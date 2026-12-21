unit Oasis.Events;

{ Oasis framework - event bus. Emit/Serial are synchronous, in registration
  order, with per-listener fault isolation (failures aggregate into
  EOasisEventError). Waterfall is around-middleware: a listener that does not
  call Next short-circuits the chain. On() attaches auto-unsubscription to an
  IEffectScope so listeners are reclaimed when their owner unloads. Emit
  bubbles to the parent bus (Fork support).

  PERFORMANCE DESIGN (perf pass, see spec §19): each event key maps to an
  IMMUTABLE listener array (copy-on-write). Dispatch (Emit/Waterfall) copies
  the array reference out under a short spin lock - no allocation, no list
  copy per dispatch - then iterates lock-free (the local dynarray reference
  keeps the snapshot alive even if a writer swaps in a new array).
  Mutations (On/RemoveListener) rebuild the array for that key only. The lock
  is TOasisSpinLock (user-mode, a few cycles) instead of a kernel
  TCriticalSection. }

interface

uses
  System.SysUtils, System.Rtti, System.Generics.Collections,
  Oasis.Types, Oasis.Errors, Oasis.Effects, Oasis.Spin;

type
  /// <summary>Hierarchical copy-on-write event bus supporting Emit, Serial, Waterfall, Bail, and typed TValue dispatch.</summary>
  IEventBus = interface
    ['{C3D4E5F6-A7B8-4C9D-0E1F-2A3B4C5D6E7F}']
    /// <summary>Registers an Emit/Serial listener; returns an idempotent disposer bound to the active owner scope.</summary>
    function On(const AEvent: TEventKey; AHandler: TEventHandler): TDisposer;
    /// <summary>Registers a Waterfall middleware listener; returns an idempotent disposer bound to the active owner scope.</summary>
    function OnWaterfall(const AEvent: TEventKey;
                         AHandler: TWaterfallHandler): TDisposer;
    /// <summary>Registers a Bail listener; returns an idempotent disposer bound to the active owner scope.</summary>
    function OnBail(const AEvent: TEventKey;
                    AHandler: TBailHandler): TDisposer;
    /// <summary>Registers a typed TValue listener; returns an idempotent disposer bound to the active owner scope.</summary>
    function OnValue(const AEvent: TEventKey;
                     AHandler: TValueHandler): TDisposer;

    /// <summary>Synchronously invokes matching listeners in registration order, bubbles to the parent bus, and aggregates errors into EOasisEventError.</summary>
    /// <remarks>In-flight snapshot semantics (P3-1): captures an immutable listener array snapshot at entry and iterates lock-free. Listeners added or removed during dispatch do not affect the current Emit call; changes take effect on subsequent dispatches. Serial, EmitValue, Bail, and Waterfall share this snapshot behavior.</remarks>
    procedure Emit(const AEvent: TEventKey; const AArgs: array of const);
    /// <summary>Synchronous alias of Emit retained for API parity with Cordis.</summary>
    procedure Serial(const AEvent: TEventKey; const AArgs: array of const);
    /// <summary>Runs Waterfall middleware listeners against an in-flight snapshot; returns True if the chain reached the end or False if short-circuited.</summary>
    function  Waterfall(const AEvent: TEventKey; const AArgs: array of const): Boolean;
    /// <summary>Runs Bail listeners in registration order with fault isolation; returns the first truthy result (OasisIsTruthy) and stops the chain.</summary>
    /// <remarks>Earlier isolated exceptions are suppressed if a later listener or parent bus yields a truthy value; otherwise raises aggregated EOasisEventError (or returns TValue.Empty when no errors occurred).</remarks>
    function  Bail(const AEvent: TEventKey; const AArgs: array of const): TValue;
    /// <summary>Dispatches a TValue payload to OnValue listeners using an in-flight snapshot and bubbles to the parent bus.</summary>
    procedure EmitValue(const AEvent: TEventKey; const AValue: TValue);
    /// <summary>Removes the listener registered under AToken for AEvent (idempotent).</summary>
    procedure RemoveListener(const AEvent: TEventKey; AToken: Integer);
    /// <summary>Reassigns the scope owning auto-unsubscribe cleanups (used by reload to rewire listeners to a fresh scope).</summary>
    procedure SetOwnerScope(AScope: IEffectScope);
  end;

  TEventBus = class(TInterfacedObject, IEventBus)
  strict private type
    TListenerKind = (lkEmit, lkWaterfall, lkBail, lkValue);
    TListener = record
      Token: Integer;
      Kind: TListenerKind;
      Emit: TEventHandler;
      Waterfall: TWaterfallHandler;
      Bail: TBailHandler;
      Value: TValueHandler;
    end;
    TListenerArray = TArray<TListener>;
    { Refcounted waterfall state so an asynchronously-stashed Next callback
      cannot access a freed object after Waterfall returns. }
    IWfState = interface
      function  GetReachedEnd: Boolean;
      procedure SetReachedEnd(AValue: Boolean);
      function  GetFinished: Boolean;
      procedure SetFinished(AValue: Boolean);
      function  CanContinue: Boolean;
      property  ReachedEnd: Boolean read GetReachedEnd write SetReachedEnd;
      property  Finished: Boolean read GetFinished write SetFinished;
    end;
    TWfState = class(TInterfacedObject, IWfState)
    strict private
      FReachedEnd: Boolean;
      FFinished: Integer;
      FOwnerThreadID: TThreadID;
      function  GetReachedEnd: Boolean;
      procedure SetReachedEnd(AValue: Boolean);
      function  GetFinished: Boolean;
      procedure SetFinished(AValue: Boolean);
    public
      constructor Create;
      function  CanContinue: Boolean;
    end;
  strict private
    FLock: TOasisSpinLock;
    FOwner: IEffectScope;
    FThreadOwners: TDictionary<TThreadID, IEffectScope>;
    FParent: IEventBus;
    FListeners: TDictionary<TEventKey, TListenerArray>;
    FNextToken: Integer;
    function CurrentOwnerScope: IEffectScope;
    function AppendListener(const AEvent: TEventKey;
      const AListener: TListener; out AOwner: IEffectScope): Integer;
    function Subscribe(const AEvent: TEventKey;
      const AListener: TListener): TDisposer;
    function SnapshotListeners(const AEvent: TEventKey): TListenerArray;
    procedure WaterfallRun(const AEvent: TEventKey; const AArr: TListenerArray;
      const AArgs: TArray<TVarRec>; AFrom: Integer; const AState: IWfState);
  public
    constructor Create(AOwner: IEffectScope; AParent: IEventBus);
    destructor Destroy; override;
    function On(const AEvent: TEventKey; AHandler: TEventHandler): TDisposer;
    function OnWaterfall(const AEvent: TEventKey;
                         AHandler: TWaterfallHandler): TDisposer;
    function OnBail(const AEvent: TEventKey;
                    AHandler: TBailHandler): TDisposer;
    function OnValue(const AEvent: TEventKey;
                     AHandler: TValueHandler): TDisposer;
    procedure Emit(const AEvent: TEventKey; const AArgs: array of const);
    procedure Serial(const AEvent: TEventKey; const AArgs: array of const);
    function  Waterfall(const AEvent: TEventKey; const AArgs: array of const): Boolean;
    function  Bail(const AEvent: TEventKey; const AArgs: array of const): TValue;
    procedure EmitValue(const AEvent: TEventKey; const AValue: TValue);
    procedure RemoveListener(const AEvent: TEventKey; AToken: Integer);
    procedure SetOwnerScope(AScope: IEffectScope); virtual;
    /// <summary>Overrides the owner scope for the calling thread only (used during plugin Apply); nil clears the override.</summary>
    procedure SetThreadOwnerScope(AScope: IEffectScope); virtual;
  end;

implementation

uses
  System.SyncObjs;

function CopyVarRecs(const AArgs: array of const): TArray<TVarRec>;
var
  I: Integer;
begin
  SetLength(Result, Length(AArgs));
  for I := 0 to High(AArgs) do
    Result[I] := AArgs[I];
end;

{ TEventBus.TWfState }

constructor TEventBus.TWfState.Create;
begin
  inherited Create;
  FOwnerThreadID := OasisCurrentThreadID;
  FFinished := 0;
end;

function TEventBus.TWfState.GetReachedEnd: Boolean;
begin
  Result := FReachedEnd;
end;

procedure TEventBus.TWfState.SetReachedEnd(AValue: Boolean);
begin
  FReachedEnd := AValue;
end;

function TEventBus.TWfState.GetFinished: Boolean;
begin
  Result := TInterlocked.CompareExchange(FFinished, 0, 0) <> 0;
end;

procedure TEventBus.TWfState.SetFinished(AValue: Boolean);
begin
  if AValue then
    TInterlocked.Exchange(FFinished, 1)
  else
    TInterlocked.Exchange(FFinished, 0);
end;

function TEventBus.TWfState.CanContinue: Boolean;
begin
  Result := (TInterlocked.CompareExchange(FFinished, 0, 0) = 0) and
    (OasisCurrentThreadID = FOwnerThreadID);
end;

{ TEventBus }

constructor TEventBus.Create(AOwner: IEffectScope; AParent: IEventBus);
begin
  inherited Create;
  FOwner := AOwner;
  FThreadOwners := TDictionary<TThreadID, IEffectScope>.Create;
  FParent := AParent;
  FListeners := TDictionary<TEventKey, TListenerArray>.Create;
  FNextToken := 1;
end;

destructor TEventBus.Destroy;
begin
  FThreadOwners.Free;
  FListeners.Free;
  inherited Destroy;
end;

function TEventBus.CurrentOwnerScope: IEffectScope;
begin
  FLock.Enter;
  try
    if FThreadOwners.Count = 0 then
      Result := FOwner
    else if not FThreadOwners.TryGetValue(OasisCurrentThreadID, Result) then
      Result := FOwner;
  finally
    FLock.Leave;
  end;
end;

function TEventBus.AppendListener(const AEvent: TEventKey;
  const AListener: TListener; out AOwner: IEffectScope): Integer;
var
  LArr: TListenerArray;
begin
  { mutation path: rebuild the key's immutable array (copy-on-write) and read
    FOwner under the same spin lock so it never races with SetOwnerScope. }
  FLock.Enter;
  try
    if not FListeners.TryGetValue(AEvent, LArr) then
      LArr := nil;
    SetLength(LArr, Length(LArr) + 1);
    Result := FNextToken;
    Inc(FNextToken);
    LArr[High(LArr)] := AListener;
    LArr[High(LArr)].Token := Result;
    FListeners.AddOrSetValue(AEvent, LArr);
    if FThreadOwners.Count = 0 then
      AOwner := FOwner
    else if not FThreadOwners.TryGetValue(OasisCurrentThreadID, AOwner) then
      AOwner := FOwner;
  finally
    FLock.Leave;
  end;
end;

function TEventBus.SnapshotListeners(const AEvent: TEventKey): TListenerArray;
begin
  FLock.Enter;
  try
    if not FListeners.TryGetValue(AEvent, Result) then
      Result := nil;
  finally
    FLock.Leave;
  end;
end;

function TEventBus.Subscribe(const AEvent: TEventKey;
  const AListener: TListener): TDisposer;
var
  LToken: Integer;
  LOwner: IEffectScope;
  LSelf: IEventBus;
  LEvent: TEventKey;
  LUnsub: TDisposer;
begin
  LOwner := CurrentOwnerScope;
  if (LOwner <> nil) and (not LOwner.IsActive) then
    Exit(OasisMakeDisposer(nil));
  LToken := AppendListener(AEvent, AListener, LOwner);
  { Capture the bus as its INTERFACE so the cleanup keeps it alive even if the
    bus variable is released before the owning scope (bus<->scope cycle is
    broken by the scope's Dispose). When LOwner=nil, OasisMakeDisposer only
    fires LUnsub if the caller invokes the returned disposer manually. }
  LSelf := Self;
  LEvent := AEvent;
  LUnsub := procedure
            begin
              LSelf.RemoveListener(LEvent, LToken);
            end;
  if LOwner <> nil then
    Result := LOwner.AddCleanup(LUnsub)
  else
    Result := OasisMakeDisposer(LUnsub);
end;

function TEventBus.On(const AEvent: TEventKey;
  AHandler: TEventHandler): TDisposer;
var
  LListener: TListener;
begin
  if not Assigned(AHandler) then
    raise EOasisError.Create('Event handler cannot be nil');
  LListener := Default(TListener);
  LListener.Kind := lkEmit;
  LListener.Emit := AHandler;
  Result := Subscribe(AEvent, LListener);
end;

function TEventBus.OnWaterfall(const AEvent: TEventKey;
  AHandler: TWaterfallHandler): TDisposer;
var
  LListener: TListener;
begin
  if not Assigned(AHandler) then
    raise EOasisError.Create('Waterfall handler cannot be nil');
  LListener := Default(TListener);
  LListener.Kind := lkWaterfall;
  LListener.Waterfall := AHandler;
  Result := Subscribe(AEvent, LListener);
end;

function TEventBus.OnBail(const AEvent: TEventKey;
  AHandler: TBailHandler): TDisposer;
var
  LListener: TListener;
begin
  if not Assigned(AHandler) then
    raise EOasisError.Create('Bail handler cannot be nil');
  LListener := Default(TListener);
  LListener.Kind := lkBail;
  LListener.Bail := AHandler;
  Result := Subscribe(AEvent, LListener);
end;

function TEventBus.OnValue(const AEvent: TEventKey;
  AHandler: TValueHandler): TDisposer;
var
  LListener: TListener;
begin
  if not Assigned(AHandler) then
    raise EOasisError.Create('Value handler cannot be nil');
  LListener := Default(TListener);
  LListener.Kind := lkValue;
  LListener.Value := AHandler;
  Result := Subscribe(AEvent, LListener);
end;

function TEventBus.Bail(const AEvent: TEventKey;
  const AArgs: array of const): TValue;
var
  LArr: TListenerArray;
  LIndex: Integer;
  LCandidate: TValue;
  LErrors: TOasisErrorBag;
  LMsg: string;
begin
  Result := TValue.Empty;
  LArr := SnapshotListeners(AEvent);
  LErrors := Default(TOasisErrorBag);
  for LIndex := 0 to High(LArr) do
    if LArr[LIndex].Kind = lkBail then
    try
      LCandidate := LArr[LIndex].Bail(AArgs);
      if OasisIsTruthy(LCandidate) then
        Exit(LCandidate);   { first truthy result wins - stop the chain }
    except
      on E: Exception do
        LErrors.Add(E);
    end;
  if FParent <> nil then
  try
    LCandidate := FParent.Bail(AEvent, AArgs);
    if OasisIsTruthy(LCandidate) then
      Exit(LCandidate);
  except
    on E: EOasisEventError do
      for LMsg in E.Messages do
        LErrors.Add(LMsg);
    on E: Exception do
      LErrors.Add(E);
  end;
  if LErrors.HasErrors then
    raise EOasisEventError.Create(LErrors.ToArray);
end;

procedure TEventBus.EmitValue(const AEvent: TEventKey; const AValue: TValue);
var
  LArr: TListenerArray;
  I: Integer;
  LErrors: TOasisErrorBag;
  LMsg: string;
begin
  LArr := SnapshotListeners(AEvent);
  LErrors := Default(TOasisErrorBag);
  for I := 0 to High(LArr) do
    if LArr[I].Kind = lkValue then
    try
      LArr[I].Value(AValue);
    except
      on E: Exception do
        LErrors.Add(E);
    end;
  if FParent <> nil then
  try
    FParent.EmitValue(AEvent, AValue);
  except
    on E: EOasisEventError do
      for LMsg in E.Messages do
        LErrors.Add(LMsg);
    on E: Exception do
      LErrors.Add(E);
  end;
  if LErrors.HasErrors then
    raise EOasisEventError.Create(LErrors.ToArray);
end;

procedure TEventBus.RemoveListener(const AEvent: TEventKey; AToken: Integer);
var
  LArr, LNew: TListenerArray;
  I, J, LFound: Integer;
begin
  FLock.Enter;
  try
    if not FListeners.TryGetValue(AEvent, LArr) then
      Exit;
    LFound := -1;
    for I := 0 to High(LArr) do
      if LArr[I].Token = AToken then
      begin
        LFound := I;
        Break;
      end;
    if LFound < 0 then
      Exit;
    if Length(LArr) = 1 then
      FListeners.Remove(AEvent)
    else
    begin
      SetLength(LNew, Length(LArr) - 1);
      J := 0;
      for I := 0 to High(LArr) do
        if I <> LFound then
        begin
          LNew[J] := LArr[I];
          Inc(J);
        end;
      FListeners.AddOrSetValue(AEvent, LNew);
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TEventBus.SetOwnerScope(AScope: IEffectScope);
var
  LOld: IEffectScope;
begin
  FLock.Enter;
  try
    LOld := FOwner;
    FOwner := AScope;
  finally
    FLock.Leave;
  end;
  LOld := nil;
end;

procedure TEventBus.SetThreadOwnerScope(AScope: IEffectScope);
var
  LThreadID: TThreadID;
  LOldOwner: IEffectScope;
begin
  LThreadID := OasisCurrentThreadID;
  FLock.Enter;
  try
    FThreadOwners.TryGetValue(LThreadID, LOldOwner);
    if AScope <> nil then
      FThreadOwners.AddOrSetValue(LThreadID, AScope)
    else
      FThreadOwners.Remove(LThreadID);
  finally
    FLock.Leave;
  end;
  LOldOwner := nil;
end;

procedure TEventBus.Emit(const AEvent: TEventKey; const AArgs: array of const);
var
  LArr: TListenerArray;
  I: Integer;
  LErrors: TOasisErrorBag;
  LMsg: string;
begin
  { In-flight snapshot dispatch (P3-1): copy the immutable dynarray reference
    out under the lock (refcount bump only), then iterate lock-free. Additions
    or removals during dispatch affect only future Emit calls, never this one. }
  LArr := SnapshotListeners(AEvent);
  LErrors := Default(TOasisErrorBag);
  for I := 0 to High(LArr) do
    if LArr[I].Kind = lkEmit then
    try
      LArr[I].Emit(AArgs);
    except
      on E: Exception do
        LErrors.Add(E);
    end;

  if FParent <> nil then
  try
    FParent.Emit(AEvent, AArgs);
  except
    on E: EOasisEventError do
      for LMsg in E.Messages do
        LErrors.Add(LMsg);
    on E: Exception do
      LErrors.Add(E);
  end;

  if LErrors.HasErrors then
    raise EOasisEventError.Create(LErrors.ToArray);
end;

procedure TEventBus.Serial(const AEvent: TEventKey; const AArgs: array of const);
begin
  { Synchronous in Delphi: identical to Emit, kept for API parity with Cordis. }
  Emit(AEvent, AArgs);
end;

function TEventBus.Waterfall(const AEvent: TEventKey;
  const AArgs: array of const): Boolean;
var
  LArr: TListenerArray;
  LState: IWfState;
begin
  LArr := SnapshotListeners(AEvent);
  LState := TWfState.Create;
  LState.ReachedEnd := False;
  LState.Finished := False;
  try
    try
      WaterfallRun(AEvent, LArr, CopyVarRecs(AArgs), 0, LState);
      Result := LState.ReachedEnd;
    except
      on E: EOasisEventError do
        raise;
      on E: Exception do
        raise EOasisEventError.Create([E.ClassName + ': ' + E.Message]);
    end;
  finally
    LState.Finished := True;
  end;
end;

procedure TEventBus.WaterfallRun(const AEvent: TEventKey;
  const AArr: TListenerArray; const AArgs: TArray<TVarRec>; AFrom: Integer;
  const AState: IWfState);
var
  I, LNextIdx: Integer;
  LCalledNext: Integer;
  LNext: TWaterfallNext;
begin
  { class-method recursion: anonymous Next callbacks may capture Self and
    local vars, but never a nested procedure (E2555) }
  I := AFrom;
  while (I <= High(AArr)) and not AState.ReachedEnd do
  begin
    if AArr[I].Kind = lkWaterfall then
    begin
      LNextIdx := I + 1;
      LCalledNext := 0;
      LNext := procedure(const ANextArgs: array of const)
               begin
                 if (not AState.CanContinue) or
                    (TInterlocked.CompareExchange(LCalledNext, 1, 0) <> 0) then
                   Exit;
                 WaterfallRun(AEvent, AArr, CopyVarRecs(ANextArgs), LNextIdx, AState);
               end;
      AArr[I].Waterfall(AArgs, LNext);
      { Whether the handler delegated (Next recursed into the rest of the
        chain in a nested frame) or vetoed, THIS frame must not resume its
        loop - resuming would re-run every remaining listener once per
        ancestor frame. Discovered by the VclShowroom selftest counters. }
      Exit;
    end;
    Inc(I);
  end;
  if FParent <> nil then
    AState.ReachedEnd := FParent.Waterfall(AEvent, AArgs)
  else
    AState.ReachedEnd := True;
end;

end.
