unit Oasis.Otl.Tests;

interface

uses
  DUnitX.TestFramework, System.SysUtils, System.Classes, System.SyncObjs,
  Oasis.Types, Oasis.Errors, Oasis.Effects, Oasis.Events, Oasis.Context, Oasis.OtlEvents;

type
  [TestFixture]
  TOtlEventsTests = class
  public
    [Test]
    procedure Parallel_Runs_All_Async_Listeners;

    [Test]
    procedure Parallel_Listener_Failure_Isolated_And_Aggregates;

    [Test]
    procedure SerialAsync_Runs_All_Sequentially;

    [Test]
    procedure Auto_Unsubscribes_On_Scope_Dispose;

    [Test]
    procedure Bus_Is_IAsyncEventBus_And_Inherits_Sync;

    [Test]
    procedure Context_Uses_AsyncEventBus_When_Registered;

    [Test]
    procedure OnAsync_Returns_Working_Idempotent_Disposer;

    [Test]
    procedure OnAsync_Without_Scope_Returns_Working_Idempotent_Disposer;

    [Test]
    procedure OnAsync_NilHandler_Raises_EOasisError;

    [Test]
    procedure Reentrant_OwnerScope_Destroy_Does_Not_Deadlock;
  end;

implementation

procedure TOtlEventsTests.Parallel_Runs_All_Async_Listeners;
var
  LScope: IEffectScope;
  LBus: IAsyncEventBus;
  LLock: TCriticalSection;
  LCount: Integer;
begin
  LCount := 0;
  LLock := TCriticalSection.Create;
  try
    LScope := TEffectScope.Create;
    LBus := TAsyncEventBus.Create(LScope, nil);
    LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
    LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
    LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
    Assert.AreEqual(3, LBus.Parallel('e', []));
    Assert.AreEqual(3, LCount);
    LScope.Dispose;
  finally
    LLock.Free;
  end;
end;

procedure TOtlEventsTests.Parallel_Listener_Failure_Isolated_And_Aggregates;
var
  LScope: IEffectScope;
  LBus: IAsyncEventBus;
  LLock: TCriticalSection;
  LCount: Integer;
begin
  LCount := 0;
  LLock := TCriticalSection.Create;
  try
    LScope := TEffectScope.Create;
    LBus := TAsyncEventBus.Create(LScope, nil);
    LBus.OnAsync('e', procedure(const A: array of const) begin raise Exception.Create('boom'); end);
    LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
    Assert.WillRaise(procedure begin LBus.Parallel('e', []); end, EOasisEventError);
    Assert.AreEqual(1, LCount, 'second listener must run despite the first raising');
    LScope.Dispose;
  finally
    LLock.Free;
  end;
end;

procedure TOtlEventsTests.SerialAsync_Runs_All_Sequentially;
var
  LScope: IEffectScope;
  LBus: IAsyncEventBus;
  LLock: TCriticalSection;
  LCount: Integer;
begin
  LCount := 0;
  LLock := TCriticalSection.Create;
  try
    LScope := TEffectScope.Create;
    LBus := TAsyncEventBus.Create(LScope, nil);
    LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
    LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
    Assert.AreEqual(2, LBus.SerialAsync('e', []));
    Assert.AreEqual(2, LCount);
    LScope.Dispose;
  finally
    LLock.Free;
  end;
end;

procedure TOtlEventsTests.Auto_Unsubscribes_On_Scope_Dispose;
var
  LScope: IEffectScope;
  LBus: IAsyncEventBus;
  LLock: TCriticalSection;
  LCount: Integer;
begin
  LCount := 0;
  LLock := TCriticalSection.Create;
  try
    LScope := TEffectScope.Create;
    LBus := TAsyncEventBus.Create(LScope, nil);
    LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
    Assert.AreEqual(1, LBus.Parallel('e', []));
    Assert.AreEqual(1, LCount);
    LScope.Dispose;                          // auto-unsubscribe
    Assert.AreEqual(0, LBus.Parallel('e', []), 'no async listeners after scope disposed');
    Assert.AreEqual(1, LCount);
  finally
    LLock.Free;
  end;
end;

procedure TOtlEventsTests.Bus_Is_IAsyncEventBus_And_Inherits_Sync;
var
  LScope: IEffectScope;
  LBus: IEventBus;
  LRan: Boolean;
begin
  LRan := False;
  LScope := TEffectScope.Create;
  LBus := TAsyncEventBus.Create(LScope, nil);   // viewed as the sync interface
  Assert.IsTrue(Supports(LBus, IAsyncEventBus), 'async bus must be QI-able to IAsyncEventBus');
  LBus.On('sync', procedure(const A: array of const) begin LRan := True; end);
  LBus.Emit('sync', []);
  Assert.IsTrue(LRan, 'synchronous On/Emit must still work (inherited)');
  LScope.Dispose;
end;

procedure TOtlEventsTests.Context_Uses_AsyncEventBus_When_Registered;
var
  Ctx: IContext;
  LBus: IAsyncEventBus;
  LLock: TCriticalSection;
  LCount: Integer;
begin
  OasisRegisterAsyncEventBus;
  try
    LCount := 0;
    LLock := TCriticalSection.Create;
    try
      Ctx := TContext.Create('root');
      Assert.IsTrue(Supports(Ctx.Events, IAsyncEventBus),
        'context bus must be IAsyncEventBus after registration');
      LBus := Ctx.Events as IAsyncEventBus;
      LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
      LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
      Assert.AreEqual(2, LBus.Parallel('e', []));
      Assert.AreEqual(2, LCount);
      Ctx.Dispose;
    finally
      LLock.Free;
    end;
  finally
    TContext.SetEventBusFactory(nil);   { restore default so other tests are unaffected }
  end;
end;

procedure TOtlEventsTests.OnAsync_Returns_Working_Idempotent_Disposer;
var
  LScope: IEffectScope;
  LBus: IAsyncEventBus;
  LLock: TCriticalSection;
  LCount: Integer;
  LDisposer: TDisposer;
begin
  LCount := 0;
  LLock := TCriticalSection.Create;
  try
    LScope := TEffectScope.Create;
    LBus := TAsyncEventBus.Create(LScope, nil);
    LDisposer := LBus.OnAsync('e',
      procedure(const A: array of const)
      begin
        LLock.Enter;
        Inc(LCount);
        LLock.Leave;
      end);
    Assert.IsTrue(Assigned(LDisposer));
    Assert.AreEqual(1, LBus.Parallel('e', []));
    Assert.AreEqual(1, LCount);
    LDisposer();
    LDisposer();
    Assert.AreEqual(0, LBus.Parallel('e', []));
    Assert.AreEqual(1, LCount);
    LScope.Dispose;
  finally
    LLock.Free;
  end;
end;

procedure TOtlEventsTests.OnAsync_Without_Scope_Returns_Working_Idempotent_Disposer;
var
  LBus: IAsyncEventBus;
  LLock: TCriticalSection;
  LCount: Integer;
  LDisposer: TDisposer;
begin
  LCount := 0;
  LLock := TCriticalSection.Create;
  try
    LBus := TAsyncEventBus.Create(nil, nil);
    LDisposer := LBus.OnAsync('e',
      procedure(const A: array of const)
      begin
        LLock.Enter;
        Inc(LCount);
        LLock.Leave;
      end);
    Assert.IsTrue(Assigned(LDisposer));
    Assert.AreEqual(1, LBus.Parallel('e', []));
    Assert.AreEqual(1, LCount);
    LDisposer();
    LDisposer();
    Assert.AreEqual(0, LBus.Parallel('e', []));
    Assert.AreEqual(1, LCount);
  finally
    LLock.Free;
  end;
end;

procedure TOtlEventsTests.OnAsync_NilHandler_Raises_EOasisError;
var
  LScope: IEffectScope;
  LBus: IAsyncEventBus;
begin
  LScope := TEffectScope.Create;
  try
    LBus := TAsyncEventBus.Create(LScope, nil);
    Assert.WillRaise(
      procedure begin LBus.OnAsync('e', TAsyncEventHandler(nil)); end,
      EOasisError);
  finally
    LScope.Dispose;
  end;
end;

type
  TReenterOtlScope = class(TInterfacedObject, IEffectScope)
  strict private
    FOnDestroy: TProc;
  public
    constructor Create(AOnDestroy: TProc);
    destructor Destroy; override;
    function IsActive: Boolean;
    function Add(AEffect: TEffectFn): TDisposer;
    function AddCleanup(ACleanup: TDisposer): TDisposer;
    procedure AddDisposable(AObj: IInterface);
    procedure Dispose;
  end;

constructor TReenterOtlScope.Create(AOnDestroy: TProc);
begin
  inherited Create;
  FOnDestroy := AOnDestroy;
end;

destructor TReenterOtlScope.Destroy;
begin
  if Assigned(FOnDestroy) then
    FOnDestroy();
  inherited Destroy;
end;

function TReenterOtlScope.IsActive: Boolean;
begin
  Result := True;
end;

function TReenterOtlScope.Add(AEffect: TEffectFn): TDisposer;
begin
  Result := nil;
end;

function TReenterOtlScope.AddCleanup(ACleanup: TDisposer): TDisposer;
begin
  Result := nil;
end;

procedure TReenterOtlScope.AddDisposable(AObj: IInterface);
begin
end;

procedure TReenterOtlScope.Dispose;
begin
end;

procedure RunOtlTestWithTimeout(const ALabel: string; AProc: TProc);
var
  LDone: TEvent;
  LErr: string;
  LThread: TThread;
  LWait: TWaitResult;
begin
  LErr := '';
  LDone := TEvent.Create(nil, True, False, '');
  LThread := TThread.CreateAnonymousThread(
    procedure
    begin
      try
        try
          AProc();
        except
          on E: Exception do
            LErr := E.ClassName + ': ' + E.Message;
        end;
      finally
        LDone.SetEvent;
      end;
    end);
  LThread.FreeOnTerminate := False;
  LThread.Start;
  LWait := LDone.WaitFor(3000);
  if LWait <> wrSignaled then
  begin
    { Skip WaitFor/Free on timeout so a deadlocked worker cannot hang the runner. }
    Assert.Fail(ALabel + ' timed out after 3000ms (possible spinlock self-deadlock)');
    Exit;
  end;
  LThread.WaitFor;
  LThread.Free;
  LDone.Free;
  Assert.AreEqual('', LErr, ALabel + ' raised unexpected error: ' + LErr);
end;

function MakeReenterOtlScope(ABus: TAsyncEventBus; AHits: PInteger): IEffectScope;
begin
  Result := TReenterOtlScope.Create(
    procedure
    begin
      ABus.Emit('reenter', []);
      ABus.Parallel('reenter', []);
      TInterlocked.Increment(AHits^);
    end);
end;

procedure SetAsyncOwnerReenter(ABus: TAsyncEventBus; AHits: PInteger);
begin
  ABus.SetOwnerScope(MakeReenterOtlScope(ABus, AHits));
end;

procedure SetAsyncThreadOwnerReenter(ABus: TAsyncEventBus; AHits: PInteger);
begin
  ABus.SetThreadOwnerScope(MakeReenterOtlScope(ABus, AHits));
end;

procedure TOtlEventsTests.Reentrant_OwnerScope_Destroy_Does_Not_Deadlock;
begin
  RunOtlTestWithTimeout('OtlEvents.SetOwnerScope/SetThreadOwnerScope',
    procedure
    var
      LBusObj: TAsyncEventBus;
      LBus: IAsyncEventBus;
      LHits: Integer;
    begin
      LHits := 0;
      LBusObj := TAsyncEventBus.Create(nil, nil);
      LBus := LBusObj;

      SetAsyncOwnerReenter(LBusObj, @LHits);
      LBus.SetOwnerScope(nil);
      Assert.AreEqual<Integer>(1, TInterlocked.CompareExchange(LHits, 0, 0), 'SetOwnerScope');

      SetAsyncThreadOwnerReenter(LBusObj, @LHits);
      SetAsyncThreadOwnerReenter(LBusObj, @LHits);
      Assert.AreEqual<Integer>(2, TInterlocked.CompareExchange(LHits, 0, 0), 'SetThreadOwnerScope overwrite');
      LBusObj.SetThreadOwnerScope(nil);
      Assert.AreEqual<Integer>(3, TInterlocked.CompareExchange(LHits, 0, 0), 'SetThreadOwnerScope remove');
    end);
end;

initialization
  TDUnitX.RegisterTestFixture(TOtlEventsTests);

end.
