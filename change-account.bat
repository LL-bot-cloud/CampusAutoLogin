@echo off
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-ChildItem -LiteralPath '%~dp0' -Recurse -ErrorAction SilentlyContinue | Unblock-File -ErrorAction SilentlyContinue"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$e=New-Object System.Text.UTF8Encoding($true); Get-ChildItem -Path '%~dp0*.ps1' | ForEach-Object { $t=[IO.File]::ReadAllText($_.FullName,[Text.Encoding]::UTF8); [IO.File]::WriteAllText($_.FullName,$t,$e) }"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0change-account.ps1"
echo.
pause
