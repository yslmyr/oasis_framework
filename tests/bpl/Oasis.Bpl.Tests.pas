unit Oasis.Bpl.Tests;

interface

uses
  DUnitX.TestFramework, System.SysUtils, System.Classes, Winapi.Windows,
  Oasis.Types, Oasis.Errors, Oasis.Context, Oasis.Plugin,
  Oasis.Loader, Oasis.Host, Oasis.BplContract, Oasis.BplLoader;

type
  [TestFixture]
  TBplLoaderTests = class
  public
    [TearDown]
    procedure TearDown;

    [Test]
    procedure BplLoader_Runs_Factory_Ctor_And_Unloads_Zero_Leak;

    [Test]
    procedure BplLoader_RefCounted_Factory_No_DoubleFree;

    [Test]
    procedure BplLoader_NoZeroArgCtor_Raises_And_Unloads;

    [Test]
    procedure BplLoader_MissingFile_Wraps_EOasisLoaderError;

    [Test]
    procedure BplLoader_HostRegistered_ShadowFactory_Raises_And_Unloads;

    [Test]
    procedure Host_Mount_And_Unload_Bpl_EndToEnd;

    [Test]
    procedure BplLoader_Destroy_Detaches_And_Frees_Factory_Zero_Leak;

    [Test]
    procedure BplLoader_RaisingCtor_Raises_EOasisLoaderError_And_Unloads;

    [Test]
    procedure Host_Mount_RaisingPluginName_Raises_EOasisLoaderError_And_Unloads;

    [Test]
    procedure Host_Mount_DupName_Unload_Disposes_All_Fibers_And_Unloads_Bpl;
  end;

implementation

type
  TProbeCounters = packed record
    NonRefCtorCount: Integer;
    NonRefDtorCount: Integer;
    RefCtorCount: Integer;
    RefDtorCount: Integer;
  end;
  PProbeCounters = ^TProbeCounters;

  TSharedCountersScope = class
  strict private
    FHandle: THandle;
    FView: PProbeCounters;
  public
    constructor Create;
    destructor Destroy; override;
    function Snapshot: TProbeCounters;
  end;

  THostShadowFactory = class(TOasisPluginFactory)
  public
    function CreatePlugin: IPlugin; override;
  end;

function ProbeBplPath: string;
begin
  Result := ExpandFileName(ExtractFilePath(ParamStr(0)) + 'ProbePlugin.bpl');
end;

procedure UnloadProbeIfLoaded;
var
  LMod: HMODULE;
  I: Integer;
begin
  for I := 1 to 8 do
  begin
    LMod := GetModuleHandle('ProbePlugin.bpl');
    if LMod = 0 then
      Exit;
    UnloadPackage(LMod);
  end;
end;

procedure VerifyPluginFromFactory(const AFactory: TPluginFactory;
  const AExpectedName: string);
var
  LPlugin: IPlugin;
begin
  LPlugin := AFactory();
  try
    Assert.IsTrue(LPlugin <> nil);
    Assert.AreEqual(AExpectedName, LPlugin.PluginName);
  finally
    LPlugin := nil;
  end;
end;

{ TSharedCountersScope }

constructor TSharedCountersScope.Create;
var
  LName: string;
begin
  inherited Create;
  LName := 'Local\Oasis.BplTests.FactoryCounters.' +
    UIntToStr(GetCurrentProcessId);
  FHandle := CreateFileMapping(INVALID_HANDLE_VALUE, nil, PAGE_READWRITE, 0,
    SizeOf(TProbeCounters), PChar(LName));
  if FHandle = 0 then
    RaiseLastOSError;
  FView := PProbeCounters(MapViewOfFile(FHandle, FILE_MAP_ALL_ACCESS, 0, 0,
    SizeOf(TProbeCounters)));
  if FView = nil then
  begin
    CloseHandle(FHandle);
    FHandle := 0;
    RaiseLastOSError;
  end;
  FillChar(FView^, SizeOf(TProbeCounters), 0);
end;

destructor TSharedCountersScope.Destroy;
begin
  if FView <> nil then
    UnmapViewOfFile(FView);
  if FHandle <> 0 then
    CloseHandle(FHandle);
  inherited Destroy;
end;

function TSharedCountersScope.Snapshot: TProbeCounters;
begin
  Result.NonRefCtorCount := AtomicCmpExchange(FView^.NonRefCtorCount, 0, 0);
  Result.NonRefDtorCount := AtomicCmpExchange(FView^.NonRefDtorCount, 0, 0);
  Result.RefCtorCount := AtomicCmpExchange(FView^.RefCtorCount, 0, 0);
  Result.RefDtorCount := AtomicCmpExchange(FView^.RefDtorCount, 0, 0);
end;

{ THostShadowFactory }

function THostShadowFactory.CreatePlugin: IPlugin;
begin
  Result := nil;
end;

{ TBplLoaderTests }

procedure TBplLoaderTests.TearDown;
begin
  UnloadProbeIfLoaded;
end;

procedure TBplLoaderTests.BplLoader_Runs_Factory_Ctor_And_Unloads_Zero_Leak;
var
  LCounters: TSharedCountersScope;
  LLoader: IPluginLoader;
  LFactory: TPluginFactory;
  LSnap: TProbeCounters;
begin
  LCounters := TSharedCountersScope.Create;
  try
    LLoader := TBplPluginLoader.Create;
    LFactory := LLoader.Load(ProbeBplPath + ';factory=TProbePluginFactory');
    LSnap := LCounters.Snapshot;
    Assert.AreEqual<Integer>(1, Integer(LSnap.NonRefCtorCount));
    Assert.AreEqual<Integer>(0, Integer(LSnap.NonRefDtorCount));
    VerifyPluginFromFactory(LFactory, 'probe-bpl');
    LLoader.Unload(LFactory);
    LFactory := nil;
    LSnap := LCounters.Snapshot;
    Assert.AreEqual<Integer>(1, Integer(LSnap.NonRefDtorCount));
    Assert.IsTrue(GetModuleHandle('ProbePlugin.bpl') = 0,
      'ProbePlugin.bpl should be unloaded');
  finally
    if Assigned(LFactory) then
      LFactory := nil;
    if LLoader <> nil then
      LLoader := nil;
    LCounters.Free;
  end;
end;

procedure TBplLoaderTests.BplLoader_RefCounted_Factory_No_DoubleFree;
var
  LCounters: TSharedCountersScope;
  LLoader: IPluginLoader;
  LFactory: TPluginFactory;
  LSnap: TProbeCounters;
begin
  LCounters := TSharedCountersScope.Create;
  try
    LLoader := TBplPluginLoader.Create;
    LFactory := LLoader.Load(ProbeBplPath + ';factory=TRefCountedProbeFactory');
    LSnap := LCounters.Snapshot;
    Assert.AreEqual<Integer>(1, Integer(LSnap.RefCtorCount));
    Assert.AreEqual<Integer>(0, Integer(LSnap.RefDtorCount));
    VerifyPluginFromFactory(LFactory, 'probe-bpl');
    LLoader.Unload(LFactory);
    LFactory := nil;
    LSnap := LCounters.Snapshot;
    Assert.AreEqual<Integer>(1, Integer(LSnap.RefDtorCount));
    Assert.IsTrue(GetModuleHandle('ProbePlugin.bpl') = 0,
      'ProbePlugin.bpl should be unloaded');
  finally
    if Assigned(LFactory) then
      LFactory := nil;
    if LLoader <> nil then
      LLoader := nil;
    LCounters.Free;
  end;
end;

procedure TBplLoaderTests.BplLoader_NoZeroArgCtor_Raises_And_Unloads;
var
  LCounters: TSharedCountersScope;
  LLoader: IPluginLoader;
begin
  LCounters := TSharedCountersScope.Create;
  try
    LLoader := TBplPluginLoader.Create;
    Assert.WillRaise(
      procedure
      begin
        LLoader.Load(ProbeBplPath + ';factory=TNoZeroArgFactory');
      end,
      EOasisLoaderError);
    Assert.IsTrue(GetModuleHandle('ProbePlugin.bpl') = 0,
      'Failed Load must unload ProbePlugin.bpl');
  finally
    if LLoader <> nil then
      LLoader := nil;
    LCounters.Free;
  end;
end;

procedure TBplLoaderTests.BplLoader_MissingFile_Wraps_EOasisLoaderError;
var
  LLoader: IPluginLoader;
begin
  LLoader := TBplPluginLoader.Create;
  Assert.WillRaise(
    procedure
    begin
      LLoader.Load(ExtractFilePath(ParamStr(0)) + 'DoesNotExist_OasisProbe.bpl');
    end,
    EOasisLoaderError);
end;

procedure TBplLoaderTests.BplLoader_HostRegistered_ShadowFactory_Raises_And_Unloads;
var
  LLoader: IPluginLoader;
begin
  System.Classes.RegisterClass(THostShadowFactory);
  try
    LLoader := TBplPluginLoader.Create;
    Assert.WillRaise(
      procedure
      begin
        LLoader.Load(ProbeBplPath + ';factory=THostShadowFactory');
      end,
      EOasisLoaderError);
    Assert.IsTrue(GetModuleHandle('ProbePlugin.bpl') = 0,
      'Shadow factory mismatch must unload ProbePlugin.bpl');
  finally
    if LLoader <> nil then
      LLoader := nil;
    System.Classes.UnregisterClass(THostShadowFactory);
  end;
end;

procedure TBplLoaderTests.Host_Mount_And_Unload_Bpl_EndToEnd;
var
  LCounters: TSharedCountersScope;
  LHost: THost;
  LApplied: Integer;
  LSnap: TProbeCounters;
begin
  LCounters := TSharedCountersScope.Create;
  try
    LApplied := 0;
    LHost := THost.Create;
    try
      LHost.Use(TBplPluginLoader.Create);
      LHost.Root.Events.On('probe.applied',
        procedure(const A: array of const)
        begin
          Inc(LApplied);
        end);
      LHost.Mount('bpl:' + ProbeBplPath + ';factory=TProbePluginFactory');
      LHost.Start;
      Assert.AreEqual(fsActive, LHost.PluginState('probe-bpl'));
      Assert.AreEqual<Integer>(1, Integer(LApplied));
      LSnap := LCounters.Snapshot;
      Assert.AreEqual<Integer>(1, Integer(LSnap.NonRefCtorCount));
      Assert.AreEqual<Integer>(0, Integer(LSnap.NonRefDtorCount));

      Assert.IsTrue(LHost.Unload('probe-bpl'));
      Assert.AreEqual(fsDisposed, LHost.PluginState('probe-bpl'));
      LSnap := LCounters.Snapshot;
      Assert.AreEqual<Integer>(1, Integer(LSnap.NonRefDtorCount));
      Assert.IsTrue(GetModuleHandle('ProbePlugin.bpl') = 0,
        'THost.Unload must unload ProbePlugin.bpl');
      LHost.Shutdown;
    finally
      LHost.Free;
    end;
  finally
    LCounters.Free;
  end;
end;

procedure TBplLoaderTests.BplLoader_Destroy_Detaches_And_Frees_Factory_Zero_Leak;
var
  LCounters: TSharedCountersScope;
  LLoader: IPluginLoader;
  LFactory: TPluginFactory;
  LSnap: TProbeCounters;
begin
  LCounters := TSharedCountersScope.Create;
  try
    LLoader := TBplPluginLoader.Create;
    LFactory := LLoader.Load(ProbeBplPath + ';factory=TProbePluginFactory');
    LSnap := LCounters.Snapshot;
    Assert.AreEqual<Integer>(1, Integer(LSnap.NonRefCtorCount));
    Assert.AreEqual<Integer>(0, Integer(LSnap.NonRefDtorCount));
    LFactory := nil;
    LLoader := nil;
    LSnap := LCounters.Snapshot;
    Assert.AreEqual<Integer>(1, Integer(LSnap.NonRefDtorCount));
    UnloadProbeIfLoaded;
    Assert.IsTrue(GetModuleHandle('ProbePlugin.bpl') = 0,
      'ProbePlugin.bpl should unload cleanly after loader destruction');
  finally
    if Assigned(LFactory) then
      LFactory := nil;
    if LLoader <> nil then
      LLoader := nil;
    UnloadProbeIfLoaded;
    LCounters.Free;
  end;
end;

procedure TBplLoaderTests.BplLoader_RaisingCtor_Raises_EOasisLoaderError_And_Unloads;
var
  LLoader: IPluginLoader;
  LErrMsg: string;
  LRaised: Boolean;
begin
  LLoader := TBplPluginLoader.Create;
  try
    LRaised := False;
    LErrMsg := '';
    try
      LLoader.Load(ProbeBplPath + ';factory=TRaisingCtorProbeFactory');
    except
      on E: EOasisLoaderError do
      begin
        LRaised := True;
        LErrMsg := E.Message;
      end;
    end;
    Assert.IsTrue(LRaised, 'Expected EOasisLoaderError from raising BPL factory ctor');
    Assert.IsTrue(Pos('TBplProbeException', LErrMsg) > 0, LErrMsg);
    Assert.IsTrue(Pos('probe ctor boom', LErrMsg) > 0, LErrMsg);
    Assert.IsTrue(GetModuleHandle('ProbePlugin.bpl') = 0,
      'Raising factory ctor must unload ProbePlugin.bpl');
  finally
    LLoader := nil;
  end;
end;

procedure TBplLoaderTests.Host_Mount_RaisingPluginName_Raises_EOasisLoaderError_And_Unloads;
var
  LHost: THost;
  LErrMsg: string;
  LRaised: Boolean;
begin
  LHost := THost.Create;
  try
    LHost.Use(TBplPluginLoader.Create);
    LRaised := False;
    LErrMsg := '';
    try
      LHost.Mount('bpl:' + ProbeBplPath + ';factory=TRaisingNameProbeFactory');
    except
      on E: EOasisLoaderError do
      begin
        LRaised := True;
        LErrMsg := E.Message;
      end;
    end;
    Assert.IsTrue(LRaised, 'Expected EOasisLoaderError from raising BPL PluginName');
    Assert.IsTrue(Pos('TBplProbeException', LErrMsg) > 0, LErrMsg);
    Assert.IsTrue(Pos('probe name boom', LErrMsg) > 0, LErrMsg);
    Assert.IsTrue(GetModuleHandle('ProbePlugin.bpl') = 0,
      'Raising PluginName must unload ProbePlugin.bpl');
    LHost.Shutdown;
  finally
    LHost.Free;
  end;
end;

procedure TBplLoaderTests.Host_Mount_DupName_Unload_Disposes_All_Fibers_And_Unloads_Bpl;
var
  LHost: THost;
  LApplied, LCleaned: Integer;
begin
  LApplied := 0;
  LCleaned := 0;
  LHost := THost.Create;
  try
    LHost.Use(TBplPluginLoader.Create);
    LHost.Root.Events.On('probe.dup.applied',
      procedure(const A: array of const)
      begin
        Inc(LApplied);
      end);
    LHost.Root.Events.On('probe.dup.cleanup',
      procedure(const A: array of const)
      begin
        Inc(LCleaned);
      end);
    LHost.Mount('bpl:' + ProbeBplPath + ';factory=TDupNameProbeFactoryA');
    LHost.Mount('bpl:' + ProbeBplPath + ';factory=TDupNameProbeFactoryB');
    LHost.Start;
    Assert.AreEqual(fsActive, LHost.PluginState('dup-probe-bpl'));
    Assert.AreEqual<Integer>(2, Integer(LApplied));
    Assert.AreEqual<Integer>(0, Integer(LCleaned));
    Assert.IsTrue(GetModuleHandle('ProbePlugin.bpl') <> 0,
      'ProbePlugin.bpl should be loaded while dup-name plugins are active');

    Assert.IsTrue(LHost.Unload('dup-probe-bpl'));
    Assert.AreEqual(fsDisposed, LHost.PluginState('dup-probe-bpl'));
    Assert.AreEqual<Integer>(2, Integer(LCleaned));
    Assert.IsTrue(GetModuleHandle('ProbePlugin.bpl') = 0,
      'THost.Unload must unload ProbePlugin.bpl after all dup-name fibers dispose');
    LHost.Shutdown;
  finally
    LHost.Free;
  end;
end;

initialization
  TDUnitX.RegisterTestFixture(TBplLoaderTests);

end.
