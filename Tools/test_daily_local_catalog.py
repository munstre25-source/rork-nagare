import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from daily_local_catalog import prepare_public_audio, publish_batch, run


class DailyLocalCatalogTests(unittest.TestCase):
    def test_public_audio_attempt_creates_reviewable_draft_without_publication(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            video = dict(video_id="abcdefghijk", category="learning",
                         status="awaiting_authorized_audio")
            args = SimpleNamespace(
                public_audio_attempts=1, public_audio_cache=None,
                model_directory=root, device="cpu",
            )
            result = dict(newDraftsReady=0, published=0, paidInferenceCalls=0)

            def local_alignment(command, **_kwargs):
                (root / "drafts").mkdir()
                run_id = command[command.index("--run-id") + 1]
                (root / "drafts/summary.json").write_text(
                    json.dumps([dict(video_id="abcdefghijk", status="ready_for_review", runId=run_id)])
                )

            with patch("daily_local_catalog.subprocess.run", side_effect=local_alignment) as worker:
                status = prepare_public_audio(args, root, [video], result)
            self.assertEqual(status, "drafts_ready_for_review")
            self.assertEqual(result["newDraftsReady"], 1)
            self.assertEqual(result["published"], 0)
            self.assertEqual(video["status"], "ready_for_review")
            self.assertNotIn("--authorized-media", worker.call_args.args[0])

    def test_public_audio_category_selects_only_requested_sources(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            args = SimpleNamespace(
                public_audio_attempts=1, public_audio_category="podcast",
                public_audio_cache=None, model_directory=root, device="cpu",
            )
            queue = [
                dict(video_id="abcdefghijk", category="learning",
                     status="awaiting_authorized_audio"),
                dict(video_id="bcdefghijkl", category="podcast",
                     status="awaiting_authorized_audio"),
            ]

            def local_alignment(*_args, **_kwargs):
                (root / "drafts").mkdir()
                (root / "drafts/summary.json").write_text(
                    json.dumps([dict(video_id="bcdefghijkl", status="held")])
                )

            result = dict(newDraftsReady=0, published=0)
            with patch("daily_local_catalog.subprocess.run", side_effect=local_alignment):
                prepare_public_audio(args, root, queue, result)
            selected = json.loads((root / "public-candidates.json").read_text())
            self.assertEqual([v["video_id"] for v in selected], ["bcdefghijkl"])

    def test_empty_inbox_seeds_source_queue_without_loading_credentials(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            report = root / "report.json"
            report.write_text(
                json.dumps(
                    dict(
                        newSources=dict(candidates=[dict(video_id="abcdefghijk")]),
                        pending=[],
                    )
                )
            )
            args = SimpleNamespace(
                state=root,
                report=report,
                publish_reviewed=True,
                limit=0,
                use_existing_vault=False,
            )
            with patch(
                "daily_local_catalog.configuration",
                return_value=("https://example.test", "anon"),
            ), patch("daily_local_catalog.public_catalog", return_value=[]), patch(
                "daily_local_catalog.maintenance_headers"
            ) as credentials:
                result = run(args)
            credentials.assert_not_called()
            queue = json.loads((root / "source-queue.json").read_text())
            self.assertEqual(
                queue,
                [dict(video_id="abcdefghijk", status="awaiting_authorized_audio")],
            )
            self.assertEqual(result["status"], "waiting_for_authorized_media_or_review")
            self.assertEqual(result["paidInferenceCalls"], 0)

    def test_changed_draft_audio_cannot_be_published_using_an_old_review(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            report = root / "report.json"
            report.write_text(
                json.dumps(
                    dict(
                        newSources=dict(
                            candidates=[
                                dict(
                                    video_id="abcdefghijk",
                                    channel_id="expected",
                                    category="learning",
                                )
                            ]
                        ),
                        pending=[],
                    )
                )
            )
            (root / "reviews.json").write_text(
                json.dumps(
                    [
                        dict(
                            id="draft",
                            videoId="abcdefghijk",
                            notes="Reviewed audio",
                            audioSha256="old",
                        )
                    ]
                )
            )
            (root / "drafts").mkdir()
            (root / "drafts/draft.json").write_text(
                json.dumps(dict(alignment=dict(audioSha256="new")))
            )
            args = SimpleNamespace(
                state=root,
                report=report,
                publish_reviewed=True,
                limit=0,
                use_existing_vault=False,
            )
            with patch(
                "daily_local_catalog.configuration",
                return_value=("https://example.test", "anon"),
            ), patch("daily_local_catalog.public_catalog", return_value=[]), patch(
                "daily_local_catalog.maintenance_headers"
            ) as credentials:
                with self.assertRaisesRegex(ValueError, "reviewed audio"):
                    run(args)
            credentials.assert_not_called()

    def test_unlimited_run_publishes_in_api_sized_batches_and_keeps_partial_receipt(
        self,
    ):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            report = root / "report.json"
            drafts = root / "drafts"
            drafts.mkdir()
            videos = [f"video{i:06d}" for i in range(7)]
            report.write_text(
                json.dumps(
                    dict(
                        newSources=dict(
                            candidates=[
                                dict(video_id=vid, category="learning")
                                for vid in videos
                            ]
                        ),
                        pending=[],
                    )
                )
            )
            reviews = []
            for vid in videos:
                reviews.append(
                    dict(id=vid, videoId=vid, notes="Reviewed", audioSha256="same")
                )
                (drafts / (vid + ".json")).write_text(
                    json.dumps(
                        dict(
                            video_id=vid,
                            category="learning",
                            alignment=dict(audioSha256="same"),
                        )
                    )
                )
            (root / "reviews.json").write_text(json.dumps(reviews))
            args = SimpleNamespace(
                state=root,
                report=report,
                publish_reviewed=True,
                limit=0,
                use_existing_vault=False,
            )
            with patch(
                "daily_local_catalog.configuration",
                return_value=("https://example.test", "anon"),
            ), patch("daily_local_catalog.public_catalog", return_value=[]), patch(
                "daily_local_catalog.maintenance_headers"
            ), patch(
                "daily_local_catalog.reviewed_clip",
                side_effect=lambda draft, review: draft,
            ), patch(
                "daily_local_catalog.PUBLISH_BATCH_SIZE", 5
            ), patch(
                "daily_local_catalog.publish_batch",
                side_effect=[dict(accepted=5), RuntimeError("youtube_quota_exhausted")],
            ) as publish:
                result = run(args)
            self.assertEqual(
                [len(call.args[2]) for call in publish.call_args_list], [5, 2]
            )
            self.assertEqual(result["published"], 5)
            self.assertEqual(result["status"], "youtube_quota_exhausted")
            self.assertEqual(
                json.loads((root / "last-publication-receipt.json").read_text())[
                    "accepted"
                ],
                5,
            )

    def test_missing_japanese_definition_holds_clip_before_network_requests(self):
        clip = {"id": "unfinished", "lines": [{"tokens": [{"surface": "架空未登録辞書試験語"}]}]}
        with patch("daily_local_catalog.request_json") as request:
            result = publish_batch("https://example.test", {}, [clip], {})
        request.assert_not_called()
        self.assertEqual(result["accepted"], 0)
        self.assertEqual(result["rejected"][0]["reason"], "word_definitions")
        self.assertEqual(result["rejected"][0]["missingWordDefinitions"][0]["token"], 0)

    def test_source_metadata_mismatch_blocks_registration_and_publication(self):
        clips = [dict(video_id="abcdefghijk")]
        candidates = {"abcdefghijk": dict(channel_id="expected")}
        with patch(
            "daily_local_catalog.request_json",
            return_value=dict(
                videos=[
                    dict(
                        video_id="abcdefghijk",
                        metadata_candidate=True,
                        channel_id="different",
                    )
                ]
            ),
        ) as request:
            result = publish_batch("https://example.test", {}, clips, candidates)
        self.assertEqual(result["accepted"], 0)
        self.assertEqual(request.call_count, 1)

    def test_verified_source_is_registered_before_reviewed_publication(self):
        clips = [dict(video_id="abcdefghijk")]
        candidates = {
            "abcdefghijk": dict(
                channel_id="expected", channel_name="Creator", category="learning"
            )
        }
        replies = [
            dict(
                videos=[
                    dict(
                        video_id="abcdefghijk",
                        metadata_candidate=True,
                        channel_id="expected",
                    )
                ]
            ),
            dict(sources=[dict(channel_id="expected", status="resolved")]),
            dict(accepted=1),
        ]
        with patch("daily_local_catalog.request_json", side_effect=replies) as request:
            result = publish_batch("https://example.test", {}, clips, candidates)
        self.assertEqual(result["accepted"], 1)
        self.assertEqual(request.call_args_list[1].args[2]["action"], "register")
        self.assertEqual(request.call_args_list[2].args[2], {"clips": clips})
