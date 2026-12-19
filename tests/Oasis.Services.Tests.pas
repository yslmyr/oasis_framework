unit Oasis.Services.Tests;

interface

uses
  DUnitX.TestFramework, System.SysUtils, System.Classes, System.SyncObjs,
  Oasis.Errors, Oasis.Effects, Oasis.Services, Oasis.Inject;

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
  end;

implementation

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
  R := TServiceRegistry.Create(nil);
  R.Register(ICounter, TCounter.Create(0));
  for I := 0 to High(LWorkers) do
  begin
    LErrors[I] := '';
    LWorkers[I] := SpawnReader(I);
    LWorkers[I].Start;
  end;
  try
    for I := 1 to 200 do
    begin
      R.Register(ICounter, TCounter.Create(I));
      if (I mod 25) = 0 then
        R.Unregister(ICounter);
    end;
  finally
    TInterlocked.Exchange(LStop, 1);
    for I := 0 to High(LWorkers) do
    begin
      while not LWorkers[I].Finished do
        TThread.Sleep(2);
      LWorkers[I].Free;
    end;
  end;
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

initialization
  TDUnitX.RegisterTestFixture(TServicesTests);

end.
