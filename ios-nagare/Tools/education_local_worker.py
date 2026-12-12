"""Local NVIDIA/Ollama worker. It only makes outbound requests to Jojo Supabase."""
from __future__ import annotations

import json
import logging
import os
import signal
import sys
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parent
ENV_FILE = ROOT / "education-local-worker.env"
LOG_FILE = ROOT / "education-local-worker.log"
SERVICE_NAME = "JojoEducationWorker"


def load_env() -> None:
    if not ENV_FILE.exists():
        return
    for raw in ENV_FILE.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        os.environ[key.strip()] = value.strip().strip('"').strip("'")


def setup_log() -> None:
    handlers: list[logging.Handler] = [logging.StreamHandler(sys.stdout)]
    try:
        handlers.append(logging.FileHandler(LOG_FILE, encoding="utf-8"))
    except OSError:
        pass
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s", handlers=handlers)


def request_json(url: str, payload: dict[str, Any] | None = None, headers: dict[str, str] | None = None, timeout: int = 60) -> dict[str, Any]:
    body = json.dumps(payload).encode("utf-8") if payload is not None else None
    req = urllib.request.Request(url, data=body, headers=headers or {}, method="POST" if payload is not None else "GET")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as response:
            parsed = json.loads(response.read().decode("utf-8"))
            if not isinstance(parsed, dict):
                raise RuntimeError("unexpected_response")
            return parsed
    except urllib.error.HTTPError as exc:
        # Avoid logging request headers or response bodies that could carry private content.
        raise RuntimeError(f"http_{exc.code}") from None


def maybe_cpu_busy() -> bool:
    limit = float(os.getenv("JOJO_MAX_CPU_PERCENT", "90"))
    try:
        import psutil  # Optional; the worker still runs if psutil is absent.
        return psutil.cpu_percent(interval=0.5) >= limit
    except Exception:
        return False


def ollama_generate(job: dict[str, Any]) -> tuple[dict[str, Any], int, int, str]:
    host = os.getenv("OLLAMA_HOST", "http://127.0.0.1:11434").rstrip("/")
    model = os.getenv("JOJO_LOCAL_MODEL", "qwen3:8b")
    payload = {
        "model": model,
        "stream": False,
        "format": "json",
        "think": False,
        "options": {"temperature": 0.1, "num_ctx": int(os.getenv("JOJO_LOCAL_CONTEXT", "4096")), "num_predict": 8000},
        "messages": [
            {"role": "system", "content": job["system"]},
            {"role": "user", "content": json.dumps(job["input"], ensure_ascii=False, separators=(",", ":"))},
        ],
    }
    result = request_json(host + "/api/chat", payload, {"Content-Type": "application/json"}, timeout=900)
    message = result.get("message") or {}
    content = message.get("content")
    if not isinstance(content, str) or not content.strip():
        raise RuntimeError("ollama_empty_response")
    text = content.strip()
    if text.startswith("```"):
        text = text.removeprefix("```json").removeprefix("```").removesuffix("```").strip()
    parsed = json.loads(text)
    if not isinstance(parsed, dict):
        raise RuntimeError("ollama_invalid_json")
    return parsed, int(result.get("prompt_eval_count") or 0), int(result.get("eval_count") or 0), model


def run_worker(stop: threading.Event) -> None:
    load_env()
    setup_log()
    base = os.getenv("JOJO_SUPABASE_URL", "").rstrip("/")
    anon = os.getenv("JOJO_SUPABASE_ANON_KEY", "")
    admin = os.getenv("JOJO_ADMIN_TOKEN", "")
    if not base or not anon or len(admin) < 16:
        logging.error("Configure JOJO_SUPABASE_URL, JOJO_SUPABASE_ANON_KEY, and JOJO_ADMIN_TOKEN in %s", ENV_FILE)
        if os.getenv("JOJO_WINDOWS_SERVICE") == "1":
            while not stop.wait(60):
                load_env()
                base = os.getenv("JOJO_SUPABASE_URL", "").rstrip("/")
                anon = os.getenv("JOJO_SUPABASE_ANON_KEY", "")
                admin = os.getenv("JOJO_ADMIN_TOKEN", "")
                if base and anon and len(admin) >= 16:
                    break
        else:
            return
    if stop.is_set():
        return
    endpoint = base + "/functions/v1/admin-education"
    headers = {"apikey": anon, "Authorization": "Bearer " + anon, "x-admin-token": admin, "Content-Type": "application/json"}
    logging.info("Local education worker running; model=%s; select local provider mode in Jojo HQ to enable processing", os.getenv("JOJO_LOCAL_MODEL", "qwen3:8b"))
    while not stop.is_set():
        if maybe_cpu_busy():
            logging.info("CPU busy; waiting before claiming another clip")
            stop.wait(30)
            continue
        lease: dict[str, Any] | None = None
        try:
            claim = request_json(endpoint, {"action": "claim_local"}, headers, timeout=30)
            lease = claim.get("job")
            if not lease:
                stop.wait(20)
                continue
            logging.info("Processing queued clip job %s", lease.get("id"))
            result, input_tokens, output_tokens, model = ollama_generate(lease)
            request_json(endpoint, {"action": "submit_local_result", "jobId": lease["id"], "queueMessageId": lease["messageId"],
                "claimToken": lease["claimToken"], "result": result, "model": model, "inputTokens": input_tokens, "outputTokens": output_tokens}, headers, timeout=45)
            logging.info("Saved local draft result for job %s; server validation and human review remain required", lease["id"])
        except Exception as exc:
            logging.warning("Worker call failed (%s)", str(exc)[:100])
            if lease:
                try:
                    request_json(endpoint, {"action": "fail_local_job", "jobId": lease["id"], "queueMessageId": lease["messageId"],
                        "claimToken": lease["claimToken"], "error": str(exc)[:300]}, headers, timeout=30)
                except Exception:
                    logging.warning("Could not report local failure; queue lease will expire and be recovered")
            stop.wait(20)


def run_console() -> None:
    stop = threading.Event()
    signal.signal(signal.SIGINT, lambda *_: stop.set())
    if hasattr(signal, "SIGTERM"):
        signal.signal(signal.SIGTERM, lambda *_: stop.set())
    run_worker(stop)


try:
    import win32event
    import win32service
    import win32serviceutil

    class JojoEducationWorkerService(win32serviceutil.ServiceFramework):
        _svc_name_ = SERVICE_NAME
        _svc_display_name_ = "Jojo Local Education Worker"
        _svc_description_ = "Runs queued Jojo Japanese content analysis locally with Ollama and an NVIDIA GPU."

        def __init__(self, args: list[str]):
            super().__init__(args)
            self.stop_event = threading.Event()
            self.handle = win32event.CreateEvent(None, 0, 0, None)

        def SvcStop(self) -> None:
            self.ReportServiceStatus(win32service.SERVICE_STOP_PENDING)
            self.stop_event.set()
            win32event.SetEvent(self.handle)

        def SvcDoRun(self) -> None:
            os.environ["JOJO_WINDOWS_SERVICE"] = "1"
            load_env()
            setup_log()
            thread = threading.Thread(target=run_worker, args=(self.stop_event,), daemon=True)
            thread.start()
            while thread.is_alive():
                win32event.WaitForSingleObject(self.handle, 5000)
            thread.join(timeout=5)

    if __name__ == "__main__":
        if len(sys.argv) == 1:
            run_console()
        else:
            win32serviceutil.HandleCommandLine(JojoEducationWorkerService)
except ImportError:
    if __name__ == "__main__":
        if len(sys.argv) > 1:
            raise SystemExit("Install pywin32 first: python -m pip install pywin32")
        run_console()
