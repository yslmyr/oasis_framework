program OasisBplTestsRunner;

{$APPTYPE CONSOLE}
{$STRONGLINKTYPES ON}

{ Automated runtime-package test runner for TBplPluginLoader and ProbePlugin.bpl.
  Must be compiled with -LUrtl -LUOasis.Core -LUOasis.Hosting -LUOasis.Bpl.
  Program name differs from Oasis.Bpl.Tests to avoid Delphi F2092. }

uses
  System.SysUtils,
  DUnitX.Loggers.Console,
  DUnitX.TestFramework,
  Oasis.Types,
  Oasis.Errors,
  Oasis.Spin,
  Oasis.Effects,
  Oasis.Services,
  Oasis.Events,
  Oasis.Inject,
  Oasis.Context,
  Oasis.Plugin,
  Oasis.Loader,
  Oasis.Config,
  Oasis.Host,
  Oasis.BplContract,
  Oasis.BplLoader,
  Oasis.Bpl.Tests in 'Oasis.Bpl.Tests.pas';

var
  LRunner: ITestRunner;
  LResults: IRunResults;
  LLogger: ITestLogger;
begin
  ReportMemoryLeaksOnShutdown := True;
  try
    TDUnitX.CheckCommandLine;
    LRunner := TDUnitX.CreateRunner;
    LLogger := TDUnitXConsoleLogger.Create(True);
    LRunner.AddLogger(LLogger);
    LResults := LRunner.Execute;
    if not LResults.AllPassed then
      ExitCode := 1;
  except
    on E: Exception do
    begin
      Writeln(E.ClassName, ': ', E.Message);
      ExitCode := 1;
    end;
  end;
  Flush(Output);
end.
