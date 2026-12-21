unit Oasis.Host;

{ Oasis framework - the host. Owns the root context, a set of loaders, and the
  dependency-activation machinery (pending queue + rescan-on-register). Mount:
  'kind:name' routing; bare name uses the first loader. Fires lifecycle events.
  Dependency ordering is resolved at runtime: a plugin activates as soon as its
  THREAD MODEL: Host lifecycle and state-query methods (Use, Mount, TryMount,
  Unload, Reconcile, Start, Shutdown, PendingPlugins, FailedPlugins,
  PluginState) must be called on the thread that created the host. Background
  Services.Register and Unregister remain thread-safe without failing pending
  plugins: off-thread additions/removals defer pending-rescan and dependency-
  cascade to the owning thread, automatically queued via TThread.Queue when the
  host is started on MainThreadID and also drainable explicitly via Reconcile
  or Start. }

interface

uses
  System.SysUtils, System.Classes, System.SyncObjs, System.Generics.Collections,
  Oasis.Types, Oasis.Errors, Oasis.Context, Oasis.Plugin, Oasis.Loader,
  Oasis.Config;

const
  EV_HOST_STARTING      : TEventKey = 'host/starting';
  EV_HOST_STARTED       : TEventKey = 'host/started';
  EV_HOST_STOPPING      : TEventKey = 'host/stopping';
  EV_HOST_PLUGIN_FAILED : TEventKey = 'host/plugin_failed';

type
  THost = class
  strict private type
    TFailedEntry = record
      Name: string;
      InRoot: Boolean;
    end;
    TLoadedBinding = record
      PluginName: string;
      Loader: IPluginLoader;
      Factory: TPluginFactory;
    end;
  strict private
    FOwnerThreadID: TThreadID;
    FRoot: IContext;
    FLoaders: TList<IPluginLoader>;
    FPending: TList<IPlugin>;
    FPendingLock: TCriticalSection;
    FDeferredRescan: Boolean;
    FDeferredRemoved: TList<TGUID>;
    FFailed: TList<TFailedEntry>;
    FMounted: TList<IPlugin>;
    FLoaded: TList<TLoadedBinding>;
    FStarted: Boolean;
    FShuttingDown: Boolean;
    procedure CheckOwnerThread;
    procedure ShutdownInternal(ACheckThread: Boolean);
    function  DetachPlugin(const APluginName: string;
      out ABindings: TArray<TLoadedBinding>): Boolean;
    function  IsPendingLocked(const AName: string): Boolean;
    procedure RecordFailure(const APluginName, AMessage: string; AInRoot: Boolean);
    function  DepsSatisfied(APlugin: IPlugin): Boolean;
    procedure DoActivate(APlugin: IPlugin);
    procedure RescanPending;
    procedure CascadeServiceRemoved(const AGUID: TGUID);
    procedure OnServiceAdded(const AGUID: TGUID);
    procedure OnServiceRemoved(const AGUID: TGUID);
    function  ResolvePluginBinding(const ASource: string;
      out ALoader: IPluginLoader; out AFactory: TPluginFactory): IPlugin;
    function  TryResolveAndReadPlugin(const ASource: string;
      out ALoader: IPluginLoader; out AFactory: TPluginFactory;
      out APlugin: IPlugin; out APluginName: string;
      out AErrMsg: string): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    function  Root: IContext;
    procedure Use(ALoader: IPluginLoader);
    procedure Mount(APlugin: IPlugin); overload;
    { Config-aware mount: returns False (and skips mounting) when an IOasisConfig
      service is registered and marks this plugin "disabled". }
    function  TryMount(APlugin: IPlugin): Boolean; overload;
    procedure Mount(const ASource: string); overload;
    { Unmount a plugin (pending, active, or failed) and unload any loader
      package binding created via Mount(ASource) after its fiber drops refs. }
    function  Unload(const APluginName: string): Boolean;
    { Drain deferred off-thread service additions/removals and rescan pending
      plugins on the owning thread. Invoked automatically via TThread.Queue
      after Start on MainThreadID (when the app pumps CheckSynchronize), or
      explicitly by callers / non-main-thread hosts. }
    procedure Reconcile;
    procedure Start;
    procedure Shutdown;
    function  PendingPlugins: TArray<string>;
    function  FailedPlugins: TArray<string>;
    { Fiber state machine (Cordis) across BOTH layers: a plugin waiting for its
      dependencies is fsPending (Host-level queue); everything else comes from
      the root context (fsLoading/fsActive/fsUnloading/fsFailed; fsDisposed for
      unknown or removed names). }
    function  PluginState(const APluginName: string): TFiberState;
  end;

implementation

type
  { Unit-level main-thread dispatcher for off-thread ServiceAdded/Removed events.
    Uses a TThreadMethod (not an anonymous procedure) so TThread.RemoveQueuedEvents
    can cleanly discard un-pumped items when a Host shuts down or the unit
    finalizes, avoiding PSyncProc leaks under ReportMemoryLeaksOnShutdown. }
  THostReconcileDispatcher = class
  strict private
    FLock: TCriticalSection;
    FLiveHosts: TList<THost>;
    FPendingHosts: TList<THost>;
    FQueued: Boolean;
    function IsLive(AHost: THost): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    procedure RegisterHost(AHost: THost);
    procedure UnregisterHost(AHost: THost);
    procedure ClearPending(AHost: THost);
    procedure Schedule(AHost: THost);
    procedure PumpMainThread;
  end;

var
  GHostReconcileDispatcher: THostReconcileDispatcher;

{ THostReconcileDispatcher }

constructor THostReconcileDispatcher.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FLiveHosts := TList<THost>.Create;
  FPendingHosts := TList<THost>.Create;
end;

destructor THostReconcileDispatcher.Destroy;
begin
  FLock.Enter;
  try
    FPendingHosts.Clear;
    FLiveHosts.Clear;
    if FQueued then
    begin
      FQueued := False;
      TThread.RemoveQueuedEvents(PumpMainThread);
    end;
  finally
    FLock.Leave;
  end;
  FPendingHosts.Free;
  FLiveHosts.Free;
  FLock.Free;
  inherited Destroy;
end;

function THostReconcileDispatcher.IsLive(AHost: THost): Boolean;
begin
  FLock.Enter;
  try
    Result := FLiveHosts.Contains(AHost);
  finally
    FLock.Leave;
  end;
end;

procedure THostReconcileDispatcher.RegisterHost(AHost: THost);
begin
  FLock.Enter;
  try
    if not FLiveHosts.Contains(AHost) then
      FLiveHosts.Add(AHost);
  finally
    FLock.Leave;
  end;
end;

procedure THostReconcileDispatcher.UnregisterHost(AHost: THost);
begin
  FLock.Enter;
  try
    FLiveHosts.Remove(AHost);
    FPendingHosts.Remove(AHost);
    if (FPendingHosts.Count = 0) and FQueued then
    begin
      FQueued := False;
      TThread.RemoveQueuedEvents(PumpMainThread);
    end;
  finally
    FLock.Leave;
  end;
end;

procedure THostReconcileDispatcher.ClearPending(AHost: THost);
begin
  FLock.Enter;
  try
    FPendingHosts.Remove(AHost);
    if (FPendingHosts.Count = 0) and FQueued then
    begin
      FQueued := False;
      TThread.RemoveQueuedEvents(PumpMainThread);
    end;
  finally
    FLock.Leave;
  end;
end;

procedure THostReconcileDispatcher.Schedule(AHost: THost);
begin
  FLock.Enter;
  try
    if not FLiveHosts.Contains(AHost) then
      Exit;
    if not FPendingHosts.Contains(AHost) then
      FPendingHosts.Add(AHost);
    if not FQueued then
    begin
      FQueued := True;
      TThread.Queue(nil, PumpMainThread);
    end;
  finally
    FLock.Leave;
  end;
end;

procedure THostReconcileDispatcher.PumpMainThread;
var
  LSnap: TArray<THost>;
  LHost: THost;
begin
  FLock.Enter;
  try
    LSnap := FPendingHosts.ToArray;
    FPendingHosts.Clear;
    FQueued := False;
  finally
    FLock.Leave;
  end;
  { Caller contract (NEW-5): callers must invoke THost.Shutdown on the owning
    thread before Destroy so UnregisterHost removes the host before any queued
    PumpMainThread callback can observe a half-destroyed instance. }
  for LHost in LSnap do
    if IsLive(LHost) then
      LHost.Reconcile;
end;

{ THost }

constructor THost.Create;
begin
  inherited Create;
  FOwnerThreadID := TThread.CurrentThread.ThreadID;
  FRoot := TContext.Create('host');
  FLoaders := TList<IPluginLoader>.Create;
  FPending := TList<IPlugin>.Create;
  FPendingLock := TCriticalSection.Create;
  FDeferredRemoved := TList<TGUID>.Create;
  FFailed := TList<TFailedEntry>.Create;
  FMounted := TList<IPlugin>.Create;
  FLoaded := TList<TLoadedBinding>.Create;
  if GHostReconcileDispatcher <> nil then
    GHostReconcileDispatcher.RegisterHost(Self);
  FRoot.Services.SetOnServiceAdded(OnServiceAdded);
  FRoot.Services.SetOnServiceRemoved(OnServiceRemoved);
  { TContext.Plugin isolates Apply failures (swallows + rolls back); this hook
    is how the failure becomes visible: FailedPlugins + EV_HOST_PLUGIN_FAILED. }
  FRoot.SetOnPluginFailed(
    procedure(const APluginName, AMessage: string)
    begin
      RecordFailure(APluginName, AMessage, True);
    end);
end;

{ Caller contract (NEW-5): invoke THost.Shutdown on the owning thread before
  Destroy; ShutdownInternal(False) here is a fallback safety net only (skipping
  CheckOwnerThread and swallowing teardown exceptions) and cannot replace an
  explicit Shutdown when background threads or queued reconciles are active. }
destructor THost.Destroy;
begin
  try
    ShutdownInternal(False);
  except
    on Exception do ;
  end;
  FLoaded.Free;
  FMounted.Free;
  FFailed.Free;
  FDeferredRemoved.Free;
  FPending.Free;
  FPendingLock.Free;
  FLoaders.Free;
  inherited Destroy;
end;

procedure THost.CheckOwnerThread;
begin
  if TThread.CurrentThread.ThreadID <> FOwnerThreadID then
    raise EOasisError.Create('Host lifecycle operations must run on the owning thread');
end;

function THost.IsPendingLocked(const AName: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to FPending.Count - 1 do
    if SameText(FPending[I].PluginName, AName) then
      Exit(True);
  Result := False;
end;

procedure THost.RecordFailure(const APluginName, AMessage: string; AInRoot: Boolean);
var
  I: Integer;
  LFound: Boolean;
  LEntry: TFailedEntry;
begin
  FPendingLock.Enter;
  try
    LFound := False;
    for I := 0 to FFailed.Count - 1 do
      if SameText(FFailed[I].Name, APluginName) then
      begin
        LEntry := FFailed[I];
        LEntry.InRoot := LEntry.InRoot or AInRoot;
        FFailed[I] := LEntry;
        LFound := True;
        Break;
      end;
    if not LFound then
    begin
      LEntry.Name := APluginName;
      LEntry.InRoot := AInRoot;
      FFailed.Add(LEntry);
    end;
  finally
    FPendingLock.Leave;
  end;
  try
    FRoot.Events.Emit(EV_HOST_PLUGIN_FAILED, [APluginName, AMessage]);
  except
    on Exception do ;   { listener failure must not abort failure recording }
  end;
end;

function THost.Root: IContext;
begin
  Result := FRoot;
end;

procedure THost.Use(ALoader: IPluginLoader);
begin
  CheckOwnerThread;
  if ALoader = nil then
    raise EOasisLoaderError.Create('Plugin loader cannot be nil');
  FLoaders.Add(ALoader);
end;

function THost.ResolvePluginBinding(const ASource: string;
  out ALoader: IPluginLoader; out AFactory: TPluginFactory): IPlugin;
var
  LKind, LName, LErrMsg: string;
  LPos: Integer;
  LLoader, LMatched: IPluginLoader;
  LFailed: Boolean;
begin
  LPos := Pos(':', ASource);
  if (LPos = 2) and CharInSet(ASource[1], ['A'..'Z', 'a'..'z']) and
     (Length(ASource) >= 3) and CharInSet(ASource[3], ['\', '/']) then
    LPos := 0;
  if LPos > 0 then
  begin
    LKind := Copy(ASource, 1, LPos - 1);
    LName := Copy(ASource, LPos + 1, MaxInt);
  end
  else
  begin
    LKind := '';
    LName := ASource;
  end;

  LMatched := nil;
  for LLoader in FLoaders do
    if (LKind = '') or SameText(LLoader.Kind, LKind) then
    begin
      LMatched := LLoader;
      Break;
    end;
  if LMatched = nil then
    raise EOasisLoaderError.CreateFmt('No loader for kind "%s"', [LKind]);
  ALoader := LMatched;
  AFactory := LMatched.Load(LName);
  if not Assigned(AFactory) then
    raise EOasisLoaderError.CreateFmt('Loader "%s" returned nil factory for "%s"',
      [LMatched.Kind, ASource]);
  Result := nil;
  LFailed := False;
  LErrMsg := '';
  try
    Result := AFactory();
    if Result = nil then
    begin
      LFailed := True;
      LErrMsg := Format('Loader "%s" factory returned nil for "%s"',
        [LMatched.Kind, ASource]);
    end;
  except
    on E: Exception do
    begin
      LFailed := True;
      if E.ClassType = EOasisLoaderError then
        LErrMsg := E.Message
      else
        LErrMsg := Format('Loader "%s" failed for "%s" (%s: %s)',
          [LMatched.Kind, ASource, E.ClassName, E.Message]);
    end;
  end;
  if LFailed then
  begin
    ALoader := nil;
    try
      LMatched.Unload(AFactory);
    except
      on Exception do ;
    end;
    AFactory := nil;
    raise EOasisLoaderError.Create(LErrMsg);
  end;
end;

function THost.DepsSatisfied(APlugin: IPlugin): Boolean;
var
  LGUID: TGUID;
begin
  { Has = pure existence check: dependency probing must NEVER trigger a lazy
    factory build (spec 4.2/F1). For instance entries identical to before. }
  for LGUID in APlugin.Inject do
    if not FRoot.Services.Has(LGUID) then
      Exit(False);
  Result := True;
end;

procedure THost.DoActivate(APlugin: IPlugin);
begin
  FRoot.Plugin(APlugin);
  if (FRoot.PluginState(APlugin.PluginName) <> fsDisposed) and
     not FMounted.Contains(APlugin) then
    FMounted.Add(APlugin);
end;

procedure THost.RescanPending;
var
  LSnap: TList<IPlugin>;
  I: Integer;
  LPlugin: IPlugin;
  LReady: Boolean;
begin
  { Snapshot under lock, then process OUTSIDE the lock: DoActivate may register
    services, which re-enters RescanPending via OnServiceAdded. Also avoid
    holding FPendingLock across DoActivate. }
  LSnap := TList<IPlugin>.Create;
  try
    FPendingLock.Enter;
    try
      for I := 0 to FPending.Count - 1 do
        LSnap.Add(FPending[I]);
      FPending.Clear;
    finally
      FPendingLock.Leave;
    end;

    for I := 0 to LSnap.Count - 1 do
    begin
      LPlugin := LSnap[I];
      try
        LReady := DepsSatisfied(LPlugin);
      except
        on E: Exception do
        begin
          RecordFailure(LPlugin.PluginName, E.Message, False);
          Continue;
        end;
      end;
      if LReady then
      begin
        try
          DoActivate(LPlugin);
        except
          on E: Exception do
            RecordFailure(LPlugin.PluginName, E.Message, False);
        end;
      end
      else
      begin
        FPendingLock.Enter;
        try
          FPending.Add(LPlugin);
        finally
          FPendingLock.Leave;
        end;
      end;
    end;
  finally
    LSnap.Free;
  end;
end;

procedure THost.OnServiceAdded(const AGUID: TGUID);
var
  LQueue: Boolean;
begin
  if TThread.CurrentThread.ThreadID = FOwnerThreadID then
  begin
    if not FShuttingDown then
      RescanPending;
    Exit;
  end;
  FPendingLock.Enter;
  try
    if FShuttingDown then
      Exit;
    FDeferredRescan := True;
    LQueue := FStarted and (FOwnerThreadID = MainThreadID);
  finally
    FPendingLock.Leave;
  end;
  if LQueue and (GHostReconcileDispatcher <> nil) then
    GHostReconcileDispatcher.Schedule(Self);
end;

procedure THost.CascadeServiceRemoved(const AGUID: TGUID);
var
  LSnap: TList<IPlugin>;
  I: Integer;
  LPlugin: IPlugin;
  LGUID: TGUID;
  LDeps: TArray<TGUID>;
  LState: TFiberState;
begin
  if FShuttingDown then
    Exit;
  { Snapshot then act outside any list mutation: Unload disposes the dependent's
    fiber, which unregisters ITS services, re-entering this handler (deeper
    cascade levels). Single-threaded by contract. }
  LSnap := TList<IPlugin>.Create;
  try
    for I := 0 to FMounted.Count - 1 do
      LSnap.Add(FMounted[I]);
    for I := 0 to LSnap.Count - 1 do
    begin
      LPlugin := LSnap[I];
      LState := FRoot.PluginState(LPlugin.PluginName);
      if LState = fsDisposed then
      begin
        FMounted.Remove(LPlugin);
        Continue;
      end;
      if LState <> fsActive then
        Continue;   { never requeue fsFailed or fsUnloading plugins }
      LDeps := nil;
      try
        LDeps := LPlugin.Inject;
      except
        on E: Exception do
        begin
          RecordFailure(LPlugin.PluginName, E.Message, False);
          Continue;
        end;
      end;
      for LGUID in LDeps do
        if IsEqualGUID(LGUID, AGUID) then
        begin
          { Provider vanished: deactivate the dependent (fiber unload -> its own
            services unregister -> deeper cascade) and requeue it; it re-activates
            when the dependency is registered again. }
          if FRoot.Unload(LPlugin.PluginName) then
          begin
            FMounted.Remove(LPlugin);
            FPendingLock.Enter;
            try
              FPending.Add(LPlugin);
            finally
              FPendingLock.Leave;
            end;
          end;
          Break;   { next dependent }
        end;
    end;
  finally
    LSnap.Free;
  end;
end;

procedure THost.OnServiceRemoved(const AGUID: TGUID);
var
  I: Integer;
  LSeen, LQueue: Boolean;
begin
  if TThread.CurrentThread.ThreadID = FOwnerThreadID then
  begin
    if not FShuttingDown then
      CascadeServiceRemoved(AGUID);
    Exit;
  end;
  FPendingLock.Enter;
  try
    if FShuttingDown then
      Exit;
    LSeen := False;
    for I := 0 to FDeferredRemoved.Count - 1 do
      if IsEqualGUID(FDeferredRemoved[I], AGUID) then
      begin
        LSeen := True;
        Break;
      end;
    if not LSeen then
      FDeferredRemoved.Add(AGUID);
    LQueue := FStarted and (FOwnerThreadID = MainThreadID);
  finally
    FPendingLock.Leave;
  end;
  if LQueue and (GHostReconcileDispatcher <> nil) then
    GHostReconcileDispatcher.Schedule(Self);
end;

function THost.TryMount(APlugin: IPlugin): Boolean;
var
  LUnk: IInterface;
  LConfig: IOasisConfig;
begin
  CheckOwnerThread;
  if FShuttingDown then
    raise EOasisError.Create('Host has been shut down');
  if APlugin = nil then
    raise EOasisError.Create('Plugin cannot be nil');
  Result := False;
  if FRoot.Services.Resolve(IOasisConfig, LUnk) and
     Supports(LUnk, IOasisConfig, LConfig) and
     LConfig.Disabled(APlugin.PluginName) then
    Exit;   { configured off }
  Mount(APlugin);
  Result := True;
end;

procedure THost.Mount(APlugin: IPlugin);
begin
  CheckOwnerThread;
  if FShuttingDown then
    raise EOasisError.Create('Host has been shut down');
  if APlugin = nil then
    raise EOasisError.Create('Plugin cannot be nil');
  if DepsSatisfied(APlugin) then
  begin
    try
      DoActivate(APlugin);
    except
      on E: Exception do
        RecordFailure(APlugin.PluginName, E.Message, False);
    end;
  end
  else
  begin
    FPendingLock.Enter;
    try
      FPending.Add(APlugin);
    finally
      FPendingLock.Leave;
    end;
  end;
end;

function THost.TryResolveAndReadPlugin(const ASource: string;
  out ALoader: IPluginLoader; out AFactory: TPluginFactory;
  out APlugin: IPlugin; out APluginName: string;
  out AErrMsg: string): Boolean;
begin
  ALoader := nil;
  AFactory := nil;
  APlugin := nil;
  APluginName := '';
  AErrMsg := '';
  APlugin := ResolvePluginBinding(ASource, ALoader, AFactory);
  try
    APluginName := APlugin.PluginName;
    if APluginName <> '' then
      UniqueString(APluginName);
    Result := True;
  except
    on E: Exception do
    begin
      APlugin := nil;
      if E.ClassType = EOasisLoaderError then
        AErrMsg := E.Message
      else
        AErrMsg := Format('Plugin "%s" metadata failed (%s: %s)',
          [ASource, E.ClassName, E.Message]);
      if AErrMsg <> '' then
        UniqueString(AErrMsg);
      Result := False;
    end;
  end;
end;

procedure THost.Mount(const ASource: string);
var
  LPlugin: IPlugin;
  LLoader: IPluginLoader;
  LFactory: TPluginFactory;
  LBinding: TLoadedBinding;
  LErrMsg: string;
begin
  CheckOwnerThread;
  if FShuttingDown then
    raise EOasisError.Create('Host has been shut down');
  LBinding := Default(TLoadedBinding);
  if not TryResolveAndReadPlugin(ASource, LLoader, LFactory, LPlugin,
    LBinding.PluginName, LErrMsg) then
  begin
    if LLoader <> nil then
    try
      LLoader.Unload(LFactory);
    except
      on Exception do ;
    end;
    raise EOasisLoaderError.Create(LErrMsg);
  end;
  LBinding.Loader := LLoader;
  LBinding.Factory := LFactory;
  FLoaded.Add(LBinding);
  Mount(LPlugin);
end;

function THost.DetachPlugin(const APluginName: string;
  out ABindings: TArray<TLoadedBinding>): Boolean;
const
  CMaxUnloadPasses = 1024;
var
  I, LCount, LPasses: Integer;
begin
  Result := False;
  SetLength(ABindings, 0);

  FPendingLock.Enter;
  try
    for I := FPending.Count - 1 downto 0 do
      if SameText(FPending[I].PluginName, APluginName) then
      begin
        FPending.Delete(I);
        Result := True;
      end;
    for I := FFailed.Count - 1 downto 0 do
      if SameText(FFailed[I].Name, APluginName) then
      begin
        FFailed.Delete(I);
        Result := True;
      end;
  finally
    FPendingLock.Leave;
  end;

  LPasses := 0;
  while LPasses < CMaxUnloadPasses do
  begin
    if not FRoot.Unload(APluginName) then
      Break;
    Result := True;
    Inc(LPasses);
  end;
  if FRoot.PluginState(APluginName) <> fsDisposed then
  begin
    if LPasses >= CMaxUnloadPasses then
      raise EOasisError.CreateFmt(
        'Plugin "%s" exceeded max unload passes (%d) without reaching fsDisposed',
        [APluginName, CMaxUnloadPasses]);
    Exit;
  end;

  for I := FMounted.Count - 1 downto 0 do
    if SameText(FMounted[I].PluginName, APluginName) then
    begin
      FMounted.Delete(I);
      Result := True;
    end;

  LCount := 0;
  for I := FLoaded.Count - 1 downto 0 do
    if SameText(FLoaded[I].PluginName, APluginName) then
    begin
      SetLength(ABindings, LCount + 1);
      ABindings[LCount] := FLoaded[I];
      Inc(LCount);
      FLoaded.Delete(I);
      Result := True;
    end;
end;

function THost.Unload(const APluginName: string): Boolean;
var
  I: Integer;
  LBinding: TLoadedBinding;
  LBindingsToUnload: TArray<TLoadedBinding>;
  LErrors: TOasisErrorBag;
begin
  CheckOwnerThread;
  { Run all IPlugin/fiber/list removals in DetachPlugin so compiler-generated
    hidden IPlugin interface temporaries (from FPending[I]/FMounted[I])
    finalize before Loader.Unload unmaps any BPL. }
  Result := DetachPlugin(APluginName, LBindingsToUnload);
  LErrors := Default(TOasisErrorBag);
  for I := 0 to High(LBindingsToUnload) do
  begin
    LBinding := LBindingsToUnload[I];
    LBindingsToUnload[I].Factory := nil;
    if LBinding.Loader <> nil then
    try
      LBinding.Loader.Unload(LBinding.Factory);
    except
      on E: Exception do
        LErrors.Add(E);
    end;
  end;
  if LErrors.HasErrors then
    raise EOasisLoaderError.Create(string.Join('; ', LErrors.ToArray));
end;

procedure THost.Reconcile;
var
  LRemoved: TArray<TGUID>;
  LNeedRescan: Boolean;
  LGUID: TGUID;
begin
  CheckOwnerThread;
  if FShuttingDown then
    Exit;
  if GHostReconcileDispatcher <> nil then
    GHostReconcileDispatcher.ClearPending(Self);
  FPendingLock.Enter;
  try
    if FShuttingDown then
      Exit;
    LRemoved := FDeferredRemoved.ToArray;
    FDeferredRemoved.Clear;
    LNeedRescan := FDeferredRescan or (FPending.Count > 0);
    FDeferredRescan := False;
  finally
    FPendingLock.Leave;
  end;
  for LGUID in LRemoved do
  begin
    if FShuttingDown then
      Exit;
    CascadeServiceRemoved(LGUID);
  end;
  if (not FShuttingDown) and (LNeedRescan or (Length(LRemoved) > 0)) then
    RescanPending;
end;

procedure THost.Start;
var
  LNeedReconcile: Boolean;
begin
  CheckOwnerThread;
  if FShuttingDown then
    raise EOasisError.Create('Host has been shut down');
  if FStarted then
    Exit;
  FRoot.Events.Emit(EV_HOST_STARTING, []);
  Reconcile;
  FPendingLock.Enter;
  try
    FStarted := True;
    LNeedReconcile := FDeferredRescan or (FDeferredRemoved.Count > 0);
  finally
    FPendingLock.Leave;
  end;
  if LNeedReconcile then
    Reconcile;
  { Caller contract (NEW-4): FStarted := True is committed before
    EV_HOST_STARTED is emitted; an exception raised by an EV_HOST_STARTED
    listener propagates to the caller without rolling back the started state. }
  FRoot.Events.Emit(EV_HOST_STARTED, []);
end;

procedure THost.Shutdown;
begin
  ShutdownInternal(True);
end;

procedure THost.ShutdownInternal(ACheckThread: Boolean);
begin
  if FShuttingDown then
    Exit;
  if ACheckThread then
    CheckOwnerThread;
  if FStarted then
  begin
    if ACheckThread then
      FRoot.Events.Emit(EV_HOST_STOPPING, [])
    else
      try
        FRoot.Events.Emit(EV_HOST_STOPPING, []);
      except
        on Exception do ;
      end;
  end;
  FPendingLock.Enter;
  try
    FStarted := False;
    FShuttingDown := True;
    FDeferredRescan := False;
    FDeferredRemoved.Clear;
  finally
    FPendingLock.Leave;
  end;
  if GHostReconcileDispatcher <> nil then
    GHostReconcileDispatcher.UnregisterHost(Self);
  { Detach host callbacks BEFORE disposing FRoot so external holders of FRoot
    cannot fire dangling callbacks after THost is destroyed. }
  if FRoot <> nil then
  begin
    FRoot.Services.SetOnServiceAdded(nil);
    FRoot.Services.SetOnServiceRemoved(nil);
    if ACheckThread then
      FRoot.SetOnPluginFailed(nil);
  end;
  { EV_HOST_STOPPED is not emitted: the root context (and its bus) is torn down
    by Dispose. Subscribers use STOPPING. }
  if FRoot <> nil then
  try
    if (not ACheckThread) and ((FRoot as TObject) is TContext) then
      TContext(FRoot as TObject).DisposeUnchecked
    else if FRoot.IsActive then
      FRoot.Dispose;
  except
    on EOasisDisposeError do ;
  end;
  FPendingLock.Enter;
  try
    FPending.Clear;
  finally
    FPendingLock.Leave;
  end;
  FMounted.Clear;
  FLoaded.Clear;
end;

function THost.PendingPlugins: TArray<string>;
var
  I: Integer;
begin
  CheckOwnerThread;
  FPendingLock.Enter;
  try
    SetLength(Result, FPending.Count);
    for I := 0 to FPending.Count - 1 do
      Result[I] := FPending[I].PluginName;
  finally
    FPendingLock.Leave;
  end;
end;

function THost.PluginState(const APluginName: string): TFiberState;
var
  LPending: TArray<string>;
  I: Integer;
begin
  CheckOwnerThread;
  LPending := PendingPlugins;
  for I := 0 to Length(LPending) - 1 do
    if SameText(LPending[I], APluginName) then
      Exit(fsPending);
  Result := FRoot.PluginState(APluginName);
end;

function THost.FailedPlugins: TArray<string>;
var
  I, LCount: Integer;
  LEntry: TFailedEntry;
  LState: TFiberState;
  LRemove: Boolean;
begin
  CheckOwnerThread;
  FPendingLock.Enter;
  try
    for I := FFailed.Count - 1 downto 0 do
    begin
      LEntry := FFailed[I];
      LRemove := False;
      if LEntry.InRoot then
        LRemove := FRoot.PluginState(LEntry.Name) <> fsFailed
      else
      begin
        LState := FRoot.PluginState(LEntry.Name);
        if (LState in [fsActive, fsLoading]) or IsPendingLocked(LEntry.Name) then
          LRemove := True;
      end;
      if LRemove then
        FFailed.Delete(I);
    end;
    LCount := FFailed.Count;
    SetLength(Result, LCount);
    for I := 0 to LCount - 1 do
      Result[I] := FFailed[I].Name;
  finally
    FPendingLock.Leave;
  end;
end;

initialization
  GHostReconcileDispatcher := THostReconcileDispatcher.Create;

finalization
  FreeAndNil(GHostReconcileDispatcher);

end.
