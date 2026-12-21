unit Oasis.Services.Tests;

interface

uses
  DUnitX.TestFramework, System.SysUtils, System.Classes, System.SyncObjs,
  Oasis.Types, Oasis.Errors, Oasis.Effects, Oasis.Services, Oasis.Inject;

type
  ICounter = interface
    ['{11111111-0000-0000-0000-000000000001}']
    function Value: Integer;
  end;

  TCounter = class(TInterfacedObject, ICounter)
  strict private
    FValue: Integer;
  public
    constructor Create(AValue: Integer);
    function Value: Integer;
  end;

  [TestFixture]
  TServicesTests = class
  public
    [Test]
    procedure Register_Then_Get_Returns_The_Instance;

    [Test]
    procedure Get_Missing_Raises_EOasisServiceNotFound;

    [Test]
    procedure Resolve_Missing_Returns_False;

    [Test]
    procedure Lookup_Walks_Parent_Chain;

    [Test]
    procedure Child_Shadows_Parent;

    [Test]
    procedure Register_Fires_OnServiceAdded;

    [Test]
    procedure Child_Lazy_Factory_Can_Decorate_Parent_Same_GUID;

    [Test]
    procedure Concurrent_Register_And_Resolve_Stress;

    [Test]
    procedure Injector_InvalidateModule_Clears_Cached_Class;

    [Test]
    procedure RegisterFactory_And_RegisterTransient_Nil_Raises;

    [Test]
    procedure RegisterEntry_InactiveOwner_Aborts_Without_EventInversion;

    [Test]
    procedure BuildGuarded_Wraps_PlainException_As_EOasisServiceFactoryError;

    [Test]
    procedure Reentrant_Destroy_Outside_Spinlock_Does_Not_Deadlock;

    [Test]
    procedure External_Scope_Outliving_Registry_Dispose_Is_Safe;

    [Test]
    procedure Register_Nil_Instance_Raises_EOasisError;

    [Test]
    procedure RWSpinLock_FourReaders_Writer_Not_Starved;
  end;

implementation

uses
  System.Diagnostics, Oasis.Spin;

const
  CThreadWaitTimeoutMs = 5000;

{ TCounter }

constructor TCounter.Create(AValue: Integer);
begin
  inherited Create;
  FValue := AValue;
end;

function TCounter.Value: Integer;
begin
  Result := FValue;
end;

{ TServicesTests }

procedure TServicesTests.Register_Then_Get_Returns_The_Instance;
var
  R: IServiceRegistry;
  C: ICounter;
begin
  R := TServiceRegistry.Create(nil);
  R.Register(ICounter, TCounter.Create(7));
  C := R.Get(ICounter) as ICounter;
  Assert.AreEqual(7, C.Value);
end;

procedure TServicesTests.Get_Missing_Raises_EOasisServiceNotFound;
var
  R: IServiceRegistry;
begin
  R := TServiceRegistry.Create(nil);
  Assert.WillRaise(
    procedure begin R.Get(ICounter); end,
    EOasisServiceNotFound);
end;

procedure TServicesTests.Resolve_Missing_Returns_False;
var
  R: IServiceRegistry;
  LInstance: IInterface;
begin
  R := TServiceRegistry.Create(nil);
  Assert.IsFalse(R.Resolve(ICounter, LInstance));
end;

procedure TServicesTests.Lookup_Walks_Parent_Chain;
var
  RParent, RChild: IServiceRegistry;
begin
  RParent := TServiceRegistry.Create(nil);
  RChild := TServiceRegistry.Create(RParent);
  RParent.Register(ICounter, TCounter.Create(9));
  Assert.AreEqual(9, (RChild.Get(ICounter) as ICounter).Value);
end;

procedure TServicesTests.Child_Shadows_Parent;
var
  RParent, RChild: IServiceRegistry;
begin
  RParent := TServiceRegistry.Create(nil);
  RChild := TServiceRegistry.Create(RParent);
  RParent.Register(ICounter, TCounter.Create(1));
  RChild.Register(ICounter, TCounter.Create(2));
  Assert.AreEqual(2, (RChild.Get(ICounter) as ICounter).Value);
  Assert.AreEqual(1, (RParent.Get(ICounter) as ICounter).Value);
end;

procedure TServicesTests.Register_Fires_OnServiceAdded;
var
  R: IServiceRegistry;
  LFired: Boolean;
begin
  LFired := False;
  R := TServiceRegistry.Create(nil);
  R.SetOnServiceAdded(
    procedure(const AGUID: TGUID) begin LFired := True; end);
  R.Register(ICounter, TCounter.Create(0));
  Assert.IsTrue(LFired);
end;

type
  TInjectedSample = class
  public
    [Inject]
    FCounter: ICounter;
  end;

function MakeConstCounterFactory(AValue: Integer): TFunc<IInterface>;
begin
  Result := function: IInterface
            begin
              Result := TCounter.Create(AValue);
            end;
end;

procedure TServicesTests.Child_Lazy_Factory_Can_Decorate_Parent_Same_GUID;
var
  RParent, RChild: IServiceRegistry;

  procedure VerifySelfCycleRaises;
  var
    LCycObj: TServiceRegistry;
    LCyc: IServiceRegistry;
  begin
    LCycObj := TServiceRegistry.Create(nil);
    LCyc := LCycObj;
    LCycObj.RegisterFactory(ICounter,
      function: IInterface
      begin
        Result := LCycObj.Get(ICounter);
      end);
    Assert.WillRaise(
      procedure begin LCycObj.Get(ICounter); end,
      EOasisServiceFactoryError);
    Assert.IsTrue(LCyc.Has(ICounter));
  end;

begin
  RParent := TServiceRegistry.Create(nil);
  RChild := TServiceRegistry.Create(RParent);
  RParent.RegisterFactory(ICounter, MakeConstCounterFactory(10));
  RChild.RegisterFactory(ICounter,
    function: IInterface
    var
      LBase: ICounter;
    begin
      LBase := RParent.Get(ICounter) as ICounter;
      Result := TCounter.Create(LBase.Value + 5);
    end);
  Assert.AreEqual(15, (RChild.Get(ICounter) as ICounter).Value);

  { True self-cycle on the same registry still raises }
  VerifySelfCycleRaises;
end;

procedure TServicesTests.Concurrent_Register_And_Resolve_Stress;
var
  R: IServiceRegistry;
  LStop: Integer;
  LWorkers: array[0..3] of TThread;
  LErrors: array[0..3] of string;
  LWatch: TStopwatch;
  LTimedOut: Boolean;
  I: Integer;

  function SpawnReader(AIdx: Integer): TThread;
  begin
    Result := TThread.CreateAnonymousThread(
      procedure
      var
        LInst: IInterface;
        LCnt: ICounter;
      begin
        try
          while TInterlocked.CompareExchange(LStop, 0, 0) = 0 do
            if R.Resolve(ICounter, LInst) and Supports(LInst, ICounter, LCnt) then
              if LCnt.Value < 0 then
                raise Exception.Create('invalid value');
        except
          on E: Exception do
            LErrors[AIdx] := E.ClassName + ': ' + E.Message;
        end;
      end);
    Result.FreeOnTerminate := False;
  end;

begin
  LStop := 0;
  LTimedOut := False;
  for I := 0 to High(LWorkers) do
    LWorkers[I] := nil;
  R := TServiceRegistry.Create(nil);
  R.Register(ICounter, TCounter.Create(0));
  try
    for I := 0 to High(LWorkers) do
    begin
      LErrors[I] := '';
      LWorkers[I] := SpawnReader(I);
      try
        LWorkers[I].Start;
      except
        LWorkers[I].Free;
        LWorkers[I] := nil;
        raise;
      end;
    end;
    for I := 1 to 200 do
    begin
      R.Register(ICounter, TCounter.Create(I));
      if (I mod 25) = 0 then
        R.Unregister(ICounter);
    end;
  finally
    TInterlocked.Exchange(LStop, 1);
    LWatch := TStopwatch.StartNew;
    for I := 0 to High(LWorkers) do
    begin
      if LWorkers[I] = nil then
        Continue;
      while (not LWorkers[I].Finished) and
        (LWatch.ElapsedMilliseconds < CThreadWaitTimeoutMs) do
        TThread.Sleep(2);
      if LWorkers[I].Finished then
      begin
        LWorkers[I].WaitFor;
        LWorkers[I].Free;
        LWorkers[I] := nil;
      end
      else
      begin
        { Skip WaitFor/Free on timeout so a hung reader cannot deadlock the runner. }
        LWorkers[I] := nil;
        LTimedOut := True;
      end;
    end;
  end;
  if LTimedOut then
    Assert.Fail('Concurrent_Register_And_Resolve_Stress timed out after 5000ms');
  for I := 0 to High(LErrors) do
    Assert.AreEqual('', LErrors[I]);
end;

procedure TServicesTests.Injector_InvalidateModule_Clears_Cached_Class;
var
  R: IServiceRegistry;
  LObj: TInjectedSample;
begin
  R := TServiceRegistry.Create(nil);
  R.Register(ICounter, TCounter.Create(7));
  LObj := TInjectedSample.Create;
  try
    TOasisInjector.InvalidateClass(TInjectedSample);
    Assert.IsFalse(TOasisInjector.IsCached(TInjectedSample));

    TOasisInjector.Populate(LObj, R);
    Assert.IsTrue(TOasisInjector.IsCached(TInjectedSample));
    Assert.AreEqual(7, LObj.FCounter.Value);
    TOasisInjector.Clear(LObj);
    Assert.IsNull(LObj.FCounter);

    TOasisInjector.InvalidateClass(TInjectedSample);
    Assert.IsFalse(TOasisInjector.IsCached(TInjectedSample));

    TOasisInjector.Populate(LObj, R);
    Assert.IsTrue(TOasisInjector.IsCached(TInjectedSample));
    TOasisInjector.InvalidateModule(NativeInt(FindClassHInstance(TInjectedSample)));
    Assert.IsFalse(TOasisInjector.IsCached(TInjectedSample));

    TOasisInjector.Populate(LObj, R);
    Assert.IsTrue(TOasisInjector.IsCached(TInjectedSample));
    Assert.AreEqual(7, LObj.FCounter.Value);
    TOasisInjector.Clear(LObj);
  finally
    LObj.Free;
  end;
end;

procedure TServicesTests.RegisterFactory_And_RegisterTransient_Nil_Raises;
var
  R: IServiceRegistry;
begin
  R := TServiceRegistry.Create(nil);
  Assert.WillRaise(
    procedure begin R.RegisterFactory(ICounter, nil); end,
    EOasisServiceFactoryError);
  Assert.WillRaise(
    procedure begin R.RegisterTransient(ICounter, nil); end,
    EOasisServiceFactoryError);
end;

procedure TServicesTests.RegisterEntry_InactiveOwner_Aborts_Without_EventInversion;
var
  R: IServiceRegistry;
  LScope: IEffectScope;
  LAdded, LRemoved: Integer;
begin
  LAdded := 0;
  LRemoved := 0;
  R := TServiceRegistry.Create(nil);
  R.SetOnServiceAdded(procedure(const AGUID: TGUID) begin Inc(LAdded); end);
  R.SetOnServiceRemoved(procedure(const AGUID: TGUID) begin Inc(LRemoved); end);
  LScope := TEffectScope.Create;
  LScope.Dispose;
  R.SetOwnerScope(LScope);
  R.Register(ICounter, TCounter.Create(1));
  R.SetOwnerScope(nil);
  Assert.IsFalse(R.Has(ICounter));
  Assert.AreEqual<Integer>(0, LAdded);
  Assert.AreEqual<Integer>(0, LRemoved);
end;

procedure TServicesTests.BuildGuarded_Wraps_PlainException_As_EOasisServiceFactoryError;
var
  RObj: TServiceRegistry;
  Reg: IServiceRegistry;
begin
  RObj := TServiceRegistry.Create(nil);
  Reg := RObj;
  RObj.RegisterFactory(ICounter,
    function: IInterface
    begin
      raise Exception.Create('plain-boom');
    end);
  Assert.WillRaise(
    procedure begin RObj.Get(ICounter); end,
    EOasisServiceFactoryError);
  Assert.IsTrue(Reg.Has(ICounter));
end;

type
  TReenterOnDestroy = class(TInterfacedObject, ICounter)
  strict private
    FOnDestroy: TProc;
  public
    constructor Create(AOnDestroy: TProc);
    destructor Destroy; override;
    function Value: Integer;
  end;

  TReenterScope = class(TInterfacedObject, IEffectScope)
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

constructor TReenterOnDestroy.Create(AOnDestroy: TProc);
begin
  inherited Create;
  FOnDestroy := AOnDestroy;
end;

destructor TReenterOnDestroy.Destroy;
begin
  if Assigned(FOnDestroy) then
    FOnDestroy();
  inherited Destroy;
end;

function TReenterOnDestroy.Value: Integer;
begin
  Result := 1;
end;

constructor TReenterScope.Create(AOnDestroy: TProc);
begin
  inherited Create;
  FOnDestroy := AOnDestroy;
end;

destructor TReenterScope.Destroy;
begin
  if Assigned(FOnDestroy) then
    FOnDestroy();
  inherited Destroy;
end;

function TReenterScope.IsActive: Boolean;
begin
  Result := True;
end;

function TReenterScope.Add(AEffect: TEffectFn): TDisposer;
begin
  Result := nil;
end;

function TReenterScope.AddCleanup(ACleanup: TDisposer): TDisposer;
begin
  Result := nil;
end;

procedure TReenterScope.AddDisposable(AObj: IInterface);
begin
end;

procedure TReenterScope.Dispose;
begin
end;

procedure RunWithTimeout(const ALabel: string; AProc: TProc);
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

function MakeReenterCounter(ARaw: TServiceRegistry; AHits: PInteger): ICounter;
begin
  Result := TReenterOnDestroy.Create(
    procedure
    begin
      ARaw.Has(ICounter);
      TInterlocked.Increment(AHits^);
    end);
end;

function MakeReenterScope(ARaw: TServiceRegistry; AHits: PInteger): IEffectScope;
begin
  Result := TReenterScope.Create(
    procedure
    begin
      ARaw.Has(ICounter);
      TInterlocked.Increment(AHits^);
    end);
end;

function MakeAddedGuard(AGuard: IInterface): TServiceAddedEvent;
begin
  Result :=
    procedure(const AGUID: TGUID)
    begin
      if AGuard <> nil then
        Exit;
    end;
end;

function MakeRemovedGuard(AGuard: IInterface): TServiceRemovedEvent;
begin
  Result :=
    procedure(const AGUID: TGUID)
    begin
      if AGuard <> nil then
        Exit;
    end;
end;

procedure RegisterReenter(const AR: IServiceRegistry; ARaw: TServiceRegistry; AHits: PInteger);
begin
  AR.Register(ICounter, MakeReenterCounter(ARaw, AHits));
end;

procedure SetAddedReenter(const AR: IServiceRegistry; ARaw: TServiceRegistry; AHits: PInteger);
begin
  AR.SetOnServiceAdded(MakeAddedGuard(MakeReenterCounter(ARaw, AHits)));
end;

procedure SetRemovedReenter(const AR: IServiceRegistry; ARaw: TServiceRegistry; AHits: PInteger);
begin
  AR.SetOnServiceRemoved(MakeRemovedGuard(MakeReenterCounter(ARaw, AHits)));
end;

procedure SetOwnerReenter(const AR: IServiceRegistry; ARaw: TServiceRegistry; AHits: PInteger);
begin
  AR.SetOwnerScope(MakeReenterScope(ARaw, AHits));
end;

procedure SetThreadOwnerReenter(ARaw: TServiceRegistry; AHits: PInteger);
begin
  ARaw.SetThreadOwnerScope(MakeReenterScope(ARaw, AHits));
end;

function MakeLoserFactory(ARaw: TServiceRegistry; ACalls, AHits: PInteger;
  AStarted, ARelease: TEvent): TFunc<IInterface>;
begin
  Result :=
    function: IInterface
    begin
      if TInterlocked.Increment(ACalls^) = 1 then
      begin
        AStarted.SetEvent;
        ARelease.WaitFor(3000);
        Result := MakeReenterCounter(ARaw, AHits);
      end
      else
        Result := TCounter.Create(99);
    end;
end;

procedure TServicesTests.Reentrant_Destroy_Outside_Spinlock_Does_Not_Deadlock;
begin
  RunWithTimeout('Services.RegisterEntry/Unregister/Handlers/Scopes',
    procedure
    var
      RObj: TServiceRegistry;
      R: IServiceRegistry;
      LHits: Integer;
    begin
      LHits := 0;
      RObj := TServiceRegistry.Create(nil);
      R := RObj;

      RegisterReenter(R, RObj, @LHits);
      R.Register(ICounter, TCounter.Create(2));
      Assert.AreEqual<Integer>(1, TInterlocked.CompareExchange(LHits, 0, 0), 'RegisterEntry overwrite');

      RegisterReenter(R, RObj, @LHits);
      Assert.IsTrue(R.Unregister(ICounter));
      Assert.AreEqual<Integer>(2, TInterlocked.CompareExchange(LHits, 0, 0), 'Unregister');

      SetAddedReenter(R, RObj, @LHits);
      R.SetOnServiceAdded(nil);
      Assert.AreEqual<Integer>(3, TInterlocked.CompareExchange(LHits, 0, 0), 'SetOnServiceAdded');

      SetRemovedReenter(R, RObj, @LHits);
      R.SetOnServiceRemoved(nil);
      Assert.AreEqual<Integer>(4, TInterlocked.CompareExchange(LHits, 0, 0), 'SetOnServiceRemoved');

      SetOwnerReenter(R, RObj, @LHits);
      R.SetOwnerScope(nil);
      Assert.AreEqual<Integer>(5, TInterlocked.CompareExchange(LHits, 0, 0), 'SetOwnerScope');

      SetThreadOwnerReenter(RObj, @LHits);
      SetThreadOwnerReenter(RObj, @LHits);
      Assert.AreEqual<Integer>(6, TInterlocked.CompareExchange(LHits, 0, 0), 'SetThreadOwnerScope overwrite');
      RObj.SetThreadOwnerScope(nil);
      Assert.AreEqual<Integer>(7, TInterlocked.CompareExchange(LHits, 0, 0), 'SetThreadOwnerScope remove');
    end);

  RunWithTimeout('Services.Resolve.LazySingleton.LoserRelease',
    procedure
    var
      RObj: TServiceRegistry;
      R: IServiceRegistry;
      LStarted, LRelease, LLoserDone: TEvent;
      LCalls, LHits: Integer;
      LWinner, LLoserRes: IInterface;
      LLoserErr: string;
      LLoserThread: TThread;
      LWait: TWaitResult;
    begin
      LCalls := 0;
      LHits := 0;
      LLoserErr := '';
      LStarted := TEvent.Create(nil, True, False, '');
      LRelease := TEvent.Create(nil, True, False, '');
      LLoserDone := TEvent.Create(nil, True, False, '');
      RObj := TServiceRegistry.Create(nil);
      R := RObj;
      R.RegisterFactory(ICounter,
        MakeLoserFactory(RObj, @LCalls, @LHits, LStarted, LRelease));
      LLoserThread := TThread.CreateAnonymousThread(
        procedure
        begin
          try
            try
              R.Resolve(ICounter, LLoserRes);
            except
              on E: Exception do
                LLoserErr := E.ClassName + ': ' + E.Message;
            end;
          finally
            LLoserDone.SetEvent;
          end;
        end);
      LLoserThread.FreeOnTerminate := False;
      LLoserThread.Start;
      LWait := LStarted.WaitFor(3000);
      if LWait <> wrSignaled then
      begin
        LRelease.SetEvent;
        Assert.Fail('Resolve loser factory did not start within 3000ms');
        Exit;
      end;
      Assert.IsTrue(R.Resolve(ICounter, LWinner));
      Assert.AreEqual<Integer>(99, (LWinner as ICounter).Value);
      LRelease.SetEvent;
      LWait := LLoserDone.WaitFor(3000);
      if LWait <> wrSignaled then
      begin
        { Skip WaitFor/Free on timeout so a deadlocked loser cannot hang the runner. }
        Assert.Fail('Resolve loser thread timed out after 3000ms (possible spinlock self-deadlock)');
        Exit;
      end;
      LLoserThread.WaitFor;
      LLoserThread.Free;
      LLoserDone.Free;
      LRelease.Free;
      LStarted.Free;
      Assert.AreEqual('', LLoserErr);
      Assert.AreEqual<Integer>(99, (LLoserRes as ICounter).Value);
      Assert.AreEqual<Integer>(1, TInterlocked.CompareExchange(LHits, 0, 0), 'Resolve losing build');
    end);
end;

type
  TTrackingServiceRegistry = class(TServiceRegistry)
  public
    class var DestroyCount: Integer;
    destructor Destroy; override;
  end;

destructor TTrackingServiceRegistry.Destroy;
begin
  TInterlocked.Increment(DestroyCount);
  inherited Destroy;
end;

procedure TServicesTests.External_Scope_Outliving_Registry_Dispose_Is_Safe;
var
  LScope: IEffectScope;
  LReg: IServiceRegistry;
  LAliveScope: IEffectScope;
  LAliveReg: IServiceRegistry;
  LRemoved: Boolean;
begin
  TTrackingServiceRegistry.DestroyCount := 0;
  LScope := TEffectScope.Create;
  LReg := TTrackingServiceRegistry.Create(nil);
  LReg.SetOwnerScope(LScope);
  LReg.Register(ICounter, TCounter.Create(42));
  Assert.AreEqual<Integer>(42, (LReg.Get(ICounter) as ICounter).Value);
  { Release the registry before disposing the external scope (P1-1). }
  LReg := nil;
  Assert.AreEqual<Integer>(1, TTrackingServiceRegistry.DestroyCount,
    'registry must be destroyed without a cleanup refcount cycle');
  { Must be a safe no-op with no AV. }
  LScope.Dispose;

  { Sanity check: when registry outlives scope, cleanup still unregisters. }
  LRemoved := False;
  LAliveScope := TEffectScope.Create;
  LAliveReg := TServiceRegistry.Create(nil);
  LAliveReg.SetOwnerScope(LAliveScope);
  LAliveReg.SetOnServiceRemoved(
    procedure(const AGUID: TGUID)
    begin
      LRemoved := True;
    end);
  LAliveReg.Register(ICounter, TCounter.Create(7));
  LAliveScope.Dispose;
  Assert.IsTrue(LRemoved, 'cleanup must still remove service while registry is alive');
  Assert.IsFalse(LAliveReg.Has(ICounter));
  LAliveReg := nil;
end;

procedure TServicesTests.Register_Nil_Instance_Raises_EOasisError;
var
  R: IServiceRegistry;
begin
  R := TServiceRegistry.Create(nil);
  Assert.WillRaise(
    procedure begin R.Register(ICounter, nil); end,
    EOasisError);
  Assert.IsFalse(R.Has(ICounter));
end;

type
  TRWStarvationState = class
  public
    Lock: TOasisRWSpinLock;
    Stop: Integer;
    ReadersStarted: Integer;
    ReaderActive: Integer;
    WriterEntered: Integer;
    WriterExclusiveViolation: Integer;
    ReadersReady: TEvent;
    WriterDone: TEvent;
    ReaderDone: array[0..3] of TEvent;
    ReaderErr: array[0..3] of string;
    WriterErr: string;
    constructor Create;
    destructor Destroy; override;
  end;

constructor TRWStarvationState.Create;
var
  I: Integer;
begin
  inherited Create;
  ReadersReady := TEvent.Create(nil, True, False, '');
  WriterDone := TEvent.Create(nil, True, False, '');
  for I := 0 to High(ReaderDone) do
    ReaderDone[I] := TEvent.Create(nil, True, False, '');
end;

destructor TRWStarvationState.Destroy;
var
  I: Integer;
begin
  for I := 0 to High(ReaderDone) do
    ReaderDone[I].Free;
  WriterDone.Free;
  ReadersReady.Free;
  inherited Destroy;
end;

function RemainingMs(const AWatch: TStopwatch; ABudgetMs: Int64): Cardinal;
var
  LRem: Int64;
begin
  LRem := ABudgetMs - AWatch.ElapsedMilliseconds;
  if LRem <= 0 then
    Result := 0
  else
    Result := Cardinal(LRem);
end;

function SpawnRWReader(AState: TRWStarvationState; AIdx: Integer): TThread;
begin
  Result := TThread.CreateAnonymousThread(
    procedure
    var
      LJ: Integer;
      LDummy: Integer;
    begin
      try
        try
          if TInterlocked.Increment(AState.ReadersStarted) = 4 then
            AState.ReadersReady.SetEvent;
          LDummy := 0;
          while TInterlocked.CompareExchange(AState.Stop, 0, 0) = 0 do
          begin
            AState.Lock.EnterRead;
            try
              TInterlocked.Increment(AState.ReaderActive);
              try
                for LJ := 1 to 64 do
                  Inc(LDummy, LJ);
              finally
                TInterlocked.Decrement(AState.ReaderActive);
              end;
            finally
              AState.Lock.LeaveRead;
            end;
          end;
          if LDummy = -1 then
            raise Exception.Create('unreachable');
        except
          on E: Exception do
            AState.ReaderErr[AIdx] := E.ClassName + ': ' + E.Message;
        end;
      finally
        AState.ReaderDone[AIdx].SetEvent;
      end;
    end);
  Result.FreeOnTerminate := False;
end;

function SpawnRWWriter(AState: TRWStarvationState; const AWatch: TStopwatch;
  AIterations: Integer): TThread;
begin
  Result := TThread.CreateAnonymousThread(
    procedure
    var
      LI: Integer;
    begin
      try
        try
          if AState.ReadersReady.WaitFor(RemainingMs(AWatch, 5000)) <> wrSignaled then
            raise Exception.Create('readers did not start within 5000ms');
          for LI := 1 to AIterations do
          begin
            AState.Lock.EnterWrite;
            try
              if TInterlocked.CompareExchange(AState.ReaderActive, 0, 0) <> 0 then
                TInterlocked.Increment(AState.WriterExclusiveViolation);
              TInterlocked.Increment(AState.WriterEntered);
              TThread.Yield;
              if TInterlocked.CompareExchange(AState.ReaderActive, 0, 0) <> 0 then
                TInterlocked.Increment(AState.WriterExclusiveViolation);
            finally
              AState.Lock.LeaveWrite;
            end;
          end;
        except
          on E: Exception do
            AState.WriterErr := E.ClassName + ': ' + E.Message;
        end;
      finally
        AState.WriterDone.SetEvent;
      end;
    end);
  Result.FreeOnTerminate := False;
end;

procedure TServicesTests.RWSpinLock_FourReaders_Writer_Not_Starved;
const
  CWriteIterations = 50;
  CTimeoutMs = 5000;
var
  LState: TRWStarvationState;
  LWatch: TStopwatch;
  LReaders: array[0..3] of TThread;
  LWriter: TThread;
  I: Integer;
  LAllDone: Boolean;
begin
  LState := TRWStarvationState.Create;
  LWatch := TStopwatch.StartNew;
  for I := 0 to High(LReaders) do
  begin
    LReaders[I] := SpawnRWReader(LState, I);
    LReaders[I].Start;
  end;
  LWriter := SpawnRWWriter(LState, LWatch, CWriteIterations);
  LWriter.Start;

  if LState.WriterDone.WaitFor(RemainingMs(LWatch, CTimeoutMs)) <> wrSignaled then
  begin
    { Bounded wait (L-R2-2): leak LState/events/threads on timeout so hung
      workers are never waited on or freed against live references. }
    TInterlocked.Exchange(LState.Stop, 1);
    Assert.Fail('TOasisRWSpinLock writer starved or timed out after 5000ms');
    Exit;
  end;

  TInterlocked.Exchange(LState.Stop, 1);
  LAllDone := True;
  for I := 0 to High(LReaders) do
    if LState.ReaderDone[I].WaitFor(RemainingMs(LWatch, CTimeoutMs)) <> wrSignaled then
      LAllDone := False;

  if not LAllDone then
  begin
    Assert.Fail('TOasisRWSpinLock reader thread timed out after 5000ms');
    Exit;
  end;

  LWriter.WaitFor;
  LWriter.Free;
  for I := 0 to High(LReaders) do
  begin
    LReaders[I].WaitFor;
    LReaders[I].Free;
  end;

  try
    Assert.AreEqual('', LState.WriterErr);
    for I := 0 to High(LReaders) do
      Assert.AreEqual('', LState.ReaderErr[I]);
    Assert.AreEqual<Integer>(0, LState.WriterExclusiveViolation,
      'writer must hold exclusive access with zero active readers');
    Assert.AreEqual<Integer>(CWriteIterations, LState.WriterEntered);
  finally
    LState.Free;
  end;
end;

initialization
  TDUnitX.RegisterTestFixture(TServicesTests);

end.
