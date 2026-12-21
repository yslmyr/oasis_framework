unit Oasis.Services;

{ Oasis framework - GUID-keyed service registry. Lookup walks the parent chain
  (child shadows parent). Register fires an optional OnServiceAdded hook that the
  Host uses for dependency-activation rescan; Unregister (explicit, or automatic
  when the owning plugin's fiber disposes) fires OnServiceRemoved so the Host can
  deactivate dependents (dependency cascade). The interface is non-generic
  (Delphi forbids generic interface methods); callers register via the
  interface-id to TGUID compiler magic: Services.Register(IConfig, Instance).

  PERFORMANCE DESIGN (perf pass, see spec §19): the registry is read-mostly
  (every Get/Inject resolution) and write-rare (mount-time), so reads take the
  lightweight multi-reader spin lock and may run CONCURRENTLY; only
  Register/Unregister/handler setters take the write side.

  THREAD MODEL: concurrent Register/Unregister/Get/Resolve/Has calls are
  thread-safe; TContext drives per-thread fiber ownership during Apply via
  SetThreadOwnerScope so background threads do not misattribute cleanups. }
interface

uses
  System.SysUtils, System.Generics.Collections,
  Oasis.Errors, Oasis.Effects, Oasis.Spin;

type
  /// <summary>Notification fired after a service registration is committed to the registry.</summary>
  TServiceAddedEvent = reference to procedure(const AGUID: TGUID);
  /// <summary>Notification fired after a service registration is removed from the registry.</summary>
  TServiceRemovedEvent = reference to procedure(const AGUID: TGUID);

  /// <summary>GUID-keyed hierarchical service registry supporting instances, lazy singletons, and transient factories.</summary>
  IServiceRegistry = interface
    ['{B2C3D4E5-F6A7-4B8C-9D0E-1F2A3B4C5D6F}']
    /// <summary>Registers a concrete service instance for AGUID, shadowing any parent registration.</summary>
    procedure Register(const AGUID: TGUID; AInstance: IInterface);
    /// <summary>Registers a lazy singleton factory built and memoized on first Get/Resolve; Has never triggers a build.</summary>
    /// <remarks>Non-EOasisServiceFactoryError exceptions are wrapped as EOasisServiceFactoryError. Do not capture the registry interface inside AFactory (refcount cycle).</remarks>
    procedure RegisterFactory(const AGUID: TGUID; AFactory: TFunc<IInterface>);
    /// <summary>Registers a transient factory that creates a fresh instance on every Get/Resolve.</summary>
    /// <remarks>Non-EOasisServiceFactoryError exceptions are wrapped as EOasisServiceFactoryError.</remarks>
    procedure RegisterTransient(const AGUID: TGUID; AFactory: TFunc<IInterface>);
    /// <summary>Removes the local registration for AGUID; returns True if removed and fires OnServiceRemoved.</summary>
    function  Unregister(const AGUID: TGUID): Boolean;
    /// <summary>Resolves AGUID across this registry and its parent chain, raising EOasisServiceNotFound if missing.</summary>
    function  Get(const AGUID: TGUID): IInterface;
    /// <summary>Attempts to resolve AGUID across this registry and its parent chain without raising when absent.</summary>
    function  Resolve(const AGUID: TGUID; out AInstance: IInterface): Boolean;
    /// <summary>Checks whether AGUID is registered locally or in a parent without invoking factories.</summary>
    function  Has(const AGUID: TGUID): Boolean;
    /// <summary>Installs the post-registration hook invoked outside the write lock; concurrent calls may arrive out of order relative to map commit order.</summary>
    procedure SetOnServiceAdded(AHandler: TServiceAddedEvent);
    /// <summary>Installs the post-removal hook invoked outside the write lock; concurrent calls may arrive out of order relative to map commit order.</summary>
    procedure SetOnServiceRemoved(AHandler: TServiceRemovedEvent);
    /// <summary>Assigns the default scope owning auto-unregister cleanups for registrations; nil detaches.</summary>
    procedure SetOwnerScope(AScope: IEffectScope);
  end;

  /// <summary>Registration lifetime strategy for a service entry.</summary>
  TServiceKind = (skInstance, skLazySingleton, skTransient);

  /// <summary>Internal registry entry storing kind, ownership token, instance/memo, and optional factory.</summary>
  TServiceEntry = record
    Kind: TServiceKind;
    Token: UInt64;              { identity for fiber-cleanup "remove if still mine" }
    Instance: IInterface;       { skInstance value / skLazySingleton memo }
    Factory: TFunc<IInterface>; { skLazySingleton / skTransient }
    /// <summary>Constructs a TServiceEntry with the supplied fields.</summary>
    class function Make(AKind: TServiceKind; AToken: UInt64;
      const AInstance: IInterface; AFactory: TFunc<IInterface>): TServiceEntry; static;
  end;

  TServiceRegistry = class(TInterfacedObject, IServiceRegistry)
  strict private type
    { Weak liveness marker captured by scope cleanup closures so an external
      IEffectScope that outlives TServiceRegistry cannot dereference a freed
      Self. Same-thread destruction contract: TServiceRegistry.Destroy must run
      on the same thread that disposes owning scopes (Invalidate does not lock
      against concurrent cleanup execution). }
    IRegistryLiveness = interface
      procedure Invalidate;
      procedure RemoveEntryIfToken(const AGUID: TGUID; AToken: UInt64);
    end;
    TRegistryLiveness = class(TInterfacedObject, IRegistryLiveness)
    strict private
      FReg: TServiceRegistry;
      FAlive: Boolean;
    public
      constructor Create(AReg: TServiceRegistry);
      procedure Invalidate;
      procedure RemoveEntryIfToken(const AGUID: TGUID; AToken: UInt64);
    end;
  strict private
    FLock: TOasisRWSpinLock;
    FMap: TDictionary<TGUID, TServiceEntry>;
    FParent: IServiceRegistry;
    FOnServiceAdded: TServiceAddedEvent;
    FOnServiceRemoved: TServiceRemovedEvent;
    FOwner: IEffectScope;
    FThreadOwners: TDictionary<TThreadID, IEffectScope>;
    FNextToken: UInt64;
    FLiveness: IRegistryLiveness;
    { Commits under write lock and invokes OnServiceAdded after unlock, so
      concurrent Register/Unregister calls may deliver OnServiceAdded out of
      order relative to the actual map mutation order (P3-2); handlers must
      treat it as a hint and re-check live state via Has/Resolve. }
    procedure RegisterEntry(AKind: TServiceKind; const AGUID: TGUID;
      const AInstance: IInterface; const AFactory: TFunc<IInterface>);
    procedure RemoveEntryIfToken(const AGUID: TGUID; AToken: UInt64);
  public
    constructor Create(AParent: IServiceRegistry);
    destructor Destroy; override;
    procedure Register(const AGUID: TGUID; AInstance: IInterface);
    procedure RegisterFactory(const AGUID: TGUID; AFactory: TFunc<IInterface>);
    procedure RegisterTransient(const AGUID: TGUID; AFactory: TFunc<IInterface>);
    function  Unregister(const AGUID: TGUID): Boolean;
    function  Get(const AGUID: TGUID): IInterface;
    function  Resolve(const AGUID: TGUID; out AInstance: IInterface): Boolean;
    function  Has(const AGUID: TGUID): Boolean;
    procedure SetOnServiceAdded(AHandler: TServiceAddedEvent);
    procedure SetOnServiceRemoved(AHandler: TServiceRemovedEvent);
    procedure SetOwnerScope(AScope: IEffectScope);
    /// <summary>Overrides the owner scope for the calling thread only (used during plugin Apply); nil clears the override.</summary>
    procedure SetThreadOwnerScope(AScope: IEffectScope);
  end;

implementation

const
  CMaxBuildDepth = 16;

type
  TBuildFrame = record
    Registry: Pointer;
    Guid: TGUID;
  end;

  { Per-thread build guard: leak-free (record threadvar, no heap). A lazy
    factory resolving its own GUID on the SAME registry re-enters and hits
    the circular check; a child registry decorating a parent's same GUID has a
    distinct Registry pointer and is allowed. }
  TBuildStack = record
    Depth: Integer;
    Frames: array[0..CMaxBuildDepth - 1] of TBuildFrame;
  end;

threadvar
  FBuildStack: TBuildStack;

function BuildGuarded(ARegistry: Pointer; const AGUID: TGUID;
  const AFactory: TFunc<IInterface>): IInterface;
var
  I: Integer;
begin
  for I := 0 to FBuildStack.Depth - 1 do
    if (FBuildStack.Frames[I].Registry = ARegistry) and
       IsEqualGUID(FBuildStack.Frames[I].Guid, AGUID) then
      raise EOasisServiceFactoryError.CreateFmt(
        'Circular lazy factory build: %s', [GUIDToString(AGUID)]);
  if FBuildStack.Depth >= CMaxBuildDepth then
    raise EOasisServiceFactoryError.Create('Lazy factory build recursion too deep');
  FBuildStack.Frames[FBuildStack.Depth].Registry := ARegistry;
  FBuildStack.Frames[FBuildStack.Depth].Guid := AGUID;
  Inc(FBuildStack.Depth);
  try
    try
      Result := AFactory();   { NEVER called under the registry lock }
    except
      on EOasisServiceFactoryError do
        raise;
      on E: Exception do
        raise EOasisServiceFactoryError.CreateFmt(
          'Service factory failed for %s: %s: %s',
          [GUIDToString(AGUID), E.ClassName, E.Message]);
    end;
  finally
    Dec(FBuildStack.Depth);
  end;
end;

{ TServiceEntry }

class function TServiceEntry.Make(AKind: TServiceKind; AToken: UInt64;
  const AInstance: IInterface; AFactory: TFunc<IInterface>): TServiceEntry;
begin
  Result.Kind := AKind;
  Result.Token := AToken;
  Result.Instance := AInstance;
  Result.Factory := AFactory;
end;

{ TServiceRegistry.TRegistryLiveness }

constructor TServiceRegistry.TRegistryLiveness.Create(AReg: TServiceRegistry);
begin
  inherited Create;
  FReg := AReg;
  FAlive := True;
end;

procedure TServiceRegistry.TRegistryLiveness.Invalidate;
begin
  FAlive := False;
  FReg := nil;
end;

procedure TServiceRegistry.TRegistryLiveness.RemoveEntryIfToken(
  const AGUID: TGUID; AToken: UInt64);
begin
  if FAlive and (FReg <> nil) then
    FReg.RemoveEntryIfToken(AGUID, AToken);
end;

{ TServiceRegistry }

constructor TServiceRegistry.Create(AParent: IServiceRegistry);
begin
  inherited Create;
  FMap := TDictionary<TGUID, TServiceEntry>.Create;
  FThreadOwners := TDictionary<TThreadID, IEffectScope>.Create;
  FParent := AParent;
  FNextToken := 0;
  FLiveness := TRegistryLiveness.Create(Self);
end;

destructor TServiceRegistry.Destroy;
begin
  { Invalidate first so any external scope cleanup running after teardown
    becomes a safe no-op (same-thread destruction contract). }
  if FLiveness <> nil then
    FLiveness.Invalidate;
  { Just drop the map. Do NOT fire removal hooks here: teardown re-entrancy is
    handled by the owner scopes (fiber disposals already ran their cleanups). }
  FLiveness := nil;
  FThreadOwners.Free;
  FMap.Free;
  inherited Destroy;
end;

procedure TServiceRegistry.RegisterEntry(AKind: TServiceKind;
  const AGUID: TGUID; const AInstance: IInterface;
  const AFactory: TFunc<IInterface>);
var
  LAdded: TServiceAddedEvent;
  LOwner: IEffectScope;
  LLiveness: IRegistryLiveness;
  LEntry, LOldEntry: TServiceEntry;
  LGuid: TGUID;
  LToken: UInt64;
begin
  FLock.EnterWrite;
  try
    if FThreadOwners.Count = 0 then
      LOwner := FOwner
    else if not FThreadOwners.TryGetValue(OasisCurrentThreadID, LOwner) then
      LOwner := FOwner;
    if (LOwner <> nil) and (not LOwner.IsActive) then
      Exit;
    Inc(FNextToken);
    LEntry := TServiceEntry.Make(AKind, FNextToken, AInstance, AFactory);
    FMap.TryGetValue(AGUID, LOldEntry);
    FMap.AddOrSetValue(AGUID, LEntry);
    LAdded := FOnServiceAdded;
  finally
    FLock.LeaveWrite;
  end;
  LOldEntry := Default(TServiceEntry);
  if LOwner <> nil then
  begin
    { Capture ONLY the weak liveness marker/GUID/token (never IServiceRegistry -
      refcount cycle, never raw Self - UAF if an external scope outlives this
      registry, and never LEntry so FMap remains the sole owner of
      Instance/Factory). Same-thread destruction contract applies: Destroy must
      run on the same thread that disposes LOwner. }
    LLiveness := FLiveness;
    LGuid := AGUID;
    LToken := LEntry.Token;
    LOwner.AddCleanup(
      procedure
      begin
        LLiveness.RemoveEntryIfToken(LGuid, LToken);
      end);
  end;
  { Invoked AFTER releasing FLock.EnterWrite to avoid re-entrancy deadlocks.
    Cross-thread out-of-order window (P3-2): concurrent registrations or
    removals may invoke LAdded/LRemoved in a different order than their writes
    committed to FMap. Callbacks must re-read current state via Has/Resolve
    rather than assuming delivery order matches committed state. }
  if Assigned(LAdded) then
    LAdded(AGUID);
end;

procedure TServiceRegistry.Register(const AGUID: TGUID; AInstance: IInterface);
begin
  if AInstance = nil then
    raise EOasisError.CreateFmt(
      'Service instance cannot be nil for %s', [GUIDToString(AGUID)]);
  RegisterEntry(skInstance, AGUID, AInstance, nil);
end;

procedure TServiceRegistry.RegisterFactory(const AGUID: TGUID;
  AFactory: TFunc<IInterface>);
begin
  if not Assigned(AFactory) then
    raise EOasisServiceFactoryError.CreateFmt(
      'Service factory cannot be nil for %s', [GUIDToString(AGUID)]);
  RegisterEntry(skLazySingleton, AGUID, nil, AFactory);
end;

procedure TServiceRegistry.RegisterTransient(const AGUID: TGUID;
  AFactory: TFunc<IInterface>);
begin
  if not Assigned(AFactory) then
    raise EOasisServiceFactoryError.CreateFmt(
      'Transient service factory cannot be nil for %s', [GUIDToString(AGUID)]);
  RegisterEntry(skTransient, AGUID, nil, AFactory);
end;

function TServiceRegistry.Unregister(const AGUID: TGUID): Boolean;
var
  LRemoved: TServiceRemovedEvent;
  LOldEntry: TServiceEntry;
begin
  FLock.EnterWrite;
  try
    Result := FMap.TryGetValue(AGUID, LOldEntry);
    if Result then
    begin
      FMap.Remove(AGUID);
      LRemoved := FOnServiceRemoved;
    end;
  finally
    FLock.LeaveWrite;
  end;
  LOldEntry := Default(TServiceEntry);
  if Result and Assigned(LRemoved) then
    LRemoved(AGUID);
end;

procedure TServiceRegistry.RemoveEntryIfToken(const AGUID: TGUID; AToken: UInt64);
var
  LRemoved: TServiceRemovedEvent;
  LEntry: TServiceEntry;
begin
  FLock.EnterWrite;
  try
    if FMap.TryGetValue(AGUID, LEntry) and (LEntry.Token = AToken) then
    begin
      FMap.Remove(AGUID);
      LRemoved := FOnServiceRemoved;
    end
    else
      Exit;
  finally
    FLock.LeaveWrite;
  end;
  if Assigned(LRemoved) then
    LRemoved(AGUID);
end;

function TServiceRegistry.Get(const AGUID: TGUID): IInterface;
begin
  if not Resolve(AGUID, Result) then
    raise EOasisServiceNotFound.CreateFmt('Service not found: %s', [GUIDToString(AGUID)]);
end;

function TServiceRegistry.Resolve(const AGUID: TGUID; out AInstance: IInterface): Boolean;
var
  LEntry, LNow: TServiceEntry;
  LBuilt, LWinner: IInterface;
  LFound: Boolean;
begin
  LFound := False;
  { hot path: shared read lock - concurrent lookups do not block each other }
  FLock.EnterRead;
  try
    if FMap.TryGetValue(AGUID, LEntry) then
    begin
      LFound := True;
      if LEntry.Kind = skInstance then
      begin
        AInstance := LEntry.Instance;
        Exit(True);
      end;
      if (LEntry.Kind = skLazySingleton) and (LEntry.Instance <> nil) then
      begin
        AInstance := LEntry.Instance;   { memoized already }
        Exit(True);
      end;
    end;
  finally
    FLock.LeaveRead;
  end;
  if not LFound then
  begin
    if FParent = nil then
      Exit(False);
    { parent delegation with NO local lock held: a parent-side factory must
      never build under the child's read lock (plan global constraint) }
    Exit(FParent.Resolve(AGUID, AInstance));
  end;
  { factory entries: build WITHOUT holding the lock; thread-local circular guard }
  LBuilt := BuildGuarded(Self, AGUID, LEntry.Factory);
  { a factory returning nil would memoize "no progress" (rebuilding on every
    resolve) and hand callers a True/nil pair - treat it as the error it is }
  if LBuilt = nil then
    raise EOasisServiceFactoryError.CreateFmt(
      'Service factory returned nil for %s', [GUIDToString(AGUID)]);
  LWinner := nil;
  if LEntry.Kind = skLazySingleton then
  begin
    FLock.EnterWrite;
    try
      { Memoize only if OUR registration is still current (token match
        against the FIRST read's token) - a newer overwrite must not be
        clobbered by an older factory's late build. If the SAME registration
        already carries a memo (a racing resolve won while we were building),
        converge on the winner's instance instead of returning our duplicate
        build - every caller of one registration sees one singleton. The
        losing build is released outside the spinlock. }
      if FMap.TryGetValue(AGUID, LNow) and (LNow.Token = LEntry.Token) then
      begin
        if LNow.Instance = nil then
          FMap.AddOrSetValue(AGUID,
            TServiceEntry.Make(LEntry.Kind, LEntry.Token, LBuilt, LEntry.Factory))
        else
          LWinner := LNow.Instance;
      end;
    finally
      FLock.LeaveWrite;
    end;
    if LWinner <> nil then
    begin
      LBuilt := LWinner;
      LWinner := nil;
    end;
    LNow := Default(TServiceEntry);
  end;
  AInstance := LBuilt;
  Result := True;
end;

function TServiceRegistry.Has(const AGUID: TGUID): Boolean;
begin
  { EXISTENCE check only - a factory must NEVER be triggered by Has/DepsSatisfied
    (spec 4.2/F1). For skInstance this is behaviorally identical to the old
    Resolve-based implementation. }
  FLock.EnterRead;
  try
    Result := FMap.ContainsKey(AGUID);
  finally
    FLock.LeaveRead;
  end;
  if (not Result) and (FParent <> nil) then
    Result := FParent.Has(AGUID);
end;

procedure TServiceRegistry.SetOnServiceAdded(AHandler: TServiceAddedEvent);
var
  LOld: TServiceAddedEvent;
begin
  FLock.EnterWrite;
  try
    LOld := FOnServiceAdded;
    FOnServiceAdded := AHandler;
  finally
    FLock.LeaveWrite;
  end;
  LOld := nil;
end;

procedure TServiceRegistry.SetOnServiceRemoved(AHandler: TServiceRemovedEvent);
var
  LOld: TServiceRemovedEvent;
begin
  FLock.EnterWrite;
  try
    LOld := FOnServiceRemoved;
    FOnServiceRemoved := AHandler;
  finally
    FLock.LeaveWrite;
  end;
  LOld := nil;
end;

procedure TServiceRegistry.SetOwnerScope(AScope: IEffectScope);
var
  LOld: IEffectScope;
begin
  FLock.EnterWrite;
  try
    LOld := FOwner;
    FOwner := AScope;
  finally
    FLock.LeaveWrite;
  end;
  LOld := nil;
end;

procedure TServiceRegistry.SetThreadOwnerScope(AScope: IEffectScope);
var
  LThreadID: TThreadID;
  LOldOwner: IEffectScope;
begin
  LThreadID := OasisCurrentThreadID;
  FLock.EnterWrite;
  try
    FThreadOwners.TryGetValue(LThreadID, LOldOwner);
    if AScope <> nil then
      FThreadOwners.AddOrSetValue(LThreadID, AScope)
    else
      FThreadOwners.Remove(LThreadID);
  finally
    FLock.LeaveWrite;
  end;
  LOldOwner := nil;
end;

end.
