unit Oasis.Hosting.Tests;

interface

uses
  DUnitX.TestFramework, System.SysUtils, System.Classes, System.Generics.Collections,
  Oasis.Types, Oasis.Errors, Oasis.Context, Oasis.Plugin,
  Oasis.Loader, Oasis.Host;

type
  IGreeter = interface
    ['{33333333-0000-0000-0000-000000000003}']
    function Greet(const AWho: string): string;
  end;

  TGreeterImpl = class(TInterfacedObject, IGreeter)
  public
    function Greet(const AWho: string): string;
  end;

  TGreeterPlugin = class(TOasisPlugin)
  public
    constructor Create;
    procedure Apply(const Ctx: IContext); override;
  end;

  TConsumerPlugin = class(TOasisPlugin)
  strict private
    FTrace: TList<string>;
  public
    constructor Create(ATrace: TList<string>);
    procedure Apply(const Ctx: IContext); override;
  end;

  [TestFixture]
  THostTests = class
  public
    [Test]
    procedure Dependency_Registered_Later_Activates_Consumer;

    [Test]
    procedure Missing_Dependency_Leaves_Plugin_Pending;

    [Test]
    procedure Lifecycle_Events_Fire_In_Order;

    [Test]
    procedure Provider_Unload_Cascades_To_Consumer_And_Back;

    [Test]
    procedure InProcLoader_Runs_Class_Constructor_And_Supports_Factory;

    [Test]
    procedure Mount_Unknown_Loader_Kind_Raises_Instead_Of_Fallback;

    [Test]
    procedure FailedPlugins_Deduplicates_And_Clears_On_Reload_Heal_Or_Unload;

    [Test]
    procedure PreStart_Provider_Unload_Cascades_To_Consumer;

    [Test]
    procedure Failed_Consumer_Not_Requeued_On_Provider_Unload_But_Revived_One_Is;

    [Test]
    procedure Shutdown_Detaches_Callbacks_From_Retained_Root;

    [Test]
    procedure Host_Unload_Calls_Loader_Unload;

    [Test]
    procedure Host_Cross_Thread_Mount_Raises;

    [Test]
    procedure Cross_Thread_Host_Destroy_With_Fork_Does_Not_Raise_Or_Leak;

    [Test]
    procedure Mount_Source_Factory_Error_Or_Nil_Unloads_Loader;

    [Test]
    procedure Host_Cross_Thread_Query_Methods_Raise;

    [Test]
    procedure RecordFailure_NonRoot_Entry_Survives_Until_Healed_Pending_Or_Unloaded;

    [Test]
    procedure Off_Thread_Service_Register_And_Unregister_Do_Not_Raise_Or_Fail_Pending;

    [Test]
    procedure Unload_Continues_All_Bindings_When_First_Loader_Raises;

    [Test]
    procedure PostStart_Off_Thread_Register_And_Unregister_Reconcile_On_Main_Thread;

    [Test]
    procedure RescanPending_InjectException_RecordsFailure_And_PreservesOtherPending;

    [Test]
    procedure Mount_WindowsDrivePath_RoutesToFirstLoader;

    [Test]
    procedure Host_Root_Reload_ProviderAndConsumer_ReappliesOnceWithoutDuplicates;

    [Test]
    procedure CascadeServiceRemoved_InjectException_RecordsFailure_And_CascadesOthers;

    [Test]
    procedure Host_Unload_ReEntrant_While_FsUnloading_Does_Not_Unload_Loader;

    [Test]
    procedure Host_Unload_Duplicate_Name_Unloads_All_Fibers_Before_Loaders;

    [Test]
    procedure Host_Unload_SelfRemounting_Raises_EOasisError_At_MaxPasses;
  end;

implementation

type
  TFlakyTogglePlugin = class(TOasisPlugin)
  strict private
    FShouldFail: PBoolean;
    FTrace: TList<string>;
  public
    constructor Create(const AName: string; AShouldFail: PBoolean;
      ANeedGreeter: Boolean; ATrace: TList<string> = nil);
    procedure Apply(const Ctx: IContext); override;
  end;

  TMockLoaderPlugin = class(TOasisPlugin)
  strict private
    FTrace: TList<string>;
  public
    constructor Create(const AName: string; ATrace: TList<string>);
    procedure Apply(const Ctx: IContext); override;
  end;

  TMockPluginLoader = class(TInterfacedObject, IPluginLoader)
  strict private
    FTrace: TList<string>;
  public
    constructor Create(ATrace: TList<string>);
    function Kind: string;
    function Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

  TBadNamePlugin = class(TOasisPlugin)
  public
    constructor Create;
    function PluginName: string; override;
    procedure Apply(const Ctx: IContext); override;
  end;
  TNonObjectPlugin = class(TObject, IPlugin)
  strict private
    FRefCount: Integer;
    FName: string;
  public
    constructor Create(const AName: string);
    function QueryInterface(const IID: TGUID; out Obj): HResult; stdcall;
    function _AddRef: Integer; stdcall;
    function _Release: Integer; stdcall;
    function PluginName: string;
    function Inject: TArray<TGUID>;
    procedure Apply(const Ctx: IContext);
  end;

  TSimpleHealPlugin = class(TOasisPlugin)
  public
    constructor Create(const AName: string; ANeedGreeter: Boolean);
    procedure Apply(const Ctx: IContext); override;
  end;
  TFailingFactoryLoader = class(TInterfacedObject, IPluginLoader)
  strict private
    FUnloadCount: PInteger;
  public
    constructor Create(AUnloadCount: PInteger);
    function Kind: string;
    function Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

  TRaisingUnloadLoader = class(TInterfacedObject, IPluginLoader)
  public
    function Kind: string;
    function Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

  TSecondCallRaisingInjectPlugin = class(TOasisPlugin)
  strict private
    FInjectCalls: Integer;
  public
    constructor Create(const AName: string);
    function Inject: TArray<TGUID>; override;
    procedure Apply(const Ctx: IContext); override;
  end;

  TCascadeFlagRaisingInjectPlugin = class(TOasisPlugin)
  strict private
    FShouldRaise: PBoolean;
  public
    constructor Create(const AName: string; AShouldRaise: PBoolean);
    function Inject: TArray<TGUID>; override;
    procedure Apply(const Ctx: IContext); override;
  end;

  TPathCaptureLoader = class(TInterfacedObject, IPluginLoader)
  strict private
    FSources: TList<string>;
  public
    constructor Create(ASources: TList<string>);
    function Kind: string;
    function Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

{ TFlakyTogglePlugin }

constructor TFlakyTogglePlugin.Create(const AName: string; AShouldFail: PBoolean;
  ANeedGreeter: Boolean; ATrace: TList<string>);
begin
  inherited Create(AName);
  FShouldFail := AShouldFail;
  FTrace := ATrace;
  if ANeedGreeter then
    AddInject(IGreeter);
end;

procedure TFlakyTogglePlugin.Apply(const Ctx: IContext);
begin
  if (FShouldFail <> nil) and FShouldFail^ then
    raise Exception.Create('boom');
  if FTrace <> nil then
  begin
    FTrace.Add(PluginName + '.apply');
    Ctx.Effects.AddCleanup(procedure begin FTrace.Add(PluginName + '.unload'); end);
  end;
end;

{ TMockLoaderPlugin }

constructor TMockLoaderPlugin.Create(const AName: string; ATrace: TList<string>);
begin
  inherited Create(AName);
  FTrace := ATrace;
end;

procedure TMockLoaderPlugin.Apply(const Ctx: IContext);
begin
  FTrace.Add('plugin.apply');
  Ctx.Effects.AddCleanup(procedure begin FTrace.Add('plugin.cleanup'); end);
end;

{ TMockPluginLoader }

constructor TMockPluginLoader.Create(ATrace: TList<string>);
begin
  inherited Create;
  FTrace := ATrace;
end;

function TMockPluginLoader.Kind: string;
begin
  Result := 'mock';
end;

function TMockPluginLoader.Load(const ASource: string): TPluginFactory;
var
  LTrace: TList<string>;
  LName: string;
begin
  LTrace := FTrace;
  LName := ASource;
  Result := function: IPlugin
            begin
              Result := TMockLoaderPlugin.Create(LName, LTrace);
            end;
end;

procedure TMockPluginLoader.Unload(const AFactory: TPluginFactory);
begin
  FTrace.Add('loader.unload');
end;

{ TGreeterImpl }

function TGreeterImpl.Greet(const AWho: string): string;
begin
  Result := 'Hello, ' + AWho;
end;

{ TGreeterPlugin }

constructor TGreeterPlugin.Create;
begin
  inherited Create('greeter');
end;

procedure TGreeterPlugin.Apply(const Ctx: IContext);
begin
  Ctx.Services.Register(IGreeter, TGreeterImpl.Create);
end;

{ TConsumerPlugin }

constructor TConsumerPlugin.Create(ATrace: TList<string>);
begin
  inherited Create('consumer');
  FTrace := ATrace;
  AddInject(IGreeter);
end;

procedure TConsumerPlugin.Apply(const Ctx: IContext);
var
  G: IGreeter;
begin
  G := Ctx.Services.Get(IGreeter) as IGreeter;
  FTrace.Add(G.Greet('Delphi'));
  Ctx.Effects.AddCleanup(procedure begin FTrace.Add('consumer.unload'); end);
end;

{ THostTests }

procedure THostTests.Dependency_Registered_Later_Activates_Consumer;
var
  Host: THost;
  Trace: TList<string>;
begin
  Trace := TList<string>.Create;
  try
    Host := THost.Create;
    try
      Host.Mount(TConsumerPlugin.Create(Trace));   // mounts first, stays pending
      Host.Mount(TGreeterPlugin.Create);           // provides IGreeter -> consumer activates
      Assert.AreEqual<Integer>(1, Integer(Trace.Count));
      Assert.AreEqual('Hello, Delphi', Trace[0]);
    finally
      Host.Free;
    end;
  finally
    Trace.Free;
  end;
end;

procedure THostTests.Missing_Dependency_Leaves_Plugin_Pending;
var
  Host: THost;
  Junk: TList<string>;
begin
  Junk := TList<string>.Create;
  try
    Host := THost.Create;
    try
      Host.Mount(TConsumerPlugin.Create(Junk));    // never satisfied
      Assert.AreEqual<Integer>(1, Integer(Length(Host.PendingPlugins)));
    finally
      Host.Free;
    end;
  finally
    Junk.Free;
  end;
end;

procedure THostTests.Lifecycle_Events_Fire_In_Order;
var
  Host: THost;
  Trace: TList<string>;
begin
  Trace := TList<string>.Create;
  try
    Host := THost.Create;
    Host.Root.Events.On(EV_HOST_STARTING, procedure(const A: array of const) begin Trace.Add('starting'); end);
    Host.Root.Events.On(EV_HOST_STARTED,  procedure(const A: array of const) begin Trace.Add('started'); end);
    Host.Root.Events.On(EV_HOST_STOPPING, procedure(const A: array of const) begin Trace.Add('stopping'); end);
    try
      Host.Start;
      Host.Shutdown;
    finally
      Host.Free;
    end;
    Assert.AreEqual<Integer>(3, Integer(Trace.Count));
    Assert.AreEqual('starting', Trace[0]);
    Assert.AreEqual('started',  Trace[1]);
    Assert.AreEqual('stopping', Trace[2]);
  finally
    Trace.Free;
  end;
end;

procedure THostTests.Provider_Unload_Cascades_To_Consumer_And_Back;
var
  Host: THost;
  Trace: TList<string>;
begin
  Trace := TList<string>.Create;
  try
    Host := THost.Create;
    try
      Host.Mount(TConsumerPlugin.Create(Trace));   { pending: no IGreeter yet }
      Host.Mount(TGreeterPlugin.Create);            { provider -> consumer activates }
      Host.Start;
      Assert.AreEqual<Integer>(1, Integer(Trace.Count));              { consumer ran }

      { Unload the provider: its fiber-owned IGreeter unregisters, OnServiceRemoved
        fires, the consumer is unloaded (cleanup trace) and requeued. }
      Assert.IsTrue(Host.Root.Unload('greeter'));
      Assert.AreEqual<Integer>(1, Integer(Length(Host.PendingPlugins)));
      Assert.AreEqual('consumer.unload', Trace[1]);
      Assert.IsFalse(Host.Root.Services.Has(IGreeter));

      { Remount the provider: the pending consumer re-activates automatically. }
      Host.Mount(TGreeterPlugin.Create);
      Assert.AreEqual<Integer>(0, Integer(Length(Host.PendingPlugins)));
      Assert.AreEqual<Integer>(3, Integer(Trace.Count));              { greet, unload, greet again }
      Assert.AreEqual('Hello, Delphi', Trace[2]);
    finally
      Host.Free;
    end;
  finally
    Trace.Free;
  end;
end;

procedure THostTests.InProcLoader_Runs_Class_Constructor_And_Supports_Factory;
var
  LInProc: TInProcPluginLoader;
  LLoader: IPluginLoader;
  LPlugin: IPlugin;
  Host: THost;
  LTrace: TList<string>;
begin
  LTrace := TList<string>.Create;
  try
    LInProc := TInProcPluginLoader.Create;
    LLoader := LInProc;
    LInProc.Register('g', TGreeterPlugin);
    LPlugin := LLoader.Load('g')();
    Assert.AreEqual('greeter', LPlugin.PluginName);
    LPlugin := nil;

    Assert.WillRaise(
      procedure begin LInProc.Register('c', TConsumerPlugin); end,
      EOasisLoaderError);

    LInProc.Register('c',
      function: IPlugin
      begin
        Result := TConsumerPlugin.Create(LTrace);
      end);

    Host := THost.Create;
    try
      Host.Use(LLoader);
      Host.Mount('inproc:c');
      Host.Mount('inproc:g');
      Host.Start;
      Assert.AreEqual<Integer>(1, Integer(LTrace.Count));
      Assert.AreEqual('Hello, Delphi', LTrace[0]);
      Host.Shutdown;
    finally
      Host.Free;
    end;
  finally
    LTrace.Free;
  end;
end;

procedure THostTests.Mount_Unknown_Loader_Kind_Raises_Instead_Of_Fallback;
var
  LInProc: TInProcPluginLoader;
  Host: THost;
begin
  LInProc := TInProcPluginLoader.Create;
  LInProc.Register('g', TGreeterPlugin);
  Host := THost.Create;
  try
    Host.Use(LInProc);
    Assert.WillRaise(
      procedure begin Host.Mount('nope:g'); end,
      EOasisLoaderError);
  finally
    Host.Free;
  end;
end;

procedure THostTests.FailedPlugins_Deduplicates_And_Clears_On_Reload_Heal_Or_Unload;
var
  Host: THost;
  LShouldFail, LShouldFail2: Boolean;
  LEventCount, LLastArgsLen: Integer;
  LLastName, LLastMsg: string;
begin
  LShouldFail := True;
  LShouldFail2 := True;
  LEventCount := 0;
  LLastArgsLen := 0;
  Host := THost.Create;
  try
    Host.Root.Events.On(EV_HOST_PLUGIN_FAILED,
      procedure(const A: array of const)
      begin
        Inc(LEventCount);
        LLastArgsLen := Length(A);
        if Length(A) >= 2 then
        begin
          LLastName := string(A[0].VUnicodeString);
          LLastMsg := string(A[1].VUnicodeString);
        end;
      end);
    Host.Mount(TFlakyTogglePlugin.Create('flaky', @LShouldFail, False));
    Assert.AreEqual(1, LEventCount);
    Assert.AreEqual(2, LLastArgsLen);
    Assert.AreEqual('flaky', LLastName);
    Assert.AreEqual('boom', LLastMsg);
    Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));

    { Repeating failure must not duplicate in FailedPlugins }
    Host.Root.Reload('flaky');
    Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));

    { Healing removes it from FailedPlugins }
    LShouldFail := False;
    Assert.IsTrue(Host.Root.Reload('flaky'));
    Assert.AreEqual(fsActive, Host.PluginState('flaky'));
    Assert.AreEqual<Integer>(0, Integer(Length(Host.FailedPlugins)));

    { Explicit Unload also removes a failed plugin from FailedPlugins }
    Host.Mount(TFlakyTogglePlugin.Create('flaky2', @LShouldFail2, False));
    Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));
    Assert.IsTrue(Host.Unload('flaky2'));
    Assert.AreEqual<Integer>(0, Integer(Length(Host.FailedPlugins)));
  finally
    Host.Free;
  end;
end;

procedure THostTests.PreStart_Provider_Unload_Cascades_To_Consumer;
var
  Host: THost;
  LTrace: TList<string>;
begin
  LTrace := TList<string>.Create;
  try
    Host := THost.Create;
    try
      Host.Mount(TConsumerPlugin.Create(LTrace));
      Host.Mount(TGreeterPlugin.Create);
      { No Host.Start called yet; unloading provider must still cascade }
      Assert.AreEqual(fsActive, Host.PluginState('consumer'));
      Assert.IsTrue(Host.Root.Unload('greeter'));
      Assert.AreEqual(fsPending, Host.PluginState('consumer'));
      Assert.IsTrue(LTrace.Contains('consumer.unload'));
    finally
      Host.Free;
    end;
  finally
    LTrace.Free;
  end;
end;

procedure THostTests.Failed_Consumer_Not_Requeued_On_Provider_Unload_But_Revived_One_Is;
var
  Host: THost;
  LShouldFail: Boolean;
  LTrace: TList<string>;
begin
  LShouldFail := True;
  LTrace := TList<string>.Create;
  try
    Host := THost.Create;
    try
      Host.Mount(TGreeterPlugin.Create);
      Host.Mount(TFlakyTogglePlugin.Create('flaky-consumer', @LShouldFail, True, LTrace));
      Host.Start;
      Assert.AreEqual(fsFailed, Host.PluginState('flaky-consumer'));

      { Unloading provider must NOT move fsFailed consumer into PendingPlugins }
      Assert.IsTrue(Host.Root.Unload('greeter'));
      Assert.AreEqual<Integer>(0, Integer(Length(Host.PendingPlugins)));
      Assert.AreEqual(fsFailed, Host.PluginState('flaky-consumer'));

      { Remount provider and heal consumer; subsequent unload DOES cascade }
      Host.Mount(TGreeterPlugin.Create);
      LShouldFail := False;
      Assert.IsTrue(Host.Root.Reload('flaky-consumer'));
      Assert.AreEqual(fsActive, Host.PluginState('flaky-consumer'));
      Assert.IsTrue(Host.Root.Unload('greeter'));
      Assert.AreEqual(fsPending, Host.PluginState('flaky-consumer'));
      Assert.IsTrue(LTrace.Contains('flaky-consumer.unload'));
    finally
      Host.Free;
    end;
  finally
    LTrace.Free;
  end;
end;

procedure THostTests.Shutdown_Detaches_Callbacks_From_Retained_Root;
var
  Host: THost;
  LRoot: IContext;
begin
  Host := THost.Create;
  LRoot := Host.Root;
  Host.Shutdown;
  Host.Free;
  { Registering/unregistering on retained LRoot after Host.Free must not AV }
  LRoot.Services.Register(IGreeter, TGreeterImpl.Create);
  Assert.IsTrue(LRoot.Services.Unregister(IGreeter));
  LRoot.Dispose;
end;

procedure THostTests.Host_Unload_Calls_Loader_Unload;
var
  Host: THost;
  LTrace: TList<string>;
begin
  LTrace := TList<string>.Create;
  try
    Host := THost.Create;
    try
      Host.Use(TMockPluginLoader.Create(LTrace));
      Host.Mount('mock:p');
      Host.Start;
      Assert.IsTrue(Host.Unload('p'));
      Assert.AreEqual<Integer>(3, Integer(LTrace.Count));
      Assert.AreEqual('plugin.apply', LTrace[0]);
      Assert.AreEqual('plugin.cleanup', LTrace[1]);
      Assert.AreEqual('loader.unload', LTrace[2]);
    finally
      Host.Free;
    end;
  finally
    LTrace.Free;
  end;
end;

procedure THostTests.Host_Cross_Thread_Mount_Raises;
var
  Host: THost;
  LRaised: Boolean;
  LThread: TThread;
begin
  LRaised := False;
  Host := THost.Create;
  try
    LThread := TThread.CreateAnonymousThread(
      procedure
      begin
        try
          Host.Mount(TGreeterPlugin.Create);
        except
          on E: EOasisError do
            LRaised := True;
        end;
      end);
    LThread.FreeOnTerminate := False;
    try
      LThread.Start;
      while not LThread.Finished do
        TThread.Sleep(5);
    finally
      LThread.Free;
    end;
    Assert.IsTrue(LRaised);
  finally
    Host.Free;
  end;
end;

{ TBadNamePlugin }

constructor TBadNamePlugin.Create;
begin
  inherited Create('bad-name');
end;

function TBadNamePlugin.PluginName: string;
begin
  raise Exception.Create('plugin-name-boom');
end;

procedure TBadNamePlugin.Apply(const Ctx: IContext);
begin
end;
{ TNonObjectPlugin }

constructor TNonObjectPlugin.Create(const AName: string);
begin
  inherited Create;
  FName := AName;
end;

function TNonObjectPlugin.QueryInterface(const IID: TGUID; out Obj): HResult;
begin
  if (IsEqualGUID(IID, IInterface) or IsEqualGUID(IID, IPlugin)) and
     GetInterface(IID, Obj) then
    Result := S_OK
  else
  begin
    Pointer(Obj) := nil;
    Result := E_NOINTERFACE;
  end;
end;

function TNonObjectPlugin._AddRef: Integer;
begin
  Result := AtomicIncrement(FRefCount);
end;

function TNonObjectPlugin._Release: Integer;
begin
  Result := AtomicDecrement(FRefCount);
  if Result = 0 then
    Destroy;
end;

function TNonObjectPlugin.PluginName: string;
begin
  Result := FName;
end;

function TNonObjectPlugin.Inject: TArray<TGUID>;
begin
  Result := nil;
end;

procedure TNonObjectPlugin.Apply(const Ctx: IContext);
begin
end;

{ TSimpleHealPlugin }

constructor TSimpleHealPlugin.Create(const AName: string; ANeedGreeter: Boolean);
begin
  inherited Create(AName);
  if ANeedGreeter then
    AddInject(IGreeter);
end;

procedure TSimpleHealPlugin.Apply(const Ctx: IContext);
begin
end;
{ TFailingFactoryLoader }

constructor TFailingFactoryLoader.Create(AUnloadCount: PInteger);
begin
  inherited Create;
  FUnloadCount := AUnloadCount;
end;

function TFailingFactoryLoader.Kind: string;
begin
  Result := 'fail';
end;

function TFailingFactoryLoader.Load(const ASource: string): TPluginFactory;
begin
  if SameText(ASource, 'raise') then
    Result := function: IPlugin
              begin
                raise Exception.Create('factory-boom');
              end
  else if SameText(ASource, 'nil') then
    Result := function: IPlugin
              begin
                Result := nil;
              end
  else if SameText(ASource, 'badname') then
    Result := function: IPlugin
              begin
                Result := TBadNamePlugin.Create;
              end
  else
    Result := nil;
end;

procedure TFailingFactoryLoader.Unload(const AFactory: TPluginFactory);
begin
  if FUnloadCount <> nil then
    Inc(FUnloadCount^);
end;

type
  PThreadID = ^TThreadID;

procedure AttachCtxTidCleanup(const ACtx: IContext; ACount: PInteger;
  ATid: PThreadID);
begin
  ACtx.Effects.AddCleanup(
    procedure
    begin
      Inc(ACount^);
      ATid^ := TThread.CurrentThread.ThreadID;
    end);
end;

procedure THostTests.Cross_Thread_Host_Destroy_With_Fork_Does_Not_Raise_Or_Leak;
var
  Host: THost;
  LFork: IContext;
  LRootCount, LForkCount: Integer;
  LRootTid, LForkTid, LWorkerTid, LMainTid: TThreadID;
  LWorkerErr: string;
  LThread: TThread;
begin
  LRootCount := 0;
  LForkCount := 0;
  LRootTid := 0;
  LForkTid := 0;
  LWorkerTid := 0;
  LMainTid := TThread.CurrentThread.ThreadID;
  LWorkerErr := '';

  Host := THost.Create;
  Host.Mount(TGreeterPlugin.Create);
  LFork := Host.Root.Fork('child');
  AttachCtxTidCleanup(Host.Root, @LRootCount, @LRootTid);
  AttachCtxTidCleanup(LFork, @LForkCount, @LForkTid);
  LFork := nil;
  Host.Start;

  LThread := TThread.CreateAnonymousThread(
    procedure
    begin
      LWorkerTid := TThread.CurrentThread.ThreadID;
      try
        Host.Free;
      except
        on E: Exception do
          LWorkerErr := E.ClassName + ': ' + E.Message;
      end;
    end);
  LThread.FreeOnTerminate := False;
  try
    LThread.Start;
    while not LThread.Finished do
      TThread.Sleep(5);
  finally
    LThread.Free;
  end;

  Assert.AreEqual('', LWorkerErr);
  Assert.AreEqual(1, LRootCount);
  Assert.AreEqual(1, LForkCount);
  Assert.IsTrue((LWorkerTid <> 0) and (LWorkerTid <> LMainTid));
  Assert.AreEqual(LWorkerTid, LRootTid);
  Assert.AreEqual(LWorkerTid, LForkTid);
end;

procedure THostTests.Mount_Source_Factory_Error_Or_Nil_Unloads_Loader;
var
  Host: THost;
  LUnloadCount: Integer;
begin
  LUnloadCount := 0;
  Host := THost.Create;
  try
    Host.Use(TFailingFactoryLoader.Create(@LUnloadCount));

    Assert.WillRaise(
      procedure begin Host.Mount('fail:raise'); end,
      EOasisLoaderError);
    Assert.AreEqual(1, LUnloadCount);

    Assert.WillRaise(
      procedure begin Host.Mount('fail:nil'); end,
      EOasisLoaderError);
    Assert.AreEqual(2, LUnloadCount);

    Assert.WillRaise(
      procedure begin Host.Mount('fail:badname'); end,
      EOasisLoaderError);
    Assert.AreEqual(3, LUnloadCount);

    Assert.WillRaise(
      procedure begin Host.Mount('fail:nilfactory'); end,
      EOasisLoaderError);
    Assert.AreEqual(3, LUnloadCount);
  finally
    Host.Free;
  end;
end;

procedure THostTests.Host_Cross_Thread_Query_Methods_Raise;
var
  Host: THost;
  LRaisedPending, LRaisedFailed, LRaisedState, LRaisedRootState: Boolean;
  LThread: TThread;
begin
  LRaisedPending := False;
  LRaisedFailed := False;
  LRaisedState := False;
  LRaisedRootState := False;
  Host := THost.Create;
  try
    LThread := TThread.CreateAnonymousThread(
      procedure
      begin
        try
          if Length(Host.PendingPlugins) >= 0 then ;
        except
          on EOasisError do
            LRaisedPending := True;
        end;
        try
          if Length(Host.FailedPlugins) >= 0 then ;
        except
          on EOasisError do
            LRaisedFailed := True;
        end;
        try
          if Host.PluginState('x') <> fsActive then ;
        except
          on EOasisError do
            LRaisedState := True;
        end;
        try
          if Host.Root.PluginState('x') <> fsActive then ;
        except
          on EOasisError do
            LRaisedRootState := True;
        end;
      end);
    LThread.FreeOnTerminate := False;
    try
      LThread.Start;
      while not LThread.Finished do
        TThread.Sleep(5);
    finally
      LThread.Free;
    end;
    Assert.IsTrue(LRaisedPending);
    Assert.IsTrue(LRaisedFailed);
    Assert.IsTrue(LRaisedState);
    Assert.IsTrue(LRaisedRootState);
  finally
    Host.Free;
  end;
end;
procedure THostTests.RecordFailure_NonRoot_Entry_Survives_Until_Healed_Pending_Or_Unloaded;
var
  Host: THost;
  LEventCount: Integer;
  LLastName, LLastMsg: string;
begin
  LEventCount := 0;
  Host := THost.Create;
  try
    Host.Root.Events.On(EV_HOST_PLUGIN_FAILED,
      procedure(const A: array of const)
      begin
        Inc(LEventCount);
        if Length(A) >= 2 then
        begin
          LLastName := string(A[0].VUnicodeString);
          LLastMsg := string(A[1].VUnicodeString);
        end;
      end);

    { 1. Pre-fiber failure in DoActivate (LPlugin as TObject raises EInvalidCast)
         records InRoot=False entry; survives repeated FailedPlugins queries }
    Host.Mount(TNonObjectPlugin.Create('p1'));
    Assert.AreEqual(1, LEventCount);
    Assert.AreEqual('p1', LLastName);
    Assert.IsTrue(LLastMsg <> '');
    Assert.AreEqual(fsDisposed, Host.PluginState('p1'));
    Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));
    Assert.AreEqual('p1', Host.FailedPlugins[0]);
    Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));

    { Re-mounting as pending prunes the stale InRoot=False failure entry }
    Host.Mount(TSimpleHealPlugin.Create('p1', True));
    Assert.AreEqual(fsPending, Host.PluginState('p1'));
    Assert.AreEqual<Integer>(0, Integer(Length(Host.FailedPlugins)));

    { 2. Active mount prunes InRoot=False failure entry }
    Host.Mount(TNonObjectPlugin.Create('p2'));
    Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));
    Host.Mount(TSimpleHealPlugin.Create('p2', False));
    Assert.AreEqual(fsActive, Host.PluginState('p2'));
    Assert.AreEqual<Integer>(0, Integer(Length(Host.FailedPlugins)));

    { 3. Explicit Unload clears InRoot=False failure entry }
    Host.Mount(TNonObjectPlugin.Create('p3'));
    Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));
    Assert.IsTrue(Host.Unload('p3'));
    Assert.AreEqual<Integer>(0, Integer(Length(Host.FailedPlugins)));
  finally
    Host.Free;
  end;
end;

{ TRaisingUnloadLoader }

function TRaisingUnloadLoader.Kind: string;
begin
  Result := 'boom';
end;

function TRaisingUnloadLoader.Load(const ASource: string): TPluginFactory;
var
  LName: string;
begin
  LName := ASource;
  Result := function: IPlugin
            begin
              Result := TSimpleHealPlugin.Create(LName, False);
            end;
end;

procedure TRaisingUnloadLoader.Unload(const AFactory: TPluginFactory);
begin
  raise Exception.Create('unload-boom');
end;

procedure THostTests.Off_Thread_Service_Register_And_Unregister_Do_Not_Raise_Or_Fail_Pending;
var
  Host: THost;
  LTrace: TList<string>;
  LBgErr: string;
  LUnregOk: Boolean;
  LThread: TThread;
begin
  LTrace := TList<string>.Create;
  try
    Host := THost.Create;
    try
      Host.Mount(TConsumerPlugin.Create(LTrace));
      Host.Mount(TSimpleHealPlugin.Create('steady', False));
      Assert.AreEqual(fsPending, Host.PluginState('consumer'));
      Assert.AreEqual(fsActive, Host.PluginState('steady'));

      LBgErr := '';
      LThread := TThread.CreateAnonymousThread(
        procedure
        begin
          try
            Host.Root.Services.Register(IGreeter, TGreeterImpl.Create);
          except
            on E: Exception do
              LBgErr := E.ClassName + ': ' + E.Message;
          end;
        end);
      LThread.FreeOnTerminate := False;
      try
        LThread.Start;
        while not LThread.Finished do
          TThread.Sleep(5);
      finally
        LThread.Free;
      end;

      Assert.AreEqual('', LBgErr);
      Assert.IsTrue(Host.Root.Services.Has(IGreeter));
      Assert.AreEqual<Integer>(0, Integer(Length(Host.FailedPlugins)));
      Assert.AreEqual(fsPending, Host.PluginState('consumer'));

      Host.Start;
      Assert.AreEqual(fsActive, Host.PluginState('consumer'));
      Assert.AreEqual<Integer>(0, Integer(Length(Host.PendingPlugins)));
      Assert.AreEqual<Integer>(1, Integer(LTrace.Count));

      LBgErr := '';
      LUnregOk := False;
      LThread := TThread.CreateAnonymousThread(
        procedure
        begin
          try
            LUnregOk := Host.Root.Services.Unregister(IGreeter);
          except
            on E: Exception do
              LBgErr := E.ClassName + ': ' + E.Message;
          end;
        end);
      LThread.FreeOnTerminate := False;
      try
        LThread.Start;
        while not LThread.Finished do
          TThread.Sleep(5);
      finally
        LThread.Free;
      end;

      Assert.AreEqual('', LBgErr);
      Assert.IsTrue(LUnregOk);
      Assert.IsFalse(Host.Root.Services.Has(IGreeter));
      Assert.AreEqual<Integer>(0, Integer(Length(Host.FailedPlugins)));
    finally
      Host.Free;
    end;
  finally
    LTrace.Free;
  end;
end;

procedure THostTests.Unload_Continues_All_Bindings_When_First_Loader_Raises;
var
  Host: THost;
  LTrace: TList<string>;
begin
  LTrace := TList<string>.Create;
  try
    Host := THost.Create;
    try
      Host.Use(TMockPluginLoader.Create(LTrace));
      Host.Use(TRaisingUnloadLoader.Create);
      Host.Mount('mock:dup');
      Host.Mount('boom:dup');
      Host.Start;

      Assert.WillRaise(
        procedure begin Host.Unload('dup'); end,
        EOasisLoaderError);
      Assert.IsTrue(LTrace.Contains('loader.unload'));
    finally
      Host.Free;
    end;
  finally
    LTrace.Free;
  end;
end;

procedure THostTests.PostStart_Off_Thread_Register_And_Unregister_Reconcile_On_Main_Thread;
var
  Host: THost;
  LTrace: TList<string>;
  LBgErr: string;
  LUnregOk: Boolean;
  LThread: TThread;
begin
  LTrace := TList<string>.Create;
  try
    Host := THost.Create;
    try
      Host.Mount(TConsumerPlugin.Create(LTrace));
      Host.Start;
      Assert.AreEqual(fsPending, Host.PluginState('consumer'));
      Assert.AreEqual<Integer>(0, Integer(LTrace.Count));

      { N5: post-Start off-thread Register queues main-thread reconcile }
      LBgErr := '';
      LThread := TThread.CreateAnonymousThread(
        procedure
        begin
          try
            Host.Root.Services.Register(IGreeter, TGreeterImpl.Create);
          except
            on E: Exception do
              LBgErr := E.ClassName + ': ' + E.Message;
          end;
        end);
      LThread.FreeOnTerminate := False;
      try
        LThread.Start;
        while not LThread.Finished do
          TThread.Sleep(5);
      finally
        LThread.Free;
      end;
      Assert.AreEqual('', LBgErr);
      CheckSynchronize;
      Assert.AreEqual(fsActive, Host.PluginState('consumer'));
      Assert.AreEqual<Integer>(0, Integer(Length(Host.PendingPlugins)));
      Assert.AreEqual<Integer>(1, Integer(LTrace.Count));
      Assert.AreEqual('Hello, Delphi', LTrace[0]);

      { N6: post-Start off-thread Unregister queues main-thread cascade }
      LBgErr := '';
      LUnregOk := False;
      LThread := TThread.CreateAnonymousThread(
        procedure
        begin
          try
            LUnregOk := Host.Root.Services.Unregister(IGreeter);
          except
            on E: Exception do
              LBgErr := E.ClassName + ': ' + E.Message;
          end;
        end);
      LThread.FreeOnTerminate := False;
      try
        LThread.Start;
        while not LThread.Finished do
          TThread.Sleep(5);
      finally
        LThread.Free;
      end;
      Assert.AreEqual('', LBgErr);
      Assert.IsTrue(LUnregOk);
      CheckSynchronize;
      Assert.AreEqual(fsPending, Host.PluginState('consumer'));
      Assert.AreEqual<Integer>(1, Integer(Length(Host.PendingPlugins)));
      Assert.AreEqual<Integer>(2, Integer(LTrace.Count));
      Assert.AreEqual('consumer.unload', LTrace[1]);

      { Explicit Reconcile drains deferred off-thread work without CheckSynchronize }
      LBgErr := '';
      LThread := TThread.CreateAnonymousThread(
        procedure
        begin
          try
            Host.Root.Services.Register(IGreeter, TGreeterImpl.Create);
          except
            on E: Exception do
              LBgErr := E.ClassName + ': ' + E.Message;
          end;
        end);
      LThread.FreeOnTerminate := False;
      try
        LThread.Start;
        while not LThread.Finished do
          TThread.Sleep(5);
      finally
        LThread.Free;
      end;
      Assert.AreEqual('', LBgErr);
      Host.Reconcile;
      Assert.AreEqual(fsActive, Host.PluginState('consumer'));
      Assert.AreEqual<Integer>(0, Integer(Length(Host.PendingPlugins)));
      Assert.AreEqual<Integer>(3, Integer(LTrace.Count));
      Assert.AreEqual('Hello, Delphi', LTrace[2]);
    finally
      Host.Free;
    end;
  finally
    LTrace.Free;
  end;
end;

{ TSecondCallRaisingInjectPlugin }

constructor TSecondCallRaisingInjectPlugin.Create(const AName: string);
begin
  inherited Create(AName);
  AddInject(IGreeter);
end;

function TSecondCallRaisingInjectPlugin.Inject: TArray<TGUID>;
begin
  Inc(FInjectCalls);
  if FInjectCalls >= 2 then
    raise EOasisInjectError.Create('inject-boom');
  Result := inherited Inject;
end;

procedure TSecondCallRaisingInjectPlugin.Apply(const Ctx: IContext);
begin
  { empty concrete override to avoid W1020 }
end;

{ TPathCaptureLoader }

constructor TPathCaptureLoader.Create(ASources: TList<string>);
begin
  inherited Create;
  FSources := ASources;
end;

function TPathCaptureLoader.Kind: string;
begin
  Result := 'cap';
end;

function TPathCaptureLoader.Load(const ASource: string): TPluginFactory;
var
  LSource: string;
begin
  FSources.Add(ASource);
  LSource := ASource;
  Result := function: IPlugin
            begin
              Result := TSimpleHealPlugin.Create(LSource, False);
            end;
end;

procedure TPathCaptureLoader.Unload(const AFactory: TPluginFactory);
begin
end;

procedure THostTests.RescanPending_InjectException_RecordsFailure_And_PreservesOtherPending;
var
  Host: THost;
begin
  Host := THost.Create;
  try
    Host.Mount(TSecondCallRaisingInjectPlugin.Create('bad-inject'));
    Host.Mount(TSimpleHealPlugin.Create('still-pending', True));
    Assert.AreEqual<Integer>(2, Integer(Length(Host.PendingPlugins)));
    Host.Start;
    Assert.AreEqual<Integer>(1, Integer(Length(Host.PendingPlugins)));
    Assert.AreEqual('still-pending', Host.PendingPlugins[0]);
    Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));
    Assert.AreEqual('bad-inject', Host.FailedPlugins[0]);
    Host.Shutdown;
  finally
    Host.Free;
  end;
end;

procedure THostTests.Mount_WindowsDrivePath_RoutesToFirstLoader;
var
  Host: THost;
  LSources: TList<string>;
begin
  LSources := TList<string>.Create;
  try
    Host := THost.Create;
    try
      Host.Use(TPathCaptureLoader.Create(LSources));
      Host.Mount('C:\plugins\Foo.bpl');
      Host.Mount('C:/a.bpl');
      Assert.AreEqual<Integer>(2, Integer(LSources.Count));
      Assert.AreEqual('C:\plugins\Foo.bpl', LSources[0]);
      Assert.AreEqual('C:/a.bpl', LSources[1]);
      Assert.WillRaise(
        procedure begin Host.Mount('C:'); end,
        EOasisLoaderError);
      Assert.WillRaise(
        procedure begin Host.Mount('C:a.bpl'); end,
        EOasisLoaderError);
      Assert.WillRaise(
        procedure begin Host.Mount('unknown:foo'); end,
        EOasisLoaderError);
    finally
      Host.Free;
    end;
  finally
    LSources.Free;
  end;
end;

type
  TReloadCountingProvider = class(TOasisPlugin)
  strict private
    FCount: PInteger;
  public
    constructor Create(const AName: string; ACount: PInteger);
    procedure Apply(const Ctx: IContext); override;
  end;

  TReloadCountingConsumer = class(TOasisPlugin)
  strict private
    FCount: PInteger;
  public
    constructor Create(const AName: string; ACount: PInteger);
    procedure Apply(const Ctx: IContext); override;
  end;

constructor TReloadCountingProvider.Create(const AName: string; ACount: PInteger);
begin
  inherited Create(AName);
  FCount := ACount;
end;

procedure TReloadCountingProvider.Apply(const Ctx: IContext);
begin
  Inc(FCount^);
  Ctx.Services.Register(IGreeter, TGreeterImpl.Create);
end;

constructor TReloadCountingConsumer.Create(const AName: string; ACount: PInteger);
begin
  inherited Create(AName);
  FCount := ACount;
  AddInject(IGreeter);
end;

procedure TReloadCountingConsumer.Apply(const Ctx: IContext);
begin
  Inc(FCount^);
  Assert.IsTrue(Ctx.Services.Has(IGreeter));
end;

procedure THostTests.Host_Root_Reload_ProviderAndConsumer_ReappliesOnceWithoutDuplicates;
var
  Host: THost;
  LProvApplies, LConsApplies: Integer;
begin
  LProvApplies := 0;
  LConsApplies := 0;
  Host := THost.Create;
  try
    Host.Mount(TReloadCountingProvider.Create('prov', @LProvApplies));
    Host.Mount(TReloadCountingConsumer.Create('cons', @LConsApplies));
    Host.Start;
    Assert.AreEqual<Integer>(1, LProvApplies);
    Assert.AreEqual<Integer>(1, LConsApplies);
    Assert.AreEqual<Integer>(0, Integer(Length(Host.PendingPlugins)));
    Assert.AreEqual(fsActive, Host.PluginState('prov'));
    Assert.AreEqual(fsActive, Host.PluginState('cons'));

    Host.Root.Reload;
    Assert.AreEqual<Integer>(2, LProvApplies);
    Assert.AreEqual<Integer>(2, LConsApplies);
    Assert.AreEqual<Integer>(0, Integer(Length(Host.PendingPlugins)));
    Assert.AreEqual(fsActive, Host.PluginState('prov'));
    Assert.AreEqual(fsActive, Host.PluginState('cons'));

    Assert.IsTrue(Host.Root.Unload('cons'));
    Assert.AreEqual(fsDisposed, Host.PluginState('cons'));
    Assert.IsTrue(Host.Root.Unload('prov'));
    Assert.AreEqual(fsDisposed, Host.PluginState('prov'));
    Host.Shutdown;
  finally
    Host.Free;
  end;
end;

{ TCascadeFlagRaisingInjectPlugin }

constructor TCascadeFlagRaisingInjectPlugin.Create(const AName: string; AShouldRaise: PBoolean);
begin
  inherited Create(AName);
  FShouldRaise := AShouldRaise;
  AddInject(IGreeter);
end;

function TCascadeFlagRaisingInjectPlugin.Inject: TArray<TGUID>;
begin
  if (FShouldRaise <> nil) and FShouldRaise^ then
    raise EOasisInjectError.Create('cascade-inject-boom');
  Result := inherited Inject;
end;

procedure TCascadeFlagRaisingInjectPlugin.Apply(const Ctx: IContext);
begin
  { empty concrete override to avoid W1020 }
end;

procedure THostTests.CascadeServiceRemoved_InjectException_RecordsFailure_And_CascadesOthers;
var
  Host: THost;
  LProvApplies, LConsApplies, LFailedEvents: Integer;
  LShouldRaise: Boolean;
  LFailedName, LFailedMsg: string;
begin
  LProvApplies := 0;
  LConsApplies := 0;
  LFailedEvents := 0;
  LFailedName := '';
  LFailedMsg := '';
  LShouldRaise := False;
  Host := THost.Create;
  try
    Host.Root.Events.On(EV_HOST_PLUGIN_FAILED,
      procedure(const A: array of const)
      begin
        Inc(LFailedEvents);
        if Length(A) >= 2 then
        begin
          LFailedName := string(A[0].VUnicodeString);
          LFailedMsg := string(A[1].VUnicodeString);
        end;
      end);
    Host.Mount(TReloadCountingProvider.Create('prov', @LProvApplies));
    Host.Mount(TCascadeFlagRaisingInjectPlugin.Create('bad-cons', @LShouldRaise));
    Host.Mount(TReloadCountingConsumer.Create('good-cons', @LConsApplies));
    Host.Start;
    Assert.AreEqual<Integer>(1, LProvApplies);
    Assert.AreEqual<Integer>(1, LConsApplies);
    Assert.AreEqual<Integer>(0, Integer(Length(Host.PendingPlugins)));

    LShouldRaise := True;
    Assert.IsTrue(Host.Root.Unload('prov'));
    Assert.AreEqual<Integer>(1, LFailedEvents);
    Assert.AreEqual('bad-cons', LFailedName);
    Assert.AreEqual('cascade-inject-boom', LFailedMsg);
    Assert.AreEqual(fsPending, Host.PluginState('good-cons'));
    Assert.AreEqual<Integer>(1, Integer(Length(Host.PendingPlugins)));
    Assert.AreEqual('good-cons', Host.PendingPlugins[0]);
    Host.Shutdown;
  finally
    Host.Free;
  end;
end;

type
  PFiberState = ^TFiberState;

  TReentrantUnloadPlugin = class(TOasisPlugin)
  strict private
    FHost: THost;
    FReEntrantState: PFiberState;
    FReEntrantResult: PBoolean;
    FUnloadCountAtReentry: PInteger;
    FUnloadCount: PInteger;
  public
    constructor Create(AHost: THost; AReEntrantState: PFiberState;
      AReEntrantResult: PBoolean; AUnloadCountAtReentry, AUnloadCount: PInteger);
    procedure Apply(const Ctx: IContext); override;
  end;

  TReentrantUnloadLoader = class(TInterfacedObject, IPluginLoader)
  strict private
    FHost: THost;
    FReEntrantState: PFiberState;
    FReEntrantResult: PBoolean;
    FUnloadCountAtReentry: PInteger;
    FUnloadCount: PInteger;
  public
    constructor Create(AHost: THost; AReEntrantState: PFiberState;
      AReEntrantResult: PBoolean; AUnloadCountAtReentry, AUnloadCount: PInteger);
    function Kind: string;
    function Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

  TDupOrderPlugin = class(TOasisPlugin)
  strict private
    FOrder: TList<string>;
  public
    constructor Create(const AName: string; AOrder: TList<string>);
    procedure Apply(const Ctx: IContext); override;
  end;

  TDupOrderLoader = class(TInterfacedObject, IPluginLoader)
  strict private
    FOrder: TList<string>;
  public
    constructor Create(AOrder: TList<string>);
    function Kind: string;
    function Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

  TSelfRemountPlugin = class(TOasisPlugin)
  strict private
    FHost: THost;
    FActive: PBoolean;
  public
    constructor Create(const AName: string; AHost: THost; AActive: PBoolean);
    procedure Apply(const Ctx: IContext); override;
  end;

  TSelfRemountLoader = class(TInterfacedObject, IPluginLoader)
  strict private
    FHost: THost;
    FActive: PBoolean;
    FUnloadCount: PInteger;
  public
    constructor Create(AHost: THost; AActive: PBoolean; AUnloadCount: PInteger);
    function Kind: string;
    function Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

{ TReentrantUnloadPlugin }

constructor TReentrantUnloadPlugin.Create(AHost: THost;
  AReEntrantState: PFiberState; AReEntrantResult: PBoolean;
  AUnloadCountAtReentry, AUnloadCount: PInteger);
begin
  inherited Create('reent');
  FHost := AHost;
  FReEntrantState := AReEntrantState;
  FReEntrantResult := AReEntrantResult;
  FUnloadCountAtReentry := AUnloadCountAtReentry;
  FUnloadCount := AUnloadCount;
end;

procedure TReentrantUnloadPlugin.Apply(const Ctx: IContext);
var
  LHost: THost;
  LStateOut: PFiberState;
  LResOut: PBoolean;
  LCountAtReentryOut: PInteger;
  LCountPtr: PInteger;
begin
  LHost := FHost;
  LStateOut := FReEntrantState;
  LResOut := FReEntrantResult;
  LCountAtReentryOut := FUnloadCountAtReentry;
  LCountPtr := FUnloadCount;
  Ctx.Effects.AddCleanup(
    procedure
    begin
      LStateOut^ := LHost.PluginState('reent');
      LResOut^ := LHost.Unload('reent');
      LCountAtReentryOut^ := LCountPtr^;
    end);
end;

{ TReentrantUnloadLoader }

constructor TReentrantUnloadLoader.Create(AHost: THost;
  AReEntrantState: PFiberState; AReEntrantResult: PBoolean;
  AUnloadCountAtReentry, AUnloadCount: PInteger);
begin
  inherited Create;
  FHost := AHost;
  FReEntrantState := AReEntrantState;
  FReEntrantResult := AReEntrantResult;
  FUnloadCountAtReentry := AUnloadCountAtReentry;
  FUnloadCount := AUnloadCount;
end;

function TReentrantUnloadLoader.Kind: string;
begin
  Result := 'reent';
end;

function TReentrantUnloadLoader.Load(const ASource: string): TPluginFactory;
var
  LHost: THost;
  LStateOut: PFiberState;
  LResOut: PBoolean;
  LCountAtReentryOut: PInteger;
  LCountPtr: PInteger;
begin
  LHost := FHost;
  LStateOut := FReEntrantState;
  LResOut := FReEntrantResult;
  LCountAtReentryOut := FUnloadCountAtReentry;
  LCountPtr := FUnloadCount;
  Result := function: IPlugin
            begin
              Result := TReentrantUnloadPlugin.Create(LHost, LStateOut, LResOut,
                LCountAtReentryOut, LCountPtr);
            end;
end;

procedure TReentrantUnloadLoader.Unload(const AFactory: TPluginFactory);
begin
  Inc(FUnloadCount^);
end;

{ TDupOrderPlugin }

constructor TDupOrderPlugin.Create(const AName: string; AOrder: TList<string>);
begin
  inherited Create(AName);
  FOrder := AOrder;
end;

procedure TDupOrderPlugin.Apply(const Ctx: IContext);
var
  LOrder: TList<string>;
begin
  LOrder := FOrder;
  Ctx.Effects.AddCleanup(
    procedure
    begin
      LOrder.Add('cleanup');
    end);
end;

{ TDupOrderLoader }

constructor TDupOrderLoader.Create(AOrder: TList<string>);
begin
  inherited Create;
  FOrder := AOrder;
end;

function TDupOrderLoader.Kind: string;
begin
  Result := 'dupord';
end;

function TDupOrderLoader.Load(const ASource: string): TPluginFactory;
var
  LName: string;
  LOrder: TList<string>;
begin
  LName := ASource;
  LOrder := FOrder;
  Result := function: IPlugin
            begin
              Result := TDupOrderPlugin.Create(LName, LOrder);
            end;
end;

procedure TDupOrderLoader.Unload(const AFactory: TPluginFactory);
begin
  FOrder.Add('unload');
end;

{ TSelfRemountPlugin }

constructor TSelfRemountPlugin.Create(const AName: string; AHost: THost;
  AActive: PBoolean);
begin
  inherited Create(AName);
  FHost := AHost;
  FActive := AActive;
end;

procedure TSelfRemountPlugin.Apply(const Ctx: IContext);
var
  LName: string;
  LHost: THost;
  LActive: PBoolean;
begin
  LName := PluginName;
  LHost := FHost;
  LActive := FActive;
  Ctx.Effects.AddCleanup(
    procedure
    begin
      if LActive^ then
        LHost.Root.Plugin(TSelfRemountPlugin.Create(LName, LHost, LActive));
    end);
end;

{ TSelfRemountLoader }

constructor TSelfRemountLoader.Create(AHost: THost; AActive: PBoolean;
  AUnloadCount: PInteger);
begin
  inherited Create;
  FHost := AHost;
  FActive := AActive;
  FUnloadCount := AUnloadCount;
end;

function TSelfRemountLoader.Kind: string;
begin
  Result := 'loop';
end;

function TSelfRemountLoader.Load(const ASource: string): TPluginFactory;
var
  LName: string;
  LHost: THost;
  LActive: PBoolean;
begin
  LName := ASource;
  LHost := FHost;
  LActive := FActive;
  Result := function: IPlugin
            begin
              Result := TSelfRemountPlugin.Create(LName, LHost, LActive);
            end;
end;

procedure TSelfRemountLoader.Unload(const AFactory: TPluginFactory);
begin
  Inc(FUnloadCount^);
end;

procedure THostTests.Host_Unload_ReEntrant_While_FsUnloading_Does_Not_Unload_Loader;
var
  Host: THost;
  LReEntrantState: TFiberState;
  LReEntrantResult: Boolean;
  LUnloadCountAtReentry, LUnloadCount: Integer;
begin
  LReEntrantState := fsDisposed;
  LReEntrantResult := True;
  LUnloadCountAtReentry := -1;
  LUnloadCount := 0;
  Host := THost.Create;
  try
    Host.Use(TReentrantUnloadLoader.Create(Host, @LReEntrantState,
      @LReEntrantResult, @LUnloadCountAtReentry, @LUnloadCount));
    Host.Mount('reent:reent');
    Host.Start;
    Assert.AreEqual(fsActive, Host.PluginState('reent'));
    Assert.AreEqual<Integer>(0, LUnloadCount);

    Assert.IsTrue(Host.Unload('reent'));
    Assert.AreEqual(fsUnloading, LReEntrantState);
    Assert.IsFalse(LReEntrantResult);
    Assert.AreEqual<Integer>(0, LUnloadCountAtReentry);
    Assert.AreEqual(fsDisposed, Host.PluginState('reent'));
    Assert.AreEqual<Integer>(1, LUnloadCount);
    Host.Shutdown;
  finally
    Host.Free;
  end;
end;

procedure THostTests.Host_Unload_Duplicate_Name_Unloads_All_Fibers_Before_Loaders;
var
  Host: THost;
  LOrder: TList<string>;
begin
  LOrder := TList<string>.Create;
  try
    Host := THost.Create;
    try
      Host.Use(TDupOrderLoader.Create(LOrder));
      Host.Mount('dupord:dup');
      Host.Mount('dupord:dup');
      Host.Start;
      Assert.AreEqual(fsActive, Host.PluginState('dup'));

      Assert.IsTrue(Host.Unload('dup'));
      Assert.AreEqual(fsDisposed, Host.PluginState('dup'));
      Assert.AreEqual<Integer>(4, Integer(LOrder.Count));
      Assert.AreEqual('cleanup', LOrder[0]);
      Assert.AreEqual('cleanup', LOrder[1]);
      Assert.AreEqual('unload', LOrder[2]);
      Assert.AreEqual('unload', LOrder[3]);
      Host.Shutdown;
    finally
      Host.Free;
    end;
  finally
    LOrder.Free;
  end;
end;

procedure THostTests.Host_Unload_SelfRemounting_Raises_EOasisError_At_MaxPasses;
var
  Host: THost;
  LActive: Boolean;
  LUnloadCount: Integer;
begin
  LActive := True;
  LUnloadCount := 0;
  Host := THost.Create;
  try
    Host.Use(TSelfRemountLoader.Create(Host, @LActive, @LUnloadCount));
    Host.Mount('loop:loop');
    Host.Start;
    Assert.AreEqual(fsActive, Host.PluginState('loop'));

    Assert.WillRaise(
      procedure
      begin
        Host.Unload('loop');
      end,
      EOasisError);
    Assert.AreEqual<Integer>(0, LUnloadCount);
    Assert.AreEqual(fsActive, Host.PluginState('loop'));

    LActive := False;
    Assert.IsTrue(Host.Unload('loop'));
    Assert.AreEqual(fsDisposed, Host.PluginState('loop'));
    Assert.AreEqual<Integer>(1, LUnloadCount);
    Host.Shutdown;
  finally
    LActive := False;
    Host.Free;
  end;
end;

initialization
  TDUnitX.RegisterTestFixture(THostTests);

end.
