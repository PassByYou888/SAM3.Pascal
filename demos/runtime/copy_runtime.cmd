@echo off
rem Copies the demo runtime DLLs next to the Lazarus / Delphi demo binaries.
rem Extra arguments are forwarded to copy_runtime.ps1, e.g.:
rem   copy_runtime.cmd -ServiceExe path\to\sam3_service.exe -ModelDir ..\..\cpp\gguf
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0copy_runtime.ps1" %*
exit /b %ERRORLEVEL%