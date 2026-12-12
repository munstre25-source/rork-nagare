# Run from an elevated PowerShell. The installed worker is a Windows auto-start service.
$ErrorActionPreference = "Stop"
$sourceRoot = Split-Path -Parent $PSScriptRoot
$sourceScript = Join-Path $sourceRoot "Tools\education_local_worker.py"
$template = Join-Path $sourceRoot "Tools\education-local-worker.env.example"
$installRoot = Join-Path $env:ProgramData "JojoEducationWorker"
$installedScript = Join-Path $installRoot "education_local_worker.py"
$installedEnv = Join-Path $installRoot "education-local-worker.env"
$pythonExe = (Get-Command python -ErrorAction Stop).Source

if (-not ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  throw "Open PowerShell as Administrator, then rerun this script."
}
if (-not (Test-Path -LiteralPath $sourceScript)) { throw "Worker source not found: $sourceScript" }
& $pythonExe -c "import win32serviceutil" 2>$null
if ($LASTEXITCODE -ne 0) { throw "Install the Windows service dependency first: python -m pip install pywin32" }

New-Item -ItemType Directory -Path $installRoot -Force | Out-Null
Copy-Item -LiteralPath $sourceScript -Destination $installedScript -Force
if (-not (Test-Path -LiteralPath $installedEnv)) { Copy-Item -LiteralPath $template -Destination $installedEnv }
$currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
& icacls $installRoot /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" "$($currentUser):(OI)(CI)M" | Out-Null
& $pythonExe $installedScript install --startup auto
if ($LASTEXITCODE -ne 0) { throw "Windows service registration failed." }
sc.exe config JojoEducationWorker start= delayed-auto | Out-Null
sc.exe failure JojoEducationWorker reset= 86400 actions= restart/60000/restart/300000/restart/300000 | Out-Null
Write-Host "Installed JojoEducationWorker. Configure $installedEnv, install Ollama/model, then start it with: python `"$installedScript`" start"
