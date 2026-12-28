@echo off
rem Starts the wizard without changing the PowerShell execution policy.
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0mega-upload-wizard.ps1" %*
exit /b %ERRORLEVEL%
