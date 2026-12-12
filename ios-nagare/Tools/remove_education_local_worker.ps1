# Run from an elevated PowerShell. Keeps the private env file for a possible reinstall.
$ErrorActionPreference = "Stop"
$installRoot = Join-Path $env:ProgramData "JojoEducationWorker"
$installedScript = Join-Path $installRoot "education_local_worker.py"
$pythonExe = (Get-Command python -ErrorAction Stop).Source
if (-not ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  throw "Open PowerShell as Administrator, then rerun this script."
}
if (Test-Path -LiteralPath $installedScript) {
  & $pythonExe $installedScript stop 2>$null
  & $pythonExe $installedScript remove
}
Write-Host "Removed the JojoEducationWorker service. Private config remains in $installRoot."
