@echo off
setlocal
cd /d "%~dp0"

set "PYTHON_EXE="
set "PYTHON_ARGS="

if exist "%CD%\.venv\Scripts\python.exe" (
  set "PYTHON_EXE=%CD%\.venv\Scripts\python.exe"
  call :validate_python
  if not errorlevel 1 goto checks_passed
)

where py >nul 2>nul
if not errorlevel 1 (
  set "PYTHON_EXE=py"
  set "PYTHON_ARGS=-3"
  call :validate_python
  if not errorlevel 1 goto checks_passed
)

where python >nul 2>nul
if not errorlevel 1 (
  set "PYTHON_EXE=python"
  set "PYTHON_ARGS="
  call :validate_python
  if not errorlevel 1 goto checks_passed
)

echo No usable Python environment was found.
echo Install Python 3.11 or newer, then run:
echo python -m pip install -r requirements.txt
echo python -m playwright install chromium
pause
exit /b 1

:checks_passed
if /I "%MEDIA_EXTRACTOR_CHECK_ONLY%"=="1" (
  echo Python and dependency checks passed.
  exit /b 0
)

"%PYTHON_EXE%" %PYTHON_ARGS% app.py
set "EXIT_CODE=%ERRORLEVEL%"

if not "%EXIT_CODE%"=="0" (
  echo.
  echo Service startup failed with exit code %EXIT_CODE%.
  echo Review the error above before closing this window.
  pause
)

exit /b %EXIT_CODE%

:validate_python
"%PYTHON_EXE%" %PYTHON_ARGS% -c "import sys; raise SystemExit(0 if sys.version_info[0] == 3 and sys.version_info[1] in range(11, 100) else 1)" >nul 2>nul
if errorlevel 1 exit /b 1
"%PYTHON_EXE%" %PYTHON_ARGS% -c "import flask, requests, httpx, dotenv, bs4, lxml, PIL, curl_cffi, playwright" >nul 2>nul
if errorlevel 1 exit /b 1
exit /b 0
