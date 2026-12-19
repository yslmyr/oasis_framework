program BplDemo;

{$APPTYPE CONSOLE}

{ Oasis phase-3 demo: load a real BPL plugin dynamically. Builds and uses a
  TBplPluginLoader (Kind='bpl'); Host.Mount('bpl:<path>') routes to it. The
  plugin (samples/BplPlugin/SamplePlugin.bpl) registers an IGreeting service via
  its factory; the host resolves it and prints the greeting.

  Notes:
  - The host EXE must be built with `-LUrtl -LUOasis.Core -LUOasis.Hosting -LUOasis.Bpl`
    so it shares the Delphi RTL (rtl.bpl) and Oasis runtime packages (single
    class identity for [Inject] / TOasisPlugin / class list).
    (rtl*.bpl and Oasis.*.bpl must be on PATH at run time.)
  - Under `-LUrtl` this console app's stdout can be silently dropped, so results
    are ALSO written to bpldemo_out.txt next to the EXE. }

uses
  System.SysUtils,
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
  Oasis.Host,
  Oasis.Config,
  Oasis.BplContract,
  Oasis.BplLoader,
  SampleContract in '..\..\samples\BplPlugin\SampleContract.pas';

var
  Host: THost;
  Bpl: IPluginLoader;
  G: IGreeting;
  BplPath, OutPath: string;
  LOut: TextFile;
begin
  ReportMemoryLeaksOnShutdown := True;
  if ParamStr(1) <> '' then
    BplPath := ParamStr(1)
  else
    BplPath := ExpandFileName(ExtractFilePath(ParamStr(0)) +
      '..\..\samples\BplPlugin\SamplePlugin.bpl');
  OutPath := ExpandFileName(ExtractFilePath(ParamStr(0)) + 'bpldemo_out.txt');

  Host := THost.Create;
  try
    if not FileExists(BplPath) then
      raise EOasisLoaderError.Create('BPL not found: ' + BplPath);
    Bpl := TBplPluginLoader.Create;
    Host.Use(Bpl);
    Host.Mount('bpl:' + BplPath);
    Host.Start;
    G := Host.Root.Services.Get(IGreeting) as IGreeting;

    AssignFile(LOut, OutPath);
    Rewrite(LOut);
    try
      Writeln(LOut, G.Greet('world'));
      Writeln(LOut, 'Pending: ', Length(Host.PendingPlugins),
              '  Failed: ', Length(Host.FailedPlugins));
    finally
      CloseFile(LOut);
    end;
    Writeln(G.Greet('world'));   { also to console (may be dropped under -LUrtl) }
    Host.Shutdown;
  finally
    Host.Free;
  end;
end.
