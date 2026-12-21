unit Oasis.Events.Tests;

interface

uses
  DUnitX.TestFramework, System.SysUtils, System.Classes, System.Rtti,
  System.SyncObjs, System.Generics.Collections,
  Oasis.Types, Oasis.Errors, Oasis.Effects, Oasis.Events;
type
  [TestFixture]
  TEventsTests = class
  public
    [Test]
    procedure Emit_Runs_Listeners_In_Registration_Order;

    [Test]
    procedure Listener_Failure_Does_Not_Stop_Others_And_Aggregates;

    [Test]
    procedure Waterfall_Calling_Next_Passes_Through;

    [Test]
    procedure Waterfall_Not_Calling_Next_Short_Circuits;

    [Test]
    procedure Auto_Unsubscribes_When_Owner_Scope_Disposes;

    [Test]
    procedure Emit_Bubbles_To_Parent_Bus;

    [Test]
    procedure On_Variants_Return_Idempotent_Disposers_With_And_Without_Scope;

    [Test]
    procedure Waterfall_Forwards_Modified_Args_To_Next_Listener;

    [Test]
    procedure Waterfall_Bubbles_To_Parent_Bus_With_Veto_And_Args;

    [Test]
    procedure Waterfall_Listener_Exception_Aborts_And_Raises_EOasisEventError;

    [Test]
    procedure Waterfall_Stashed_Next_After_Return_Is_Safe_NoOp;

    [Test]
    procedure Waterfall_Cross_Thread_Next_While_Running_And_After_Return_Is_Safe_NoOp;

    [Test]
    procedure On_NilHandler_Raises_EOasisError;

    [Test]
    procedure Reentrant_OwnerScope_Destroy_Does_Not_Deadlock;

    [Test]
    procedure RemoveListener_Missing_And_Existing_Tokens_And_EmitValue;

    [Test]
    procedure Bail_Parent_NonOasisEventError_Is_Isolated_And_Aggregated;

    [Test]
    procedure Subscribe_With_Disposed_OwnerScope_Returns_NoOp_And_IsActive_Runs_LockFree;
  end;

implementation

uses
  System.Diagnostics;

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

{ Each On() registration creates a bus<->scope reference cycle that is broken by
  disposing the scope. These tests dispose their scopes explicitly. }

procedure TEventsTests.Emit_Runs_Listeners_In_Registration_Order;
var
  LScope: IEffectScope;
  LBus: IEventBus;
  LOrder: TList<string>;
begin
  LOrder := TList<string>.Create;
  try
    LScope := TEffectScope.Create;
    LBus := TEventBus.Create(LScope, nil);
    LBus.On('e', procedure(const A: array of const) begin LOrder.Add('a'); end);
    LBus.On('e', procedure(const A: array of const) begin LOrder.Add('b'); end);
    LBus.Emit('e', []);
    Assert.AreEqual<Integer>(2, Integer(LOrder.Count));
    Assert.AreEqual('a', LOrder[0]);
    Assert.AreEqual('b', LOrder[1]);
    LScope.Dispose;
  finally
    LOrder.Free;
  end;
end;

procedure TEventsTests.Listener_Failure_Does_Not_Stop_Others_And_Aggregates;
var
  LScope: IEffectScope;
  LBus: IEventBus;
  LRanSecond: Boolean;
begin
  LRanSecond := False;
  LScope := TEffectScope.Create;
  LBus := TEventBus.Create(LScope, nil);
  LBus.On('e', procedure(const A: array of const) begin raise Exception.Create('x'); end);
  LBus.On('e', procedure(const A: array of const) begin LRanSecond := True; end);
  Assert.WillRaise(procedure begin LBus.Emit('e', []); end, EOasisEventError);
  Assert.IsTrue(LRanSecond);
  LScope.Dispose;
end;

procedure TEventsTests.Waterfall_Calling_Next_Passes_Through;
var
  LScope: IEffectScope;
  LBus: IEventBus;
  LTrace: Integer;
begin
  LTrace := 0;
  LScope := TEffectScope.Create;
  LBus := TEventBus.Create(LScope, nil);
  LBus.OnWaterfall('w',
    procedure(const A: array of const; const ANext: TWaterfallNext)
    begin
      Inc(LTrace, 10);
      ANext(A);
    end);
  LBus.OnWaterfall('w',
    procedure(const A: array of const; const ANext: TWaterfallNext)
    begin
      Inc(LTrace, 1);
      ANext(A);
    end);
  LBus.Waterfall('w', []);
  Assert.AreEqual(11, LTrace);
  LScope.Dispose;
end;

procedure TEventsTests.Waterfall_Not_Calling_Next_Short_Circuits;
var
  LScope: IEffectScope;
  LBus: IEventBus;
  LReachedDownstream: Boolean;
begin
  LReachedDownstream := False;
  LScope := TEffectScope.Create;
  LBus := TEventBus.Create(LScope, nil);
  LBus.OnWaterfall('w',
    procedure(const A: array of const; const ANext: TWaterfallNext)
    begin
      { deliberately veto: do not call ANext }
    end);
  LBus.OnWaterfall('w',
    procedure(const A: array of const; const ANext: TWaterfallNext)
    begin
      LReachedDownstream := True;
      ANext(A);
    end);
  LBus.Waterfall('w', []);
  Assert.IsFalse(LReachedDownstream, 'downstream must not run after a veto');
  LScope.Dispose;
end;

procedure TEventsTests.Auto_Unsubscribes_When_Owner_Scope_Disposes;
var
  LScope: IEffectScope;
  LBus: IEventBus;
  LCount: Integer;
begin
  LCount := 0;
  LScope := TEffectScope.Create;
  LBus := TEventBus.Create(LScope, nil);
  LBus.On('e', procedure(const A: array of const) begin Inc(LCount); end);
  LBus.Emit('e', []);
  Assert.AreEqual(1, LCount);
  LScope.Dispose;                         // auto-unsubscribes
  LBus.Emit('e', []);                     // no listener now
  Assert.AreEqual(1, LCount);
end;

procedure TEventsTests.Emit_Bubbles_To_Parent_Bus;
var
  LRootScope, LForkScope: IEffectScope;
  LRootBus, LForkBus: IEventBus;
  LRootHeard: Boolean;
begin
  LRootHeard := False;
  LRootScope := TEffectScope.Create;
  LForkScope := TEffectScope.Create;
  LRootBus := TEventBus.Create(LRootScope, nil);
  LForkBus := TEventBus.Create(LForkScope, LRootBus);
  LRootBus.On('e', procedure(const A: array of const) begin LRootHeard := True; end);
  LForkBus.Emit('e', []);                 // bubbles up
  Assert.IsTrue(LRootHeard);
  LForkScope.Dispose;
  LRootScope.Dispose;
end;

procedure TEventsTests.On_Variants_Return_Idempotent_Disposers_With_And_Without_Scope;
var
  LScope: IEffectScope;
  LBus: IEventBus;
  LEmitHits, LWfHits, LBailHits, LValHits, LScopedHits: Integer;
  DEmit, DWf, DBail, DVal, DScoped: TDisposer;
begin
  LEmitHits := 0;
  LWfHits := 0;
  LBailHits := 0;
  LValHits := 0;
  LScopedHits := 0;

  { Unscoped bus (FOwner = nil) }
  LBus := TEventBus.Create(nil, nil);
  DEmit := LBus.On('e', procedure(const A: array of const) begin Inc(LEmitHits); end);
  DWf := LBus.OnWaterfall('w', procedure(const A: array of const; const N: TWaterfallNext) begin Inc(LWfHits); N(A); end);
  DBail := LBus.OnBail('b', function(const A: array of const): TValue begin Inc(LBailHits); Result := 'ok'; end);
  DVal := LBus.OnValue('v', procedure(const V: TValue) begin Inc(LValHits); end);
  Assert.IsTrue(Assigned(DEmit) and Assigned(DWf) and Assigned(DBail) and Assigned(DVal));

  LBus.Emit('e', []);
  LBus.Waterfall('w', []);
  LBus.Bail('b', []);
  LBus.EmitValue('v', 1);

  DEmit(); DEmit();
  DWf(); DWf();
  DBail(); DBail();
  DVal(); DVal();

  LBus.Emit('e', []);
  LBus.Waterfall('w', []);
  LBus.Bail('b', []);
  LBus.EmitValue('v', 2);

  Assert.AreEqual(1, LEmitHits);
  Assert.AreEqual(1, LWfHits);
  Assert.AreEqual(1, LBailHits);
  Assert.AreEqual(1, LValHits);

  { Scoped bus (FOwner <> nil): early manual disposer + scope Dispose }
  LScope := TEffectScope.Create;
  LBus := TEventBus.Create(LScope, nil);
  DScoped := LBus.On('s', procedure(const A: array of const) begin Inc(LScopedHits); end);
  Assert.IsTrue(Assigned(DScoped));
  LBus.Emit('s', []);
  DScoped();
  DScoped();
  LBus.Emit('s', []);
  LScope.Dispose;
  Assert.AreEqual(1, LScopedHits);
end;

procedure TEventsTests.Waterfall_Forwards_Modified_Args_To_Next_Listener;
var
  LScope: IEffectScope;
  LBus: IEventBus;
  LSeen: Integer;
begin
  LSeen := -1;
  LScope := TEffectScope.Create;
  LBus := TEventBus.Create(LScope, nil);
  LBus.OnWaterfall('w',
    procedure(const A: array of const; const ANext: TWaterfallNext)
    begin
      Assert.AreEqual(1, A[0].VInteger);
      ANext([42]);
    end);
  LBus.OnWaterfall('w',
    procedure(const A: array of const; const ANext: TWaterfallNext)
    begin
      LSeen := A[0].VInteger;
      ANext(A);
    end);
  Assert.IsTrue(LBus.Waterfall('w', [1]));
  Assert.AreEqual(42, LSeen);
  LScope.Dispose;
end;

procedure TEventsTests.Waterfall_Bubbles_To_Parent_Bus_With_Veto_And_Args;
var
  LRootScope, LForkScope: IEffectScope;
  LRootBus, LForkBus: IEventBus;
  LParentSeen: Integer;
  LParentVeto, LChildVeto: Boolean;
begin
  LParentSeen := 0;
  LParentVeto := False;
  LChildVeto := False;
  LRootScope := TEffectScope.Create;
  LForkScope := TEffectScope.Create;
  LRootBus := TEventBus.Create(LRootScope, nil);
  LForkBus := TEventBus.Create(LForkScope, LRootBus);

  { Empty chain completes }
  Assert.IsTrue(LForkBus.Waterfall('w', []));

  LForkBus.OnWaterfall('w',
    procedure(const A: array of const; const ANext: TWaterfallNext)
    begin
      if not LChildVeto then
        ANext([A[0].VInteger + 10]);
    end);
  LRootBus.OnWaterfall('w',
    procedure(const A: array of const; const ANext: TWaterfallNext)
    begin
      LParentSeen := A[0].VInteger;
      if not LParentVeto then
        ANext(A);
    end);

  Assert.IsTrue(LForkBus.Waterfall('w', [5]));
  Assert.AreEqual(15, LParentSeen);

  LParentVeto := True;
  Assert.IsFalse(LForkBus.Waterfall('w', [6]));
  Assert.AreEqual(16, LParentSeen);

  LParentVeto := False;
  LChildVeto := True;
  LParentSeen := -1;
  Assert.IsFalse(LForkBus.Waterfall('w', [7]));
  Assert.AreEqual(-1, LParentSeen);

  LForkScope.Dispose;
  LRootScope.Dispose;
end;

procedure TEventsTests.Waterfall_Listener_Exception_Aborts_And_Raises_EOasisEventError;
var
  LScope: IEffectScope;
  LBus: IEventBus;
  LSecondRan: Boolean;
begin
  LSecondRan := False;
  LScope := TEffectScope.Create;
  LBus := TEventBus.Create(LScope, nil);
  LBus.OnWaterfall('w',
    procedure(const A: array of const; const ANext: TWaterfallNext)
    begin
      raise Exception.Create('wf-boom');
    end);
  LBus.OnWaterfall('w',
    procedure(const A: array of const; const ANext: TWaterfallNext)
    begin
      LSecondRan := True;
      ANext(A);
    end);
  Assert.WillRaise(procedure begin LBus.Waterfall('w', []); end, EOasisEventError);
  Assert.IsFalse(LSecondRan);
  LScope.Dispose;
end;

procedure TEventsTests.Waterfall_Stashed_Next_After_Return_Is_Safe_NoOp;
var
  LScope: IEffectScope;
  LBus: IEventBus;
  LStashed: TWaterfallNext;
  LSecondRan: Boolean;
begin
  LSecondRan := False;
  LStashed := nil;
  LScope := TEffectScope.Create;
  LBus := TEventBus.Create(LScope, nil);
  LBus.OnWaterfall('w',
    procedure(const A: array of const; const ANext: TWaterfallNext)
    begin
      LStashed := ANext;   { veto now, stash callback }
    end);
  LBus.OnWaterfall('w',
    procedure(const A: array of const; const ANext: TWaterfallNext)
    begin
      LSecondRan := True;
      ANext(A);
    end);
  Assert.IsFalse(LBus.Waterfall('w', [1]));
  Assert.IsTrue(Assigned(LStashed));
  LStashed([99]);   { must be a safe no-op after Waterfall finished }
  Assert.IsFalse(LSecondRan);
  LStashed := nil;
  LScope.Dispose;
end;

procedure TEventsTests.Waterfall_Cross_Thread_Next_While_Running_And_After_Return_Is_Safe_NoOp;
var
  LScope: IEffectScope;
  LBus: IEventBus;
  LStashed: TWaterfallNext;
  LSecondCount, LSeenVal: Integer;
  LThread: TThread;
begin
  LSecondCount := 0;
  LSeenVal := 0;
  LStashed := nil;
  LScope := TEffectScope.Create;
  try
    LBus := TEventBus.Create(LScope, nil);
    LBus.OnWaterfall('w',
      procedure(const A: array of const; const ANext: TWaterfallNext)
      var
        LBgNext: TWaterfallNext;
        LBgThread: TThread;
      begin
        LStashed := ANext;
        LBgNext := ANext;
        { Cross-thread Next while Waterfall is still running must be ignored. }
        LBgThread := TThread.CreateAnonymousThread(
          procedure
          begin
            LBgNext([42]);
          end);
        LBgThread.FreeOnTerminate := False;
        try
          LBgThread.Start;
        except
          LBgThread.Free;
          LBgThread := nil;
          raise;
        end;
        JoinAndFreeThread(LBgThread,
          'Waterfall_Cross_Thread_Next_While_Running');
        Assert.AreEqual(0, LSecondCount);
        ANext([7]);
      end);
    LBus.OnWaterfall('w',
      procedure(const A: array of const; const ANext: TWaterfallNext)
      begin
        Inc(LSecondCount);
        if (Length(A) >= 1) and (A[0].VType = vtInteger) then
          LSeenVal := A[0].VInteger;
        ANext(A);
      end);
    Assert.IsTrue(LBus.Waterfall('w', [1]));
    Assert.AreEqual(1, LSecondCount);
    Assert.AreEqual(7, LSeenVal);

    LThread := TThread.CreateAnonymousThread(
      procedure
      begin
        LStashed([99]);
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
      'Waterfall_Cross_Thread_Next_After_Return');
    Assert.AreEqual(1, LSecondCount);
    LStashed := nil;
  finally
    LScope.Dispose;
  end;
end;

procedure TEventsTests.On_NilHandler_Raises_EOasisError;
var
  LScope: IEffectScope;
  LBus: IEventBus;
begin
  LScope := TEffectScope.Create;
  try
    LBus := TEventBus.Create(LScope, nil);
    Assert.WillRaise(
      procedure begin LBus.On('e', TEventHandler(nil)); end,
      EOasisError);
    Assert.WillRaise(
      procedure begin LBus.OnWaterfall('w', TWaterfallHandler(nil)); end,
      EOasisError);
    Assert.WillRaise(
      procedure begin LBus.OnBail('b', TBailHandler(nil)); end,
      EOasisError);
    Assert.WillRaise(
      procedure begin LBus.OnValue('v', TValueHandler(nil)); end,
      EOasisError);
  finally
    LScope.Dispose;
  end;
end;

type
  TReenterEventScope = class(TInterfacedObject, IEffectScope)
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

constructor TReenterEventScope.Create(AOnDestroy: TProc);
begin
  inherited Create;
  FOnDestroy := AOnDestroy;
end;

destructor TReenterEventScope.Destroy;
begin
  if Assigned(FOnDestroy) then
    FOnDestroy();
  inherited Destroy;
end;

function TReenterEventScope.IsActive: Boolean;
begin
  Result := True;
end;

function TReenterEventScope.Add(AEffect: TEffectFn): TDisposer;
begin
  Result := nil;
end;

function TReenterEventScope.AddCleanup(ACleanup: TDisposer): TDisposer;
begin
  Result := nil;
end;

procedure TReenterEventScope.AddDisposable(AObj: IInterface);
begin
end;

procedure TReenterEventScope.Dispose;
begin
end;

procedure RunEventTestWithTimeout(const ALabel: string; AProc: TProc);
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

function MakeReenterEventScope(ABus: TEventBus; AHits: PInteger): IEffectScope;
begin
  Result := TReenterEventScope.Create(
    procedure
    begin
      ABus.Emit('reenter', []);
      TInterlocked.Increment(AHits^);
    end);
end;

procedure SetBusOwnerReenter(ABus: TEventBus; AHits: PInteger);
begin
  ABus.SetOwnerScope(MakeReenterEventScope(ABus, AHits));
end;

procedure SetBusThreadOwnerReenter(ABus: TEventBus; AHits: PInteger);
begin
  ABus.SetThreadOwnerScope(MakeReenterEventScope(ABus, AHits));
end;

procedure TEventsTests.Reentrant_OwnerScope_Destroy_Does_Not_Deadlock;
begin
  RunEventTestWithTimeout('Events.SetOwnerScope/SetThreadOwnerScope',
    procedure
    var
      LBusObj: TEventBus;
      LBus: IEventBus;
      LHits: Integer;
    begin
      LHits := 0;
      LBusObj := TEventBus.Create(nil, nil);
      LBus := LBusObj;

      SetBusOwnerReenter(LBusObj, @LHits);
      LBus.SetOwnerScope(nil);
      Assert.AreEqual<Integer>(1, TInterlocked.CompareExchange(LHits, 0, 0), 'SetOwnerScope');

      SetBusThreadOwnerReenter(LBusObj, @LHits);
      SetBusThreadOwnerReenter(LBusObj, @LHits);
      Assert.AreEqual<Integer>(2, TInterlocked.CompareExchange(LHits, 0, 0), 'SetThreadOwnerScope overwrite');
      LBusObj.SetThreadOwnerScope(nil);
      Assert.AreEqual<Integer>(3, TInterlocked.CompareExchange(LHits, 0, 0), 'SetThreadOwnerScope remove');
    end);
end;

procedure TEventsTests.RemoveListener_Missing_And_Existing_Tokens_And_EmitValue;
var
  LBus: IEventBus;
  D1, D2, D3: TDisposer;
  LTrace: TList<string>;
  LValSum: Integer;
begin
  LTrace := TList<string>.Create;
  try
    LBus := TEventBus.Create(nil, nil);
    { Missing event key }
    LBus.RemoveListener('missing', 1);
    LBus.RemoveListener('missing', 999);

    { Missing token with 1 listener }
    D1 := LBus.On('ev',
      procedure(const A: array of const)
      begin
        LTrace.Add('1');
      end);
    LBus.RemoveListener('ev', 9999);
    LBus.Emit('ev', []);
    Assert.AreEqual<Integer>(1, Integer(LTrace.Count));
    Assert.AreEqual('1', LTrace[0]);

    { Missing token and Length-1 copy with 3 listeners }
    D2 := LBus.On('ev',
      procedure(const A: array of const)
      begin
        LTrace.Add('2');
      end);
    D3 := LBus.On('ev',
      procedure(const A: array of const)
      begin
        LTrace.Add('3');
      end);
    LBus.RemoveListener('ev', 9999);
    LTrace.Clear;
    D2();
    LBus.Emit('ev', []);
    Assert.AreEqual<Integer>(2, Integer(LTrace.Count));
    Assert.AreEqual('1', LTrace[0]);
    Assert.AreEqual('3', LTrace[1]);

    { Idempotent second remove + final Length=1 removal }
    D2();
    D1();
    LTrace.Clear;
    LBus.Emit('ev', []);
    Assert.AreEqual<Integer>(1, Integer(LTrace.Count));
    Assert.AreEqual('3', LTrace[0]);

    D3();
    LTrace.Clear;
    LBus.Emit('ev', []);
    Assert.AreEqual<Integer>(0, Integer(LTrace.Count));
    { Removing again after event entry is gone }
    D3();

    { EmitValue index-loop path }
    LValSum := 0;
    D1 := LBus.OnValue('val',
      procedure(const AValue: TValue)
      begin
        Inc(LValSum, AValue.AsInteger);
      end);
    D2 := LBus.OnValue('val',
      procedure(const AValue: TValue)
      begin
        Inc(LValSum, AValue.AsInteger * 10);
      end);
    LBus.EmitValue('val', TValue.From<Integer>(3));
    Assert.AreEqual<Integer>(33, LValSum);
    D1();
    D2();
  finally
    LTrace.Free;
  end;
end;

type
  TFailingBailParent = class(TInterfacedObject, IEventBus)
  public
    function On(const AEvent: TEventKey; AHandler: TEventHandler): TDisposer;
    function OnWaterfall(const AEvent: TEventKey;
      AHandler: TWaterfallHandler): TDisposer;
    function OnBail(const AEvent: TEventKey; AHandler: TBailHandler): TDisposer;
    function OnValue(const AEvent: TEventKey; AHandler: TValueHandler): TDisposer;
    procedure Emit(const AEvent: TEventKey; const AArgs: array of const);
    procedure Serial(const AEvent: TEventKey; const AArgs: array of const);
    function Waterfall(const AEvent: TEventKey;
      const AArgs: array of const): Boolean;
    function Bail(const AEvent: TEventKey; const AArgs: array of const): TValue;
    procedure EmitValue(const AEvent: TEventKey; const AValue: TValue);
    procedure RemoveListener(const AEvent: TEventKey; AToken: Integer);
    procedure SetOwnerScope(AScope: IEffectScope);
  end;

  TProbeActiveScope = class(TInterfacedObject, IEffectScope)
  strict private
    FActive: Boolean;
    FOnIsActive: TProc;
  public
    constructor Create(AActive: Boolean; AOnIsActive: TProc);
    function IsActive: Boolean;
    function Add(AEffect: TEffectFn): TDisposer;
    function AddCleanup(ACleanup: TDisposer): TDisposer;
    procedure AddDisposable(AObj: IInterface);
    procedure Dispose;
  end;

function TFailingBailParent.On(const AEvent: TEventKey;
  AHandler: TEventHandler): TDisposer;
begin
  Result := OasisMakeDisposer(nil);
end;

function TFailingBailParent.OnWaterfall(const AEvent: TEventKey;
  AHandler: TWaterfallHandler): TDisposer;
begin
  Result := OasisMakeDisposer(nil);
end;

function TFailingBailParent.OnBail(const AEvent: TEventKey;
  AHandler: TBailHandler): TDisposer;
begin
  Result := OasisMakeDisposer(nil);
end;

function TFailingBailParent.OnValue(const AEvent: TEventKey;
  AHandler: TValueHandler): TDisposer;
begin
  Result := OasisMakeDisposer(nil);
end;

procedure TFailingBailParent.Emit(const AEvent: TEventKey;
  const AArgs: array of const);
begin
end;

procedure TFailingBailParent.Serial(const AEvent: TEventKey;
  const AArgs: array of const);
begin
end;

function TFailingBailParent.Waterfall(const AEvent: TEventKey;
  const AArgs: array of const): Boolean;
begin
  Result := True;
end;

function TFailingBailParent.Bail(const AEvent: TEventKey;
  const AArgs: array of const): TValue;
begin
  raise EInvalidOpException.Create('parent-bail-boom');
end;

procedure TFailingBailParent.EmitValue(const AEvent: TEventKey;
  const AValue: TValue);
begin
end;

procedure TFailingBailParent.RemoveListener(const AEvent: TEventKey;
  AToken: Integer);
begin
end;

procedure TFailingBailParent.SetOwnerScope(AScope: IEffectScope);
begin
end;

constructor TProbeActiveScope.Create(AActive: Boolean; AOnIsActive: TProc);
begin
  inherited Create;
  FActive := AActive;
  FOnIsActive := AOnIsActive;
end;

function TProbeActiveScope.IsActive: Boolean;
begin
  if Assigned(FOnIsActive) then
    FOnIsActive();
  Result := FActive;
end;

function TProbeActiveScope.Add(AEffect: TEffectFn): TDisposer;
begin
  Result := OasisMakeDisposer(nil);
end;

function TProbeActiveScope.AddCleanup(ACleanup: TDisposer): TDisposer;
begin
  Result := OasisMakeDisposer(nil);
end;

procedure TProbeActiveScope.AddDisposable(AObj: IInterface);
begin
end;

procedure TProbeActiveScope.Dispose;
begin
  FActive := False;
end;

procedure TEventsTests.Bail_Parent_NonOasisEventError_Is_Isolated_And_Aggregated;
var
  LParent, LChild: IEventBus;
  LD1: TDisposer;
  LRaised, LHasChild, LHasParent: Boolean;
  LMsg: string;
begin
  LParent := TFailingBailParent.Create;
  LChild := TEventBus.Create(nil, LParent);

  { Subcase A: non-matching child + non-EOasisEventError from parent }
  LD1 := LChild.OnBail('ev',
    function(const A: array of const): TValue
    begin
      Result := False;
    end);
  LRaised := False;
  LHasParent := False;
  try
    LChild.Bail('ev', []);
  except
    on E: EOasisEventError do
    begin
      LRaised := True;
      for LMsg in E.Messages do
        if Pos('parent-bail-boom', LMsg) > 0 then
          LHasParent := True;
    end;
  end;
  Assert.IsTrue(LRaised, 'Bail must wrap parent non-EOasisEventError in EOasisEventError');
  Assert.IsTrue(LHasParent, 'aggregated error must include parent message');
  LD1();

  { Subcase B: throwing child + non-EOasisEventError from parent }
  LD1 := LChild.OnBail('ev',
    function(const A: array of const): TValue
    begin
      raise Exception.Create('child-bail-boom');
    end);
  LRaised := False;
  LHasChild := False;
  LHasParent := False;
  try
    LChild.Bail('ev', []);
  except
    on E: EOasisEventError do
    begin
      LRaised := True;
      Assert.AreEqual<Integer>(2, Length(E.Messages));
      for LMsg in E.Messages do
      begin
        if Pos('child-bail-boom', LMsg) > 0 then
          LHasChild := True;
        if Pos('parent-bail-boom', LMsg) > 0 then
          LHasParent := True;
      end;
    end;
  end;
  Assert.IsTrue(LRaised, 'Bail must aggregate child and parent errors');
  Assert.IsTrue(LHasChild, 'aggregated error must include child message');
  Assert.IsTrue(LHasParent, 'aggregated error must include parent message');
  LD1();
end;

procedure TEventsTests.Subscribe_With_Disposed_OwnerScope_Returns_NoOp_And_IsActive_Runs_LockFree;
var
  LScope, LDefaultScope, LThreadScope: IEffectScope;
  LBus: IEventBus;
  LBusObj: TEventBus;
  D1, D2, D3, D4: TDisposer;
  LCalls: Integer;
begin
  LCalls := 0;
  LScope := TEffectScope.Create;
  LBus := TEventBus.Create(LScope, nil);
  LScope.Dispose;

  D1 := LBus.On('ev',
    procedure(const A: array of const)
    begin
      Inc(LCalls);
    end);
  D2 := LBus.OnWaterfall('ev',
    procedure(const A: array of const; const ANext: TWaterfallNext)
    begin
      Inc(LCalls);
      ANext(A);
    end);
  D3 := LBus.OnBail('ev',
    function(const A: array of const): TValue
    begin
      Inc(LCalls);
      Result := True;
    end);
  D4 := LBus.OnValue('ev',
    procedure(const AValue: TValue)
    begin
      Inc(LCalls);
    end);
  Assert.IsTrue(Assigned(D1) and Assigned(D2) and Assigned(D3) and Assigned(D4));
  LBus.Emit('ev', []);
  Assert.IsTrue(LBus.Waterfall('ev', []));
  Assert.IsTrue(LBus.Bail('ev', []).IsEmpty);
  LBus.EmitValue('ev', TValue.From<Integer>(1));
  Assert.AreEqual<Integer>(0, LCalls, 'disposed owner scope must skip listener registration');
  D1(); D1();
  D2(); D2();
  D3(); D3();
  D4(); D4();

  { Thread owner disposed while default owner is still active }
  LDefaultScope := TEffectScope.Create;
  LThreadScope := TEffectScope.Create;
  LThreadScope.Dispose;
  LBusObj := TEventBus.Create(LDefaultScope, nil);
  LBus := LBusObj;
  try
    LBusObj.SetThreadOwnerScope(LThreadScope);
    D1 := LBus.On('ev',
      procedure(const A: array of const)
      begin
        Inc(LCalls);
      end);
    LBus.Emit('ev', []);
    Assert.AreEqual<Integer>(0, LCalls, 'disposed thread owner scope must skip listener registration');
    D1();
    LBusObj.SetThreadOwnerScope(nil);
  finally
    LDefaultScope.Dispose;
  end;

  { Verify IsActive is invoked outside FLock by re-entering the bus inside IsActive }
  RunEventTestWithTimeout('Events.Subscribe.IsActiveOutsideLock',
    procedure
    var
      LProbeScope: IEffectScope;
      LProbeBus: IEventBus;
      LProbed, LHits: Integer;
      LD: TDisposer;
    begin
      LProbed := 0;
      LHits := 0;
      LProbeBus := TEventBus.Create(nil, nil);
      LProbeScope := TProbeActiveScope.Create(False,
        procedure
        begin
          Inc(LProbed);
          LProbeBus.Emit('probe', []);
          LProbeBus.RemoveListener('probe', 0);
        end);
      LProbeBus.SetOwnerScope(LProbeScope);
      LD := LProbeBus.On('ev',
        procedure(const A: array of const)
        begin
          Inc(LHits);
        end);
      LProbeBus.Emit('ev', []);
      Assert.AreEqual<Integer>(1, LProbed);
      Assert.AreEqual<Integer>(0, LHits);
      LD();
      LProbeBus.SetOwnerScope(nil);
    end);
end;

initialization
  TDUnitX.RegisterTestFixture(TEventsTests);

end.
