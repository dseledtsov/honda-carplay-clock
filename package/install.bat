@echo off
setlocal EnableExtensions DisableDelayedExpansion
pushd "%~dp0" || exit /b 1
if not defined ADB (
    set "ADB=%CD%\platform-tools\windows\adb.exe"
)
if not exist "%ADB%" set "ADB=adb.exe"
if not exist "reports" mkdir "reports"
set "REPORT=%CD%\reports\honda-%RANDOM%-%RANDOM%"
mkdir "%REPORT%"
if errorlevel 1 (
    echo Cannot create diagnostic report: "%REPORT%"
    popd
    exit /b 1
)
echo Diagnostic report: "%REPORT%"
set "RESULT=1"
set "PHASE=arguments"
set "TRANSFER=not_started"
set "DEVICE_RESULT=not_started"
set "STAGE="
>"%REPORT%\host.log" echo Started: %DATE% %TIME%
ver >>"%REPORT%\host.log"
set "SERIAL=%~1"
if "%SERIAL%"=="" set /p "SERIAL=Honda ADB address or serial [192.168.43.1:5555]: "
if "%SERIAL%"=="" set "SERIAL=192.168.43.1:5555"
set "MODE="
set "RATE="
echo Target: "%SERIAL%" >>"%REPORT%\host.log"
echo Arguments: "%~2" "%~3" >>"%REPORT%\host.log"
if not "%~4"=="" goto usage
if "%~2"=="" goto connect
if "%~2"=="--status" set "MODE=--status"
if "%~2"=="--disable" set "MODE=--disable"
if "%~2"=="--enable" set "MODE=--enable"
if "%~2"=="--diagnose" set "MODE=--diagnose"
if "%~2"=="--rate" (
    set "MODE=--rate"
    set "RATE=%~3"
)
if "%MODE%"=="" goto usage
if "%MODE%"=="--rate" (
    if "%RATE%"=="" goto usage
    for /f "delims=0123456789" %%D in ("%RATE%") do goto usage
) else (
    if not "%~3"=="" goto usage
)
:connect
set "PHASE=adb_version"
"%ADB%" version >>"%REPORT%\host.log" 2>&1
if errorlevel 1 goto failed
set "PHASE=adb_connection"
echo "%SERIAL%"| findstr ":" >nul && "%ADB%" connect "%SERIAL%" >>"%REPORT%\host.log" 2>&1
"%ADB%" -s "%SERIAL%" get-state >"%REPORT%\connection.txt" 2>&1
if errorlevel 1 goto failed
findstr /x "device" "%REPORT%\connection.txt" >nul
if errorlevel 1 goto failed
set "PHASE=create_staging"
set "STAGE=/data/local/tmp/honda-clock-staging-win-%RANDOM%-%RANDOM%"
"%ADB%" -s "%SERIAL%" shell "mkdir -m 700 %STAGE%" >>"%REPORT%\host.log" 2>&1
if errorlevel 1 goto failed
set "PHASE=create_remote_report"
"%ADB%" -s "%SERIAL%" shell "mkdir -m 700 %STAGE%/report" >>"%REPORT%\host.log" 2>&1
if errorlevel 1 goto cleanupfail
set "PHASE=push_probe"
"%ADB%" -s "%SERIAL%" push "bin\arm64\honda-clock-probe" "%STAGE%/probe" >>"%REPORT%\host.log" 2>&1
if errorlevel 1 goto cleanupfail
set "PHASE=push_patch"
"%ADB%" -s "%SERIAL%" push "bin\arm64\honda-clock-patch" "%STAGE%/patch" >>"%REPORT%\host.log" 2>&1
if errorlevel 1 goto cleanupfail
for %%F in (run.sh watchdog.sh control.sh boot.sh device-install.sh install-device.sh CarPlay_Clock_Boot.apk) do (
    set "PHASE=push_%%F"
    "%ADB%" -s "%SERIAL%" push "%%F" "%STAGE%/%%F" >>"%REPORT%\host.log" 2>&1
    if errorlevel 1 goto cleanupfail
)
set "PHASE=device_installation"
echo Running device checks. Calibration takes about one minute.
"%ADB%" -s "%SERIAL%" shell -T "sh %STAGE%/install-device.sh %STAGE% %MODE% %RATE%" >"%REPORT%\install.log" 2>&1
set "RESULT=%ERRORLEVEL%"
set "DEVICE_RESULT=%RESULT%"
type "%REPORT%\install.log"
call :cleanup
if not "%RESULT%"=="0" goto finish
set "PHASE=completed"
goto finish
:cleanupfail
set "RESULT=%ERRORLEVEL%"
if "%RESULT%"=="0" set "RESULT=1"
call :cleanup
goto finish
:failed
set "RESULT=%ERRORLEVEL%"
if "%RESULT%"=="0" set "RESULT=1"
goto finish
:usage
set "RESULT=2"
echo Usage: install.bat [ADB serial] [--rate Hz ^| --status ^| --disable ^| --enable ^| --diagnose]
:finish
if not "%RESULT%"=="0" (
    echo.
    echo Failed at %PHASE% [exit code %RESULT%].
    if exist "%REPORT%\connection.txt" type "%REPORT%\connection.txt"
) else (
    echo.
    echo Finished.
)
>"%REPORT%\host-result.txt" echo exit_code=%RESULT%
>>"%REPORT%\host-result.txt" echo phase=%PHASE%
>>"%REPORT%\host-result.txt" echo device_exit_code=%DEVICE_RESULT%
>>"%REPORT%\host-result.txt" echo report_transfer=%TRANSFER%
>>"%REPORT%\host.log" echo Finished: %DATE% %TIME%
type "%REPORT%\host-result.txt" >>"%REPORT%\host.log"
echo Report: "%REPORT%"
pause
popd
exit /b %RESULT%
:cleanup
"%ADB%" -s "%SERIAL%" pull "%STAGE%/report/." "%REPORT%" >>"%REPORT%\host.log" 2>&1
if errorlevel 1 (
    set "TRANSFER=failed"
    echo Report transfer incomplete. Recover with adb pull %STAGE%/report
    echo remote_report=%STAGE%/report >>"%REPORT%\host.log"
    if "%RESULT%"=="0" (
        set "RESULT=1"
        set "PHASE=report_transfer"
    )
) else (
    set "TRANSFER=complete"
    "%ADB%" -s "%SERIAL%" shell "rm -rf %STAGE%/report" >>"%REPORT%\host.log" 2>&1
    if errorlevel 1 echo remote_report_cleanup_failed=%STAGE%/report >>"%REPORT%\host.log"
)
"%ADB%" -s "%SERIAL%" shell "rm -f %STAGE%/root.key %STAGE%/root-call.sh %STAGE%/probe %STAGE%/patch %STAGE%/run.sh %STAGE%/watchdog.sh %STAGE%/control.sh %STAGE%/boot.sh %STAGE%/device-install.sh %STAGE%/CarPlay_Clock_Boot.apk %STAGE%/install-device.sh; rmdir %STAGE% 2>/dev/null || true" >>"%REPORT%\host.log" 2>&1
if errorlevel 1 echo remote_staging_cleanup_failed=%STAGE% >>"%REPORT%\host.log"
exit /b 0
