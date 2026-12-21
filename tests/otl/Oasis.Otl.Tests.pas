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

    [Test]
    procedure BubbleAsync_False_By_Default_Does_Not_Bubble;

    [Test]
    procedure BubbleAsync_True_Bubbles_Counts_And_Aggregates_Errors;

    [Test]
    procedure OasisCopyArgs_Cross_Thread_Read_Regression;

    [Test]
    procedure RemoveAsyncListener_Missing_Token_Is_Safe_NoOp;

    [Test]
    procedure OnAsync_Disposed_Scope_Returns_NoOp_Disposer;

    [Test]
    procedure OnAsync_Reentrant_IsActive_Does_Not_Deadlock;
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
    try
      LBus := TAsyncEventBus.Create(LScope, nil);
      LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
      LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
      LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
      Assert.AreEqual(3, LBus.Parallel('e', []));
      Assert.AreEqual(3, LCount);
    finally
      LScope.Dispose;
    end;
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
    try
      LBus := TAsyncEventBus.Create(LScope, nil);
      LBus.OnAsync('e', procedure(const A: array of const) begin raise Exception.Create('boom'); end);
      LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
      Assert.WillRaise(procedure begin LBus.Parallel('e', []); end, EOasisEventError);
      Assert.AreEqual(1, LCount, 'second listener must run despite the first raising');
    finally
      LScope.Dispose;
    end;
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
    try
      LBus := TAsyncEventBus.Create(LScope, nil);
      LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
      LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
      Assert.AreEqual(2, LBus.SerialAsync('e', []));
      Assert.AreEqual(2, LCount);
    finally
      LScope.Dispose;
    end;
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
    try
      LBus := TAsyncEventBus.Create(LScope, nil);
      LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
      Assert.AreEqual(1, LBus.Parallel('e', []));
      Assert.AreEqual(1, LCount);
      LScope.Dispose;                          // auto-unsubscribe
      Assert.AreEqual(0, LBus.Parallel('e', []), 'no async listeners after scope disposed');
      Assert.AreEqual(1, LCount);
    finally
      LScope.Dispose;
    end;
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
  try
    LBus := TAsyncEventBus.Create(LScope, nil);   // viewed as the sync interface
    Assert.IsTrue(Supports(LBus, IAsyncEventBus), 'async bus must be QI-able to IAsyncEventBus');
    LBus.On('sync', procedure(const A: array of const) begin LRan := True; end);
    LBus.Emit('sync', []);
    Assert.IsTrue(LRan, 'synchronous On/Emit must still work (inherited)');
  finally
    LScope.Dispose;
  end;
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
      try
        Assert.IsTrue(Supports(Ctx.Events, IAsyncEventBus),
          'context bus must be IAsyncEventBus after registration');
        LBus := Ctx.Events as IAsyncEventBus;
        LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
        LBus.OnAsync('e', procedure(const A: array of const) begin LLock.Enter; Inc(LCount); LLock.Leave; end);
        Assert.AreEqual(2, LBus.Parallel('e', []));
        Assert.AreEqual(2, LCount);
      finally
        Ctx.Dispose;
      end;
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
    try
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
    finally
      LScope.Dispose;
    end;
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

procedure TOtlEventsTests.BubbleAsync_False_By_Default_Does_Not_Bubble;
var
  LParent: IAsyncEventBus;
  LChildObj: TAsyncEventBus;
  LChild: IAsyncEventBus;
  LParentHits: Integer;
  LChildHits: Integer;
begin
  LParentHits := 0;
  LChildHits := 0;
  LParent := TAsyncEventBus.Create(nil, nil);
  LChildObj := TAsyncEventBus.Create(nil, LParent);
  LChild := LChildObj;

  Assert.IsFalse(LChildObj.BubbleAsync, 'BubbleAsync must default to False');
  LParent.OnAsync('e',
    procedure(const A: array of const)
    begin
      TInterlocked.Increment(LParentHits);
    end);

  { LArr = nil on child }
  Assert.AreEqual(0, LChild.Parallel('e', []));
  Assert.AreEqual(0, LChild.SerialAsync('e', []));
  Assert.AreEqual<Integer>(0, TInterlocked.CompareExchange(LParentHits, 0, 0));

  { LArr <> nil on child }
  LChild.OnAsync('e',
    procedure(const A: array of const)
    begin
      TInterlocked.Increment(LChildHits);
    end);
  Assert.AreEqual(1, LChild.Parallel('e', []));
  Assert.AreEqual(1, LChild.SerialAsync('e', []));
  Assert.AreEqual<Integer>(2, TInterlocked.CompareExchange(LChildHits, 0, 0));
  Assert.AreEqual<Integer>(0, TInterlocked.CompareExchange(LParentHits, 0, 0));
end;

procedure TOtlEventsTests.BubbleAsync_True_Bubbles_Counts_And_Aggregates_Errors;
var
  LParent: IAsyncEventBus;
  LChildObj: TAsyncEventBus;
  LChild: IAsyncEventBus;
  LSyncParent: IEventBus;
  LSyncChildObj: TAsyncEventBus;
  LSyncChild: IAsyncEventBus;
  LParentHits: Integer;
  LChildHits: Integer;
  LRaised: Boolean;
  LJoined: string;
  LMsg: string;
begin
  LParentHits := 0;
  LChildHits := 0;
  LParent := TAsyncEventBus.Create(nil, nil);
  LChildObj := TAsyncEventBus.Create(nil, LParent);
  LChild := LChildObj;
  LChildObj.BubbleAsync := True;

  LParent.OnAsync('parentOnly',
    procedure(const A: array of const)
    begin
      TInterlocked.Increment(LParentHits);
    end);
  LParent.OnAsync('parentOnly',
    procedure(const A: array of const)
    begin
      TInterlocked.Increment(LParentHits);
    end);

  { LArr = nil on child must still bubble to parent }
  Assert.AreEqual(2, LChild.Parallel('parentOnly', []));
  Assert.AreEqual(2, LChild.SerialAsync('parentOnly', []));
  Assert.AreEqual<Integer>(4, TInterlocked.CompareExchange(LParentHits, 0, 0));

  { Count accumulation when both child and parent have listeners }
  LParentHits := 0;
  LChild.OnAsync('both',
    procedure(const A: array of const)
    begin
      TInterlocked.Increment(LChildHits);
    end);
  LParent.OnAsync('both',
    procedure(const A: array of const)
    begin
      TInterlocked.Increment(LParentHits);
    end);
  LParent.OnAsync('both',
    procedure(const A: array of const)
    begin
      TInterlocked.Increment(LParentHits);
    end);
  Assert.AreEqual(3, LChild.Parallel('both', []));
  Assert.AreEqual(3, LChild.SerialAsync('both', []));
  Assert.AreEqual<Integer>(2, TInterlocked.CompareExchange(LChildHits, 0, 0));
  Assert.AreEqual<Integer>(4, TInterlocked.CompareExchange(LParentHits, 0, 0));

  { Error aggregation: parent-only error when child LArr = nil }
  LParentHits := 0;
  LParent.OnAsync('parentErr',
    procedure(const A: array of const)
    begin
      raise Exception.Create('parent-only boom');
    end);
  LParent.OnAsync('parentErr',
    procedure(const A: array of const)
    begin
      TInterlocked.Increment(LParentHits);
    end);

  LRaised := False;
  try
    LChild.Parallel('parentErr', []);
  except
    on E: EOasisEventError do
    begin
      LRaised := True;
      Assert.AreEqual<Integer>(1, Length(E.Messages), 'parent-only Parallel error count');
      Assert.IsTrue(E.Messages[0].Contains('parent-only boom'), E.Messages[0]);
    end;
  end;
  Assert.IsTrue(LRaised, 'Parallel must bubble parent-only EOasisEventError');
  Assert.AreEqual<Integer>(1, TInterlocked.CompareExchange(LParentHits, 0, 0));

  LRaised := False;
  try
    LChild.SerialAsync('parentErr', []);
  except
    on E: EOasisEventError do
    begin
      LRaised := True;
      Assert.AreEqual<Integer>(1, Length(E.Messages), 'parent-only SerialAsync error count');
      Assert.IsTrue(E.Messages[0].Contains('parent-only boom'), E.Messages[0]);
    end;
  end;
  Assert.IsTrue(LRaised, 'SerialAsync must bubble parent-only EOasisEventError');
  Assert.AreEqual<Integer>(2, TInterlocked.CompareExchange(LParentHits, 0, 0));

  { Error aggregation: both child and parent raise (flat Messages, no double wrap) }
  LParentHits := 0;
  LChild.OnAsync('err',
    procedure(const A: array of const)
    begin
      raise Exception.Create('child boom');
    end);
  LParent.OnAsync('err',
    procedure(const A: array of const)
    begin
      raise Exception.Create('parent boom');
    end);
  LParent.OnAsync('err',
    procedure(const A: array of const)
    begin
      TInterlocked.Increment(LParentHits);
    end);

  LRaised := False;
  LJoined := '';
  try
    LChild.Parallel('err', []);
  except
    on E: EOasisEventError do
    begin
      LRaised := True;
      Assert.AreEqual<Integer>(2, Length(E.Messages), 'Parallel must flatten child + parent errors');
      for LMsg in E.Messages do
        LJoined := LJoined + LMsg + '|';
    end;
  end;
  Assert.IsTrue(LRaised, 'Parallel must raise aggregated EOasisEventError');
  Assert.IsTrue(LJoined.Contains('child boom'), LJoined);
  Assert.IsTrue(LJoined.Contains('parent boom'), LJoined);
  Assert.AreEqual<Integer>(1, TInterlocked.CompareExchange(LParentHits, 0, 0));

  LRaised := False;
  LJoined := '';
  try
    LChild.SerialAsync('err', []);
  except
    on E: EOasisEventError do
    begin
      LRaised := True;
      Assert.AreEqual<Integer>(2, Length(E.Messages), 'SerialAsync must flatten child + parent errors');
      for LMsg in E.Messages do
        LJoined := LJoined + LMsg + '|';
    end;
  end;
  Assert.IsTrue(LRaised, 'SerialAsync must raise aggregated EOasisEventError');
  Assert.IsTrue(LJoined.Contains('child boom'), LJoined);
  Assert.IsTrue(LJoined.Contains('parent boom'), LJoined);
  Assert.AreEqual<Integer>(2, TInterlocked.CompareExchange(LParentHits, 0, 0));

  { Plain sync parent (not IAsyncEventBus) with BubbleAsync=True must safely skip }
  LSyncParent := TEventBus.Create(nil, nil);
  LSyncChildObj := TAsyncEventBus.Create(nil, LSyncParent);
  LSyncChild := LSyncChildObj;
  LSyncChildObj.BubbleAsync := True;
  Assert.AreEqual(0, LSyncChild.Parallel('none', []));
  Assert.AreEqual(0, LSyncChild.SerialAsync('none', []));
end;

procedure TOtlEventsTests.OasisCopyArgs_Cross_Thread_Read_Regression;
var
  LBus: IAsyncEventBus;
  LLock: TCriticalSection;
  LObj: TObject;
  LIntf: IInterface;
  LStr: string;
  LInt64: Int64;
  LExt: Extended;
  LExpectedStr: string;
  LExpectedInt64: Int64;
  LExpectedExt: Extended;
  LExpectedObj: TObject;
  LExpectedIntfPtr: Pointer;
  LHits: Integer;
  LMismatch: string;
  I: Integer;
  LHandler: TAsyncEventHandler;
begin
  LHits := 0;
  LMismatch := '';
  LStr := 'oasis-' + IntToStr(77);
  LInt64 := 9000000000123;
  LExt := 3.5;
  LExpectedStr := 'oasis-77';
  LExpectedInt64 := 9000000000123;
  LExpectedExt := 3.5;
  LIntf := TInterfacedObject.Create;
  LExpectedIntfPtr := Pointer(LIntf);
  LLock := TCriticalSection.Create;
  LObj := TObject.Create;
  try
    LExpectedObj := LObj;
    LBus := TAsyncEventBus.Create(nil, nil);
    LHandler :=
      procedure(const A: array of const)
      var
        LErr: string;
      begin
        LErr := '';
        if Length(A) <> 7 then
          LErr := 'len=' + IntToStr(Length(A))
        else if (A[0].VType <> vtInteger) or (A[0].VInteger <> 42) then
          LErr := 'arg0'
        else if (A[1].VType <> vtUnicodeString) or (string(A[1].VUnicodeString) <> LExpectedStr) then
          LErr := 'arg1'
        else if (A[2].VType <> vtBoolean) or (not A[2].VBoolean) then
          LErr := 'arg2'
        else if (A[3].VType <> vtInt64) or (A[3].VInt64^ <> LExpectedInt64) then
          LErr := 'arg3'
        else if (A[4].VType <> vtExtended) or (Abs(A[4].VExtended^ - LExpectedExt) > 1e-9) then
          LErr := 'arg4'
        else if (A[5].VType <> vtObject) or (A[5].VObject <> LExpectedObj) then
          LErr := 'arg5'
        else if (A[6].VType <> vtInterface) or (A[6].VInterface <> LExpectedIntfPtr) then
          LErr := 'arg6';
        LLock.Enter;
        try
          Inc(LHits);
          if (LErr <> '') and (LMismatch = '') then
            LMismatch := LErr;
        finally
          LLock.Leave;
        end;
      end;

    for I := 1 to 3 do
      LBus.OnAsync('args', LHandler);

    Assert.AreEqual(3, LBus.Parallel('args', [42, LStr, True, LInt64, LExt, LObj, LIntf]));
    Assert.AreEqual(3, LHits);
    Assert.AreEqual('', LMismatch, 'Parallel cross-thread OasisCopyArgs mismatch: ' + LMismatch);

    Assert.AreEqual(3, LBus.SerialAsync('args', [42, LStr, True, LInt64, LExt, LObj, LIntf]));
    Assert.AreEqual(6, LHits);
    Assert.AreEqual('', LMismatch, 'SerialAsync cross-thread OasisCopyArgs mismatch: ' + LMismatch);
  finally
    LObj.Free;
    LLock.Free;
  end;
end;

procedure TOtlEventsTests.RemoveAsyncListener_Missing_Token_Is_Safe_NoOp;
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
    try
      LBus := TAsyncEventBus.Create(LScope, nil);
      { Missing event key }
      LBus.RemoveAsyncListener('missing', 1);

      { Existing event key, absent tokens }
      LBus.OnAsync('e',
        procedure(const A: array of const)
        begin
          LLock.Enter;
          Inc(LCount);
          LLock.Leave;
        end);
      LBus.OnAsync('e',
        procedure(const A: array of const)
        begin
          LLock.Enter;
          Inc(LCount);
          LLock.Leave;
        end);
      LBus.RemoveAsyncListener('e', 999999);
      LBus.RemoveAsyncListener('e', -1);
      Assert.AreEqual(2, LBus.Parallel('e', []));
      Assert.AreEqual(2, LCount);
      LScope.Dispose;
      Assert.AreEqual(0, LBus.Parallel('e', []));
    finally
      LScope.Dispose;
    end;
  finally
    LLock.Free;
  end;
end;

procedure TOtlEventsTests.OnAsync_Disposed_Scope_Returns_NoOp_Disposer;
var
  LScope: IEffectScope;
  LBus: IAsyncEventBus;
  LDisp: TDisposer;
  LCalled: Boolean;
begin
  LCalled := False;
  LScope := TEffectScope.Create;
  LScope.Dispose;
  LBus := TAsyncEventBus.Create(LScope, nil);
  LDisp := LBus.OnAsync('e',
    procedure(const A: array of const)
    begin
      LCalled := True;
    end);
  Assert.IsTrue(Assigned(LDisp));
  LDisp();
  LDisp();
  Assert.AreEqual(0, LBus.Parallel('e', []));
  Assert.IsFalse(LCalled);
end;

type
  TReenterIsActiveOtlScope = class(TInterfacedObject, IEffectScope)
  strict private
    FOnIsActive: TProc;
  public
    constructor Create(AOnIsActive: TProc);
    function IsActive: Boolean;
    function Add(AEffect: TEffectFn): TDisposer;
    function AddCleanup(ACleanup: TDisposer): TDisposer;
    procedure AddDisposable(AObj: IInterface);
    procedure Dispose;
  end;

constructor TReenterIsActiveOtlScope.Create(AOnIsActive: TProc);
begin
  inherited Create;
  FOnIsActive := AOnIsActive;
end;

function TReenterIsActiveOtlScope.IsActive: Boolean;
begin
  if Assigned(FOnIsActive) then
    FOnIsActive();
  Result := True;
end;

function TReenterIsActiveOtlScope.Add(AEffect: TEffectFn): TDisposer;
begin
  Result := nil;
end;

function TReenterIsActiveOtlScope.AddCleanup(ACleanup: TDisposer): TDisposer;
begin
  Result := nil;
end;

procedure TReenterIsActiveOtlScope.AddDisposable(AObj: IInterface);
begin
end;

procedure TReenterIsActiveOtlScope.Dispose;
begin
  FOnIsActive := nil;
end;

function MakeReenterIsActiveOtlScope(ABus: IAsyncEventBus;
  AHits: PInteger): IEffectScope;
begin
  Result := TReenterIsActiveOtlScope.Create(
    procedure
    begin
      ABus.Parallel('e', []);
      TInterlocked.Increment(AHits^);
    end);
end;

procedure TOtlEventsTests.OnAsync_Reentrant_IsActive_Does_Not_Deadlock;
begin
  RunOtlTestWithTimeout('OtlEvents.OnAsync.IsActive',
    procedure
    var
      LBus: IAsyncEventBus;
      LScope: IEffectScope;
      LHits: Integer;
    begin
      LHits := 0;
      LBus := TAsyncEventBus.Create(nil, nil);
      LScope := MakeReenterIsActiveOtlScope(LBus, @LHits);
      try
        LBus.SetOwnerScope(LScope);
        LBus.OnAsync('e', procedure(const A: array of const) begin end);
        Assert.AreEqual<Integer>(1, TInterlocked.CompareExchange(LHits, 0, 0));
      finally
        LBus.SetOwnerScope(nil);
        LScope.Dispose;
      end;
    end);
end;

initialization
  TDUnitX.RegisterTestFixture(TOtlEventsTests);

end.
