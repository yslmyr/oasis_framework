unit Oasis.Effects;

{ Oasis framework - reversible effect scopes. A scope is a LIFO stack of cleanup
  callbacks. Dispose pops in reverse order. A cleanup raising does NOT abort the
  rest; failures are aggregated into EOasisDisposeError. Manual early dispose via
  the returned TDisposer is idempotent and claims the entry so Dispose won't
  double-run it.

  PERFORMANCE DESIGN (perf pass, see spec §19): the lock is TOasisSpinLock -
  these critical sections are a few instructions (push/pop/claim) and never
  held while user cleanup code runs. }

interface

uses
  System.SysUtils, System.Generics.Collections,
  Oasis.Types, Oasis.Errors, Oasis.Spin;

type
  /// <summary>Reversible LIFO scope of cleanup callbacks and retained interface references.</summary>
  IEffectScope = interface
    ['{A1B2C3D4-E5F6-4A7B-8C9D-0E1F2A3B4C5D}']
    /// <summary>Returns True while this scope has not been disposed.</summary>
    function IsActive: Boolean;
    /// <summary>Runs AEffect immediately and registers its returned cleanup callback.</summary>
    function Add(AEffect: TEffectFn): TDisposer;
    /// <summary>Registers ACleanup to run on Dispose (or immediately if already disposed); returns an idempotent early disposer.</summary>
    function AddCleanup(ACleanup: TDisposer): TDisposer;
    /// <summary>Retains AObj until Dispose releases it without allocating a cleanup closure.</summary>
    procedure AddDisposable(AObj: IInterface);
    /// <summary>Runs remaining cleanups in LIFO order without holding the lock, aggregating failures into EOasisDisposeError.</summary>
    procedure Dispose;
  end;

  /// <summary>Default thread-safe IEffectScope implementation backed by TOasisSpinLock.</summary>
  TEffectScope = class(TInterfacedObject, IEffectScope)
  private type
    { Refcounted, atomically-claimed cleanup slot so a returned TDisposer can
      outlive scope teardown safely without dangling pointers. }
    IEffectEntry = interface
      function TryClaim(out ACleanup: TDisposer): Boolean;
      function IsClaimed: Boolean;
    end;
  strict private
    FLock: TOasisSpinLock;
    FEntries: TList<IEffectEntry>;
    FCompactThreshold: Integer;
    FDisposed: Boolean;
    procedure CompactLocked;
    procedure PushEntry(const AEntry: IEffectEntry);
    function TryPop(out AEntry: IEffectEntry): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    function IsActive: Boolean;
    /// <summary>Returns the current count of queued (not yet popped or compacted) entries.</summary>
    function EntryCount: Integer;
    function Add(AEffect: TEffectFn): TDisposer;
    function AddCleanup(ACleanup: TDisposer): TDisposer;
    procedure AddDisposable(AObj: IInterface);
    procedure Dispose;
  end;

/// <summary>Wraps an arbitrary cleanup closure into a thread-safe, idempotent TDisposer.</summary>
function OasisMakeDisposer(ACleanup: TDisposer): TDisposer;

implementation

uses
  System.SyncObjs;

type
  TEffectEntry = class(TInterfacedObject, TEffectScope.IEffectEntry)
  strict private
    FClaimed: Integer;
    FCleanup: TDisposer;
  public
    constructor Create(const ACleanup: TDisposer);
    function TryClaim(out ACleanup: TDisposer): Boolean;
    function IsClaimed: Boolean;
  end;

  { Lightweight disposable slot holding FObj directly without allocating an
    extra cleanup closure or returned disposer wrapper. }
  TDisposableEntry = class(TInterfacedObject, TEffectScope.IEffectEntry)
  strict private
    FClaimed: Integer;
    FObj: IInterface;
  public
    constructor Create(const AObj: IInterface);
    function TryClaim(out ACleanup: TDisposer): Boolean;
    function IsClaimed: Boolean;
  end;

function MakeEntryDisposer(const AEntry: TEffectScope.IEffectEntry): TDisposer;
begin
  { Standalone factory so the closure captures ONLY AEntry (not TEffectScope). }
  Result := procedure
            var
              LCleanup: TDisposer;
            begin
              if AEntry.TryClaim(LCleanup) and Assigned(LCleanup) then
                LCleanup();
            end;
end;

function OasisMakeDisposer(ACleanup: TDisposer): TDisposer;
begin
  Result := MakeEntryDisposer(TEffectEntry.Create(ACleanup));
end;

{ TEffectEntry }

constructor TEffectEntry.Create(const ACleanup: TDisposer);
begin
  inherited Create;
  FCleanup := ACleanup;
  FClaimed := 0;
end;

function TEffectEntry.TryClaim(out ACleanup: TDisposer): Boolean;
begin
  { 0 = live, 1 = claiming (FCleanup still clearing), 2 = claimed and cleared }
  Result := TInterlocked.CompareExchange(FClaimed, 1, 0) = 0;
  if Result then
  begin
    ACleanup := FCleanup;
    FCleanup := nil;   { drop captured references immediately on claim }
    TInterlocked.Exchange(FClaimed, 2);
  end
  else
    ACleanup := nil;
end;

function TEffectEntry.IsClaimed: Boolean;
begin
  Result := TInterlocked.CompareExchange(FClaimed, 0, 0) = 2;
end;

{ TDisposableEntry }

constructor TDisposableEntry.Create(const AObj: IInterface);
begin
  inherited Create;
  FObj := AObj;
  FClaimed := 0;
end;

function TDisposableEntry.TryClaim(out ACleanup: TDisposer): Boolean;
var
  LObj: IInterface;
begin
  ACleanup := nil;
  Result := TInterlocked.CompareExchange(FClaimed, 1, 0) = 0;
  if Result then
  begin
    LObj := FObj;
    FObj := nil;
    TInterlocked.Exchange(FClaimed, 2);
    LObj := nil;
  end;
end;

function TDisposableEntry.IsClaimed: Boolean;
begin
  Result := TInterlocked.CompareExchange(FClaimed, 0, 0) = 2;
end;

{ TEffectScope }

constructor TEffectScope.Create;
begin
  inherited Create;
  FEntries := TList<IEffectEntry>.Create;
  FCompactThreshold := 64;
end;

destructor TEffectScope.Destroy;
begin
  try
    try
      Dispose;
    except
      on EOasisDisposeError do ;
    end;
  finally
    FEntries.Free;
    inherited Destroy;
  end;
end;

function TEffectScope.IsActive: Boolean;
begin
  FLock.Enter;
  try
    Result := not FDisposed;
  finally
    FLock.Leave;
  end;
end;

function TEffectScope.EntryCount: Integer;
begin
  FLock.Enter;
  try
    Result := FEntries.Count;
  finally
    FLock.Leave;
  end;
end;

procedure TEffectScope.CompactLocked;
var
  LRead, LWrite: Integer;
begin
  LWrite := 0;
  for LRead := 0 to FEntries.Count - 1 do
    if not FEntries[LRead].IsClaimed then
    begin
      if LWrite <> LRead then
        FEntries[LWrite] := FEntries[LRead];
      Inc(LWrite);
    end;
  if LWrite < FEntries.Count then
    FEntries.DeleteRange(LWrite, FEntries.Count - LWrite);
  if FEntries.Count * 2 > 64 then
    FCompactThreshold := FEntries.Count * 2
  else
    FCompactThreshold := 64;
end;

procedure TEffectScope.PushEntry(const AEntry: IEffectEntry);
var
  LRunNow: Boolean;
  LCleanup: TDisposer;
begin
  LRunNow := False;
  FLock.Enter;
  try
    if FDisposed then
      LRunNow := True
    else
    begin
      while (FEntries.Count > 0) and FEntries[FEntries.Count - 1].IsClaimed do
        FEntries.Delete(FEntries.Count - 1);
      if FEntries.Count >= FCompactThreshold then
        CompactLocked;
      FEntries.Add(AEntry);
    end;
  finally
    FLock.Leave;
  end;
  if LRunNow and AEntry.TryClaim(LCleanup) and Assigned(LCleanup) then
    LCleanup();   { already torn down: run OUTSIDE the spin lock }
end;

function TEffectScope.TryPop(out AEntry: IEffectEntry): Boolean;
var
  LLast: Integer;
begin
  FLock.Enter;
  try
    LLast := FEntries.Count - 1;
    Result := LLast >= 0;
    if Result then
    begin
      AEntry := FEntries[LLast];
      FEntries.Delete(LLast);
    end;
  finally
    FLock.Leave;
  end;
end;

function TEffectScope.Add(AEffect: TEffectFn): TDisposer;
var
  LCleanup: TDisposer;
begin
  if Assigned(AEffect) then
    LCleanup := AEffect()
  else
    LCleanup := nil;
  Result := AddCleanup(LCleanup);
end;

function TEffectScope.AddCleanup(ACleanup: TDisposer): TDisposer;
var
  LEntry: IEffectEntry;
begin
  LEntry := TEffectEntry.Create(ACleanup);
  PushEntry(LEntry);
  Result := MakeEntryDisposer(LEntry);
end;

procedure TEffectScope.AddDisposable(AObj: IInterface);
var
  LEntry: IEffectEntry;
begin
  if AObj = nil then
    Exit;
  LEntry := TDisposableEntry.Create(AObj);
  PushEntry(LEntry);
end;

procedure TEffectScope.Dispose;
var
  LErrors: TOasisErrorBag;
  LEntry: IEffectEntry;
  LCleanup: TDisposer;
begin
  FLock.Enter;
  try
    if FDisposed then
      Exit;
    FDisposed := True;
  finally
    FLock.Leave;
  end;

  LErrors := Default(TOasisErrorBag);
  while TryPop(LEntry) do
  try
    if LEntry.TryClaim(LCleanup) and Assigned(LCleanup) then
      LCleanup();   { runs WITHOUT the lock held }
  except
    on E: Exception do
      LErrors.Add(E);
  end;

  if LErrors.HasErrors then
    raise EOasisDisposeError.Create(LErrors.ToArray);
end;

end.
