@echo off
setlocal EnableExtensions DisableDelayedExpansion
pushd "%~dp0" || exit /b 1
set "ROOT=%CD%"
set "ID=windows-check-%RANDOM%-%RANDOM%"
if not exist "%ROOT%\dist\reports" mkdir "%ROOT%\dist\reports"
set "OUT=%ROOT%\dist\reports\%ID%"
set "TESTDIR=%TEMP%\Honda Clock Test %RANDOM%-%RANDOM%"
mkdir "%OUT%" || goto failed
mkdir "%TESTDIR%" || goto failed
tar.exe -xf "%ROOT%\dist\CarPlay_Clock.zip" -C "%TESTDIR%" >"%OUT%\setup.log" 2>&1
if errorlevel 1 goto failed
pushd "%TESTDIR%\CarPlay_Clock" || goto failed
ver >"%OUT%\windows.log"
echo Running Windows CMD tests...
if /i "%~1"=="--full" goto full
call install.bat 127.0.0.1:1 --status <nul >"%OUT%\connection-failure-console.log" 2>&1
echo connection_failure_exit=%ERRORLEVEL% >>"%OUT%\windows.log"
call install.bat 127.0.0.1:1 --unknown <nul >"%OUT%\invalid-arguments-console.log" 2>&1
echo invalid_arguments_exit=%ERRORLEVEL% >>"%OUT%\windows.log"
call install.bat 192.168.43.1:5555 --status <nul >"%OUT%\status-console.log" 2>&1
echo status_exit=%ERRORLEVEL% >>"%OUT%\windows.log"
if /i "%~1"=="--device-failure" (
    call :devicefailure
)
goto copyreports
:full
call install.bat 192.168.43.1:5555 <nul >"%OUT%\full-install-console.log" 2>&1
echo full_install_exit=%ERRORLEVEL% >>"%OUT%\windows.log"
:copyreports
xcopy "reports\*" "%OUT%\reports\" /E /I /Y >"%OUT%\copy.log" 2>&1
set "RESULT=%ERRORLEVEL%"
popd
if not "%RESULT%"=="0" goto failed
echo Reports saved: "%OUT%"
type "%OUT%\windows.log"
popd
pause
exit /b 0
:devicefailure
call install.bat 192.168.43.1:5555 --rate 1 <nul >"%OUT%\device-failure-console.log" 2>&1
echo device_failure_exit=%ERRORLEVEL% >>"%OUT%\windows.log"
exit /b 0
:failed
echo Test preparation or report copy failed. See "%OUT%".
pause
exit /b 1
