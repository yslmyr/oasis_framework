program HostApp;

(* Oasis VCL host demo - a Windows app as a plugin system.

  Build: dcc32 -B -LUrtl -LUvcl -LUOasis.Core -LUOasis.Hosting -LUOasis.Bpl -LUOasis.UI
         (plus -U paths, see build.cmd / README).
  Run:   HostApp.exe            - interactive plugin manager
         HostApp.exe /selftest - automated end-to-end verification (writes
                                vclhost_selftest.txt next to the EXE).
  Loading the BPL plugin at run time additionally needs rtl.bpl, vcl.bpl,
  Oasis.Core.bpl, Oasis.Hosting.bpl, Oasis.Bpl.bpl and Oasis.UI.bpl on PATH
  (see build.cmd notes). *)

uses
  Vcl.Forms,
  System.SysUtils, System.IOUtils,
  Oasis.Types,
  Oasis.Errors,
  Oasis.Spin,
  Oasis.Effects,
  Oasis.Services,
  Oasis.Events,
  Oasis.Inject,
  Oasis.Context,
  Oasis.Plugin,
  Oasis.UI,
  Oasis.BplContract,
  Oasis.BplLoader,
  Oasis.Loader,
  Oasis.Host,
  Oasis.Config,
  VclPluginContract in '..\..\samples\VclBplPlugin\VclPluginContract.pas',
  InProcPlugins in 'InProcPlugins.pas',
  MainForm in 'MainForm.pas';

begin
  Application.Initialize;
  Application.MainFormOnTaskbar := True;
  Application.CreateForm(TMainForm, GMainForm);
  Application.Run;
end.
