@echo off
rem ============================================================================
rem  Oasis framework - one-click build & test (Delphi 13 / RAD Studio 37.0)
rem
rem  Builds the runtime packages, builds + runs all test suites (core, OTL, BPL, mORMot) on Win32 and in an isolated Win64 smoke, and builds/runs the demos.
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
mkdir "%BIN%\dcu_otl"
mkdir "%BIN%\dcu_tests"
mkdir "%BIN%\dcu_otl_tests"
mkdir "%BIN%\dcu_bpl_tests"
mkdir "%BIN%\dcu_otl_demo"
mkdir "%BIN%\dcu_mormot_tests"
mkdir "%BIN%\dcu_mormot_demo"
for %%I in ("%DCC%") do set "DCCBIN=%%~dpI"
set "PATH=%BIN%;%DCCBIN%;%PATH%"

echo.
echo [1/6] Building runtime packages...
pushd "%CORE%" && "%DCC%" -B %NS% -U"%CORE%" -LE"%BIN%" -LN"%BIN%" Oasis.Core.dpk   || goto :fail
popd
pushd "%HOSTING%" && "%DCC%" -B %NS% -U"%CORE%" -U"%HOSTING%" -U"%BIN%" -LE"%BIN%" -LN"%BIN%" Oasis.Hosting.dpk || goto :fail
popd
if not exist "%OTL%\OtlParallel.pas" goto :skip_otl_pkg
pushd "%OTLP%" && "%DCC%" -B %NS% -U"%CORE%" -U"%OTLP%" -U"%OTL%" -U"%OTL%\src" -U"%BIN%" -LE"%BIN%" -LN"%BIN%" -NU"%BIN%\dcu_otl" -N0"%BIN%\dcu_otl" Oasis.Otl.dpk || goto :fail
popd
goto :after_otl_pkg
:skip_otl_pkg
echo SKIP: OmniThreadLibrary not found at %OTL% - Oasis.Otl.dpk not built
:after_otl_pkg
pushd "%BPLP%" && "%DCC%" -B %NS% -U"%CORE%" -U"%HOSTING%" -U"%BPLP%" -U"%BIN%" -LE"%BIN%" -LN"%BIN%" Oasis.Bpl.dpk || goto :fail
popd
pushd "%UIP%" && "%DCC%" -B %NS% -U"%CORE%" -U"%UIP%" -U"%BIN%" -LE"%BIN%" -LN"%BIN%" Oasis.UI.dpk || goto :fail
popd

echo [2/6] Building + running MVP test suite (Core + Hosting)...
pushd "%ROOT%tests" && "%DCC%" -B -U"%DUX%" -NU"%BIN%\dcu_tests" -N0"%BIN%\dcu_tests" Oasis.Tests.dpr || goto :fail
call :run_checked Oasis.Tests.exe || goto :fail
popd

echo [3/6] Building + running OTL test suite...
if not exist "%OTL%\OtlParallel.pas" goto :skip_otl_tests
pushd "%ROOT%tests\otl" && "%DCC%" -B %NS% -U"%DUX%" -U"%OTL%" -U"%OTL%\src" -NU"%BIN%\dcu_otl_tests" -N0"%BIN%\dcu_otl_tests" Oasis.Otl.Tests.dpr || goto :fail
call :run_checked Oasis.Otl.Tests.exe || goto :fail
popd
goto :after_otl_tests
:skip_otl_tests
echo SKIP: OmniThreadLibrary not found at %OTL% - Oasis.Otl.Tests skipped
:after_otl_tests

echo [+] Building + running BPL loader test suite (ProbePlugin + Oasis.Bpl.Tests)...
pushd "%ROOT%tests\bpl" && "%DCC%" -B %NS% -U"%CORE%" -U"%HOSTING%" -U"%BPLP%" -U"%BIN%" -U. -LE. -LN. ProbePlugin.dpk || goto :fail
"%DCC%" -B %NS% -U"%DUX%" -U"%CORE%" -U"%HOSTING%" -U"%BPLP%" -U"%BIN%" -U. -NU"%BIN%\dcu_bpl_tests" -N0"%BIN%\dcu_bpl_tests" -LUrtl -LUOasis.Core -LUOasis.Hosting -LUOasis.Bpl Oasis.Bpl.Tests.dpr || goto :fail
call :run_checked Oasis.Bpl.Tests.exe || goto :fail
popd

echo [4/6] Building demos...
pushd "%ROOT%demos\ConsoleDemo" && "%DCC%" -B ConsoleDemo.dpr || goto :fail
popd
if not exist "%OTL%\OtlParallel.pas" goto :skip_otl_demo
pushd "%ROOT%demos\OtlDemo" && "%DCC%" -B %NS% -U"%OTL%" -U"%OTL%\src" -NU"%BIN%\dcu_otl_demo" -N0"%BIN%\dcu_otl_demo" OasisOtlDemo.dpr || goto :fail
popd
goto :after_otl_demo
:skip_otl_demo
echo SKIP: OmniThreadLibrary not found at %OTL% - OasisOtlDemo not built
:after_otl_demo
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
if not exist "%MORMOT%\src\core\mormot.core.interfaces.pas" goto :skip_mormot_w32
pushd "%ROOT%tests\mormot" && "%DCC%" -B %NS% -U"%DUX%" -U"%CORE%" -U"%HOSTING%" -U"%MORMOT%\src\core" -U"%MORMOT%\src\soa" -U"%MORMOT%\static" -NU"%BIN%\dcu_mormot_tests" -N0"%BIN%\dcu_mormot_tests" Oasis.Mormot.Tests.dpr || goto :fail
call :run_checked Oasis.Mormot.Tests.exe || goto :fail
popd
pushd "%ROOT%demos\MormotBridgeDemo" && "%DCC%" -B %NS% -U"%MORMOT%\src\core" -U"%MORMOT%\src\soa" -U"%MORMOT%\static" -NU"%BIN%\dcu_mormot_demo" -N0"%BIN%\dcu_mormot_demo" MormotBridgeDemo.dpr || goto :fail
popd
goto :mormot_done
:skip_mormot_w32
echo SKIP: mormot2 not found at %MORMOT% - bridge not built
:mormot_done

echo [+] Win64 smoke (isolated in %%TEMP%%\oasis-w64-buildcmd, SKIP when dcc64 absent)...
set "DCC64=%DCCBIN%dcc64.exe"
if not exist "%DCC64%" goto :skip_w64_all
set "W64OUT=%TEMP%\oasis-w64-buildcmd"
if exist "%W64OUT%" rmdir /s /q "%W64OUT%"
mkdir "%W64OUT%" || goto :fail
mkdir "%W64OUT%\dcu_pkg" || goto :fail
mkdir "%W64OUT%\dcu_tests" || goto :fail
mkdir "%W64OUT%\dcu_bpl" || goto :fail
mkdir "%W64OUT%\dcu_otl" || goto :fail
mkdir "%W64OUT%\dcu_mormot" || goto :fail

pushd "%CORE%" && "%DCC64%" -B %NS% -U"%CORE%" -LE"%W64OUT%" -LN"%W64OUT%" -NU"%W64OUT%\dcu_pkg" -NO"%W64OUT%\dcu_pkg" Oasis.Core.dpk || goto :fail
popd
pushd "%HOSTING%" && "%DCC64%" -B %NS% -U"%CORE%" -U"%HOSTING%" -U"%W64OUT%" -LE"%W64OUT%" -LN"%W64OUT%" -NU"%W64OUT%\dcu_pkg" -NO"%W64OUT%\dcu_pkg" Oasis.Hosting.dpk || goto :fail
popd
pushd "%BPLP%" && "%DCC64%" -B %NS% -U"%CORE%" -U"%HOSTING%" -U"%BPLP%" -U"%W64OUT%" -LE"%W64OUT%" -LN"%W64OUT%" -NU"%W64OUT%\dcu_pkg" -NO"%W64OUT%\dcu_pkg" Oasis.Bpl.dpk || goto :fail
popd
pushd "%UIP%" && "%DCC64%" -B %NS% -U"%CORE%" -U"%UIP%" -U"%W64OUT%" -LE"%W64OUT%" -LN"%W64OUT%" -NU"%W64OUT%\dcu_pkg" -NO"%W64OUT%\dcu_pkg" Oasis.UI.dpk || goto :fail
popd

pushd "%ROOT%tests" && "%DCC64%" -B -U"%DUX%" -E"%W64OUT%" -NU"%W64OUT%\dcu_tests" -NO"%W64OUT%\dcu_tests" Oasis.Tests.dpr || goto :fail
popd
call :run_checked "%W64OUT%\Oasis.Tests.exe" || goto :fail

pushd "%ROOT%tests\bpl" && "%DCC64%" -B %NS% -U"%CORE%" -U"%HOSTING%" -U"%BPLP%" -U"%W64OUT%" -U. -LE"%W64OUT%" -LN"%W64OUT%" -NU"%W64OUT%\dcu_bpl" -NO"%W64OUT%\dcu_bpl" ProbePlugin.dpk || goto :fail
"%DCC64%" -B -U"%DUX%" -U"%CORE%" -U"%HOSTING%" -U"%BPLP%" -U"%W64OUT%" -U. -E"%W64OUT%" -LE"%W64OUT%" -LN"%W64OUT%" -NU"%W64OUT%\dcu_bpl" -NO"%W64OUT%\dcu_bpl" -LUrtl -LUOasis.Core -LUOasis.Hosting -LUOasis.Bpl Oasis.Bpl.Tests.dpr || goto :fail
popd
call :run_w64_checked "%W64OUT%\Oasis.Bpl.Tests.exe" || goto :fail

if not exist "%OTL%\OtlParallel.pas" goto :skip_w64_otl
pushd "%OTLP%" && "%DCC64%" -B %NS% -U"%CORE%" -U"%OTLP%" -U"%OTL%" -U"%OTL%\src" -U"%W64OUT%" -LE"%W64OUT%" -LN"%W64OUT%" -NU"%W64OUT%\dcu_otl" -NO"%W64OUT%\dcu_otl" Oasis.Otl.dpk || goto :fail
popd
pushd "%ROOT%tests\otl" && "%DCC64%" -B %NS% -U"%DUX%" -U"%OTL%" -U"%OTL%\src" -E"%W64OUT%" -NU"%W64OUT%\dcu_otl" -NO"%W64OUT%\dcu_otl" Oasis.Otl.Tests.dpr || goto :fail
popd
call :run_checked "%W64OUT%\Oasis.Otl.Tests.exe" || goto :fail
goto :after_w64_otl
:skip_w64_otl
echo SKIP: OmniThreadLibrary not found at %OTL% - Win64 OTL smoke skipped
:after_w64_otl

if not exist "%MORMOT%\src\core\mormot.core.interfaces.pas" goto :skip_w64_mormot
pushd "%ROOT%tests\mormot" && "%DCC64%" -B %NS% -U"%DUX%" -U"%CORE%" -U"%HOSTING%" -U"%MORMOT%\src\core" -U"%MORMOT%\src\soa" -U"%MORMOT%\static" -E"%W64OUT%" -NU"%W64OUT%\dcu_mormot" -NO"%W64OUT%\dcu_mormot" Oasis.Mormot.Tests.dpr || goto :fail
popd
call :run_checked "%W64OUT%\Oasis.Mormot.Tests.exe" || goto :fail
goto :after_w64_mormot
:skip_w64_mormot
echo SKIP: mormot2 not found at %MORMOT% - Win64 mORMot smoke skipped
:after_w64_mormot

if defined W64OUT if exist "%W64OUT%" rmdir /s /q "%W64OUT%"
goto :after_w64_all
:skip_w64_all
echo SKIP: dcc64.exe not found at %DCC64% - Win64 smoke skipped
:after_w64_all

echo.
echo ALL GREEN - packages in bin\, tests passed, demos built.
exit /b 0

:fail
if defined W64OUT if exist "%W64OUT%" rmdir /s /q "%W64OUT%"
echo.
echo BUILD FAILED - see errors above.
exit /b 1

:run_w64_checked
setlocal
set "PATH=%W64OUT%;%DCCBIN%..\bin64;%PATH%"
call :run_checked %*
set "W64RC=%ERRORLEVEL%"
endlocal & exit /b %W64RC%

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
