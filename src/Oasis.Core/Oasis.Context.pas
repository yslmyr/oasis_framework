unit Oasis.Context;

{ Oasis framework - the central context. IContext and IPlugin live together
  here because they are mutually recursive (IContext.Plugin takes IPlugin;
  IPlugin.Apply takes IContext) and Delphi forbids a cross-unit interface
  circular uses.

  Isolation model = FIBER: plugins mount on a shared context (shared services +
  events, so DI works across plugins). Each plugin gets its own IEffectScope
  ("fiber") that tracks its side effects, so the plugin can unload independently.
  During Apply, the context's active effect scope is the plugin's fiber; outside
  Apply it is the context-level scope (nested mounts save/restore the active
  fiber).

  Fork creates an isolated sub-context (own services/events/effects, parent
  chain) for genuine sub-scoping. Dispose order: children (reverse) -> fibers
  (reverse mount order) -> context effects; failures aggregate into
  EOasisDisposeError. Idempotent. A plugin Apply that raises has its partial
  effects rolled back; the rest keep mounting (fault isolation).

  THREAD MODEL: Context lifecycle methods (Plugin, Fork, Dispose, Reload,
  Unload, PluginState, SetOnPluginFailed) are bound to the owning thread that
  created the context and raise EOasisError on cross-thread calls. Runtime
  Service/Event lookups and emissions remain thread-safe. }

interface

uses
  System.SysUtils, System.Generics.Collections,
  Oasis.Types, Oasis.Errors, Oasis.Effects, Oasis.Services, Oasis.Events,
  Oasis.Spin;

type
  IContext = interface;   // forward: IPlugin.Apply references IContext

  /// <summary>Observer callback invoked when a plugin Apply or teardown raises under fault isolation.</summary>
  TPluginFailedEvent = reference to procedure(const APluginName: string;
                                              const AMessage: string);

  /// <summary>Contract implemented by class-based Oasis plugins mounted on an IContext.</summary>
  IPlugin = interface
    ['{E5F6A7B8-C9D0-4E1F-2A3B-4C5D6E7F8091}']
    /// <summary>Returns the logical plugin name.</summary>
    function PluginName: string;
    /// <summary>Returns the GUIDs of services required before Apply runs.</summary>
    function Inject: TArray<TGUID>;
    /// <summary>Registers the plugin's services, listeners, and side effects against Ctx.</summary>
    procedure Apply(const Ctx: IContext);
  end;

  /// <summary>Central runtime context owning services, events, effects, child forks, and mounted plugin fibers.</summary>
  IContext = interface
    ['{D4E5F6A7-B8C9-4D0E-1F2A-3B4C5D6E7F80}']
    /// <summary>Returns the parent context for forks, or nil for a root context.</summary>
    function  Parent: IContext;
    /// <summary>Returns the context name.</summary>
    function  Name: string;
    /// <summary>Returns True while this context has not been disposed.</summary>
    function  IsActive: Boolean;

    /// <summary>Returns the active effect scope: the current plugin fiber during Apply on the owner thread, otherwise the context scope.</summary>
    function  Effects: IEffectScope;
    /// <summary>Returns the hierarchical service registry.</summary>
    function  Services: IServiceRegistry;
    /// <summary>Returns the hierarchical event bus.</summary>
    function  Events: IEventBus;

    /// <summary>Registers AEffect on the active effect scope.</summary>
    procedure Effect(AEffect: TEffectFn);

    /// <summary>Mounts a class plugin under a fresh fiber; suppressed during full Reload's teardown-drain phase.</summary>
    procedure Plugin(APlugin: IPlugin); overload;
    /// <summary>Mounts a closure plugin under a fresh fiber with no declared dependencies.</summary>
    procedure Plugin(const AName: string; AFn: TProc<IContext>); overload;
    /// <summary>Mounts a closure plugin that returns a top-level cleanup disposer (Cordis style).</summary>
    procedure Plugin(const AName: string; AFn: TFunc<IContext, TDisposer>); overload;

    /// <summary>Creates an isolated child context with its own services, events, and effects chained to this context.</summary>
    function  Fork(const AName: string = ''): IContext;

    /// <summary>Disposes child contexts, plugin fibers, and context effects in reverse order (idempotent; owner thread only).</summary>
    procedure Dispose;
    /// <summary>Tears down all plugin and context side effects and re-runs every mounted plugin's Apply.</summary>
    procedure Reload; overload;
    /// <summary>Tears down one plugin's side effects and re-runs its Apply; returns False if not found or already unloading.</summary>
    function  Reload(const AName: string): Boolean; overload;
    /// <summary>Unmounts one plugin by disposing its fiber; returns False if not found or already unloading.</summary>
    function  Unload(const AName: string): Boolean;

    /// <summary>Installs the fault-visibility hook notified after a plugin failure rollback.</summary>
    procedure SetOnPluginFailed(AHandler: TPluginFailedEvent);

    /// <summary>Returns the lifecycle state of the named plugin fiber, or fsDisposed when unknown or removed.</summary>
    function  PluginState(const AName: string): TFiberState;
  end;

  /// <summary>Factory hook used by TContext to construct event buses (e.g. OTL-backed implementations).</summary>
  TEventBusFactory = reference to function(AOwner: IEffectScope;
                                           AParent: IEventBus): IEventBus;

  /// <summary>Optional hook invoked before APlugin.Apply when mounting an IPlugin class instance (e.g. [Inject] field activation).</summary>
  IPluginActivator = interface
    ['{7F8E9D0C-1B2A-4F3E-8D9C-0A1B2C3D4E5F}']
    /// <summary>Prepares APluginObj (such as populating [Inject] fields and registering cleanup) before Apply runs.</summary>
    procedure Activate(APluginObj: TObject; const Ctx: IContext);
  end;

  TContext = class(TInterfacedObject, IContext)
  strict private type
    TPluginEntry = record
      Name: string;
      Apply: TProc<IContext>;
      Returned: TFunc<IContext, TDisposer>;
      Fiber: IEffectScope;
      State: TFiberState;
    end;
  strict private
    FName: string;
    FParent: IContext;
    FOwnerThreadID: TThreadID;
    FContextEffects: IEffectScope;
    FServices: IServiceRegistry;
    FEvents: IEventBus;
    FPlugins: TList<TPluginEntry>;
    FChildren: TList<IContext>;
    FActiveFiber: IEffectScope;
    FDisposed: Boolean;
    FTeardownDraining: Boolean;
    FOnPluginFailed: TPluginFailedEvent;
    procedure CheckOwnerThread;
    procedure DetachChild(const AChild: IContext);
    procedure DisposeInternal(ACheckThread: Boolean);
    function  FindPluginByFiber(const AFiber: IEffectScope): Integer;
    procedure MountUnderFreshFiber(const AName: string;
                                   const AApply: TProc<IContext>;
                                   const AReturned: TFunc<IContext, TDisposer>;
                                   AInsertAt: Integer = -1);
    function  CreateEventBus(const AParent: IEventBus): IEventBus;
  public
    constructor Create(const AName: string; AParent: IContext = nil);
    /// <summary>Returns the process-wide custom event bus factory, or nil if using TEventBus.</summary>
    class function  EventBusFactory: TEventBusFactory; static;
    /// <summary>Sets or clears the process-wide event bus factory (thread-safe).</summary>
    class procedure SetEventBusFactory(AFactory: TEventBusFactory); static;
    /// <summary>Returns the process-wide plugin activator hook, or nil if unset.</summary>
    class function  PluginActivator: IPluginActivator; static;
    /// <summary>Sets or clears the process-wide plugin activator hook (thread-safe).</summary>
    class procedure SetPluginActivator(const AActivator: IPluginActivator); static;
    destructor Destroy; override;
    function  Parent: IContext;
    function  Name: string;
    function  IsActive: Boolean;
    function  Effects: IEffectScope;
    function  Services: IServiceRegistry;
    function  Events: IEventBus;
    procedure Effect(AEffect: TEffectFn);
    procedure Plugin(APlugin: IPlugin); overload;
    procedure Plugin(const AName: string; AFn: TProc<IContext>); overload;
    procedure Plugin(const AName: string; AFn: TFunc<IContext, TDisposer>); overload;
    function  Fork(const AName: string = ''): IContext;
    procedure Dispose;
    /// <summary>Disposes this context and child TContexts without enforcing the owner-thread check (used by destructor/teardown paths).</summary>
    procedure DisposeUnchecked;
    procedure Reload; overload;
    function  Reload(const AName: string): Boolean; overload;
    function  Unload(const AName: string): Boolean;
    procedure SetOnPluginFailed(AHandler: TPluginFailedEvent);
    function  PluginState(const AName: string): TFiberState;
  end;

implementation

var
  GGlobalHooksLock: TOasisSpinLock;
  GEventBusFactory: TEventBusFactory;
  GPluginActivator: IPluginActivator;

{ TContext }

constructor TContext.Create(const AName: string; AParent: IContext);
begin
  inherited Create;
  FName := AName;
  FParent := AParent;
  FOwnerThreadID := OasisCurrentThreadID;
  FContextEffects := TEffectScope.Create;
  if AParent <> nil then
    FServices := TServiceRegistry.Create(AParent.Services)
  else
    FServices := TServiceRegistry.Create(nil);
  FServices.SetOwnerScope(FContextEffects);
  if AParent <> nil then
    FEvents := CreateEventBus(AParent.Events)
  else
    FEvents := CreateEventBus(nil);
  FPlugins := TList<TPluginEntry>.Create;
  FChildren := TList<IContext>.Create;
end;

destructor TContext.Destroy;
begin
  try
    DisposeUnchecked;
  except
    on EOasisDisposeError do ;
  end;
  FPlugins.Free;
  FChildren.Free;
  inherited Destroy;
end;

function TContext.CreateEventBus(const AParent: IEventBus): IEventBus;
var
  LParentBus: IEventBus;
  LFactory: TEventBusFactory;
begin
  LParentBus := AParent;
  GGlobalHooksLock.Enter;
  try
    LFactory := GEventBusFactory;
  finally
    GGlobalHooksLock.Leave;
  end;
  if Assigned(LFactory) then
    Result := LFactory(FContextEffects, LParentBus)
  else
    Result := TEventBus.Create(FContextEffects, LParentBus);
end;

class function TContext.EventBusFactory: TEventBusFactory;
begin
  GGlobalHooksLock.Enter;
  try
    Result := GEventBusFactory;
  finally
    GGlobalHooksLock.Leave;
  end;
end;

class procedure TContext.SetEventBusFactory(AFactory: TEventBusFactory);
var
  LOld: TEventBusFactory;
begin
  GGlobalHooksLock.Enter;
  try
    LOld := GEventBusFactory;
    GEventBusFactory := AFactory;
  finally
    GGlobalHooksLock.Leave;
  end;
  LOld := nil;
end;

class function TContext.PluginActivator: IPluginActivator;
begin
  GGlobalHooksLock.Enter;
  try
    Result := GPluginActivator;
  finally
    GGlobalHooksLock.Leave;
  end;
end;

class procedure TContext.SetPluginActivator(const AActivator: IPluginActivator);
var
  LOld: IPluginActivator;
begin
  GGlobalHooksLock.Enter;
  try
    LOld := GPluginActivator;
    GPluginActivator := AActivator;
  finally
    GGlobalHooksLock.Leave;
  end;
  LOld := nil;
end;

procedure TContext.SetOnPluginFailed(AHandler: TPluginFailedEvent);
begin
  CheckOwnerThread;
  FOnPluginFailed := AHandler;
end;

procedure TContext.CheckOwnerThread;
begin
  if OasisCurrentThreadID <> FOwnerThreadID then
    raise EOasisError.Create('Context lifecycle operations must run on the owning thread');
end;

function TContext.FindPluginByFiber(const AFiber: IEffectScope): Integer;
var
  I: Integer;
begin
  for I := 0 to FPlugins.Count - 1 do
    if FPlugins[I].Fiber = AFiber then
      Exit(I);
  Result := -1;
end;

function TContext.Parent: IContext;
begin
  Result := FParent;
end;

function TContext.Name: string;
begin
  Result := FName;
end;

function TContext.IsActive: Boolean;
begin
  Result := not FDisposed;
end;

function TContext.Effects: IEffectScope;
var
  LActive: IEffectScope;
begin
  if OasisCurrentThreadID = FOwnerThreadID then
  begin
    LActive := FActiveFiber;
    if LActive <> nil then
      Exit(LActive);
  end;
  Result := FContextEffects;
end;

function TContext.Services: IServiceRegistry;
begin
  Result := FServices;
end;

function TContext.Events: IEventBus;
begin
  Result := FEvents;
end;

procedure TContext.Effect(AEffect: TEffectFn);
begin
  Effects.Add(AEffect);
end;

procedure TContext.MountUnderFreshFiber(const AName: string;
  const AApply: TProc<IContext>; const AReturned: TFunc<IContext, TDisposer>;
  AInsertAt: Integer);
var
  LFiber: IEffectScope;
  LPrev: IEffectScope;
  LDisp: TDisposer;
  LEntry: TPluginEntry;
  LIdx: Integer;
  LEventsObj, LServicesObj: TObject;
begin
  CheckOwnerThread;
  if FDisposed then
    raise EOasisError.Create('Cannot mount plugin on a disposed context');
  if FTeardownDraining then
    Exit;
  LFiber := TEffectScope.Create;
  LEntry.Name := AName;
  LEntry.Apply := AApply;
  LEntry.Returned := AReturned;
  LEntry.Fiber := LFiber;
  LEntry.State := fsLoading;
  if (AInsertAt >= 0) and (AInsertAt < FPlugins.Count) then
    FPlugins.Insert(AInsertAt, LEntry)
  else
    FPlugins.Add(LEntry);    { registered up-front so PluginState sees fsLoading }
  LPrev := FActiveFiber;     // save (nested mounts restore it)
  FActiveFiber := LFiber;
  { While Apply runs on the owning thread, scope service/event registrations
    for this thread to the plugin fiber (leaving background threads unaffected). }
  LEventsObj := FEvents as TObject;
  if LEventsObj is TEventBus then
    TEventBus(LEventsObj).SetThreadOwnerScope(LFiber)
  else
    FEvents.SetOwnerScope(LFiber);
  LServicesObj := FServices as TObject;
  if LServicesObj is TServiceRegistry then
    TServiceRegistry(LServicesObj).SetThreadOwnerScope(LFiber)
  else
    FServices.SetOwnerScope(LFiber);
  try
    try
      if Assigned(AApply) then
        AApply(Self);
      if Assigned(AReturned) then
      begin
        LDisp := AReturned(Self);
        if Assigned(LDisp) then
          LFiber.AddCleanup(LDisp);
      end;
    except
      { Fault isolation: roll back this fiber's partial effects and swallow the
        exception, then surface it through the optional failure hook (the Host
        records FailedPlugins and emits EV_HOST_PLUGIN_FAILED). The entry is
        KEPT with State=fsFailed and Fiber=nil (already disposed, owns nothing)
        so PluginState can report it. }
      on E: Exception do
      begin
        try
          LFiber.Dispose;
        except
          on EOasisDisposeError do ;
        end;
        LIdx := FindPluginByFiber(LFiber);
        if LIdx >= 0 then
        begin
          FPlugins.List[LIdx].Fiber := nil;
          FPlugins.List[LIdx].State := fsFailed;
        end;
        if Assigned(FOnPluginFailed) then
          try
            FOnPluginFailed(AName, E.Message);
          except
            on Exception do ;   { fault-isolation observer must not abort rollback }
          end;
        Exit;   { failed plugin keeps no side-effects }
      end;
    end;
  finally
    FActiveFiber := LPrev;
    LServicesObj := FServices as TObject;
    if LServicesObj is TServiceRegistry then
      TServiceRegistry(LServicesObj).SetThreadOwnerScope(LPrev)
    else
      FServices.SetOwnerScope(Effects); // ditto for service registrations
    LEventsObj := FEvents as TObject;
    if LEventsObj is TEventBus then
      TEventBus(LEventsObj).SetThreadOwnerScope(LPrev)
    else
      FEvents.SetOwnerScope(Effects);  // back to the enclosing active scope
  end;
  LIdx := FindPluginByFiber(LFiber);
  if LIdx >= 0 then
    FPlugins.List[LIdx].State := fsActive;
end;

procedure TContext.Plugin(APlugin: IPlugin);
var
  LPlugin: IPlugin;
  LObj: TObject;
begin
  CheckOwnerThread;
  if APlugin = nil then
    raise EOasisError.Create('Plugin cannot be nil');
  LPlugin := APlugin;
  { Plain-class plugins only (aggregated implementations raise here, spec 9). }
  LObj := LPlugin as TObject;
  MountUnderFreshFiber(APlugin.PluginName,
    procedure(C: IContext)
    var
      LActivator: IPluginActivator;
    begin
      { Keep the plugin alive for the lifetime of its fiber: its cleanups may
        capture the plugin object via Self. Registered first so it is released
        last (after the plugin's own cleanups run). }
      C.Effects.AddDisposable(LPlugin);
      LActivator := PluginActivator;
      if LActivator <> nil then
        LActivator.Activate(LObj, C);
      LPlugin.Apply(C);
    end, nil);
end;

procedure TContext.Plugin(const AName: string; AFn: TProc<IContext>);
begin
  CheckOwnerThread;
  { AFn is stored and re-run by Reload; anonymous-method captures are
    compiler-managed (refcounted), so passing the caller's closure directly is
    safe - no wrapper needed. }
  MountUnderFreshFiber(AName, AFn, nil);
end;

procedure TContext.Plugin(const AName: string; AFn: TFunc<IContext, TDisposer>);
begin
  CheckOwnerThread;
  { Same direct-pass reasoning as the TProc overload above. }
  MountUnderFreshFiber(AName, nil, AFn);
end;

function TContext.Fork(const AName: string): IContext;
var
  LForkName: string;
begin
  CheckOwnerThread;
  if FDisposed then
    raise EOasisError.Create('Cannot fork a disposed context');
  if AName = '' then
    LForkName := FName + '.fork'
  else
    LForkName := AName;
  Result := TContext.Create(LForkName, Self);
  FChildren.Add(Result);
end;

procedure TContext.Dispose;
begin
  DisposeInternal(True);
end;

procedure TContext.DisposeUnchecked;
begin
  FOnPluginFailed := nil;
  DisposeInternal(False);
end;

procedure TContext.DetachChild(const AChild: IContext);
begin
  if not FDisposed then
    FChildren.Remove(AChild);
end;

procedure TContext.DisposeInternal(ACheckThread: Boolean);
var
  I: Integer;
  LErrors: TOasisErrorBag;
  LMsgs: TArray<string>;
  LChildObj, LParentObj: TObject;
  LParentCtx: TContext;
begin
  if FDisposed then
    Exit;
  if ACheckThread then
    CheckOwnerThread;
  FDisposed := True;
  FOnPluginFailed := nil;
  LErrors := Default(TOasisErrorBag);

  if FChildren <> nil then
  begin
    for I := FChildren.Count - 1 downto 0 do
    try
      if not ACheckThread then
      begin
        LChildObj := FChildren[I] as TObject;
        if LChildObj is TContext then
          TContext(LChildObj).DisposeUnchecked
        else
          FChildren[I].Dispose;
      end
      else
        FChildren[I].Dispose;
    except
      on E: Exception do
        LErrors.Add(E);
    end;
    FChildren.Clear;
  end;
  if FPlugins <> nil then
  begin
    for I := FPlugins.Count - 1 downto 0 do
    begin
      FPlugins.List[I].State := fsUnloading;
      if FPlugins[I].Fiber <> nil then
        try
          FPlugins[I].Fiber.Dispose;
        except
          on E: Exception do
            LErrors.Add(E);
        end;
    end;
    FPlugins.Clear;
  end;

  if FContextEffects <> nil then
  try
    FContextEffects.Dispose;
  except
    on E: Exception do
      LErrors.Add(E);
  end;
  if FServices <> nil then
    FServices.SetOwnerScope(nil);
  if FEvents <> nil then
    FEvents.SetOwnerScope(nil);

  LMsgs := nil;
  if LErrors.HasErrors then
    LMsgs := LErrors.ToArray;
  { FIX-10: only explicit Dispose (ACheckThread=True, never DisposeUnchecked/Destroy
    at RefCount=0) when parent is a same-thread TContext. Placed BEFORE raise so
    throwing cleanups still detach, and as the LAST statement touching Self. }
  if ACheckThread and (FParent <> nil) then
  begin
    LParentObj := FParent as TObject;
    if LParentObj is TContext then
    begin
      LParentCtx := TContext(LParentObj);
      if LParentCtx.FOwnerThreadID = OasisCurrentThreadID then
        LParentCtx.DetachChild(Self);
    end;
  end;
  if Length(LMsgs) > 0 then
    raise EOasisDisposeError.Create(LMsgs);
end;

procedure TContext.Reload;
var
  LSnap: TList<TPluginEntry>;
  I: Integer;
  LEntry: TPluginEntry;
  LErrors: TOasisErrorBag;
  LNew: TList<IEffectScope>;
  LPrevDraining: Boolean;
begin
  CheckOwnerThread;
  if FDisposed then
    Exit;
  LSnap := TList<TPluginEntry>.Create;
  try
    for I := 0 to FPlugins.Count - 1 do
    begin
      LSnap.Add(FPlugins[I]);
      { Mark all entries fsUnloading BEFORE disposing fibers so Host cascade
        checks neither prune FMounted nor re-queue entries being reloaded. }
      FPlugins.List[I].State := fsUnloading;
    end;
    LErrors := Default(TOasisErrorBag);
    { 1. tear down plugin fibers (reverse) - reverses their registered effects }
    for I := LSnap.Count - 1 downto 0 do
      if LSnap[I].Fiber <> nil then
      try
        LSnap[I].Fiber.Dispose;
      except
        on E: Exception do
          LErrors.Add(E);
      end;
    LPrevDraining := FTeardownDraining;
    FTeardownDraining := True;
    try
      LNew := TList<IEffectScope>.Create;
      try
        for I := 0 to FPlugins.Count - 1 do
          if (FPlugins[I].State <> fsUnloading) and (FPlugins[I].Fiber <> nil) then
          begin
            FPlugins.List[I].State := fsUnloading;
            LNew.Add(FPlugins[I].Fiber);
          end;
        for I := LNew.Count - 1 downto 0 do
          try
            LNew[I].Dispose;
          except
            on E: Exception do
              LErrors.Add(E);
          end;
      finally
        LNew.Free;
      end;
      FPlugins.Clear;
    finally
      FTeardownDraining := LPrevDraining;
    end;
    { 2. tear down context-level effects (this also removes ALL event listeners,
      since On() registered their auto-unsubscribe here) }
    try
      FContextEffects.Dispose;
    except
      on E: Exception do
        LErrors.Add(E);
    end;
    { 3. fresh context scope; rewire BOTH services and bus so new context-level
      registrations attach here }
    if FDisposed then
      Exit;
    FContextEffects := TEffectScope.Create;
    FServices.SetOwnerScope(FContextEffects);
    FEvents.SetOwnerScope(FContextEffects);
    { 4. re-run every plugin's Apply (re-registers effects/listeners/services) }
    for I := 0 to LSnap.Count - 1 do
    begin
      if FDisposed then
        Exit;
      LEntry := LSnap[I];
      MountUnderFreshFiber(LEntry.Name, LEntry.Apply, LEntry.Returned);
    end;
    if LErrors.HasErrors then
      raise EOasisDisposeError.Create(LErrors.ToArray);
  finally
    LSnap.Free;
  end;
end;

function TContext.Reload(const AName: string): Boolean;
var
  I, LIdx, LInsertAt: Integer;
  LEntry: TPluginEntry;
begin
  CheckOwnerThread;
  Result := False;
  if FDisposed then
    Exit;
  for I := FPlugins.Count - 1 downto 0 do
    if SameText(FPlugins[I].Name, AName) then
    begin
      if FPlugins[I].State = fsUnloading then
        Exit(False);
      LEntry := FPlugins[I];
      if LEntry.Fiber = nil then
      begin
        LInsertAt := I;
        FPlugins.Delete(I);
      end
      else
      begin
        { Dispose removes this plugin's effects AND its event listeners (they are
          fiber-owned since Apply ran with the bus owner set to the fiber). A
          cleanup raising does not stop the remount (fault isolation). }
        FPlugins.List[I].State := fsUnloading;
        try
          try
            LEntry.Fiber.Dispose;
          except
            on E: EOasisDisposeError do
              if Assigned(FOnPluginFailed) then
                try
                  FOnPluginFailed(LEntry.Name, E.Message);
                except
                  on Exception do ;   { fault-isolation observer must not abort teardown/remount }
                end;
          end;
        finally
          LIdx := FindPluginByFiber(LEntry.Fiber);
          LInsertAt := LIdx;
          if LIdx >= 0 then
            FPlugins.Delete(LIdx);
        end;
      end;
      MountUnderFreshFiber(LEntry.Name, LEntry.Apply, LEntry.Returned, LInsertAt);
      Exit(True);
    end;
end;

function TContext.Unload(const AName: string): Boolean;
var
  I, LIdx: Integer;
  LEntry: TPluginEntry;
begin
  CheckOwnerThread;
  Result := False;
  if FDisposed then
    Exit;
  for I := FPlugins.Count - 1 downto 0 do
    if SameText(FPlugins[I].Name, AName) then
    begin
      if FPlugins[I].State = fsUnloading then
        Exit(False);
      LEntry := FPlugins[I];
      if LEntry.Fiber = nil then
        FPlugins.Delete(I)
      else
      begin
        { Fiber disposal rolls back the plugin's effects + listeners and now also
          unregisters its fiber-owned services (firing OnServiceRemoved, which
          the Host uses to deactivate dependents). Afterwards PluginState reports
          fsDisposed. }
        FPlugins.List[I].State := fsUnloading;
        try
          try
            LEntry.Fiber.Dispose;
          except
            on E: EOasisDisposeError do
              if Assigned(FOnPluginFailed) then
                try
                  FOnPluginFailed(LEntry.Name, E.Message);
                except
                  on Exception do ;   { fault-isolation observer must not abort teardown/remount }
                end;
          end;
        finally
          LIdx := FindPluginByFiber(LEntry.Fiber);
          if LIdx >= 0 then
            FPlugins.Delete(LIdx);
        end;
      end;
      Exit(True);
    end;
end;

function TContext.PluginState(const AName: string): TFiberState;
var
  I: Integer;
begin
  CheckOwnerThread;
  { last matching entry wins if duplicate plugin names were mounted }
  Result := fsDisposed;
  for I := 0 to FPlugins.Count - 1 do
    if SameText(FPlugins[I].Name, AName) then
      Result := FPlugins[I].State;
end;

initialization

finalization
  TContext.SetEventBusFactory(nil);
  TContext.SetPluginActivator(nil);

end.
