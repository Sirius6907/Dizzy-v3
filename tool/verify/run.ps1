# Runs the stream verification harness and opens the report.
#
#   tool\verify\run.ps1
#   tool\verify\run.ps1 -Target dune-part-two
#   tool\verify\run.ps1 -Target breaking-bad-s1e1 -MaxSources 1
#
# ASCII only: this script is read on Windows terminals.
#
# Exit codes: 0 when the harness wrote a report (some sources may still be
# UNPLAYABLE - that is a finding, not an error), non-zero when it crashed.

param(
  [string]$Target = '',
  [int]$MaxSources = 2,
  [switch]$NoOpen
)

$ErrorActionPreference = 'Stop'

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Split-Path -Parent (Split-Path -Parent $here)
Set-Location $root

$flutter = 'C:\Users\opcha\flutter\bin\flutter.bat'
if (-not (Test-Path $flutter)) {
  $cmd = Get-Command flutter -ErrorAction SilentlyContinue
  if ($null -eq $cmd) {
    Write-Host 'flutter not found. Install Flutter or set $flutter in this script.' -ForegroundColor Red
    exit 1
  }
  $flutter = $cmd.Source
}

Write-Host 'Dizzy stream verification' -ForegroundColor Cyan
Write-Host "  package:  $root"
Write-Host "  target:   $(if ($Target) { $Target } else { 'all' })"
Write-Host "  sources:  up to $MaxSources per provider"
Write-Host ''

# ffprobe/ffmpeg are used for duration, codec and frame checks. Missing tools
# do not stop the run: those checks report as skipped instead.
$ffprobe = Get-Command ffprobe -ErrorAction SilentlyContinue
$ffmpeg = Get-Command ffmpeg -ErrorAction SilentlyContinue
if ($null -eq $ffprobe -or $null -eq $ffmpeg) {
  Write-Host 'WARNING: ffprobe/ffmpeg not on PATH. Probe and frame checks will be skipped.' -ForegroundColor Yellow
  Write-Host '         Expected at C:\ffmpeg\bin.' -ForegroundColor Yellow
  Write-Host ''
}

$flutterArgs = @(
  'test',
  'tool/verify/verify_test.dart',
  '--reporter',
  'expanded',
  "--dart-define=VERIFY_MAX_SOURCES=$MaxSources"
)
if ($Target) {
  $flutterArgs += "--dart-define=VERIFY_TARGET=$Target"
}

& $flutter @flutterArgs
$code = $LASTEXITCODE

Write-Host ''
$latest = Join-Path $root 'tool/verify/out/latest.txt'
if (Test-Path $latest) {
  $dir = (Get-Content $latest -Raw).Trim()
  $report = Join-Path $dir 'index.html'
  Write-Host "Report: $report" -ForegroundColor Green
  if ((Test-Path $report) -and (-not $NoOpen)) {
    Start-Process $report | Out-Null
  }
} elseif ($code -eq 0) {
  Write-Host 'No report was written. Check the console output above.' -ForegroundColor Yellow
}

exit $code

