@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0claude-docker.ps1" %*
exit /b %ERRORLEVEL%
