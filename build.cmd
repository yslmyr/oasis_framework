@echo off
rem ============================================================================
rem  Oasis framework - one-click build & test (Delphi 13 / RAD Studio 37.0)
rem
rem  Builds the runtime packages, both test suites (runs them), and the demos.
rem  Edit the paths below if your Delphi or OmniThreadLibrary lives elsewhere.
rem ============================================================================
setlocal

if not defined DCC if defined BDS set "DCC=%BDS%\bin\dcc32.exe"
if not defined DCC set "DCC=C:\Program Files (x86)\Embarcadero\Studio\37.0\bin\dcc32.EXE"
if not defined DUX if defined BDS set "DUX=%BDS%\source\DunitX"
if not defined DUX set "DUX=C:\Program Files (x86)\Embarcadero\Studio\37.0\source\DunitX"
if not defined OTL set "OTL=D:\code\awesome-pascal\OmniThreadLibrary"
set "ROOT=%~dp0"
set "NS=-NSWinapi;System;System.Win;Vcl;System.Classes"

set "CORE=%ROOT%src\Oasis.Core"
set "HOSTING=%ROOT%src\Oasis.Hosting"
set "OTLP=%ROOT%src\Oasis.Otl"
set "BPLP=%ROOT%src\Oasis.Bpl"
set "UIP=%ROOT%src\Oasis.UI"
set "BIN=%ROOT%bin"

if exist "%BIN%" rmdir /s /q "%BIN%"
mkdir "%BIN%"
for %%I in ("%DCC%") do set "DCCBIN=%%~dpI"
set "PATH=%BIN%;%DCCBIN%;%PATH%"

echo.
echo [1/6] Building runtime packages...
pushd "%CORE%" && "%DCC%" -B %NS% -U"%CORE%" -LE"%BIN%" -LN"%BIN%" Oasis.Core.dpk   || goto :fail
popd
pushd "%HOSTING%" && "%DCC%" -B %NS% -U"%CORE%" -U"%HOSTING%" -U"%BIN%" -LE"%BIN%" -LN"%BIN%" Oasis.Hosting.dpk || goto :fail
popd
pushd "%OTLP%" && "%DCC%" -B %NS% -U"%CORE%" -U"%OTLP%" -U"%OTL%" -U"%OTL%\src" -U"%BIN%" -LE"%BIN%" -LN"%BIN%" Oasis.Otl.dpk || goto :fail
popd
pushd "%BPLP%" && "%DCC%" -B %NS% -U"%CORE%" -U"%HOSTING%" -U"%BPLP%" -U"%BIN%" -LE"%BIN%" -LN"%BIN%" Oasis.Bpl.dpk || goto :fail
popd
pushd "%UIP%" && "%DCC%" -B %NS% -U"%CORE%" -U"%UIP%" -U"%BIN%" -LE"%BIN%" -LN"%BIN%" Oasis.UI.dpk || goto :fail
popd

echo [2/6] Building + running MVP test suite (Core + Hosting)...
pushd "%ROOT%tests" && "%DCC%" -B -U"%DUX%" Oasis.Tests.dpr || goto :fail
call :run_checked Oasis.Tests.exe || goto :fail
popd

echo [3/6] Building + running OTL test suite...
pushd "%ROOT%tests\otl" && "%DCC%" -B %NS% -U"%DUX%" -U"%OTL%" -U"%OTL%\src" Oasis.Otl.Tests.dpr || goto :fail
call :run_checked Oasis.Otl.Tests.exe || goto :fail
popd

echo [+] Building + running BPL loader test suite (ProbePlugin + Oasis.Bpl.Tests)...
pushd "%ROOT%tests\bpl" && "%DCC%" -B %NS% -U"%CORE%" -U"%HOSTING%" -U"%BPLP%" -U"%BIN%" -U. -LE. -LN. ProbePlugin.dpk || goto :fail
"%DCC%" -B %NS% -U"%DUX%" -U"%CORE%" -U"%HOSTING%" -U"%BPLP%" -U"%BIN%" -U. -LUrtl -LUOasis.Core -LUOasis.Hosting -LUOasis.Bpl Oasis.Bpl.Tests.dpr || goto :fail
call :run_checked Oasis.Bpl.Tests.exe || goto :fail
popd

echo [4/6] Building demos...
pushd "%ROOT%demos\ConsoleDemo" && "%DCC%" -B ConsoleDemo.dpr || goto :fail
popd
pushd "%ROOT%demos\OtlDemo" && "%DCC%" -B %NS% -U"%OTL%" -U"%OTL%\src" OasisOtlDemo.dpr || goto :fail
popd
pushd "%ROOT%demos\CascadeDemo" && "%DCC%" -B CascadeDemo.dpr || goto :fail
popd
pushd "%ROOT%demos\ConfigDemo" && "%DCC%" -B ConfigDemo.dpr || goto :fail
popd
pushd "%ROOT%demos\WaterfallDemo" && "%DCC%" -B WaterfallDemo.dpr || goto :fail
popd
pushd "%ROOT%demos\UiMarshalDemo" && "%DCC%" -B UiMarshalDemo.dpr || goto :fail
popd

echo [5/6] Building BPL sample plugin (requires Oasis.Core + Oasis.Bpl)...
pushd "%ROOT%samples\BplPlugin" && "%DCC%" -B %NS% -U"%CORE%" -U"%HOSTING%" -U"%BPLP%" -U"%BIN%" -U. SamplePlugin.dpk || goto :fail
popd

echo [6/6] Building + running BPL host demo (runtime packages -LUrtl..-LUOasis.Bpl)...
pushd "%ROOT%demos\BplDemo" && "%DCC%" -B %NS% -U"%CORE%" -U"%HOSTING%" -U"%BPLP%" -U"%BIN%" -LUrtl -LUOasis.Core -LUOasis.Hosting -LUOasis.Bpl BplDemo.dpr || goto :fail
if exist bpldemo_out.txt del /f /q bpldemo_out.txt
call :run_checked BplDemo.exe || goto :fail
findstr /c:"Hello from BPL, world" bpldemo_out.txt >nul || goto :fail
findstr /c:"Pending: 0  Failed: 0" bpldemo_out.txt >nul || goto :fail
popd

echo [+] Building VCL host demo (plugin-manager GUI, runtime packages) + selftest...
pushd "%ROOT%demos\VclHostDemo" && "%DCC%" -B %NS% -U"%CORE%" -U"%HOSTING%" -U"%BPLP%" -U"%UIP%" -U"%BIN%" -LUrtl -LUvcl -LUOasis.Core -LUOasis.Hosting -LUOasis.Bpl -LUOasis.UI HostApp.dpr || goto :fail
popd
pushd "%ROOT%samples\VclBplPlugin" && "%DCC%" -B %NS% -U"%CORE%" -U"%HOSTING%" -U"%BPLP%" -U"%BIN%" -U. VclBplPlugin.dpk || goto :fail
popd
pushd "%ROOT%demos\VclHostDemo"
if exist vclhost_selftest.txt del /f /q vclhost_selftest.txt
HostApp.exe /selftest
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" goto :fail
findstr /c:"mounted-bpl" vclhost_selftest.txt || goto :fail
findstr /c:"views:4;" vclhost_selftest.txt || goto :fail
findstr /c:"after-unload:pending=1,views=2;" vclhost_selftest.txt || goto :fail
findstr /c:"after-remount:pending=0,views=4;" vclhost_selftest.txt || goto :fail
findstr /c:"EXCEPTION:" vclhost_selftest.txt >nul && goto :fail
popd

echo [+] Building Oasis Showroom (six-scenario Cordis showcase GUI) + selftest...
pushd "%ROOT%demos\VclShowroom" && "%DCC%" -B %NS% -LUrtl -LUvcl Showroom.dpr || goto :fail
Showroom.exe /selftest
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" goto :fail
type vclshowroom_selftest.txt
popd

echo [+] Building BPL Suite demo (host exe + interface-oriented BPL modules) + selftest...
set "SUITE=%ROOT%demos\BplSuiteDemo"
pushd "%SUITE%\shared" && "%DCC%" -B %NS% -LE"%BIN%" -LN"%BIN%" SuiteContracts.dpk || goto :fail
popd
pushd "%SUITE%\modules\SuiteCore" && "%DCC%" -B %NS% -U"%CORE%" -U"%BPLP%" -U"%HOSTING%" -U"%BIN%" -U"%SUITE%\shared" -U. SuiteCore.dpk || goto :fail
popd
pushd "%SUITE%\modules\SuiteDashboard" && "%DCC%" -B %NS% -U"%CORE%" -U"%BPLP%" -U"%HOSTING%" -U"%BIN%" -U"%SUITE%\shared" -U. SuiteDashboard.dpk || goto :fail
popd
pushd "%SUITE%\modules\SuiteOrders" && "%DCC%" -B %NS% -U"%CORE%" -U"%BPLP%" -U"%HOSTING%" -U"%BIN%" -U"%SUITE%\shared" -U. SuiteOrders.dpk || goto :fail
popd
pushd "%SUITE%\host" && "%DCC%" -B %NS% -U"%CORE%" -U"%HOSTING%" -U"%BPLP%" -U"%BIN%" -LUrtl -LUvcl -LUOasis.Core -LUOasis.Hosting -LUOasis.Bpl SuiteHost.dpr || goto :fail
SuiteHost.exe /selftest
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" goto :fail
type bplsuite_selftest.txt
popd

if not defined MORMOT set "MORMOT=D:\code\awesome-pascal\mormot2"

echo [+] Building + running mORMot bridge tests + demo (SKIP when mormot2 absent)...
if not exist "%MORMOT%\src\core\mormot.core.interfaces.pas" (
  echo SKIP: mormot2 not found at %MORMOT% - bridge not built
  goto :mormot_done
)
pushd "%ROOT%tests\mormot" && "%DCC%" -B %NS% -U"%DUX%" -U"%CORE%" -U"%HOSTING%" -U"%MORMOT%\src\core" -U"%MORMOT%\src\soa" -U"%MORMOT%\static" Oasis.Mormot.Tests.dpr || goto :fail
call :run_checked Oasis.Mormot.Tests.exe || goto :fail
popd
pushd "%ROOT%demos\MormotBridgeDemo" && "%DCC%" -B %NS% -U"%MORMOT%\src\core" -U"%MORMOT%\src\soa" -U"%MORMOT%\static" MormotBridgeDemo.dpr || goto :fail
popd
:mormot_done

echo.
echo ALL GREEN - packages in bin\, tests passed, demos built.
exit /b 0

:fail
echo.
echo BUILD FAILED - see errors above.
exit /b 1

:run_checked
set "ERRFILE=%TEMP%\oasis_test_err.tmp"
if exist "%ERRFILE%" del /f /q "%ERRFILE%"
%* 2>"%ERRFILE%"
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" goto :rc_failed
set "ERRSIZE="
if not exist "%ERRFILE%" exit /b 0
for %%F in ("%ERRFILE%") do set "ERRSIZE=%%~zF"
if not "%ERRSIZE%"=="0" goto :rc_stderr
del /f /q "%ERRFILE%"
exit /b 0
:rc_failed
echo [FAIL] EXIT CODE %RC% for %*
if exist "%ERRFILE%" type "%ERRFILE%"
if exist "%ERRFILE%" del /f /q "%ERRFILE%"
exit /b 1
:rc_stderr
echo [FAIL] STDERR/LEAK DETECTED (%ERRSIZE% bytes) for %*
if exist "%ERRFILE%" type "%ERRFILE%"
if exist "%ERRFILE%" del /f /q "%ERRFILE%"
exit /b 1
