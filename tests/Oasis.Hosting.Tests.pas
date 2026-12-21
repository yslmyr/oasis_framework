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

    [Test]
    procedure Mount_DepsSatisfiedException_RecordsFailure_And_SourceMountRollsBack;

    [Test]
    procedure MountSource_SelfUnloadInApply_DefersLoaderUnloadUntilReturn;

    [Test]
    procedure Apply_CallingShutdown_DoesNotAV_Or_UnloadEarly;

    [Test]
    procedure RescanPending_ApplyRegistersService_ActivatesOnceWithoutRecursion;

    [Test]
    procedure RescanPending_ReentrantUnload_PreventsOtherPendingActivation;

    [Test]
    procedure Start_Reentrancy_And_ShutdownInStarting;

    [Test]
    procedure Shutdown_BC1_StoppingListener_CannotMountOrStart_And_ExceptionStillDisposes;

    [Test]
    procedure MountSource_RollbackSafetyGate_ApplyAndNameFail_And_NonDisposedBlocksUnload;

    [Test]
    procedure FindZeroArgCtor_Visibility_And_Shadowing;

    [Test]
    procedure Host_Empty_And_Throwing_PluginName_Defenses;

    [Test]
    procedure InProcLoader_Register_EmptyOrWhitespaceName_Raises;

    [Test]
    procedure PumpMainThread_Isolates_Host_Reconcile_Exception_And_Aggregates;

    [Test]
    procedure CascadeServiceRemoved_ReentrantUnload_DefersLoaderUnloadUntilCascadeReturns;

    [Test]
    procedure MountSource_SameNameFailure_PreservesHealthySiblingAndRollsBackFailedBinding;

    [Test]
    procedure MountSource_SameNameFailure_S1_ActiveTailAndCascade_RollsBackFailedSibling;

    [Test]
    procedure MountSource_SameNameFailure_S3_PreAppendRaise_And_S6_PreExistingFailed;
  end;

implementation

uses
  System.Rtti, System.Diagnostics;

const
  CThreadWaitTimeoutMs = 5000;

procedure JoinAndFreeThread(var AThread: TThread; const ALabel: string;
  ATimeoutMs: Int64 = CThreadWaitTimeoutMs);
var
  LWatch: TStopwatch;
begin
  LWatch := TStopwatch.StartNew;
  while (not AThread.Finished) and (LWatch.ElapsedMilliseconds < ATimeoutMs) do
    TThread.Sleep(5);
  if AThread.Finished then
  begin
    AThread.WaitFor;
    AThread.Free;
    AThread := nil;
  end
  else
  begin
    { Skip WaitFor/Free on timeout so a hung thread cannot deadlock the runner. }
    AThread := nil;
    Assert.Fail(ALabel + ' timed out after ' + IntToStr(ATimeoutMs) + 'ms');
  end;
end;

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
    except
      LThread.Free;
      LThread := nil;
      raise;
    end;
    JoinAndFreeThread(LThread, 'Host_Cross_Thread_Mount_Raises');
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
  except
    LThread.Free;
    LThread := nil;
    raise;
  end;
  JoinAndFreeThread(LThread,
    'Cross_Thread_Final_Release_Of_Host_No_Raise_Or_Leak');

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
    except
      LThread.Free;
      LThread := nil;
      raise;
    end;
    JoinAndFreeThread(LThread, 'Host_Cross_Thread_Inspection_Raises');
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
      except
        LThread.Free;
        LThread := nil;
        raise;
      end;
      JoinAndFreeThread(LThread, 'Off_Thread_Service_Changes_Before_Start_Register');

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
      except
        LThread.Free;
        LThread := nil;
        raise;
      end;
      JoinAndFreeThread(LThread, 'Off_Thread_Service_Changes_Before_Start_Unregister');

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
      except
        LThread.Free;
        LThread := nil;
        raise;
      end;
      JoinAndFreeThread(LThread, 'Off_Thread_Service_Changes_Post_Start_Register');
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
      except
        LThread.Free;
        LThread := nil;
        raise;
      end;
      JoinAndFreeThread(LThread, 'Off_Thread_Service_Changes_Post_Start_Unregister');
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
      except
        LThread.Free;
        LThread := nil;
        raise;
      end;
      JoinAndFreeThread(LThread, 'Off_Thread_Service_Changes_Reconcile_Register');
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

type
  IExtraHostSvc = interface
    ['{77777777-0000-0000-0000-000000000077}']
  end;

  TExtraHostSvcImpl = class(TInterfacedObject, IExtraHostSvc)
  end;

  TDepsFailPlugin = class(TOasisPlugin)
  strict private
    FMessage: string;
    FAliveCount: PInteger;
  public
    constructor Create(const AName, AMessage: string; AAliveCount: PInteger = nil);
    destructor Destroy; override;
    function Inject: TArray<TGUID>; override;
    procedure Apply(const Ctx: IContext); override;
  end;

  TDepsFailLoader = class(TInterfacedObject, IPluginLoader)
  strict private
    FMessage: string;
    FAliveCount: PInteger;
    FUnloadCount: PInteger;
    FAliveAtUnload: PInteger;
  public
    constructor Create(const AMessage: string;
      AAliveCount, AUnloadCount, AAliveAtUnload: PInteger);
    function Kind: string;
    function Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

  TSelfUnloadApplyPlugin = class(TOasisPlugin)
  strict private
    FHost: THost;
    FUnloadCount: PInteger;
    FUnloadResult: PBoolean;
    FUnloadCallsInApply: PInteger;
    FStateInApply: PFiberState;
  public
    constructor Create(const AName: string; AHost: THost;
      AUnloadCount, AUnloadCallsInApply: PInteger;
      AUnloadResult: PBoolean; AStateInApply: PFiberState);
    procedure Apply(const Ctx: IContext); override;
  end;

  TSelfUnloadApplyLoader = class(TInterfacedObject, IPluginLoader)
  strict private
    FHost: THost;
    FUnloadCount: PInteger;
    FUnloadResult: PBoolean;
    FUnloadCallsInApply: PInteger;
    FStateInApply: PFiberState;
  public
    constructor Create(AHost: THost;
      AUnloadCount, AUnloadCallsInApply: PInteger;
      AUnloadResult: PBoolean; AStateInApply: PFiberState);
    function Kind: string;
    function Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

  TShutdownInApplyPlugin = class(TOasisPlugin)
  strict private
    FHost: THost;
    FDoSelfUnload: Boolean;
    FUnloadCount: PInteger;
    FUnloadCallsInApply: PInteger;
    FMountAfterShutdownRaised: PBoolean;
  public
    constructor Create(const AName: string; AHost: THost; ADoSelfUnload: Boolean;
      AUnloadCount, AUnloadCallsInApply: PInteger;
      AMountAfterShutdownRaised: PBoolean);
    procedure Apply(const Ctx: IContext); override;
  end;

  TShutdownInApplyLoader = class(TInterfacedObject, IPluginLoader)
  strict private
    FHost: THost;
    FDoSelfUnload: Boolean;
    FUnloadCount: PInteger;
    FUnloadCallsInApply: PInteger;
    FMountAfterShutdownRaised: PBoolean;
  public
    constructor Create(AHost: THost; ADoSelfUnload: Boolean;
      AUnloadCount, AUnloadCallsInApply: PInteger;
      AMountAfterShutdownRaised: PBoolean);
    function Kind: string;
    function Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

  TRegisterOnActivatePlugin = class(TOasisPlugin)
  strict private
    FApplyCount: PInteger;
  public
    constructor Create(const AName: string; AApplyCount: PInteger);
    procedure Apply(const Ctx: IContext); override;
  end;

  TUnloadOtherPendingPlugin = class(TOasisPlugin)
  strict private
    FHost: THost;
    FTargetName: string;
    FApplyCount: PInteger;
    FTargetUnloadCount: PInteger;
    FTargetUnloadInApply: PInteger;
  public
    constructor Create(const AName, ATargetName: string; AHost: THost;
      AApplyCount, ATargetUnloadCount, ATargetUnloadInApply: PInteger);
    procedure Apply(const Ctx: IContext); override;
  end;

  TCountingPendingLoader = class(TInterfacedObject, IPluginLoader)
  strict private
    FApplyCount: PInteger;
    FUnloadCount: PInteger;
  public
    constructor Create(AApplyCount, AUnloadCount: PInteger);
    function Kind: string;
    function Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

  TCountingPendingPlugin = class(TOasisPlugin)
  strict private
    FApplyCount: PInteger;
  public
    constructor Create(const AName: string; AApplyCount: PInteger);
    procedure Apply(const Ctx: IContext); override;
  end;

  TCleanupFlagPlugin = class(TOasisPlugin)
  strict private
    FCleanupRan: PBoolean;
  public
    constructor Create(const AName: string; ACleanupRan: PBoolean);
    procedure Apply(const Ctx: IContext); override;
  end;

  TDisposableCallback = class(TInterfacedObject)
  strict private
    FOnDestroy: TProc;
  public
    constructor Create(const AOnDestroy: TProc);
    destructor Destroy; override;
  end;

  TGateProbePlugin = class(TOasisPlugin)
  strict private
    FAliveCount: PInteger;
    FNameCalls: Integer;
    FThrowOnNameCall: Integer;
    FThrowApply: Boolean;
  public
    constructor Create(const AName: string; AAliveCount: PInteger;
      AThrowOnNameCall: Integer; AThrowApply: Boolean);
    destructor Destroy; override;
    function PluginName: string; override;
    procedure Apply(const Ctx: IContext); override;
  end;

  TGateFirstPlugin = class(TOasisPlugin)
  strict private
    FOnDispose: TProc;
  public
    constructor Create(const AName: string; const AOnDispose: TProc);
    procedure Apply(const Ctx: IContext); override;
  end;

  TGateProbeLoader = class(TInterfacedObject, IPluginLoader)
  strict private
    FHost: THost;
    FUseSecondPlugin: PBoolean;
    FFirstOnDispose: TProc;
    FAliveCount: PInteger;
    FUnloadCount: PInteger;
    FStateAtUnload: PFiberState;
    FAliveAtUnload: PInteger;
    FFailedAtUnload: TList<string>;
  public
    constructor Create(AHost: THost; AUseSecondPlugin: PBoolean;
      const AFirstOnDispose: TProc;
      AAliveCount, AUnloadCount, AAliveAtUnload: PInteger;
      AStateAtUnload: PFiberState; AFailedAtUnload: TList<string>);
    function Kind: string;
    function Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

{ TDepsFailPlugin }

constructor TDepsFailPlugin.Create(const AName, AMessage: string;
  AAliveCount: PInteger);
begin
  inherited Create(AName);
  FMessage := AMessage;
  FAliveCount := AAliveCount;
  if FAliveCount <> nil then
    Inc(FAliveCount^);
end;

destructor TDepsFailPlugin.Destroy;
begin
  if FAliveCount <> nil then
    Dec(FAliveCount^);
  inherited Destroy;
end;

function TDepsFailPlugin.Inject: TArray<TGUID>;
begin
  raise EOasisInjectError.Create(FMessage);
end;

procedure TDepsFailPlugin.Apply(const Ctx: IContext);
begin
  { empty concrete override to avoid W1020 }
end;

{ TDepsFailLoader }

constructor TDepsFailLoader.Create(const AMessage: string;
  AAliveCount, AUnloadCount, AAliveAtUnload: PInteger);
begin
  inherited Create;
  FMessage := AMessage;
  FAliveCount := AAliveCount;
  FUnloadCount := AUnloadCount;
  FAliveAtUnload := AAliveAtUnload;
end;

function TDepsFailLoader.Kind: string;
begin
  Result := 'depsfail';
end;

function TDepsFailLoader.Load(const ASource: string): TPluginFactory;
var
  LName, LMsg: string;
  LAlive: PInteger;
begin
  LName := ASource;
  LMsg := FMessage;
  LAlive := FAliveCount;
  Result := function: IPlugin
            begin
              Result := TDepsFailPlugin.Create(LName, LMsg, LAlive);
            end;
end;

procedure TDepsFailLoader.Unload(const AFactory: TPluginFactory);
begin
  if FAliveAtUnload <> nil then
    FAliveAtUnload^ := FAliveCount^;
  Inc(FUnloadCount^);
end;

{ TSelfUnloadApplyPlugin }

constructor TSelfUnloadApplyPlugin.Create(const AName: string; AHost: THost;
  AUnloadCount, AUnloadCallsInApply: PInteger;
  AUnloadResult: PBoolean; AStateInApply: PFiberState);
begin
  inherited Create(AName);
  FHost := AHost;
  FUnloadCount := AUnloadCount;
  FUnloadCallsInApply := AUnloadCallsInApply;
  FUnloadResult := AUnloadResult;
  FStateInApply := AStateInApply;
end;

procedure TSelfUnloadApplyPlugin.Apply(const Ctx: IContext);
begin
  FUnloadResult^ := FHost.Unload(PluginName);
  FUnloadCallsInApply^ := FUnloadCount^;
  FStateInApply^ := FHost.PluginState(PluginName);
end;

{ TSelfUnloadApplyLoader }

constructor TSelfUnloadApplyLoader.Create(AHost: THost;
  AUnloadCount, AUnloadCallsInApply: PInteger;
  AUnloadResult: PBoolean; AStateInApply: PFiberState);
begin
  inherited Create;
  FHost := AHost;
  FUnloadCount := AUnloadCount;
  FUnloadCallsInApply := AUnloadCallsInApply;
  FUnloadResult := AUnloadResult;
  FStateInApply := AStateInApply;
end;

function TSelfUnloadApplyLoader.Kind: string;
begin
  Result := 'selfunload';
end;

function TSelfUnloadApplyLoader.Load(const ASource: string): TPluginFactory;
var
  LName: string;
  LHost: THost;
  LUnloadCount, LUnloadCallsInApply: PInteger;
  LUnloadResult: PBoolean;
  LStateInApply: PFiberState;
begin
  LName := ASource;
  LHost := FHost;
  LUnloadCount := FUnloadCount;
  LUnloadCallsInApply := FUnloadCallsInApply;
  LUnloadResult := FUnloadResult;
  LStateInApply := FStateInApply;
  Result := function: IPlugin
            begin
              Result := TSelfUnloadApplyPlugin.Create(LName, LHost,
                LUnloadCount, LUnloadCallsInApply, LUnloadResult, LStateInApply);
            end;
end;

procedure TSelfUnloadApplyLoader.Unload(const AFactory: TPluginFactory);
begin
  Inc(FUnloadCount^);
end;

{ TShutdownInApplyPlugin }

constructor TShutdownInApplyPlugin.Create(const AName: string; AHost: THost;
  ADoSelfUnload: Boolean; AUnloadCount, AUnloadCallsInApply: PInteger;
  AMountAfterShutdownRaised: PBoolean);
begin
  inherited Create(AName);
  FHost := AHost;
  FDoSelfUnload := ADoSelfUnload;
  FUnloadCount := AUnloadCount;
  FUnloadCallsInApply := AUnloadCallsInApply;
  FMountAfterShutdownRaised := AMountAfterShutdownRaised;
end;

procedure TShutdownInApplyPlugin.Apply(const Ctx: IContext);
begin
  if FDoSelfUnload then
    FHost.Unload(PluginName);
  FHost.Shutdown;
  if FUnloadCallsInApply <> nil then
    FUnloadCallsInApply^ := FUnloadCount^;
  if FMountAfterShutdownRaised <> nil then
  try
    FHost.Mount(TGreeterPlugin.Create);
  except
    on EOasisError do
      FMountAfterShutdownRaised^ := True;
  end;
end;

{ TShutdownInApplyLoader }

constructor TShutdownInApplyLoader.Create(AHost: THost; ADoSelfUnload: Boolean;
  AUnloadCount, AUnloadCallsInApply: PInteger;
  AMountAfterShutdownRaised: PBoolean);
begin
  inherited Create;
  FHost := AHost;
  FDoSelfUnload := ADoSelfUnload;
  FUnloadCount := AUnloadCount;
  FUnloadCallsInApply := AUnloadCallsInApply;
  FMountAfterShutdownRaised := AMountAfterShutdownRaised;
end;

function TShutdownInApplyLoader.Kind: string;
begin
  Result := 'shutself';
end;

function TShutdownInApplyLoader.Load(const ASource: string): TPluginFactory;
var
  LName: string;
  LHost: THost;
  LDoSelfUnload: Boolean;
  LUnloadCount, LUnloadCallsInApply: PInteger;
  LMountAfterShutdownRaised: PBoolean;
begin
  LName := ASource;
  LHost := FHost;
  LDoSelfUnload := FDoSelfUnload;
  LUnloadCount := FUnloadCount;
  LUnloadCallsInApply := FUnloadCallsInApply;
  LMountAfterShutdownRaised := FMountAfterShutdownRaised;
  Result := function: IPlugin
            begin
              Result := TShutdownInApplyPlugin.Create(LName, LHost,
                LDoSelfUnload, LUnloadCount, LUnloadCallsInApply,
                LMountAfterShutdownRaised);
            end;
end;

procedure TShutdownInApplyLoader.Unload(const AFactory: TPluginFactory);
begin
  Inc(FUnloadCount^);
end;

{ TRegisterOnActivatePlugin }

constructor TRegisterOnActivatePlugin.Create(const AName: string;
  AApplyCount: PInteger);
begin
  inherited Create(AName);
  FApplyCount := AApplyCount;
  AddInject(IGreeter);
end;

procedure TRegisterOnActivatePlugin.Apply(const Ctx: IContext);
begin
  Inc(FApplyCount^);
  Ctx.Services.Register(IExtraHostSvc, TExtraHostSvcImpl.Create);
end;

{ TUnloadOtherPendingPlugin }

constructor TUnloadOtherPendingPlugin.Create(const AName, ATargetName: string;
  AHost: THost; AApplyCount, ATargetUnloadCount, ATargetUnloadInApply: PInteger);
begin
  inherited Create(AName);
  FHost := AHost;
  FTargetName := ATargetName;
  FApplyCount := AApplyCount;
  FTargetUnloadCount := ATargetUnloadCount;
  FTargetUnloadInApply := ATargetUnloadInApply;
  AddInject(IGreeter);
end;

procedure TUnloadOtherPendingPlugin.Apply(const Ctx: IContext);
begin
  Inc(FApplyCount^);
  FHost.Unload(FTargetName);
  FTargetUnloadInApply^ := FTargetUnloadCount^;
end;

{ TCountingPendingPlugin }

constructor TCountingPendingPlugin.Create(const AName: string;
  AApplyCount: PInteger);
begin
  inherited Create(AName);
  FApplyCount := AApplyCount;
  AddInject(IGreeter);
end;

procedure TCountingPendingPlugin.Apply(const Ctx: IContext);
begin
  Inc(FApplyCount^);
end;

{ TCountingPendingLoader }

constructor TCountingPendingLoader.Create(AApplyCount, AUnloadCount: PInteger);
begin
  inherited Create;
  FApplyCount := AApplyCount;
  FUnloadCount := AUnloadCount;
end;

function TCountingPendingLoader.Kind: string;
begin
  Result := 'sec';
end;

function TCountingPendingLoader.Load(const ASource: string): TPluginFactory;
var
  LName: string;
  LApplyCount: PInteger;
begin
  LName := ASource;
  LApplyCount := FApplyCount;
  Result := function: IPlugin
            begin
              Result := TCountingPendingPlugin.Create(LName, LApplyCount);
            end;
end;

procedure TCountingPendingLoader.Unload(const AFactory: TPluginFactory);
begin
  Inc(FUnloadCount^);
end;

{ TCleanupFlagPlugin }

constructor TCleanupFlagPlugin.Create(const AName: string; ACleanupRan: PBoolean);
begin
  inherited Create(AName);
  FCleanupRan := ACleanupRan;
end;

procedure TCleanupFlagPlugin.Apply(const Ctx: IContext);
var
  LFlag: PBoolean;
begin
  LFlag := FCleanupRan;
  Ctx.Effects.AddCleanup(procedure begin LFlag^ := True; end);
end;

{ TDisposableCallback }

constructor TDisposableCallback.Create(const AOnDestroy: TProc);
begin
  inherited Create;
  FOnDestroy := AOnDestroy;
end;

destructor TDisposableCallback.Destroy;
begin
  if Assigned(FOnDestroy) then
    FOnDestroy();
  inherited Destroy;
end;

{ TGateProbePlugin }

constructor TGateProbePlugin.Create(const AName: string; AAliveCount: PInteger;
  AThrowOnNameCall: Integer; AThrowApply: Boolean);
begin
  inherited Create(AName);
  FAliveCount := AAliveCount;
  FThrowOnNameCall := AThrowOnNameCall;
  FThrowApply := AThrowApply;
  if FAliveCount <> nil then
    Inc(FAliveCount^);
end;

destructor TGateProbePlugin.Destroy;
begin
  if FAliveCount <> nil then
    Dec(FAliveCount^);
  inherited Destroy;
end;

function TGateProbePlugin.PluginName: string;
begin
  Inc(FNameCalls);
  if (FThrowOnNameCall > 0) and (FNameCalls = FThrowOnNameCall) then
    raise Exception.Create('name-boom');
  Result := inherited PluginName;
end;

procedure TGateProbePlugin.Apply(const Ctx: IContext);
begin
  if FThrowApply then
    raise Exception.Create('apply-boom');
end;

{ TGateFirstPlugin }

constructor TGateFirstPlugin.Create(const AName: string; const AOnDispose: TProc);
begin
  inherited Create(AName);
  FOnDispose := AOnDispose;
end;

procedure TGateFirstPlugin.Apply(const Ctx: IContext);
var
  LOnDispose: TProc;
begin
  LOnDispose := FOnDispose;
  FOnDispose := nil;
  Ctx.Effects.AddDisposable(TDisposableCallback.Create(LOnDispose));
end;

{ TGateProbeLoader }

constructor TGateProbeLoader.Create(AHost: THost; AUseSecondPlugin: PBoolean;
  const AFirstOnDispose: TProc;
  AAliveCount, AUnloadCount, AAliveAtUnload: PInteger;
  AStateAtUnload: PFiberState; AFailedAtUnload: TList<string>);
begin
  inherited Create;
  FHost := AHost;
  FUseSecondPlugin := AUseSecondPlugin;
  FFirstOnDispose := AFirstOnDispose;
  FAliveCount := AAliveCount;
  FUnloadCount := AUnloadCount;
  FAliveAtUnload := AAliveAtUnload;
  FStateAtUnload := AStateAtUnload;
  FFailedAtUnload := AFailedAtUnload;
end;

function TGateProbeLoader.Kind: string;
begin
  Result := 'gate';
end;

function TGateProbeLoader.Load(const ASource: string): TPluginFactory;
var
  LName: string;
  LUseSecond: PBoolean;
  LOnDispose: TProc;
  LAlive: PInteger;
begin
  LName := ASource;
  LUseSecond := FUseSecondPlugin;
  LOnDispose := FFirstOnDispose;
  LAlive := FAliveCount;
  if (LUseSecond <> nil) and (not LUseSecond^) then
    Result := function: IPlugin
              begin
                Result := TGateFirstPlugin.Create(LName, LOnDispose);
              end
  else
    Result := function: IPlugin
              begin
                Result := TGateProbePlugin.Create(LName, LAlive, 3, True);
              end;
end;

procedure TGateProbeLoader.Unload(const AFactory: TPluginFactory);
var
  LFailed: TArray<string>;
  LItem: string;
begin
  if FStateAtUnload <> nil then
    FStateAtUnload^ := FHost.PluginState('boom');
  if FAliveAtUnload <> nil then
    FAliveAtUnload^ := FAliveCount^;
  if FFailedAtUnload <> nil then
  begin
    FFailedAtUnload.Clear;
    LFailed := FHost.FailedPlugins;
    for LItem in LFailed do
      FFailedAtUnload.Add(LItem);
  end;
  Inc(FUnloadCount^);
end;

procedure THostTests.Mount_DepsSatisfiedException_RecordsFailure_And_SourceMountRollsBack;
var
  Host: THost;
  LFailedEvents, LAlive, LUnloadCount, LAliveAtUnload: Integer;
  LFailedName, LFailedMsg: string;
begin
  LFailedEvents := 0;
  LFailedName := '';
  LFailedMsg := '';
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
    Host.Mount(TDepsFailPlugin.Create('bad-deps', 'deps-boom'));
    Assert.AreEqual<Integer>(1, LFailedEvents);
    Assert.AreEqual('bad-deps', LFailedName);
    Assert.AreEqual('deps-boom', LFailedMsg);
    Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));
    Assert.AreEqual('bad-deps', Host.FailedPlugins[0]);
    Assert.AreEqual(fsDisposed, Host.PluginState('bad-deps'));
    Assert.AreEqual<Integer>(0, Integer(Length(Host.PendingPlugins)));
    Host.Shutdown;
  finally
    Host.Free;
  end;

  LFailedEvents := 0;
  LFailedName := '';
  LFailedMsg := '';
  LAlive := 0;
  LUnloadCount := 0;
  LAliveAtUnload := -1;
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
    Host.Use(TDepsFailLoader.Create('src-deps-boom', @LAlive, @LUnloadCount,
      @LAliveAtUnload));
    Host.Mount('depsfail:bad-src-deps');
    Assert.AreEqual<Integer>(1, LFailedEvents);
    Assert.AreEqual('bad-src-deps', LFailedName);
    Assert.AreEqual('src-deps-boom', LFailedMsg);
    Assert.AreEqual<Integer>(1, LUnloadCount);
    Assert.AreEqual<Integer>(0, LAliveAtUnload);
    Assert.AreEqual<Integer>(0, LAlive);
    Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));
    Assert.AreEqual('bad-src-deps', Host.FailedPlugins[0]);
    Assert.AreEqual(fsDisposed, Host.PluginState('bad-src-deps'));
    Assert.IsTrue(Host.Unload('bad-src-deps'));
    Assert.AreEqual<Integer>(1, LUnloadCount);
    Assert.AreEqual<Integer>(0, Integer(Length(Host.FailedPlugins)));
    Host.Shutdown;
  finally
    Host.Free;
  end;
end;

procedure THostTests.MountSource_SelfUnloadInApply_DefersLoaderUnloadUntilReturn;
var
  Host: THost;
  LUnloadCount, LUnloadCallsInApply: Integer;
  LUnloadResult: Boolean;
  LStateInApply: TFiberState;
begin
  LUnloadCount := 0;
  LUnloadCallsInApply := -1;
  LUnloadResult := False;
  LStateInApply := fsActive;
  Host := THost.Create;
  try
    Host.Use(TSelfUnloadApplyLoader.Create(Host, @LUnloadCount,
      @LUnloadCallsInApply, @LUnloadResult, @LStateInApply));
    Host.Mount('selfunload:self');
    Assert.IsTrue(LUnloadResult);
    Assert.AreEqual<Integer>(0, LUnloadCallsInApply);
    Assert.AreEqual(fsDisposed, LStateInApply);
    Assert.AreEqual<Integer>(1, LUnloadCount);
    Assert.AreEqual(fsDisposed, Host.PluginState('self'));
    Assert.IsFalse(Host.Unload('self'));
    Assert.AreEqual<Integer>(1, LUnloadCount);
    Host.Shutdown;
  finally
    Host.Free;
  end;
end;

procedure THostTests.Apply_CallingShutdown_DoesNotAV_Or_UnloadEarly;
var
  Host: THost;
  LUnloadCount, LUnloadCallsInApply: Integer;
  LMountAfterShutdownRaised: Boolean;
begin
  LUnloadCount := 0;
  LUnloadCallsInApply := -1;
  LMountAfterShutdownRaised := False;
  Host := THost.Create;
  try
    Host.Use(TShutdownInApplyLoader.Create(Host, True, @LUnloadCount,
      @LUnloadCallsInApply, @LMountAfterShutdownRaised));
    Host.Mount('shutself:shut');
    Assert.IsTrue(LMountAfterShutdownRaised);
    Assert.AreEqual<Integer>(0, LUnloadCallsInApply);
    Assert.AreEqual<Integer>(1, LUnloadCount);
  finally
    Host.Free;
  end;

  LUnloadCount := 0;
  LUnloadCallsInApply := -1;
  LMountAfterShutdownRaised := False;
  Host := THost.Create;
  try
    Host.Use(TShutdownInApplyLoader.Create(Host, False, @LUnloadCount,
      @LUnloadCallsInApply, @LMountAfterShutdownRaised));
    Host.Mount('shutself:shut2');
    Assert.IsTrue(LMountAfterShutdownRaised);
    Assert.AreEqual<Integer>(0, LUnloadCallsInApply);
    Assert.AreEqual<Integer>(0, LUnloadCount);
  finally
    Host.Free;
  end;
end;

procedure THostTests.RescanPending_ApplyRegistersService_ActivatesOnceWithoutRecursion;
var
  Host: THost;
  LApplyCount: Integer;
begin
  LApplyCount := 0;
  Host := THost.Create;
  try
    Host.Mount(TRegisterOnActivatePlugin.Create('p-b1', @LApplyCount));
    Assert.AreEqual<Integer>(1, Integer(Length(Host.PendingPlugins)));
    Host.Mount(TGreeterPlugin.Create);
    Assert.AreEqual<Integer>(1, LApplyCount);
    Assert.AreEqual(fsActive, Host.PluginState('p-b1'));
    Assert.AreEqual<Integer>(0, Integer(Length(Host.PendingPlugins)));
    Host.Shutdown;
  finally
    Host.Free;
  end;
end;

procedure THostTests.RescanPending_ReentrantUnload_PreventsOtherPendingActivation;
var
  Host: THost;
  LFirstApply, LSecondApply, LSecondUnload, LSecondUnloadInApply: Integer;
begin
  LFirstApply := 0;
  LSecondApply := 0;
  LSecondUnload := 0;
  LSecondUnloadInApply := -1;
  Host := THost.Create;
  try
    Host.Use(TCountingPendingLoader.Create(@LSecondApply, @LSecondUnload));
    Host.Mount(TUnloadOtherPendingPlugin.Create('p-first', 'p-second', Host,
      @LFirstApply, @LSecondUnload, @LSecondUnloadInApply));
    Host.Mount('sec:p-second');
    Assert.AreEqual<Integer>(2, Integer(Length(Host.PendingPlugins)));
    Host.Mount(TGreeterPlugin.Create);
    Assert.AreEqual<Integer>(1, LFirstApply);
    Assert.AreEqual<Integer>(0, LSecondApply);
    Assert.AreEqual<Integer>(0, LSecondUnloadInApply);
    Assert.AreEqual<Integer>(1, LSecondUnload);
    Assert.AreEqual(fsDisposed, Host.PluginState('p-second'));
    Assert.AreEqual<Integer>(0, Integer(Length(Host.PendingPlugins)));
    Host.Shutdown;
  finally
    Host.Free;
  end;
end;

procedure THostTests.Start_Reentrancy_And_ShutdownInStarting;
var
  Host: THost;
  LStartingCount, LStartedCount, LStoppingCount: Integer;
  LRaisedOnce: Boolean;
begin
  LStartingCount := 0;
  LStartedCount := 0;
  Host := THost.Create;
  try
    Host.Root.Events.On(EV_HOST_STARTING,
      procedure(const A: array of const)
      begin
        Inc(LStartingCount);
        Host.Start;
      end);
    Host.Root.Events.On(EV_HOST_STARTED,
      procedure(const A: array of const)
      begin
        Inc(LStartedCount);
      end);
    Host.Start;
    Assert.AreEqual<Integer>(1, LStartingCount);
    Assert.AreEqual<Integer>(1, LStartedCount);
    Host.Shutdown;
  finally
    Host.Free;
  end;

  LStartingCount := 0;
  LStartedCount := 0;
  LStoppingCount := 0;
  Host := THost.Create;
  try
    Host.Root.Events.On(EV_HOST_STARTING,
      procedure(const A: array of const)
      begin
        Inc(LStartingCount);
        Host.Shutdown;
      end);
    Host.Root.Events.On(EV_HOST_STARTED,
      procedure(const A: array of const)
      begin
        Inc(LStartedCount);
      end);
    Host.Root.Events.On(EV_HOST_STOPPING,
      procedure(const A: array of const)
      begin
        Inc(LStoppingCount);
      end);
    Host.Start;
    Assert.AreEqual<Integer>(1, LStartingCount);
    Assert.AreEqual<Integer>(0, LStartedCount);
    Assert.AreEqual<Integer>(0, LStoppingCount);
    Assert.WillRaise(
      procedure
      begin
        Host.Start;
      end,
      EOasisError);
  finally
    Host.Free;
  end;

  LStartingCount := 0;
  LStartedCount := 0;
  LRaisedOnce := False;
  Host := THost.Create;
  try
    Host.Root.Events.On(EV_HOST_STARTING,
      procedure(const A: array of const)
      begin
        Inc(LStartingCount);
        if not LRaisedOnce then
        begin
          LRaisedOnce := True;
          raise Exception.Create('start-fail-once');
        end;
      end);
    Host.Root.Events.On(EV_HOST_STARTED,
      procedure(const A: array of const)
      begin
        Inc(LStartedCount);
      end);
    Assert.WillRaise(
      procedure
      begin
        Host.Start;
      end,
      EOasisEventError);
    Assert.AreEqual<Integer>(1, LStartingCount);
    Assert.AreEqual<Integer>(0, LStartedCount);
    Host.Start;
    Assert.AreEqual<Integer>(2, LStartingCount);
    Assert.AreEqual<Integer>(1, LStartedCount);
    Host.Shutdown;
  finally
    Host.Free;
  end;
end;

procedure THostTests.Shutdown_BC1_StoppingListener_CannotMountOrStart_And_ExceptionStillDisposes;
var
  Host: THost;
  LRoot: IContext;
  LCleanupRan, LMountRaised, LStartRaised, LShutdownRaised: Boolean;
  LMountErr, LStartErr, LShutdownErr: string;
begin
  LCleanupRan := False;
  LMountRaised := False;
  LStartRaised := False;
  LShutdownRaised := False;
  LMountErr := '';
  LStartErr := '';
  LShutdownErr := '';
  Host := THost.Create;
  LRoot := Host.Root;
  try
    Host.Mount(TCleanupFlagPlugin.Create('clean', @LCleanupRan));
    Host.Root.Events.On(EV_HOST_STOPPING,
      procedure(const A: array of const)
      begin
        try
          Host.Mount(TGreeterPlugin.Create);
        except
          on E: EOasisError do
          begin
            LMountRaised := True;
            LMountErr := E.Message;
          end;
        end;
        try
          Host.Start;
        except
          on E: EOasisError do
          begin
            LStartRaised := True;
            LStartErr := E.Message;
          end;
        end;
        raise Exception.Create('stopping-boom');
      end);
    Host.Start;
    try
      Host.Shutdown;
    except
      on E: EOasisEventError do
      begin
        LShutdownRaised := True;
        LShutdownErr := E.Message;
      end;
    end;
    Assert.IsTrue(LShutdownRaised);
    Assert.IsTrue(Pos('stopping-boom', LShutdownErr) > 0,
      'Expected stopping-boom in: ' + LShutdownErr);
    Assert.IsTrue(LMountRaised);
    Assert.AreEqual('Host has been shut down', LMountErr);
    Assert.IsTrue(LStartRaised);
    Assert.AreEqual('Host has been shut down', LStartErr);
    Assert.IsTrue(LCleanupRan);
    Assert.IsFalse(LRoot.IsActive);
  finally
    Host.Free;
  end;
  { Retained root must have host callbacks detached }
  LRoot.Services.Register(IGreeter, TGreeterImpl.Create);
  Assert.IsTrue(LRoot.Services.Unregister(IGreeter));
  LRoot.Dispose;
end;

procedure THostTests.MountSource_RollbackSafetyGate_ApplyAndNameFail_And_NonDisposedBlocksUnload;
var
  Host: THost;
  LFailedAtUnload: TList<string>;
  LAlive, LUnloadCalls, LAliveAtUnload, LUnloadCallsAfterNested: Integer;
  LStateAtUnload, LStateBeforeNested, LStateAfterNested: TFiberState;
  LUseSecond: Boolean;
  LAliveAfterNested: Integer;
begin
  { Case A: Apply raises + 3rd PluginName call raises in DoActivate -> bounded
    FRoot.Unload reaches fsDisposed, downgrades FFailed to InRoot=False (no
    ClassName duplicate), drops LPlugin (Alive=0), and then calls Loader.Unload. }
  LFailedAtUnload := TList<string>.Create;
  try
    LAlive := 0;
    LUnloadCalls := 0;
    LAliveAtUnload := -1;
    LStateAtUnload := fsActive;
    LUseSecond := True;
    Host := THost.Create;
    try
      Host.Use(TGateProbeLoader.Create(Host, @LUseSecond, nil,
        @LAlive, @LUnloadCalls, @LAliveAtUnload, @LStateAtUnload, LFailedAtUnload));
      Host.Mount('gate:boom');
      Assert.AreEqual<Integer>(1, LUnloadCalls);
      Assert.AreEqual(fsDisposed, LStateAtUnload);
      Assert.AreEqual(fsDisposed, Host.PluginState('boom'));
      Assert.AreEqual<Integer>(0, LAliveAtUnload);
      Assert.AreEqual<Integer>(0, LAlive);
      Assert.AreEqual<Integer>(1, Integer(LFailedAtUnload.Count));
      Assert.AreEqual('boom', LFailedAtUnload[0]);
      Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));
      Assert.AreEqual('boom', Host.FailedPlugins[0]);
      { Second query confirms InRoot=False ownership survived fsDisposed }
      Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));
      Assert.AreEqual('boom', Host.FailedPlugins[0]);
      Assert.IsTrue(Host.Unload('boom'));
      Assert.AreEqual<Integer>(1, LUnloadCalls);
      Assert.AreEqual<Integer>(0, Integer(Length(Host.FailedPlugins)));
      Host.Shutdown;
    finally
      Host.Free;
    end;
  finally
    LFailedAtUnload.Free;
  end;

  { Case B: First plugin enters fsUnloading during Host.Unload('boom') and its
    AddDisposable cleanup calls Host.Mount('gate:boom') whose Apply+Name fail.
    Because PluginState('boom') remains fsUnloading (<> fsDisposed), the nested
    Mount must NOT call Loader.Unload (0) and must keep binding in FLoaded so
    the outer Host.Unload unloads both bindings (2). }
  LAlive := 0;
  LUnloadCalls := 0;
  LUnloadCallsAfterNested := -1;
  LAliveAfterNested := -1;
  LStateBeforeNested := fsDisposed;
  LStateAfterNested := fsDisposed;
  LUseSecond := False;
  Host := THost.Create;
  try
    Host.Use(TGateProbeLoader.Create(Host, @LUseSecond,
      procedure
      begin
        LStateBeforeNested := Host.PluginState('boom');
        LUseSecond := True;
        Host.Mount('gate:boom');
        LUnloadCallsAfterNested := LUnloadCalls;
        LStateAfterNested := Host.PluginState('boom');
        LAliveAfterNested := LAlive;
      end,
      @LAlive, @LUnloadCalls, nil, nil, nil));
    Host.Mount('gate:boom');
    Assert.AreEqual(fsActive, Host.PluginState('boom'));
    Assert.AreEqual<Integer>(0, LUnloadCalls);

    Assert.IsTrue(Host.Unload('boom'));
    Assert.AreEqual(fsUnloading, LStateBeforeNested);
    Assert.AreEqual(fsUnloading, LStateAfterNested);
    Assert.AreEqual<Integer>(0, LUnloadCallsAfterNested);
    Assert.AreEqual<Integer>(0, LAliveAfterNested);
    Assert.AreEqual<Integer>(2, LUnloadCalls);
    Assert.AreEqual(fsDisposed, Host.PluginState('boom'));
    Assert.AreEqual<Integer>(0, LAlive);
    Host.Shutdown;
  finally
    Host.Free;
  end;
end;

type
  TCtorBaseZero = class(TInterfacedObject, IPlugin)
  public
    constructor Create;
    function PluginName: string;
    function Inject: TArray<TGUID>;
    procedure Apply(const Ctx: IContext);
  end;

  TCtorDerivedParam = class(TCtorBaseZero)
  public
    constructor Create(const AArg: string);
  end;

  TCtorDerivedSub = class(TCtorDerivedParam)
  end;

  TCtorDerivedZero = class(TCtorBaseZero)
  end;

  TCtorDerivedBoth = class(TCtorBaseZero)
  public
    constructor Create; overload;
    constructor Create(const AArg: string); overload;
  end;

{$RTTI EXPLICIT METHODS([vcPrivate, vcProtected, vcPublic, vcPublished])}
  TCtorPrivateZero = class(TInterfacedObject, IPlugin)
  strict private
    constructor Create;
  public
    class function MakeForTest: IPlugin;
    function PluginName: string;
    function Inject: TArray<TGUID>;
    procedure Apply(const Ctx: IContext);
  end;

  TCtorProtectedZero = class(TInterfacedObject, IPlugin)
  strict protected
    constructor Create;
  public
    class function MakeForTest: IPlugin;
    function PluginName: string;
    function Inject: TArray<TGUID>;
    procedure Apply(const Ctx: IContext);
  end;

  TCtorDerivedPrivateZero = class(TCtorBaseZero)
  strict private
    constructor Create;
  public
    class function MakeForTest: IPlugin;
  end;

  TCtorDerivedProtectedParam = class(TCtorBaseZero)
  strict protected
    constructor Create(const AArg: string);
  public
    class function MakeForTest: IPlugin;
  end;
{$RTTI EXPLICIT METHODS([vcPublic, vcPublished])}

  TEmptyNamePlugin = class(TOasisPlugin)
  public
    constructor Create;
    function PluginName: string; override;
    procedure Apply(const Ctx: IContext); override;
  end;

  TEmptyNameLoader = class(TInterfacedObject, IPluginLoader)
  strict private
    FUnloadCount: PInteger;
  public
    constructor Create(AUnloadCount: PInteger);
    function Kind: string;
    function Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

  TFlipBadNamePendingPlugin = class(TOasisPlugin)
  strict private
    FRaiseName: PBoolean;
  public
    constructor Create(const AName: string; ARaiseName: PBoolean);
    function PluginName: string; override;
    procedure Apply(const Ctx: IContext); override;
  end;

constructor TCtorBaseZero.Create;
begin
  inherited Create;
end;

function TCtorBaseZero.PluginName: string;
begin
  Result := 'ctor-base';
end;

function TCtorBaseZero.Inject: TArray<TGUID>;
begin
  Result := nil;
end;

procedure TCtorBaseZero.Apply(const Ctx: IContext);
begin
end;

constructor TCtorDerivedParam.Create(const AArg: string);
begin
  inherited Create;
end;

constructor TCtorDerivedBoth.Create;
begin
  inherited Create;
end;

constructor TCtorDerivedBoth.Create(const AArg: string);
begin
  inherited Create;
end;

constructor TCtorPrivateZero.Create;
begin
  inherited Create;
end;

class function TCtorPrivateZero.MakeForTest: IPlugin;
begin
  Result := TCtorPrivateZero.Create;
end;

function TCtorPrivateZero.PluginName: string;
begin
  Result := 'ctor-priv';
end;

function TCtorPrivateZero.Inject: TArray<TGUID>;
begin
  Result := nil;
end;

procedure TCtorPrivateZero.Apply(const Ctx: IContext);
begin
end;

constructor TCtorProtectedZero.Create;
begin
  inherited Create;
end;

class function TCtorProtectedZero.MakeForTest: IPlugin;
begin
  Result := TCtorProtectedZero.Create;
end;

function TCtorProtectedZero.PluginName: string;
begin
  Result := 'ctor-prot';
end;

function TCtorProtectedZero.Inject: TArray<TGUID>;
begin
  Result := nil;
end;

procedure TCtorProtectedZero.Apply(const Ctx: IContext);
begin
end;

constructor TCtorDerivedPrivateZero.Create;
begin
  inherited Create;
end;

class function TCtorDerivedPrivateZero.MakeForTest: IPlugin;
begin
  Result := TCtorDerivedPrivateZero.Create;
end;

constructor TCtorDerivedProtectedParam.Create(const AArg: string);
begin
  inherited Create;
end;

class function TCtorDerivedProtectedParam.MakeForTest: IPlugin;
begin
  Result := TCtorDerivedProtectedParam.Create('x');
end;

constructor TEmptyNamePlugin.Create;
begin
  inherited Create('tmp');
end;

function TEmptyNamePlugin.PluginName: string;
begin
  Result := '';
end;

procedure TEmptyNamePlugin.Apply(const Ctx: IContext);
begin
end;

constructor TEmptyNameLoader.Create(AUnloadCount: PInteger);
begin
  inherited Create;
  FUnloadCount := AUnloadCount;
end;

function TEmptyNameLoader.Kind: string;
begin
  Result := 'emptyname';
end;

function TEmptyNameLoader.Load(const ASource: string): TPluginFactory;
begin
  Result := function: IPlugin
            begin
              Result := TEmptyNamePlugin.Create;
            end;
end;

procedure TEmptyNameLoader.Unload(const AFactory: TPluginFactory);
begin
  if FUnloadCount <> nil then
    Inc(FUnloadCount^);
end;

constructor TFlipBadNamePendingPlugin.Create(const AName: string;
  ARaiseName: PBoolean);
begin
  inherited Create(AName);
  FRaiseName := ARaiseName;
  AddInject(IGreeter);
end;

function TFlipBadNamePendingPlugin.PluginName: string;
begin
  if (FRaiseName <> nil) and FRaiseName^ then
    raise Exception.Create('flip-name-boom');
  Result := inherited PluginName;
end;

procedure TFlipBadNamePendingPlugin.Apply(const Ctx: IContext);
begin
end;

procedure THostTests.FindZeroArgCtor_Visibility_And_Shadowing;
var
  LCtx: TRttiContext;
  LInProc: TInProcPluginLoader;
  LLoader: IPluginLoader;
begin
  LCtx := TRttiContext.Create;
  try
    Assert.IsNotNull(FindZeroArgCtor(LCtx.GetType(TCtorBaseZero)), 'base zero-arg');
    Assert.IsNull(FindZeroArgCtor(LCtx.GetType(TCtorDerivedParam)),
      'base zero-arg must not shadow derived parameterized ctor');
    Assert.IsNull(FindZeroArgCtor(LCtx.GetType(TCtorDerivedSub)),
      'subclass of derived parameterized ctor must remain nil');
    Assert.IsNotNull(FindZeroArgCtor(LCtx.GetType(TCtorDerivedZero)),
      'subclass without declared ctor inherits base zero-arg');
    Assert.IsNotNull(FindZeroArgCtor(LCtx.GetType(TCtorDerivedBoth)),
      'derived declaring both overloads keeps public zero-arg');
    Assert.IsNull(FindZeroArgCtor(LCtx.GetType(TCtorPrivateZero)),
      'private zero-arg ctor must be rejected');
    Assert.IsNull(FindZeroArgCtor(LCtx.GetType(TCtorProtectedZero)),
      'protected zero-arg ctor must be rejected');
    Assert.IsNull(FindZeroArgCtor(LCtx.GetType(TCtorDerivedPrivateZero)),
      'derived private ctor must hide base public zero-arg');
    Assert.IsNull(FindZeroArgCtor(LCtx.GetType(TCtorDerivedProtectedParam)),
      'derived protected parameterized ctor must hide base public zero-arg');
  finally
    LCtx.Free;
  end;

  { Reference test factory helpers so no H2219 hints are emitted }
  Assert.IsNotNull(TCtorPrivateZero.MakeForTest);
  Assert.IsNotNull(TCtorProtectedZero.MakeForTest);
  Assert.IsNotNull(TCtorDerivedPrivateZero.MakeForTest);
  Assert.IsNotNull(TCtorDerivedProtectedParam.MakeForTest);

  LInProc := TInProcPluginLoader.Create;
  LLoader := LInProc;
  LInProc.Register('dz', TCtorDerivedZero);
  LInProc.Register('db', TCtorDerivedBoth);
  Assert.WillRaise(
    procedure begin LInProc.Register('dp', TCtorDerivedParam); end,
    EOasisLoaderError);
  Assert.WillRaise(
    procedure begin LInProc.Register('pv', TCtorPrivateZero); end,
    EOasisLoaderError);
  LLoader := nil;
end;

procedure THostTests.Host_Empty_And_Throwing_PluginName_Defenses;
var
  Host: THost;
  LUnloadCount: Integer;
  LRaiseName: Boolean;
  LPending: TArray<string>;
begin
  LUnloadCount := 0;
  LRaiseName := False;
  Host := THost.Create;
  try
    Assert.AreEqual(fsDisposed, Host.PluginState(''));
    Assert.IsFalse(Host.Unload(''));

    Host.Use(TEmptyNameLoader.Create(@LUnloadCount));
    Assert.WillRaise(
      procedure begin Host.Mount('emptyname:x'); end,
      EOasisLoaderError);
    Assert.AreEqual<Integer>(1, LUnloadCount);

    Host.Mount(TFlipBadNamePendingPlugin.Create('flip-bad', @LRaiseName));
    Assert.AreEqual(fsPending, Host.PluginState('flip-bad'));
    LRaiseName := True;
    LPending := Host.PendingPlugins;
    Assert.AreEqual<Integer>(1, Integer(Length(LPending)));
    Assert.AreEqual('', LPending[0]);
    Assert.AreEqual(fsDisposed, Host.PluginState('other'));
    Assert.IsFalse(Host.Unload('other'));
    LRaiseName := False;
    Assert.IsTrue(Host.Unload('flip-bad'));
    Host.Shutdown;
  finally
    Host.Free;
  end;
end;

type
  TBadUnloadNoOpPlugin = class(TOasisPlugin)
  public
    constructor Create(const AName: string);
    procedure Apply(const Ctx: IContext); override;
  end;

  TBadUnloadPluginLoader = class(TInterfacedObject, IPluginLoader)
  strict private
    FErrorMsg: string;
  public
    constructor Create(const AErrorMsg: string);
    function  Kind: string;
    function  Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

  TUnloadOtherOnApplyPlugin = class(TOasisPlugin)
  strict private
    FHost: THost;
    FTargetName: string;
  public
    constructor Create(const AName: string; AHost: THost; const ATargetName: string);
    procedure Apply(const Ctx: IContext); override;
  end;

  TAppExceptionCapture = class
  public
    Count: Integer;
    ExcClass: TClass;
    ExcMsg: string;
    procedure Handle(Sender: TObject);
  end;

constructor TBadUnloadNoOpPlugin.Create(const AName: string);
begin
  inherited Create(AName);
end;

procedure TBadUnloadNoOpPlugin.Apply(const Ctx: IContext);
begin
end;

constructor TBadUnloadPluginLoader.Create(const AErrorMsg: string);
begin
  inherited Create;
  FErrorMsg := AErrorMsg;
end;

function TBadUnloadPluginLoader.Kind: string;
begin
  Result := 'badunload';
end;

function TBadUnloadPluginLoader.Load(const ASource: string): TPluginFactory;
var
  LName: string;
begin
  LName := ASource;
  Result := function: IPlugin
            begin
              Result := TBadUnloadNoOpPlugin.Create(LName);
            end;
end;

procedure TBadUnloadPluginLoader.Unload(const AFactory: TPluginFactory);
begin
  raise EOasisLoaderError.Create(FErrorMsg);
end;

constructor TUnloadOtherOnApplyPlugin.Create(const AName: string;
  AHost: THost; const ATargetName: string);
begin
  inherited Create(AName);
  FHost := AHost;
  FTargetName := ATargetName;
  AddInject(IGreeter);
end;

procedure TUnloadOtherOnApplyPlugin.Apply(const Ctx: IContext);
begin
  FHost.Unload(FTargetName);
end;

procedure TAppExceptionCapture.Handle(Sender: TObject);
begin
  Inc(Count);
  if ExceptObject <> nil then
  begin
    ExcClass := ExceptObject.ClassType;
    if ExceptObject is Exception then
      ExcMsg := Exception(ExceptObject).Message
    else
      ExcMsg := '';
  end;
end;

procedure THostTests.InProcLoader_Register_EmptyOrWhitespaceName_Raises;
var
  LInProc: TInProcPluginLoader;
  LLoader: IPluginLoader;
  LFactory: TPluginFactory;
begin
  LInProc := TInProcPluginLoader.Create;
  LLoader := LInProc;
  LFactory := function: IPlugin
              begin
                Result := TGreeterPlugin.Create;
              end;
  try
    Assert.WillRaise(
      procedure begin LInProc.Register('', TGreeterPlugin); end,
      EOasisLoaderError);
    Assert.WillRaise(
      procedure begin LInProc.Register('   ', TGreeterPlugin); end,
      EOasisLoaderError);
    Assert.WillRaise(
      procedure begin LInProc.Register(#$09' '#13#10, TGreeterPlugin); end,
      EOasisLoaderError);
    Assert.WillRaise(
      procedure begin LInProc.Register(#$00A0, TGreeterPlugin); end,
      EOasisLoaderError);
    Assert.WillRaise(
      procedure begin LInProc.Register(#$3000, TGreeterPlugin); end,
      EOasisLoaderError);
    Assert.WillRaise(
      procedure begin LInProc.Register('', LFactory); end,
      EOasisLoaderError);
    Assert.WillRaise(
      procedure begin LInProc.Register('   ', LFactory); end,
      EOasisLoaderError);
    Assert.WillRaise(
      procedure begin LInProc.Register(#$09' '#13#10, LFactory); end,
      EOasisLoaderError);
    Assert.WillRaise(
      procedure begin LInProc.Register(#$00A0, LFactory); end,
      EOasisLoaderError);
    Assert.WillRaise(
      procedure begin LInProc.Register(#$3000, LFactory); end,
      EOasisLoaderError);
  finally
    { Break Delphi shared $ActRec self-reference cycle before exiting. }
    LFactory := nil;
    LLoader := nil;
  end;
end;

procedure THostTests.PumpMainThread_Isolates_Host_Reconcile_Exception_And_Aggregates;
var
  LHost1, LHost2: THost;
  LTrace2: TList<string>;
  LCapture: TAppExceptionCapture;
  LOldHandler: procedure(Sender: TObject) of object;
  LThread: TThread;
  LBgErr: string;
begin
  LHost1 := nil;
  LHost2 := nil;
  LTrace2 := TList<string>.Create;
  LCapture := TAppExceptionCapture.Create;
  LOldHandler := ApplicationHandleException;
  try
    LHost1 := THost.Create;
    LHost2 := THost.Create;

    LHost1.Use(TBadUnloadPluginLoader.Create('unload-boom-1'));
    LHost1.Mount('badunload:target');
    LHost1.Mount(TUnloadOtherOnApplyPlugin.Create('trigger', LHost1, 'target'));
    LHost1.Start;

    LHost2.Mount(TConsumerPlugin.Create(LTrace2));
    LHost2.Start;

    Assert.AreEqual(fsActive, LHost1.PluginState('target'));
    Assert.AreEqual(fsPending, LHost1.PluginState('trigger'));
    Assert.AreEqual(fsPending, LHost2.PluginState('consumer'));

    ApplicationHandleException := LCapture.Handle;
    LBgErr := '';
    LThread := TThread.CreateAnonymousThread(
      procedure
      begin
        try
          LHost1.Root.Services.Register(IGreeter, TGreeterImpl.Create);
          LHost2.Root.Services.Register(IGreeter, TGreeterImpl.Create);
        except
          on E: Exception do
            LBgErr := E.ClassName + ': ' + E.Message;
        end;
      end);
    LThread.FreeOnTerminate := False;
    try
      LThread.Start;
    except
      LThread.Free;
      LThread := nil;
      raise;
    end;
    JoinAndFreeThread(LThread, 'PumpMainThread_Isolates_Host_Reconcile_Exception');
    Assert.AreEqual('', LBgErr);

    CheckSynchronize;

    Assert.AreEqual(fsDisposed, LHost1.PluginState('target'));
    Assert.AreEqual(fsActive, LHost1.PluginState('trigger'));
    Assert.AreEqual(fsActive, LHost2.PluginState('consumer'));
    Assert.AreEqual<Integer>(1, Integer(LTrace2.Count));
    Assert.AreEqual('Hello, Delphi', LTrace2[0]);

    Assert.AreEqual<Integer>(1, LCapture.Count);
    Assert.IsTrue(LCapture.ExcClass = EOasisError,
      'Expected EOasisError from PumpMainThread');
    Assert.IsTrue(LCapture.ExcMsg.StartsWith('Host reconcile errors: '),
      'Unexpected message: ' + LCapture.ExcMsg);
    Assert.IsTrue(LCapture.ExcMsg.Contains('unload-boom-1'),
      'Expected host1 error in message: ' + LCapture.ExcMsg);
  finally
    ApplicationHandleException := LOldHandler;
    if LHost2 <> nil then
    begin
      LHost2.Shutdown;
      LHost2.Free;
    end;
    if LHost1 <> nil then
    begin
      LHost1.Shutdown;
      LHost1.Free;
    end;
    LCapture.Free;
    LTrace2.Free;
  end;
end;

type
  TCascadeDepUnloadPlugin = class(TOasisPlugin)
  strict private
    FOnDispose: TProc;
  public
    constructor Create(const AName: string; const AOnDispose: TProc);
    procedure Apply(const Ctx: IContext); override;
  end;

constructor TCascadeDepUnloadPlugin.Create(const AName: string; const AOnDispose: TProc);
begin
  inherited Create(AName);
  AddInject(IGreeter);
  FOnDispose := AOnDispose;
end;

procedure TCascadeDepUnloadPlugin.Apply(const Ctx: IContext);
var
  LOnDispose: TProc;
begin
  LOnDispose := FOnDispose;
  FOnDispose := nil;
  Ctx.Effects.AddDisposable(TDisposableCallback.Create(LOnDispose));
end;

procedure THostTests.CascadeServiceRemoved_ReentrantUnload_DefersLoaderUnloadUntilCascadeReturns;
var
  Host: THost;
  LUseSecond: Boolean;
  LAlive, LUnloadCalls, LUnloadCallsInCleanup: Integer;
  LVictimUnloadResult: Boolean;
  LVictimStateInCleanup: TFiberState;
begin
  LUseSecond := False;
  LAlive := 0;
  LUnloadCalls := 0;
  LUnloadCallsInCleanup := -1;
  LVictimUnloadResult := False;
  LVictimStateInCleanup := fsActive;
  Host := THost.Create;
  try
    Host.Use(TGateProbeLoader.Create(Host, @LUseSecond, nil,
      @LAlive, @LUnloadCalls, nil, nil, nil));
    Host.Mount(TGreeterPlugin.Create);
    Host.Mount('gate:victim');
    Host.Mount(TCascadeDepUnloadPlugin.Create('dep',
      procedure
      begin
        LVictimUnloadResult := Host.Unload('victim');
        LUnloadCallsInCleanup := LUnloadCalls;
        LVictimStateInCleanup := Host.PluginState('victim');
      end));
    Host.Start;
    Assert.AreEqual(fsActive, Host.PluginState('greeter'));
    Assert.AreEqual(fsActive, Host.PluginState('victim'));
    Assert.AreEqual(fsActive, Host.PluginState('dep'));
    Assert.AreEqual<Integer>(0, LUnloadCalls);

    Assert.IsTrue(Host.Unload('greeter'));
    Assert.IsTrue(LVictimUnloadResult, 'expected nested Host.Unload(victim) to succeed');
    Assert.AreEqual<Integer>(0, LUnloadCallsInCleanup,
      'Loader.Unload must be deferred until CascadeServiceRemoved returns');
    Assert.AreEqual(fsDisposed, LVictimStateInCleanup);
    Assert.AreEqual<Integer>(1, LUnloadCalls,
      'deferred Loader.Unload must run once CascadeServiceRemoved returns');
    Assert.AreEqual(fsDisposed, Host.PluginState('victim'));
    Host.Shutdown;
  finally
    Host.Free;
  end;
end;

procedure THostTests.MountSource_SameNameFailure_PreservesHealthySiblingAndRollsBackFailedBinding;
var
  Host: THost;
  LUseSecond: Boolean;
  LAlive, LUnloadCalls, LFailedEvents: Integer;
  LFailedName: string;
begin
  LUseSecond := False;
  LAlive := 0;
  LUnloadCalls := 0;
  LFailedEvents := 0;
  LFailedName := '';
  Host := THost.Create;
  try
    Host.Root.Events.On(EV_HOST_PLUGIN_FAILED,
      procedure(const A: array of const)
      begin
        Inc(LFailedEvents);
        if Length(A) >= 1 then
          LFailedName := string(A[0].VUnicodeString);
      end);
    Host.Use(TGateProbeLoader.Create(Host, @LUseSecond, nil,
      @LAlive, @LUnloadCalls, nil, nil, nil));
    Host.Mount('gate:dup');
    Assert.AreEqual(fsActive, Host.PluginState('dup'));
    Assert.AreEqual<Integer>(0, LUnloadCalls);

    LUseSecond := True;
    Host.Mount('gate:dup');
    Assert.AreEqual(fsActive, Host.PluginState('dup'),
      'healthy same-name sibling A must stay fsActive when sibling B fails');
    Assert.AreEqual<Integer>(1, LUnloadCalls,
      'failed sibling B binding must roll back and call Loader.Unload');
    Assert.AreEqual<Integer>(0, LAlive);
    Assert.IsTrue(LFailedEvents >= 1, 'EV_HOST_PLUGIN_FAILED must fire for sibling B');
    Assert.AreEqual('dup', LFailedName);
    { FailedPlugins prunes names whose live state in FRoot is fsActive (sibling A). }
    Assert.AreEqual<Integer>(0, Integer(Length(Host.FailedPlugins)));

    Assert.IsTrue(Host.Unload('dup'));
    Assert.AreEqual(fsDisposed, Host.PluginState('dup'));
    Assert.AreEqual<Integer>(2, LUnloadCalls);
    Host.Shutdown;
  finally
    Host.Free;
  end;
end;

type
  TSiblingProbePlugin = class(TOasisPlugin)
  strict private
    FAliveCount: PInteger;
    FApplyCount: PInteger;
    FDisposeCount: PInteger;
    FMarker: PBoolean;
    FThrowOnNameCall: Integer;
    FNameCalls: Integer;
    FThrowApply: Boolean;
  public
    constructor Create(const AName: string;
      AAliveCount, AApplyCount, ADisposeCount: PInteger;
      AMarker: PBoolean; AThrowOnNameCall: Integer;
      AThrowApply, ADepGreeter: Boolean);
    destructor Destroy; override;
    function PluginName: string; override;
    procedure Apply(const Ctx: IContext); override;
  end;

  TSiblingProbeLoader = class(TInterfacedObject, IPluginLoader)
  strict private
    FUnloadCount: PInteger;
    FAliveCount: PInteger;
    FApplyCount: PInteger;
    FDisposeCount: PInteger;
    FMarker: PBoolean;
    FThrowOnNameCall: Integer;
    FThrowApply: Boolean;
    FDepGreeter: Boolean;
  public
    constructor Create(AUnloadCount: PInteger);
    procedure Configure(AAliveCount, AApplyCount, ADisposeCount: PInteger;
      AMarker: PBoolean; AThrowOnNameCall: Integer;
      AThrowApply, ADepGreeter: Boolean);
    function Kind: string;
    function Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

constructor TSiblingProbePlugin.Create(const AName: string;
  AAliveCount, AApplyCount, ADisposeCount: PInteger;
  AMarker: PBoolean; AThrowOnNameCall: Integer;
  AThrowApply, ADepGreeter: Boolean);
begin
  inherited Create(AName);
  FAliveCount := AAliveCount;
  FApplyCount := AApplyCount;
  FDisposeCount := ADisposeCount;
  FMarker := AMarker;
  FThrowOnNameCall := AThrowOnNameCall;
  FThrowApply := AThrowApply;
  if ADepGreeter then
    AddInject(IGreeter);
  if FAliveCount <> nil then
    Inc(FAliveCount^);
end;

destructor TSiblingProbePlugin.Destroy;
begin
  if FAliveCount <> nil then
    Dec(FAliveCount^);
  inherited Destroy;
end;

function TSiblingProbePlugin.PluginName: string;
begin
  Inc(FNameCalls);
  if (FThrowOnNameCall > 0) and (FNameCalls = FThrowOnNameCall) then
    raise Exception.Create('sibling-name-boom');
  Result := inherited PluginName;
end;

procedure TSiblingProbePlugin.Apply(const Ctx: IContext);
var
  LMarker: PBoolean;
  LDisposeCount: PInteger;
begin
  if FApplyCount <> nil then
    Inc(FApplyCount^);
  if FThrowApply then
    raise Exception.Create('sibling-apply-boom');
  LMarker := FMarker;
  LDisposeCount := FDisposeCount;
  if LMarker <> nil then
    LMarker^ := True;
  Ctx.Effects.AddDisposable(TDisposableCallback.Create(
    procedure
    begin
      if LMarker <> nil then
        LMarker^ := False;
      if LDisposeCount <> nil then
        Inc(LDisposeCount^);
    end));
end;

constructor TSiblingProbeLoader.Create(AUnloadCount: PInteger);
begin
  inherited Create;
  FUnloadCount := AUnloadCount;
end;

procedure TSiblingProbeLoader.Configure(
  AAliveCount, AApplyCount, ADisposeCount: PInteger;
  AMarker: PBoolean; AThrowOnNameCall: Integer;
  AThrowApply, ADepGreeter: Boolean);
begin
  FAliveCount := AAliveCount;
  FApplyCount := AApplyCount;
  FDisposeCount := ADisposeCount;
  FMarker := AMarker;
  FThrowOnNameCall := AThrowOnNameCall;
  FThrowApply := AThrowApply;
  FDepGreeter := ADepGreeter;
end;

function TSiblingProbeLoader.Kind: string;
begin
  Result := 'sib';
end;

function TSiblingProbeLoader.Load(const ASource: string): TPluginFactory;
var
  LName: string;
  LAliveCount, LApplyCount, LDisposeCount: PInteger;
  LMarker: PBoolean;
  LThrowOnNameCall: Integer;
  LThrowApply, LDepGreeter: Boolean;
begin
  LName := ASource;
  LAliveCount := FAliveCount;
  LApplyCount := FApplyCount;
  LDisposeCount := FDisposeCount;
  LMarker := FMarker;
  LThrowOnNameCall := FThrowOnNameCall;
  LThrowApply := FThrowApply;
  LDepGreeter := FDepGreeter;
  Result := function: IPlugin
            begin
              Result := TSiblingProbePlugin.Create(LName, LAliveCount,
                LApplyCount, LDisposeCount, LMarker, LThrowOnNameCall,
                LThrowApply, LDepGreeter);
            end;
end;

procedure TSiblingProbeLoader.Unload(const AFactory: TPluginFactory);
begin
  if FUnloadCount <> nil then
    Inc(FUnloadCount^);
end;

procedure THostTests.MountSource_SameNameFailure_S1_ActiveTailAndCascade_RollsBackFailedSibling;
var
  Host: THost;
  LLoader: TSiblingProbeLoader;
  LUnloadCalls, LFailedEvents: Integer;
  LAliveA, LApplyCountA, LDisposeCountA: Integer;
  LAliveB, LApplyCountB, LDisposeCountB: Integer;
  LMarkerA, LMarkerB: Boolean;
begin
  LUnloadCalls := 0;
  LFailedEvents := 0;
  LAliveA := 0;
  LApplyCountA := 0;
  LDisposeCountA := 0;
  LAliveB := 0;
  LApplyCountB := 0;
  LDisposeCountB := 0;
  LMarkerA := False;
  LMarkerB := False;
  Host := THost.Create;
  try
    Host.Root.Events.On(EV_HOST_PLUGIN_FAILED,
      procedure(const A: array of const)
      begin
        Inc(LFailedEvents);
      end);
    LLoader := TSiblingProbeLoader.Create(@LUnloadCalls);
    Host.Use(LLoader);
    Host.Mount(TGreeterPlugin.Create);

    LLoader.Configure(@LAliveA, @LApplyCountA, @LDisposeCountA, @LMarkerA,
      0, False, True);
    Host.Mount('sib:dup');
    Assert.AreEqual(fsActive, Host.PluginState('dup'));
    Assert.AreEqual<Integer>(1, LApplyCountA);
    Assert.AreEqual<Integer>(0, LDisposeCountA);
    Assert.IsTrue(LMarkerA);
    Assert.AreEqual<Integer>(1, LAliveA);

    { S1: sibling B Apply succeeds (appending active tail fiber), then 3rd PluginName throws. }
    LLoader.Configure(@LAliveB, @LApplyCountB, @LDisposeCountB, @LMarkerB,
      3, False, True);
    Host.Mount('sib:dup');
    Assert.AreEqual(fsActive, Host.PluginState('dup'),
      'healthy sibling A must stay fsActive after S1 failure');
    Assert.AreEqual<Integer>(1, LApplyCountA);
    Assert.AreEqual<Integer>(0, LDisposeCountA);
    Assert.AreEqual<Integer>(1, LApplyCountB);
    Assert.AreEqual<Integer>(1, LDisposeCountB);
    Assert.IsFalse(LMarkerB, 'failed sibling B tail fiber must be disposed');
    Assert.AreEqual<Integer>(0, LAliveB, 'failed sibling B must be released');
    Assert.AreEqual<Integer>(1, LUnloadCalls, 'failed sibling B binding must roll back');
    Assert.IsTrue(LFailedEvents >= 1, 'EV_HOST_PLUGIN_FAILED must fire for S1');

    { S9: subsequent dependency cascade must hit sibling A directly (no ghost fiber B). }
    Assert.IsTrue(Host.Unload('greeter'));
    Assert.AreEqual<Integer>(1, LDisposeCountA);
    Assert.AreEqual(fsPending, Host.PluginState('dup'));

    Host.Mount(TGreeterPlugin.Create);
    Assert.AreEqual(fsActive, Host.PluginState('dup'));
    Assert.AreEqual<Integer>(2, LApplyCountA,
      'sibling A must re-activate cleanly once without ghost double-mount');

    Assert.IsTrue(Host.Unload('dup'));
    Assert.AreEqual(fsDisposed, Host.PluginState('dup'));
    Assert.AreEqual<Integer>(2, LDisposeCountA);
    Assert.AreEqual<Integer>(2, LUnloadCalls);
    Assert.AreEqual<Integer>(0, LAliveA);
    Host.Shutdown;
  finally
    Host.Free;
  end;
end;

procedure THostTests.MountSource_SameNameFailure_S3_PreAppendRaise_And_S6_PreExistingFailed;
var
  Host: THost;
  LLoader: TSiblingProbeLoader;
  LUnloadCalls, LFailedEvents: Integer;
  LAliveA, LApplyCountA, LDisposeCountA: Integer;
  LAliveB, LApplyCountB, LDisposeCountB: Integer;
  LAliveX, LApplyCountX, LDisposeCountX: Integer;
  LMarkerA, LMarkerB, LMarkerX: Boolean;
begin
  { Part 1 (S3): sibling A is fsActive; sibling B throws on 2nd PluginName before append. }
  LUnloadCalls := 0;
  LFailedEvents := 0;
  LAliveA := 0;
  LApplyCountA := 0;
  LDisposeCountA := 0;
  LAliveB := 0;
  LApplyCountB := 0;
  LDisposeCountB := 0;
  LMarkerA := False;
  LMarkerB := False;
  Host := THost.Create;
  try
    Host.Root.Events.On(EV_HOST_PLUGIN_FAILED,
      procedure(const A: array of const)
      begin
        Inc(LFailedEvents);
      end);
    LLoader := TSiblingProbeLoader.Create(@LUnloadCalls);
    Host.Use(LLoader);

    LLoader.Configure(@LAliveA, @LApplyCountA, @LDisposeCountA, @LMarkerA,
      0, False, False);
    Host.Mount('sib:dup');
    Assert.AreEqual(fsActive, Host.PluginState('dup'));

    LLoader.Configure(@LAliveB, @LApplyCountB, @LDisposeCountB, @LMarkerB,
      2, False, False);
    Host.Mount('sib:dup');
    Assert.AreEqual(fsActive, Host.PluginState('dup'),
      'healthy sibling A must stay fsActive after S3 pre-append failure');
    Assert.AreEqual<Integer>(0, LDisposeCountA);
    Assert.AreEqual<Integer>(0, LApplyCountB);
    Assert.AreEqual<Integer>(0, LAliveB);
    Assert.AreEqual<Integer>(1, LUnloadCalls, 'S3 failed sibling B binding must roll back');
    Assert.IsTrue(LFailedEvents >= 1, 'EV_HOST_PLUGIN_FAILED must fire for S3');

    Assert.IsTrue(Host.Unload('dup'));
    Assert.AreEqual(fsDisposed, Host.PluginState('dup'));
    Assert.AreEqual<Integer>(1, LDisposeCountA);
    Assert.AreEqual<Integer>(2, LUnloadCalls);
    Assert.AreEqual<Integer>(0, LAliveA);
    Host.Shutdown;
  finally
    Host.Free;
  end;

  { Part 2 (S6): pre-existing fsFailed sibling X; sibling B throws in Apply and 3rd PluginName. }
  LUnloadCalls := 0;
  LAliveX := 0;
  LApplyCountX := 0;
  LDisposeCountX := 0;
  LAliveB := 0;
  LApplyCountB := 0;
  LDisposeCountB := 0;
  LMarkerX := False;
  LMarkerB := False;
  Host := THost.Create;
  try
    LLoader := TSiblingProbeLoader.Create(@LUnloadCalls);
    Host.Use(LLoader);

    LLoader.Configure(@LAliveX, @LApplyCountX, @LDisposeCountX, @LMarkerX,
      0, True, False);
    Host.Mount('sib:faildup');
    Assert.AreEqual(fsFailed, Host.PluginState('faildup'));
    Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));
    Assert.AreEqual<Integer>(0, LUnloadCalls);

    LLoader.Configure(@LAliveB, @LApplyCountB, @LDisposeCountB, @LMarkerB,
      3, True, False);
    Host.Mount('sib:faildup');
    Assert.AreEqual(fsFailed, Host.PluginState('faildup'));
    Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));
    Assert.AreEqual('faildup', Host.FailedPlugins[0]);
    Assert.AreEqual<Integer>(0, LAliveB);
    Assert.AreEqual<Integer>(1, LUnloadCalls,
      'S6 failed sibling B binding must roll back while preserving X until Unload');

    Assert.IsTrue(Host.Unload('faildup'));
    Assert.AreEqual(fsDisposed, Host.PluginState('faildup'));
    Assert.AreEqual<Integer>(0, Integer(Length(Host.FailedPlugins)));
    Assert.AreEqual<Integer>(2, LUnloadCalls);
    Host.Shutdown;
  finally
    Host.Free;
  end;
end;

initialization
  TDUnitX.RegisterTestFixture(THostTests);

end.
