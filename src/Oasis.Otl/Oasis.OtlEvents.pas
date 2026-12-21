unit Oasis.OtlEvents;

{ Oasis framework - phase 2: async event bus backed by OmniThreadLibrary.
  TAsyncEventBus inherits the synchronous TEventBus (reusing On/Emit/Serial/
  Waterfall + the token-based auto-unsubscribe) and adds async handlers that run
  on the OTL thread pool. Parallel runs them concurrently (fork-join via
  IOmniFuture<T>.Value); SerialAsync runs them sequentially.

  Phase-2 refinements over the spec (forced by OTL reality, same 'spec-meets-
  reality' pattern as the MVP):
    - TAsyncEventHandler is a procedure (not a function returning IOmniFuture):
      OTL futures are generic and the framework wraps each listener in a future
      itself, which is far more ergonomic.
    - Parallel/SerialAsync return Integer (count run) and block until complete.
      The parallelism is in concurrent listener execution on the pool — the
      actual value Cordis 'parallel' provides. A non-blocking IOmniFuture<Integer>
      variant is a future refinement.
    - DEADLOCK RED-LINE: Because Parallel and SerialAsync block the calling
      thread until all futures complete, NEVER call IUIInvoker.Sync (or
      TThread.Synchronize) from an async listener while the main/UI thread is
      blocked inside Parallel or SerialAsync - that causes an immediate
      deadlock. Use IUIInvoker.Queue instead (or call Parallel/SerialAsync from
      a background thread).
  Like the sync bus, an OnAsync registration creates a bus<->owner-scope
  reference cycle broken by calling the scope's Dispose.

  PERF PASS (spec §19): async listeners are stored per key as IMMUTABLE arrays
  (copy-on-write) guarded by a spin lock - Parallel/SerialAsync copy the array
  reference out once and iterate lock-free (no per-dispatch TList allocation). }

interface

uses
  System.SysUtils, System.Generics.Collections,
  OtlParallel,
  Oasis.Types, Oasis.Errors, Oasis.Effects, Oasis.Events, Oasis.Spin,
  Oasis.Context;

type
  /// <summary>Asynchronous event listener executed on the OmniThreadLibrary thread pool.</summary>
  TAsyncEventHandler = reference to procedure(const AArgs: array of const);

  /// <summary>Event bus extending IEventBus with OTL-backed asynchronous dispatch.</summary>
  IAsyncEventBus = interface(IEventBus)
    ['{1A2B3C4D-5E6F-4A7B-8C9D-0F1E2A3B4C5E}']
    /// <summary>Subscribes AHandler for AEvent and returns an idempotent disposer tied to the current owner scope.</summary>
    function OnAsync(const AEvent: TEventKey; AHandler: TAsyncEventHandler): TDisposer;
    /// <summary>
    /// Run all async listeners for AEvent concurrently on the OTL thread pool,
    /// block until all complete, return the number run. A listener raising does
    /// not stop the others; failures aggregate into EOasisEventError.
    /// </summary>
    function Parallel(const AEvent: TEventKey; const AArgs: array of const): Integer;
    /// <summary>Run async listeners sequentially (each on a pool thread), block, return count.</summary>
    function SerialAsync(const AEvent: TEventKey; const AArgs: array of const): Integer;
    /// <summary>Removes the async listener registered under AEvent with AToken; missing tokens are a safe no-op.</summary>
    procedure RemoveAsyncListener(const AEvent: TEventKey; AToken: Integer);
  end;

  /// <summary>Copy-on-write async event bus backed by OmniThreadLibrary futures.</summary>
  TAsyncEventBus = class(TEventBus, IEventBus, IAsyncEventBus)
  strict private type
    TAsyncListener = record
      Token: Integer;
      Handler: TAsyncEventHandler;
    end;
    TAsyncListenerArray = TArray<TAsyncListener>;
  strict private
    FAsyncLock: TOasisSpinLock;
    FAsyncOwner: IEffectScope;
    FAsyncThreadOwners: TDictionary<TThreadID, IEffectScope>;
    FAsyncListeners: TDictionary<TEventKey, TAsyncListenerArray>;
    FAsyncNextToken: Integer;
    FAsyncParent: IAsyncEventBus;
    FBubbleAsync: Boolean;
    function CurrentAsyncOwnerScope: IEffectScope;
    function AppendAsync(const AEvent: TEventKey;
      const AListener: TAsyncListener; out AOwner: IEffectScope): Integer;
    function SnapshotAsync(const AEvent: TEventKey): TAsyncListenerArray;
    function MakeFuture(const AHandler: TAsyncEventHandler;
      const AArgs: TArray<TVarRec>): IOmniFuture<string>;
  public
    /// <summary>Creates an async event bus owned by AOwner with optional parent bus AParent (BubbleAsync defaults to False).</summary>
    constructor Create(AOwner: IEffectScope; AParent: IEventBus);
    destructor Destroy; override;
    /// <summary>Updates the default owner scope for both synchronous and asynchronous registrations.</summary>
    procedure SetOwnerScope(AScope: IEffectScope); override;
    /// <summary>Sets or clears the per-thread owner scope override for both sync and async registrations.</summary>
    procedure SetThreadOwnerScope(AScope: IEffectScope); override;
    /// <summary>Registers an async listener; raises EOasisError when AHandler is nil.</summary>
    function OnAsync(const AEvent: TEventKey; AHandler: TAsyncEventHandler): TDisposer;
    /// <summary>Runs all async listeners for AEvent concurrently on the OTL pool and blocks until completion.</summary>
    function Parallel(const AEvent: TEventKey; const AArgs: array of const): Integer;
    /// <summary>Runs all async listeners for AEvent sequentially on the OTL pool and blocks until completion.</summary>
    function SerialAsync(const AEvent: TEventKey; const AArgs: array of const): Integer;
    /// <summary>Removes an async listener by event key and token.</summary>
    procedure RemoveAsyncListener(const AEvent: TEventKey; AToken: Integer);
    /// <summary>When True, Parallel and SerialAsync bubble to an IAsyncEventBus parent and aggregate counts and errors (defaults to False).</summary>
    property BubbleAsync: Boolean read FBubbleAsync write FBubbleAsync;
  end;

/// <summary>
/// Shallow-copy an open-array 'array of const' into a capture-friendly dynamic
/// array (open arrays cannot be captured by anonymous methods).
///
/// SHALLOW-COPY CONTRACT:
/// - Each TVarRec is copied verbatim; no referenced value or managed payload
///   (vtString, vtPChar, vtPWideChar, vtAnsiString, vtUnicodeString,
///   vtWideString, vtExtended, vtInt64, vtCurrency, vtObject, vtInterface,
///   vtVariant, vtClass, etc.) is cloned, retained (no AddRef/CopyRecord), or
///   owned by the returned array.
/// - The caller MUST keep all referenced data, buffers, objects, and interfaces
///   alive until every consumer finishes reading the returned array. For
///   concurrent readers (e.g. Parallel), referenced data must also remain
///   unmutated / thread-safe for the full dispatch duration.
/// - Do NOT return or store the copied array past the caller's lifetime; for
///   Parallel/SerialAsync this contract holds because both block until all
///   worker futures have completed before returning.
/// </summary>
function OasisCopyArgs(const A: array of const): TArray<TVarRec>;

/// <summary>
/// Install TAsyncEventBus as the default event bus for all subsequently created
/// TContext instances (including forks). Call once at program start, before any
/// context is created; afterwards Supports(Ctx.Events, IAsyncEventBus) is True.
/// </summary>
procedure OasisRegisterAsyncEventBus;

implementation

var
  GAsyncEventBusFactory: TEventBusFactory;

function OasisCopyArgs(const A: array of const): TArray<TVarRec>;
var
  I: Integer;
begin
  SetLength(Result, Length(A));
  for I := 0 to High(A) do
    Result[I] := A[I];
end;

{ TAsyncEventBus }

constructor TAsyncEventBus.Create(AOwner: IEffectScope; AParent: IEventBus);
begin
  inherited Create(AOwner, AParent);
  FAsyncOwner := AOwner;   // own ref for OnAsync auto-unsubscribe
  FAsyncThreadOwners := TDictionary<TThreadID, IEffectScope>.Create;
  FAsyncListeners := TDictionary<TEventKey, TAsyncListenerArray>.Create;
  FAsyncNextToken := 1;
  Supports(AParent, IAsyncEventBus, FAsyncParent);
  FBubbleAsync := False;
end;

destructor TAsyncEventBus.Destroy;
begin
  FAsyncThreadOwners.Free;
  FAsyncListeners.Free;
  inherited Destroy;
end;

procedure TAsyncEventBus.SetOwnerScope(AScope: IEffectScope);
var
  LOld: IEffectScope;
begin
  inherited SetOwnerScope(AScope);   { update sync listeners' owner }
  FAsyncLock.Enter;
  try
    LOld := FAsyncOwner;
    FAsyncOwner := AScope;           { update async listeners' owner too }
  finally
    FAsyncLock.Leave;
  end;
  LOld := nil;
end;

procedure TAsyncEventBus.SetThreadOwnerScope(AScope: IEffectScope);
var
  LThreadID: TThreadID;
  LOldOwner: IEffectScope;
begin
  inherited SetThreadOwnerScope(AScope);
  LThreadID := OasisCurrentThreadID;
  FAsyncLock.Enter;
  try
    FAsyncThreadOwners.TryGetValue(LThreadID, LOldOwner);
    if AScope <> nil then
      FAsyncThreadOwners.AddOrSetValue(LThreadID, AScope)
    else
      FAsyncThreadOwners.Remove(LThreadID);
  finally
    FAsyncLock.Leave;
  end;
  LOldOwner := nil;
end;

function TAsyncEventBus.CurrentAsyncOwnerScope: IEffectScope;
begin
  FAsyncLock.Enter;
  try
    if FAsyncThreadOwners.Count = 0 then
      Result := FAsyncOwner
    else if not FAsyncThreadOwners.TryGetValue(OasisCurrentThreadID, Result) then
      Result := FAsyncOwner;
  finally
    FAsyncLock.Leave;
  end;
end;

function TAsyncEventBus.AppendAsync(const AEvent: TEventKey;
  const AListener: TAsyncListener; out AOwner: IEffectScope): Integer;
var
  LArr: TAsyncListenerArray;
begin
  FAsyncLock.Enter;
  try
    if not FAsyncListeners.TryGetValue(AEvent, LArr) then
      LArr := nil;
    SetLength(LArr, Length(LArr) + 1);
    Result := FAsyncNextToken;
    Inc(FAsyncNextToken);
    LArr[High(LArr)] := AListener;
    LArr[High(LArr)].Token := Result;
    FAsyncListeners.AddOrSetValue(AEvent, LArr);
    if FAsyncThreadOwners.Count = 0 then
      AOwner := FAsyncOwner
    else if not FAsyncThreadOwners.TryGetValue(OasisCurrentThreadID, AOwner) then
      AOwner := FAsyncOwner;
  finally
    FAsyncLock.Leave;
  end;
end;

function TAsyncEventBus.SnapshotAsync(const AEvent: TEventKey): TAsyncListenerArray;
begin
  FAsyncLock.Enter;
  try
    if not FAsyncListeners.TryGetValue(AEvent, Result) then
      Result := nil;
  finally
    FAsyncLock.Leave;
  end;
end;

function TAsyncEventBus.MakeFuture(const AHandler: TAsyncEventHandler;
  const AArgs: TArray<TVarRec>): IOmniFuture<string>;
begin
  { AHandler/AArgs are value-captured (parameters): each future closes over its
    own pair. The delegate returns '' on success or the exception message on
    failure, so the future never raises fatally — isolation is handled by the
    caller aggregating non-empty results. Qualify OtlParallel.Parallel because
    this class also has a method named Parallel. }
  Result := OtlParallel.Parallel.Future<string>(
    function: string
    begin
      Result := '';
      try
        AHandler(AArgs);
      except
        on E: Exception do
          Result := E.ClassName + ': ' + E.Message;
      end;
    end);
end;

function TAsyncEventBus.OnAsync(const AEvent: TEventKey;
  AHandler: TAsyncEventHandler): TDisposer;
var
  LSelf: IAsyncEventBus;
  LEvent: TEventKey;
  LToken: Integer;
  LOwner: IEffectScope;
  LListener: TAsyncListener;
  LUnsub: TDisposer;
begin
  if not Assigned(AHandler) then
    raise EOasisError.Create('Async event handler cannot be nil');
  { L-6: read owner scope under the short spin lock, then check IsActive
    strictly OUTSIDE FAsyncLock to avoid re-entrant spinlock deadlock. }
  LOwner := CurrentAsyncOwnerScope;
  if (LOwner <> nil) and (not LOwner.IsActive) then
    Exit(OasisMakeDisposer(nil));
  LSelf := Self;   // refcounted keep-alive (cycle broken by owner scope Dispose)
  LEvent := AEvent;
  LListener.Token := 0;
  LListener.Handler := AHandler;
  LToken := AppendAsync(AEvent, LListener, LOwner);
  LUnsub := procedure
            begin
              LSelf.RemoveAsyncListener(LEvent, LToken);
            end;
  if LOwner <> nil then
    Result := LOwner.AddCleanup(LUnsub)
  else
    Result := OasisMakeDisposer(LUnsub);
end;

procedure TAsyncEventBus.RemoveAsyncListener(const AEvent: TEventKey; AToken: Integer);
var
  LArr, LNew: TAsyncListenerArray;
  I, J, LFound: Integer;
begin
  FAsyncLock.Enter;
  try
    if not FAsyncListeners.TryGetValue(AEvent, LArr) then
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
      FAsyncListeners.Remove(AEvent)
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
      FAsyncListeners.AddOrSetValue(AEvent, LNew);
    end;
  finally
    FAsyncLock.Leave;
  end;
end;

function TAsyncEventBus.Parallel(const AEvent: TEventKey;
  const AArgs: array of const): Integer;
var
  LArr: TAsyncListenerArray;
  LArgs: TArray<TVarRec>;
  LFutures: TList<IOmniFuture<string>>;
  LListener: TAsyncListener;
  LFut: IOmniFuture<string>;
  LErrors: TOasisErrorBag;
  LMsg: string;
begin
  Result := 0;
  LErrors := Default(TOasisErrorBag);
  LArr := SnapshotAsync(AEvent);
  if LArr <> nil then
  begin
    LArgs := OasisCopyArgs(AArgs);
    LFutures := TList<IOmniFuture<string>>.Create;
    try
      LFutures.Capacity := Length(LArr);
      for LListener in LArr do
        LFutures.Add(MakeFuture(LListener.Handler, LArgs));
      for LFut in LFutures do
      begin
        LMsg := LFut.Value;   // blocks until this future is done (join)
        if LMsg <> '' then
          LErrors.Add(LMsg);
      end;
      Result := LFutures.Count;
    finally
      { FIX-09: In this OTL revision TOmniFuture<T>.Destroy -> IOmniTaskControl.Terminate
        (maxWait_ms = INFINITE, OtlTaskControl.pas:553, 3746-3763) does wait for the
        worker, but explicitly joining unfinished futures via .Value avoids relying on
        an undocumented destructor side-effect while consuming future exceptions before
        LFutures.Free. }
      for LFut in LFutures do
        if (LFut <> nil) and (not LFut.IsDone) then
          try
            LFut.Value;
          except
            on Exception do ;
          end;
      LFutures.Free;
    end;
  end;
  if FBubbleAsync and (FAsyncParent <> nil) then
  try
    Inc(Result, FAsyncParent.Parallel(AEvent, AArgs));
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

function TAsyncEventBus.SerialAsync(const AEvent: TEventKey;
  const AArgs: array of const): Integer;
var
  LArr: TAsyncListenerArray;
  LArgs: TArray<TVarRec>;
  LListener: TAsyncListener;
  LFut: IOmniFuture<string>;
  LErrors: TOasisErrorBag;
  LMsg: string;
begin
  Result := 0;
  LErrors := Default(TOasisErrorBag);
  LArr := SnapshotAsync(AEvent);
  if LArr <> nil then
  begin
    LArgs := OasisCopyArgs(AArgs);
    for LListener in LArr do
    begin
      LFut := MakeFuture(LListener.Handler, LArgs);
      LMsg := LFut.Value;   // await before launching the next (sequential)
      if LMsg <> '' then
        LErrors.Add(LMsg);
      Inc(Result);
    end;
  end;
  if FBubbleAsync and (FAsyncParent <> nil) then
  try
    Inc(Result, FAsyncParent.SerialAsync(AEvent, AArgs));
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

procedure OasisRegisterAsyncEventBus;
begin
  GAsyncEventBusFactory :=
    function(AOwner: IEffectScope; AParent: IEventBus): IEventBus
    begin
      Result := TAsyncEventBus.Create(AOwner, AParent);
    end;
  TContext.SetEventBusFactory(GAsyncEventBusFactory);
end;

procedure OasisUnregisterAsyncEventBus;
var
  LCurrent: TEventBusFactory;
begin
  if not Assigned(GAsyncEventBusFactory) then
    Exit;
  LCurrent := TContext.EventBusFactory();
  if PPointer(@LCurrent)^ = PPointer(@GAsyncEventBusFactory)^ then
    TContext.SetEventBusFactory(nil);
  GAsyncEventBusFactory := nil;
end;

initialization

finalization
  OasisUnregisterAsyncEventBus;

end.
