param(
  [switch]$Elevated,
  [switch]$ReplaceRunning
)

$exe = Join-Path $PSScriptRoot "build\windows\x64\runner\Release\liquid_glass_taskbar.exe"
if (-not (Test-Path $exe)) {
  Write-Error "Release executable not found: $exe"
  exit 1
}

$argsList = @()
if ($Elevated -or $ReplaceRunning) {
  $argsList += "--replace-running"
}

if ($Elevated) {
  Start-Process -FilePath $exe -Verb RunAs -ArgumentList $argsList
} elseif ($argsList.Count -gt 0) {
  Start-Process -FilePath $exe -ArgumentList $argsList
} else {
  Start-Process -FilePath $exe
}
