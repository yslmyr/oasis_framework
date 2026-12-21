unit Oasis.Parity.Tests;

interface

uses
  DUnitX.TestFramework, System.SysUtils, System.Types, System.Rtti,
  Oasis.Types, Oasis.Errors, Oasis.Effects, Oasis.Services, Oasis.Events,
  Oasis.Context, Oasis.Plugin, Oasis.TypedEvents,
  Oasis.Loader, Oasis.Host;

type
  IGreetCfg = interface
    ['{3A21D001-0000-0000-0000-000000000001}']
    function Prefix: string;
  end;

  [TestFixture]
  TParityTests = class
  public
    { #1 bail }
    [Test]
    procedure Bail_FirstTruthyWinsAndStops;

    [Test]
    procedure Bail_AllFalsyReturnsEmpty;

    [Test]
    procedure Bail_BubblesToParent;

    [Test]
    procedure Bail_SingleFalseReturnsEmpty;

    [Test]
    procedure Bail_ListenerException_Isolated_And_Aggregates;

    { #2 strongly-typed events }
    [Test]
    procedure TypedEvent_RecordPayloadRoundtrip;

    [Test]
    procedure TypedEvent_AutoUnsubOnScopeDispose;

    [Test]
    procedure TypedEvent_NilBus_Or_NilHandler_Raises_EOasisError;
    { #3 fiber state machine }
    [Test]
    procedure PluginState_Lifecycle_Active_Failed_Disposed;

    [Test]
    procedure PluginState_HostPending_WhenDependencyMissing;

    [Test]
    procedure PluginState_ReloadReturnsToActive;

    { #4 truthiness contract }
    [Test]
    procedure OasisIsTruthy_Matches_Baseline_Semantics;
  end;

implementation

uses
  System.Variants, System.Classes;

type
  TNeedCfg = class(TOasisPlugin)
  public
    constructor Create;
    { mounted only to prove it stays fsPending - Apply never runs }
    procedure Apply(const Ctx: IContext); override;
  end;

  TSteady = class(TOasisPlugin)
  public
    constructor Create;
    procedure Apply(const Ctx: IContext); override;
  end;

  TThrowingParentBus = class(TInterfacedObject, IEventBus)
  public
    function On(const AEvent: TEventKey; AHandler: TEventHandler): TDisposer; overload;
    function OnWaterfall(const AEvent: TEventKey; AHandler: TWaterfallHandler): TDisposer; overload;
    function OnBail(const AEvent: TEventKey; AHandler: TBailHandler): TDisposer; overload;
    function OnValue(const AEvent: TEventKey; AHandler: TValueHandler): TDisposer; overload;
    procedure Emit(const AEvent: TEventKey; const AArgs: array of const);
    procedure Serial(const AEvent: TEventKey; const AArgs: array of const);
    function Waterfall(const AEvent: TEventKey; const AArgs: array of const): Boolean;
    function Bail(const AEvent: TEventKey; const AArgs: array of const): TValue;
    procedure EmitValue(const AEvent: TEventKey; const AValue: TValue);
    procedure RemoveListener(const AEvent: TEventKey; AToken: Integer);
    procedure SetOwnerScope(AScope: IEffectScope);
  end;

{ TNeedCfg }

constructor TNeedCfg.Create;
begin
  inherited Create('needs-cfg');
  AddInject(IGreetCfg);
end;

procedure TNeedCfg.Apply(const Ctx: IContext);
begin
  { no-op - the plugin is dependency-starved by design and never activates }
end;

{ TSteady }
constructor TSteady.Create;
begin
  inherited Create('steady');
end;

procedure TSteady.Apply(const Ctx: IContext);
begin
  { no-op plugin - only its state matters }
end;

{ TThrowingParentBus }

function TThrowingParentBus.On(const AEvent: TEventKey;
  AHandler: TEventHandler): TDisposer;
begin
  Result := nil;
end;

function TThrowingParentBus.OnWaterfall(const AEvent: TEventKey;
  AHandler: TWaterfallHandler): TDisposer;
begin
  Result := nil;
end;

function TThrowingParentBus.OnBail(const AEvent: TEventKey;
  AHandler: TBailHandler): TDisposer;
begin
  Result := nil;
end;

function TThrowingParentBus.OnValue(const AEvent: TEventKey;
  AHandler: TValueHandler): TDisposer;
begin
  Result := nil;
end;

procedure TThrowingParentBus.Emit(const AEvent: TEventKey;
  const AArgs: array of const);
begin
end;

procedure TThrowingParentBus.Serial(const AEvent: TEventKey;
  const AArgs: array of const);
begin
end;

function TThrowingParentBus.Waterfall(const AEvent: TEventKey;
  const AArgs: array of const): Boolean;
begin
  Result := True;
end;

function TThrowingParentBus.Bail(const AEvent: TEventKey;
  const AArgs: array of const): TValue;
begin
  raise EOasisError.Create('parent-direct-error');
end;

procedure TThrowingParentBus.EmitValue(const AEvent: TEventKey;
  const AValue: TValue);
begin
end;

procedure TThrowingParentBus.RemoveListener(const AEvent: TEventKey;
  AToken: Integer);
begin
end;

procedure TThrowingParentBus.SetOwnerScope(AScope: IEffectScope);
begin
end;

{ TParityTests - bail }

procedure TParityTests.Bail_FirstTruthyWinsAndStops;
var
  LScope: IEffectScope;
  LBus: IEventBus;
  LCalls: Integer;
  LResult: TValue;
begin
  LCalls := 0;
  LScope := TEffectScope.Create;
  LBus := TEventBus.Create(LScope, nil);
  LBus.OnBail('q',
    function(const A: array of const): TValue
    begin
      Inc(LCalls);
      Result := TValue.Empty;   { falsy - chain continues }
    end);
  LBus.OnBail('q',
    function(const A: array of const): TValue
    begin
      Inc(LCalls);
      Result := 'winner';       { first truthy wins }
    end);
  LBus.OnBail('q',
    function(const A: array of const): TValue
    begin
      Inc(LCalls);              { must NOT run - chain stopped }
      Result := 'never';
    end);
  LResult := LBus.Bail('q', []);
  Assert.AreEqual(2, LCalls, 'downstream bail listener must not run');
  Assert.IsTrue(LResult.IsType<string>);
  Assert.AreEqual('winner', LResult.AsString);
  LScope.Dispose;
end;

procedure TParityTests.Bail_AllFalsyReturnsEmpty;
var
  LScope: IEffectScope;
  LBus: IEventBus;
begin
  LScope := TEffectScope.Create;
  LBus := TEventBus.Create(LScope, nil);
  LBus.OnBail('q',
    function(const A: array of const): TValue
    begin
      Result := TValue.Empty;   { empty }
    end);
  LBus.OnBail('q',
    function(const A: array of const): TValue
    begin
      Result := False;          { falsy boolean last - exposes tail overwrite }
    end);
  Assert.IsTrue(LBus.Bail('q', []).IsEmpty,
    'no truthy result -> TValue.Empty');
  LScope.Dispose;
end;

procedure TParityTests.Bail_BubblesToParent;
var
  LRootScope, LForkScope: IEffectScope;
  LRootBus, LForkBus: IEventBus;
begin
  LRootScope := TEffectScope.Create;
  LForkScope := TEffectScope.Create;
  LRootBus := TEventBus.Create(LRootScope, nil);
  LForkBus := TEventBus.Create(LForkScope, LRootBus);
  LRootBus.OnBail('q',
    function(const A: array of const): TValue
    begin
      Result := 'from-root';
    end);
  Assert.AreEqual('from-root', LForkBus.Bail('q', []).AsString,
    'fork bail falls through to the parent chain');
  LForkScope.Dispose;
  LRootScope.Dispose;
end;

procedure TParityTests.Bail_SingleFalseReturnsEmpty;
var
  LScope: IEffectScope;
  LBus: IEventBus;
begin
  LScope := TEffectScope.Create;
  try
    LBus := TEventBus.Create(LScope, nil);
    LBus.OnBail('q',
      function(const A: array of const): TValue
      begin
        Result := False;
      end);
    Assert.IsTrue(LBus.Bail('q', []).IsEmpty,
      'single falsy listener must return TValue.Empty');
  finally
    LScope.Dispose;
  end;
end;

procedure TParityTests.Bail_ListenerException_Isolated_And_Aggregates;
var
  LScope, LParentScope, LChildScope: IEffectScope;
  LBus, LParentBus, LChildBus, LStubParent: IEventBus;
  LRes: TValue;
  LAfterFail, LNeverRun, LChildSecondRan: Integer;
  LAggRaised, LPropagated: Boolean;
begin
  { (a) Listener exception isolation + truthy short-circuit suppresses earlier error }
  LAfterFail := 0;
  LNeverRun := 0;
  LScope := TEffectScope.Create;
  try
    LBus := TEventBus.Create(LScope, nil);
    LBus.OnBail('q',
      function(const A: array of const): TValue
      begin
        raise Exception.Create('c-fail-1');
      end);
    LBus.OnBail('q',
      function(const A: array of const): TValue
      begin
        Inc(LAfterFail);
        Result := 'recovered';
      end);
    LBus.OnBail('q',
      function(const A: array of const): TValue
      begin
        Inc(LNeverRun);
        Result := 'never';
      end);
    LRes := LBus.Bail('q', []);
    Assert.AreEqual<Integer>(1, LAfterFail);
    Assert.AreEqual<Integer>(0, LNeverRun);
    Assert.AreEqual('recovered', LRes.AsString);
  finally
    LScope.Dispose;
  end;

  { (b) Child + parent TEventBus EOasisEventError aggregation }
  LChildSecondRan := 0;
  LAggRaised := False;
  LParentScope := TEffectScope.Create;
  LChildScope := TEffectScope.Create;
  try
    LParentBus := TEventBus.Create(LParentScope, nil);
    LChildBus := TEventBus.Create(LChildScope, LParentBus);
    LChildBus.OnBail('agg',
      function(const A: array of const): TValue
      begin
        raise Exception.Create('child-boom');
      end);
    LChildBus.OnBail('agg',
      function(const A: array of const): TValue
      begin
        Inc(LChildSecondRan);
        Result := False;
      end);
    LParentBus.OnBail('agg',
      function(const A: array of const): TValue
      begin
        raise Exception.Create('parent-boom');
      end);
    try
      LChildBus.Bail('agg', []);
    except
      on E: EOasisEventError do
      begin
        LAggRaised := True;
        Assert.AreEqual<Integer>(1, LChildSecondRan);
        Assert.AreEqual<Integer>(2, Integer(Length(E.Messages)));
        Assert.IsTrue(E.Messages[0].Contains('child-boom'));
        Assert.IsTrue(E.Messages[1].Contains('parent-boom'));
      end;
    end;
    Assert.IsTrue(LAggRaised, 'expected aggregated EOasisEventError');
  finally
    LChildScope.Dispose;
    LParentScope.Dispose;
  end;

  { (c) Parent truthy short-circuit suppresses child error }
  LParentScope := TEffectScope.Create;
  LChildScope := TEffectScope.Create;
  try
    LParentBus := TEventBus.Create(LParentScope, nil);
    LChildBus := TEventBus.Create(LChildScope, LParentBus);
    LChildBus.OnBail('save',
      function(const A: array of const): TValue
      begin
        raise Exception.Create('child-suppressed');
      end);
    LParentBus.OnBail('save',
      function(const A: array of const): TValue
      begin
        Result := 'parent-saved';
      end);
    LRes := LChildBus.Bail('save', []);
    Assert.AreEqual('parent-saved', LRes.AsString);
  finally
    LChildScope.Dispose;
    LParentScope.Dispose;
  end;

  { (d) Custom stub IEventBus parent raising non-EOasisEventError is isolated
    and aggregated into EOasisEventError (BC-5(3), aligned with Emit/EmitValue) }
  LPropagated := False;
  LChildScope := TEffectScope.Create;
  try
    LStubParent := TThrowingParentBus.Create;
    LChildBus := TEventBus.Create(LChildScope, LStubParent);
    LChildBus.OnBail('prop',
      function(const A: array of const): TValue
      begin
        raise Exception.Create('child-before-parent');
      end);
    try
      LChildBus.Bail('prop', []);
    except
      on E: EOasisEventError do
      begin
        LPropagated := True;
        Assert.AreEqual<Integer>(2, Length(E.Messages));
        Assert.IsTrue(E.Messages[0].Contains('child-before-parent'),
          'expected child error message, got: ' + E.Messages[0]);
        Assert.IsTrue(E.Messages[1].Contains('parent-direct-error'),
          'expected parent error message, got: ' + E.Messages[1]);
      end;
    end;
    Assert.IsTrue(LPropagated,
      'expected parent non-EOasisEventError to be aggregated into EOasisEventError');
  finally
    LChildScope.Dispose;
  end;
end;

{ TParityTests - strongly-typed events }

procedure TParityTests.TypedEvent_RecordPayloadRoundtrip;
var
  LScope: IEffectScope;
  LBus: IEventBus;
  LMove: TOasisEvent<TPoint>;
  LGot: TPoint;
begin
  LGot.X := 0;
  LGot.Y := 0;
  LScope := TEffectScope.Create;
  LBus := TEventBus.Create(LScope, nil);
  LMove := TOasisEvent<TPoint>.Create('mouse/move');
  LMove.Subscribe(LBus,
    procedure(P: TPoint)
    begin
      LGot := P;   { fully typed - field access at compile time }
    end);
  LMove.Emit(LBus, Point(3, 4));
  Assert.AreEqual(3, LGot.X);
  Assert.AreEqual(4, LGot.Y);
  LScope.Dispose;
end;

procedure TParityTests.TypedEvent_AutoUnsubOnScopeDispose;
var
  LScope: IEffectScope;
  LBus: IEventBus;
  LMove: TOasisEvent<Integer>;
  LCount: Integer;
begin
  LCount := 0;
  LScope := TEffectScope.Create;
  LBus := TEventBus.Create(LScope, nil);
  LMove := TOasisEvent<Integer>.Create('tick');
  LMove.Subscribe(LBus,
    procedure(N: Integer)
    begin
      Inc(LCount);
    end);
  LMove.Emit(LBus, 1);
  LScope.Dispose;               { auto-unsubscribe via the underlying bus }
  LMove.Emit(LBus, 2);          { nobody listening }
  Assert.AreEqual(1, LCount);
end;

procedure TParityTests.TypedEvent_NilBus_Or_NilHandler_Raises_EOasisError;
var
  LScope: IEffectScope;
  LBus: IEventBus;
  LEvt: TOasisEvent<Integer>;
begin
  LEvt := TOasisEvent<Integer>.Create('typed/nil');
  LScope := TEffectScope.Create;
  try
    LBus := TEventBus.Create(LScope, nil);
    Assert.WillRaise(
      procedure
      begin
        LEvt.Subscribe(nil, procedure(N: Integer) begin end);
      end,
      EOasisError);
    Assert.WillRaise(
      procedure
      begin
        LEvt.Subscribe(LBus, TProc<Integer>(nil));
      end,
      EOasisError);
    Assert.WillRaise(
      procedure
      begin
        LEvt.Emit(nil, 42);
      end,
      EOasisError);
  finally
    LScope.Dispose;
  end;
end;

{ TParityTests - fiber state machine }

procedure TParityTests.PluginState_Lifecycle_Active_Failed_Disposed;
var
  Ctx: IContext;
begin
  Ctx := TContext.Create('root');
  Assert.AreEqual(fsDisposed, Ctx.PluginState('never-mounted'));

  Ctx.Plugin('ok', procedure(C: IContext) begin end);
  Assert.AreEqual(fsActive, Ctx.PluginState('ok'));

  Ctx.Plugin('bad', procedure(C: IContext) begin raise Exception.Create('x'); end);
  Assert.AreEqual(fsFailed, Ctx.PluginState('bad'),
    'failed entry is KEPT so its state is queryable');

  Ctx.Unload('ok');
  Assert.AreEqual(fsDisposed, Ctx.PluginState('ok'));

  Ctx.Dispose;
end;

procedure TParityTests.PluginState_HostPending_WhenDependencyMissing;
var
  Host: THost;
begin
  Host := THost.Create;
  try
    Host.Mount(TNeedCfg.Create);   { injects IGreetCfg, which nobody provides }
    Host.Mount(TSteady.Create);
    Host.Start;
    Assert.AreEqual(fsPending, Host.PluginState('needs-cfg'),
      'dependency-starved plugin is Host-level fsPending');
    Assert.AreEqual(fsActive, Host.PluginState('steady'));
    Assert.AreEqual(fsDisposed, Host.PluginState('nobody'));
  finally
    Host.Free;
  end;
end;

procedure TParityTests.PluginState_ReloadReturnsToActive;
var
  Ctx: IContext;
  LRuns: Integer;
begin
  LRuns := 0;
  Ctx := TContext.Create('root');
  Ctx.Plugin('p',
    procedure(C: IContext)
    begin
      Inc(LRuns);
    end);
  Assert.AreEqual(fsActive, Ctx.PluginState('p'));
  Ctx.Reload('p');
  Assert.AreEqual(fsActive, Ctx.PluginState('p'),
    'reload remounts under a fresh entry');
  Assert.AreEqual(2, LRuns);
  Ctx.Dispose;
end;

{ TParityTests - truthiness contract }

procedure TParityTests.OasisIsTruthy_Matches_Baseline_Semantics;
var
  LByteFalse, LByteTrue: ByteBool;
  LWordFalse, LWordTrue: WordBool;
  LLongFalse, LLongTrue: LongBool;
  LV: Variant;
  LCls: TClass;
  LPtr: Pointer;
  LMethod: TNotifyEvent;
  LBytes: TArray<Byte>;
  LObj: TObject;
  LIntf: IInterface;
  LScope: IEffectScope;
  LBus: IEventBus;
  LRes: TValue;
begin
  { Falsy cases matching baf0116 baseline }
  Assert.IsFalse(OasisIsTruthy(TValue.Empty), 'TValue.Empty must be falsy');
  Assert.IsFalse(OasisIsTruthy(TValue.From<Boolean>(False)), 'Boolean False must be falsy');

  LByteFalse := False;
  Assert.IsFalse(OasisIsTruthy(TValue.From<ByteBool>(LByteFalse)), 'ByteBool False must be falsy');
  LWordFalse := False;
  Assert.IsFalse(OasisIsTruthy(TValue.From<WordBool>(LWordFalse)), 'WordBool False must be falsy');
  LLongFalse := False;
  Assert.IsFalse(OasisIsTruthy(TValue.From<LongBool>(LLongFalse)), 'LongBool False must be falsy');

  LV := Unassigned;
  Assert.IsFalse(OasisIsTruthy(TValue.From<Variant>(LV)), 'Variant Unassigned must be falsy');
  LV := 0;
  Assert.IsFalse(OasisIsTruthy(TValue.From<Variant>(LV)), 'Variant 0 must be falsy');
  LV := False;
  Assert.IsFalse(OasisIsTruthy(TValue.From<Variant>(LV)), 'Variant False must be falsy');

  LCls := nil;
  Assert.IsFalse(OasisIsTruthy(TValue.From<TClass>(LCls)), 'nil TClass must be falsy');
  LPtr := nil;
  Assert.IsFalse(OasisIsTruthy(TValue.From<Pointer>(LPtr)), 'nil Pointer must be falsy');
  LMethod := nil;
  Assert.IsFalse(OasisIsTruthy(TValue.From<TNotifyEvent>(LMethod)), 'nil TNotifyEvent must be falsy');
  LBytes := nil;
  Assert.IsFalse(OasisIsTruthy(TValue.From<TArray<Byte>>(LBytes)), 'nil dynarray must be falsy');
  LObj := nil;
  Assert.IsFalse(OasisIsTruthy(TValue.From<TObject>(LObj)), 'nil TObject must be falsy');
  LIntf := nil;
  Assert.IsFalse(OasisIsTruthy(TValue.From<IInterface>(LIntf)), 'nil IInterface must be falsy');

  { Truthy cases including mandatory Delphi semantics edge cases }
  Assert.IsTrue(OasisIsTruthy(TValue.From<Boolean>(True)), 'Boolean True must be truthy');
  LByteTrue := True;
  Assert.IsTrue(OasisIsTruthy(TValue.From<ByteBool>(LByteTrue)), 'ByteBool True must be truthy');
  LWordTrue := True;
  Assert.IsTrue(OasisIsTruthy(TValue.From<WordBool>(LWordTrue)), 'WordBool True must be truthy');
  LLongTrue := True;
  Assert.IsTrue(OasisIsTruthy(TValue.From<LongBool>(LLongTrue)), 'LongBool True must be truthy');
  LV := True;
  Assert.IsTrue(OasisIsTruthy(TValue.From<Variant>(LV)), 'Variant True must be truthy');
  LV := 1;
  Assert.IsTrue(OasisIsTruthy(TValue.From<Variant>(LV)), 'Variant 1 must be truthy');
  LV := Null;
  Assert.IsTrue(OasisIsTruthy(TValue.From<Variant>(LV)), 'Variant Null must be truthy');
  Assert.IsTrue(OasisIsTruthy(TValue.From<Integer>(0)), 'Integer 0 must be truthy');
  Assert.IsTrue(OasisIsTruthy(TValue.From<string>('')), 'empty string must be truthy');
  LCls := TObject;
  Assert.IsTrue(OasisIsTruthy(TValue.From<TClass>(LCls)), 'non-nil TClass must be truthy');
  LPtr := Pointer(1);
  Assert.IsTrue(OasisIsTruthy(TValue.From<Pointer>(LPtr)), 'non-nil Pointer must be truthy');

  LObj := TObject.Create;
  try
    Assert.IsTrue(OasisIsTruthy(TValue.From<TObject>(LObj)), 'live TObject must be truthy');
  finally
    LObj.Free;
  end;
  LIntf := TInterfacedObject.Create;
  Assert.IsTrue(OasisIsTruthy(TValue.From<IInterface>(LIntf)), 'live IInterface must be truthy');
  LIntf := nil;

  { End-to-end Bail dispatch: falsy ByteBool, Variant(False), and nil TClass must not short-circuit }
  LScope := TEffectScope.Create;
  try
    LBus := TEventBus.Create(LScope, nil);
    LBus.OnBail('t',
      function(const A: array of const): TValue
      var
        B: ByteBool;
      begin
        B := False;
        Result := TValue.From<ByteBool>(B);
      end);
    LBus.OnBail('t',
      function(const A: array of const): TValue
      var
        V: Variant;
      begin
        V := False;
        Result := TValue.From<Variant>(V);
      end);
    LBus.OnBail('t',
      function(const A: array of const): TValue
      var
        C: TClass;
      begin
        C := nil;
        Result := TValue.From<TClass>(C);
      end);
    LBus.OnBail('t',
      function(const A: array of const): TValue
      begin
        Result := 'won';
      end);
    LRes := LBus.Bail('t', []);
    Assert.AreEqual('won', LRes.AsString);
  finally
    LScope.Dispose;
  end;
end;

initialization
  TDUnitX.RegisterTestFixture(TParityTests);

end.
