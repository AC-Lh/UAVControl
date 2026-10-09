@echo off
rem Start PlanMap with SITL flight controls enabled.
rem The control switch is opt-in by design (safety gate in src/main.cpp):
rem   PLANMAP_SITL_CONTROLS=1  ->  controls enabled (SITL only)
rem Without this variable the control tab stays disabled ("control off").
rem
rem Note: the environment variable only applies to the process started here.
rem Double-clicking PlanMap.exe directly always starts with controls OFF.

setlocal
set PLANMAP_SITL_CONTROLS=1

set EXE=%~dp0..\build-release\release\PlanMap.exe
if not exist "%EXE%" (
    echo PlanMap.exe not found: %EXE%
    echo Run tools\build.ps1 first.
    pause
    exit /b 1
)

start "PlanMap" "%EXE%"
endlocal
