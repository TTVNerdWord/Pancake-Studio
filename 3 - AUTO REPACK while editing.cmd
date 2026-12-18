@echo off
setlocal enabledelayedexpansion
title Auto-repack (leave this window open)

set "SCRIPT=%~dp0ipa-tool.ps1"
set "TARGET="
set "MULTI="

if not "%~1"=="" set "TARGET=%~1"

if not defined TARGET (
  for %%F in ("%~dp0*.ipa") do (
    if exist "%%~fF" (
      if defined TARGET ( set "MULTI=1" ) else ( set "TARGET=%%~fF" )
    )
  )
)

if defined MULTI (
  set "TARGET="
  echo.
  echo   There is more than one .ipa in this folder.
)

if not defined TARGET (
  echo.
  echo   No .ipa found in this folder.
  echo   Drag your .ipa onto this window and press Enter,
  echo   or paste the full path to the .ipa and press Enter.
  echo.
  set /p "TARGET=IPA path: "
)

set TARGET=%TARGET:"=%

if not exist "%TARGET%" (
  echo.
  echo   Could not find that file:
  echo   %TARGET%
  echo.
  pause
  exit /b 1
)

echo.
echo   Watching for saves. Edit files, press Ctrl+S, watch this window.
echo   Close this window (or press Ctrl+C) when you are done.
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" watch "%TARGET%"
echo.
pause
