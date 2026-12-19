$exe = Join-Path $PSScriptRoot "build\windows\x64\runner\Release\liquid_glass_taskbar.exe"
if (-not (Test-Path $exe)) {
  Write-Error "Release executable not found: $exe"
  exit 1
}
Start-Process -FilePath $exe
