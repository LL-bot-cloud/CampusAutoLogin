@echo off
cd /d "%~dp0"
if exist "%~dp0run-hidden.vbs" (
  wscript "%~dp0run-hidden.vbs"
  echo Started in background. Check login.log in about 30 seconds.
) else (
  echo run-hidden.vbs not found - please run install.bat first.
)
timeout /t 4 >nul
