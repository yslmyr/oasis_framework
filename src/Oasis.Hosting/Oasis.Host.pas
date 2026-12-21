unit Oasis.Host;

{ Oasis framework - the host. Owns the root context, a set of loaders, and the
  dependency-activation machinery (pending queue + rescan-on-register). Mount:
  'kind:name' routing; bare name uses the first loader. Fires lifecycle events.
  Dependency ordering is resolved at runtime: a plugin activates as soon as its
  declared dependencies are registered.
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
  /// <summary>
  /// Coordinates the root context, plugin loaders, pending dependency queue,
  /// and lifecycle events. Lifecycle and query methods must run on the owning thread.
  /// </summary>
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
    FActivateDepth: Integer;
    FDeferredUnloads: TList<TLoadedBinding>;
    FStarting: Boolean;
    procedure CheckOwnerThread;
    procedure ShutdownInternal(ACheckThread: Boolean);
    procedure FlushDeferredUnloads;
    function  DetachPlugin(const APluginName: string;
      out ABindings: TArray<TLoadedBinding>): Boolean;
    function  IsPendingLocked(const AName: string): Boolean;
    procedure RecordFailure(const APluginName, AMessage: string; AInRoot: Boolean);
    function  DepsSatisfied(const APlugin: IPlugin): Boolean;
    procedure DoActivate(const APlugin: IPlugin; out AAppendedToRoot: Boolean);
    function  MountPluginInternal(const APlugin: IPlugin; out AAppendedToRoot: Boolean;
      const AKnownName: string = ''): Boolean;
    procedure MountSourceInner(const ASource: string;
      out ARollback: TLoadedBinding; out ANeedRollback: Boolean);
    procedure RescanPendingInner;
    procedure RescanPending;
    procedure CascadeServiceRemovedInner(const AGUID: TGUID);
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
    /// <summary>Creates a host bound to the calling thread.</summary>
    constructor Create;
    /// <summary>Fallback cleanup; callers must invoke Shutdown explicitly on the owning thread before Destroy.</summary>
    destructor Destroy; override;
    /// <summary>Returns the host root IContext.</summary>
    function  Root: IContext;
    /// <summary>Registers a plugin loader for Mount(ASource) routing.</summary>
    procedure Use(ALoader: IPluginLoader);
    /// <summary>Mounts APlugin immediately if dependencies exist, or queues it as fsPending.</summary>
    procedure Mount(APlugin: IPlugin); overload;
    /// <summary>
    /// Config-aware mount: returns False (and skips mounting) when an IOasisConfig
    /// service is registered and marks this plugin "disabled".
    /// </summary>
    function  TryMount(APlugin: IPlugin): Boolean;
    /// <summary>Resolves and mounts a plugin via registered loaders using 'kind:name' or bare source routing.</summary>
    procedure Mount(const ASource: string); overload;
    /// <summary>
    /// Unmounts a plugin (pending, active, or failed) and unloads any loader
    /// package binding created via Mount(ASource) after its fiber drops refs
    /// (deferred until the outermost Mount/RescanPending/CascadeServiceRemoved returns when called inside Apply or service-removal cascade).
    /// </summary>
    function  Unload(const APluginName: string): Boolean;
    /// <summary>
    /// Drains deferred off-thread service additions/removals and rescans pending
    /// plugins on the owning thread. Invoked automatically via TThread.Queue
    /// after Start on MainThreadID (when the app pumps CheckSynchronize), or
    /// explicitly by callers / non-main-thread hosts.
    /// </summary>
    procedure Reconcile;
    /// <summary>Emits EV_HOST_STARTING, reconciles pending work, marks started, and emits EV_HOST_STARTED.</summary>
    procedure Start;
    /// <summary>
    /// Shuts down the host on the owning thread: emits EV_HOST_STOPPING (when
    /// started), detaches host callbacks, disposes the root context, and clears
    /// FPending/FMounted/FLoaded. Clearing FLoaded deliberately does NOT call
    /// Loader.Unload - loaded BPL packages remain permanently resident for the
    /// process lifetime (call Host.Unload explicitly before Shutdown if package
    /// unloading is required).
    /// </summary>
    procedure Shutdown;
    /// <summary>Returns names of plugins currently waiting in the host pending queue.</summary>
    function  PendingPlugins: TArray<string>;
    /// <summary>Returns names of plugins recorded as failed (pruning entries healed or unloaded).</summary>
    function  FailedPlugins: TArray<string>;
    /// <summary>
    /// Fiber state machine (Cordis) across BOTH layers: a plugin waiting for its
    /// dependencies is fsPending (Host-level queue); everything else comes from
    /// the root context (fsLoading/fsActive/fsUnloading/fsFailed; fsDisposed for
    /// unknown or removed names).
    /// </summary>
    function  PluginState(const APluginName: string): TFiberState;
  end;

implementation

uses
  Oasis.Spin;

function SafePluginName(const APlugin: IPlugin): string;
begin
  if APlugin = nil then
    Exit('');
  try
    Result := APlugin.PluginName;
  except
    on Exception do
      Result := '';
  end;
end;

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
  LErrors: TOasisErrorBag;
begin
  FLock.Enter;
  try
    LSnap := FPendingHosts.ToArray;
    FPendingHosts.Clear;
    FQueued := False;
  finally
    FLock.Leave;
  end;
  LErrors := Default(TOasisErrorBag);
  { Caller contract (NEW-5): callers must invoke THost.Shutdown on the owning
    thread before Destroy so UnregisterHost removes the host before any queued
    PumpMainThread callback can observe a half-destroyed instance. }
  for LHost in LSnap do
    if IsLive(LHost) then
    try
      LHost.Reconcile;
    except
      on E: Exception do
        LErrors.Add(E);
    end;
  if LErrors.HasErrors then
    raise EOasisError.Create('Host reconcile errors: ' + string.Join('; ', LErrors.ToArray));
end;

{ THost }

const
  CMaxUnloadPasses = 1024;

constructor THost.Create;
begin
  inherited Create;
  FOwnerThreadID := OasisCurrentThreadID;
  FRoot := TContext.Create('host');
  FLoaders := TList<IPluginLoader>.Create;
  FPending := TList<IPlugin>.Create;
  FPendingLock := TCriticalSection.Create;
  FDeferredRemoved := TList<TGUID>.Create;
  FFailed := TList<TFailedEntry>.Create;
  FMounted := TList<IPlugin>.Create;
  FLoaded := TList<TLoadedBinding>.Create;
  FDeferredUnloads := TList<TLoadedBinding>.Create;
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
  FDeferredUnloads.Free;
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
  if OasisCurrentThreadID <> FOwnerThreadID then
    raise EOasisError.Create('Host lifecycle operations must run on the owning thread');
end;

function THost.IsPendingLocked(const AName: string): Boolean;
var
  I: Integer;
  LName: string;
begin
  if AName = '' then
    Exit(False);
  for I := 0 to FPending.Count - 1 do
  begin
    LName := SafePluginName(FPending[I]);
    if (LName <> '') and SameText(LName, AName) then
      Exit(True);
  end;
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
      begin
        LErrMsg := E.Message;
        UniqueString(LErrMsg);
      end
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

function THost.DepsSatisfied(const APlugin: IPlugin): Boolean;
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

procedure THost.DoActivate(const APlugin: IPlugin; out AAppendedToRoot: Boolean);
begin
  AAppendedToRoot := False;
  FRoot.Plugin(APlugin);
  AAppendedToRoot := True;
  if (FRoot.PluginState(APlugin.PluginName) <> fsDisposed) and
     not FMounted.Contains(APlugin) then
    FMounted.Add(APlugin);
end;

procedure THost.RescanPendingInner;
var
  LSnap: TArray<IPlugin>;
  I, LIdx: Integer;
  LPlugin: IPlugin;
  LReady, LAppended: Boolean;
  LName: string;
begin
  { Snapshot under lock WITHOUT clearing FPending (fixes B-1): each instance
    is removed right before DoActivate so a re-entrant RescanPending triggered
    by Apply registering a service cannot activate the same plugin twice. }
  LSnap := nil;
  FPendingLock.Enter;
  try
    if FShuttingDown or (FPending.Count = 0) then
      Exit;
    LSnap := FPending.ToArray;
  finally
    FPendingLock.Leave;
  end;

  Inc(FActivateDepth);
  try
    try
      for I := 0 to High(LSnap) do
      begin
        if FShuttingDown then
          Exit;
        LPlugin := LSnap[I];
        FPendingLock.Enter;
        try
          LIdx := FPending.IndexOf(LPlugin);
        finally
          FPendingLock.Leave;
        end;
        if LIdx < 0 then
          Continue;
        try
          LReady := DepsSatisfied(LPlugin);
        except
          on E: Exception do
          begin
            FPendingLock.Enter;
            try
              FPending.Remove(LPlugin);
            finally
              FPendingLock.Leave;
            end;
            try
              LName := LPlugin.PluginName;
            except
              LName := (LPlugin as TObject).ClassName;
            end;
            RecordFailure(LName, E.Message, False);
            Continue;
          end;
        end;
        if not LReady then
          Continue;
        FPendingLock.Enter;
        try
          if FShuttingDown then
            LIdx := -2
          else
          begin
            LIdx := FPending.IndexOf(LPlugin);
            if LIdx >= 0 then
              FPending.Delete(LIdx);
          end;
        finally
          FPendingLock.Leave;
        end;
        if LIdx = -2 then
          Exit;
        if LIdx < 0 then
          Continue;
        try
          DoActivate(LPlugin, LAppended);
        except
          on E: Exception do
          begin
            try
              LName := LPlugin.PluginName;
            except
              LName := (LPlugin as TObject).ClassName;
            end;
            RecordFailure(LName, E.Message, False);
          end;
        end;
      end;
    finally
      try
        LPlugin := nil;
      finally
        LSnap := nil;
      end;
    end;
  finally
    Dec(FActivateDepth);
  end;
end;

procedure THost.RescanPending;
begin
  try
    RescanPendingInner;
  finally
    if FActivateDepth = 0 then
      FlushDeferredUnloads;
  end;
end;

procedure THost.OnServiceAdded(const AGUID: TGUID);
var
  LQueue: Boolean;
begin
  if OasisCurrentThreadID = FOwnerThreadID then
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

procedure THost.CascadeServiceRemovedInner(const AGUID: TGUID);
var
  LSnap: TList<IPlugin>;
  I: Integer;
  LPlugin: IPlugin;
  LName: string;
  LGUID: TGUID;
  LDeps: TArray<TGUID>;
  LState: TFiberState;
begin
  { Snapshot then act outside any list mutation: Unload disposes the dependent's
    fiber, which unregisters ITS services, re-entering this handler (deeper
    cascade levels). Single-threaded by contract. Wrap in FActivateDepth so a
    nested Host.Unload inside a dependent's cleanup defers Loader.Unload until
    LSnap/LPlugin are released after the outermost frame returns (L-1). }
  LSnap := TList<IPlugin>.Create;
  Inc(FActivateDepth);
  try
    try
      for I := 0 to FMounted.Count - 1 do
        LSnap.Add(FMounted[I]);
      for I := 0 to LSnap.Count - 1 do
      begin
        if FShuttingDown then
          Exit;
        LPlugin := LSnap[I];
        LName := SafePluginName(LPlugin);
        if LName = '' then
          Continue;
        LState := FRoot.PluginState(LName);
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
            RecordFailure(LName, E.Message, False);
            Continue;
          end;
        end;
        for LGUID in LDeps do
          if IsEqualGUID(LGUID, AGUID) then
          begin
            if FShuttingDown then
              Exit;
            { Provider vanished: deactivate the dependent (fiber unload -> its own
              services unregister -> deeper cascade) and requeue it; it re-activates
              when the dependency is registered again. }
            if FRoot.Unload(LName) then
            begin
              FMounted.Remove(LPlugin);
              FPendingLock.Enter;
              try
                if not FShuttingDown then
                  FPending.Add(LPlugin);
              finally
                FPendingLock.Leave;
              end;
            end;
            Break;   { next dependent }
          end;
      end;
    finally
      try
        LPlugin := nil;
      finally
        LSnap.Free;
      end;
    end;
  finally
    Dec(FActivateDepth);
  end;
end;

procedure THost.CascadeServiceRemoved(const AGUID: TGUID);
begin
  if FShuttingDown or (FMounted.Count = 0) then
    Exit;
  try
    CascadeServiceRemovedInner(AGUID);
  finally
    if FActivateDepth = 0 then
      FlushDeferredUnloads;
  end;
end;

procedure THost.OnServiceRemoved(const AGUID: TGUID);
var
  I: Integer;
  LSeen, LQueue: Boolean;
begin
  if OasisCurrentThreadID = FOwnerThreadID then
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

function THost.MountPluginInternal(const APlugin: IPlugin; out AAppendedToRoot: Boolean;
  const AKnownName: string = ''): Boolean;
var
  LName: string;
  LReady: Boolean;
begin
  AAppendedToRoot := False;
  if AKnownName <> '' then
    LName := AKnownName
  else
    try
      LName := APlugin.PluginName;
    except
      LName := (APlugin as TObject).ClassName;
    end;
  try
    LReady := DepsSatisfied(APlugin);
  except
    on E: Exception do
    begin
      RecordFailure(LName, E.Message, False);
      Exit(False);
    end;
  end;
  if LReady then
  begin
    try
      DoActivate(APlugin, AAppendedToRoot);
    except
      on E: Exception do
      begin
        RecordFailure(LName, E.Message, False);
        Exit(False);
      end;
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
  Result := True;
end;

procedure THost.Mount(APlugin: IPlugin);
var
  LAppendedToRoot: Boolean;
begin
  CheckOwnerThread;
  if FShuttingDown then
    raise EOasisError.Create('Host has been shut down');
  if APlugin = nil then
    raise EOasisError.Create('Plugin cannot be nil');
  MountPluginInternal(APlugin, LAppendedToRoot);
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
    if APluginName = '' then
    begin
      APlugin := nil;
      AErrMsg := Format('Plugin "%s" returned an empty plugin name', [ASource]);
      Exit(False);
    end;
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

procedure THost.MountSourceInner(const ASource: string;
  out ARollback: TLoadedBinding; out ANeedRollback: Boolean);
var
  LPlugin: IPlugin;
  LLoader: IPluginLoader;
  LFactory: TPluginFactory;
  LBinding, LB: TLoadedBinding;
  LFailedEntry: TFailedEntry;
  LPluginName, LErrMsg: string;
  LAppendedToRoot, LMountedOk, LCanRollback: Boolean;
  LPreExistingState: TFiberState;
  I, LPasses: Integer;
begin
  ARollback := Default(TLoadedBinding);
  ANeedRollback := False;
  LBinding := Default(TLoadedBinding);
  if not TryResolveAndReadPlugin(ASource, LLoader, LFactory, LPlugin,
    LPluginName, LErrMsg) then
  begin
    LPlugin := nil;
    if LLoader <> nil then
    try
      LLoader.Unload(LFactory);
    except
      on Exception do ;
    end;
    raise EOasisLoaderError.Create(LErrMsg);
  end;
  LBinding.PluginName := LPluginName;
  LBinding.Loader := LLoader;
  LBinding.Factory := LFactory;
  FLoaded.Add(LBinding);
  LPreExistingState := FRoot.PluginState(LPluginName);
  Inc(FActivateDepth);
  try
    LMountedOk := MountPluginInternal(LPlugin, LAppendedToRoot, LPluginName);
  finally
    Dec(FActivateDepth);
  end;
  if not LMountedOk then
  begin
    if not LAppendedToRoot then
      LCanRollback := True
    else if LPreExistingState = fsDisposed then
    begin
      { No pre-existing sibling in FRoot: drain all entries for LPluginName
        and require fsDisposed before rolling back FLoaded/BPL (M-R2-1, BC-5(1)). }
      LPasses := 0;
      while (LPasses < CMaxUnloadPasses) and FRoot.Unload(LPluginName) do
        Inc(LPasses);
      FMounted.Remove(LPlugin);
      LCanRollback := FRoot.PluginState(LPluginName) = fsDisposed;
    end
    else
    begin
      { Pre-existing same-name sibling exists in FRoot (L-3, L-R2-1):
        FRoot.Plugin succeeded so this failed mount's entry is at the tail of FRoot.
        Unload strictly that single tail entry (TContext.Unload scans tail-to-head)
        without touching the pre-existing sibling, and roll back this binding when
        the remaining sibling is not fsUnloading (preserves Test #8 Case B gate). }
      FMounted.Remove(LPlugin);
      LCanRollback := FRoot.Unload(LPluginName) and
        (FRoot.PluginState(LPluginName) <> fsUnloading);
    end;
    if LCanRollback then
    begin
      if LAppendedToRoot then
      begin
        { Transfer failure-record ownership from the now-disposed root fiber to
          the host so FailedPlugins retains the entry (M-R3-1). }
        FPendingLock.Enter;
        try
          for I := FFailed.Count - 1 downto 0 do
            if SameText(FFailed[I].Name, LPluginName) then
            begin
              LFailedEntry := FFailed[I];
              LFailedEntry.InRoot := False;
              FFailed[I] := LFailedEntry;
            end;
        finally
          FPendingLock.Leave;
        end;
      end;
      for I := FLoaded.Count - 1 downto 0 do
      begin
        LB := FLoaded[I];
        if (LB.Loader = LLoader) and
           (PPointer(@LB.Factory)^ = PPointer(@LFactory)^) then
        begin
          ARollback := LB;
          FLoaded.Delete(I);
          ANeedRollback := True;
          Break;
        end;
      end;
    end;
  end;
  LPlugin := nil;
end;

procedure THost.Mount(const ASource: string);
var
  LRollback: TLoadedBinding;
  LNeedRollback: Boolean;
begin
  CheckOwnerThread;
  if FShuttingDown then
    raise EOasisError.Create('Host has been shut down');
  MountSourceInner(ASource, LRollback, LNeedRollback);
  try
    if LNeedRollback then
    begin
      if FActivateDepth > 0 then
        FDeferredUnloads.Add(LRollback)
      else if LRollback.Loader <> nil then
      try
        LRollback.Loader.Unload(LRollback.Factory);
      except
        on Exception do ;
      end;
    end;
  finally
    LRollback := Default(TLoadedBinding);
  end;
  if FActivateDepth = 0 then
    FlushDeferredUnloads;
end;

function THost.DetachPlugin(const APluginName: string;
  out ABindings: TArray<TLoadedBinding>): Boolean;
var
  I, LCount, LPasses: Integer;
  LName: string;
begin
  Result := False;
  SetLength(ABindings, 0);
  if APluginName = '' then
    Exit;

  FPendingLock.Enter;
  try
    for I := FPending.Count - 1 downto 0 do
    begin
      LName := SafePluginName(FPending[I]);
      if (LName <> '') and SameText(LName, APluginName) then
      begin
        FPending.Delete(I);
        Result := True;
      end;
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
  begin
    LName := SafePluginName(FMounted[I]);
    if (LName <> '') and SameText(LName, APluginName) then
    begin
      FMounted.Delete(I);
      Result := True;
    end;
  end;

  LCount := 0;
  if FLoaded.Count > 0 then
  begin
    SetLength(ABindings, FLoaded.Count);
    for I := FLoaded.Count - 1 downto 0 do
      if SameText(FLoaded[I].PluginName, APluginName) then
      begin
        ABindings[LCount] := FLoaded[I];
        Inc(LCount);
        FLoaded.Delete(I);
        Result := True;
      end;
    SetLength(ABindings, LCount);
  end;
end;

procedure THost.FlushDeferredUnloads;
var
  LToUnload: TArray<TLoadedBinding>;
  LBinding: TLoadedBinding;
  I: Integer;
  LErrors: TOasisErrorBag;
begin
  if (FActivateDepth > 0) or (FDeferredUnloads = nil) or
     (FDeferredUnloads.Count = 0) then
    Exit;
  LToUnload := FDeferredUnloads.ToArray;
  FDeferredUnloads.Clear;
  LErrors := Default(TOasisErrorBag);
  for I := 0 to High(LToUnload) do
  begin
    LBinding := LToUnload[I];
    LToUnload[I].Factory := nil;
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
  if FActivateDepth > 0 then
  begin
    for I := 0 to High(LBindingsToUnload) do
    begin
      FDeferredUnloads.Add(LBindingsToUnload[I]);
      LBindingsToUnload[I].Factory := nil;
    end;
    Exit;
  end;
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
  if FStarted or FStarting then
    Exit;
  FStarting := True;
  try
    FRoot.Events.Emit(EV_HOST_STARTING, []);
    if FShuttingDown then
      Exit;
    Reconcile;
    if FShuttingDown then
      Exit;
    LNeedReconcile := False;
    FPendingLock.Enter;
    try
      if not FShuttingDown then
      begin
        FStarted := True;
        LNeedReconcile := FDeferredRescan or (FDeferredRemoved.Count > 0);
      end;
    finally
      FPendingLock.Leave;
    end;
    if FShuttingDown then
      Exit;
    if LNeedReconcile then
      Reconcile;
    if FShuttingDown then
      Exit;
    { Caller contract (NEW-4): FStarted := True is committed before
      EV_HOST_STARTED is emitted; an exception raised by an EV_HOST_STARTED
      listener propagates to the caller without rolling back the started state. }
    FRoot.Events.Emit(EV_HOST_STARTED, []);
  finally
    FStarting := False;
  end;
end;

procedure THost.Shutdown;
begin
  ShutdownInternal(True);
end;

procedure THost.ShutdownInternal(ACheckThread: Boolean);
var
  LWasStarted: Boolean;
begin
  if ACheckThread then
    CheckOwnerThread;
  FPendingLock.Enter;
  try
    if FShuttingDown then
      Exit;
    LWasStarted := FStarted;
    FStarted := False;
    FShuttingDown := True;
    FDeferredRescan := False;
    FDeferredRemoved.Clear;
  finally
    FPendingLock.Leave;
  end;
  try
    if LWasStarted then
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
  finally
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
    { Deliberately does not call Loader.Unload: BPL packages stay resident for
      the lifetime of the process (use Host.Unload before Shutdown to unload). }
    FLoaded.Clear;
    if FActivateDepth = 0 then
      FlushDeferredUnloads;
  end;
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
      Result[I] := SafePluginName(FPending[I]);
  finally
    FPendingLock.Leave;
  end;
end;

function THost.PluginState(const APluginName: string): TFiberState;
var
  LPending: Boolean;
begin
  CheckOwnerThread;
  if APluginName = '' then
    Exit(fsDisposed);
  FPendingLock.Enter;
  try
    LPending := IsPendingLocked(APluginName);
  finally
    FPendingLock.Leave;
  end;
  if LPending then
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
