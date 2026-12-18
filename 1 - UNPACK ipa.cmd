@echo off
setlocal enabledelayedexpansion
title Unpack IPA

set "SCRIPT=%~dp0ipa-tool.ps1"
set "TARGET="
set "MULTI="

rem 1) If an .ipa was dragged onto this file, use it.
if not "%~1"=="" set "TARGET=%~1"

rem 2) Otherwise auto-detect the .ipa sitting in this same folder.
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
powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" unpack "%TARGET%"

echo.
echo   Your files are in a project folder inside "IPAs" (one per ipa):
echo   %~dp0IPAs
echo.
echo   Open that folder in VS Code, or just use Pancake Studio.
echo.
pause
