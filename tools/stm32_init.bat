@echo off
rem CubeMX project setup for dinosaur_library (Windows)
rem Usage: in the project folder, run  ..\dinosaur_library\tools\stm32_init.bat
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0stm32_init.ps1"
exit /b %ERRORLEVEL%
