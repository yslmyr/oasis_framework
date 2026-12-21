unit Oasis.Mormot.Tests;

{ Task 7: mORMot2 forward-bridge tests (spec 5.2 / 7.2). Standalone runner
  (tests/mormot/) requiring a local mormot2 checkout on the compiler path -
  deliberately NOT part of the mormot-free core suite (tests/Oasis.Tests.dpr).
  Leak backstop: ReportMemoryLeaksOnShutdown in the .dpr. }

interface

uses
  DUnitX.TestFramework, System.SysUtils,
  Oasis.Types, Oasis.Errors, Oasis.Services, Oasis.Inject, Oasis.Context,
  Oasis.Plugin, Oasis.Loader, Oasis.Host, Oasis.Mormot,
  mormot.core.base, mormot.core.interfaces;

type
  IMormotCalc = interface
    ['{33333333-0000-0000-0000-000000000001}']
    function Add(A, B: Integer): Integer;
  end;

  TMormotCalcImpl = class(TInterfacedObject, IMormotCalc)
  public
    function Add(A, B: Integer): Integer;
  end;

  TTrackedCalcImpl = class(TInterfacedObject, IMormotCalc)
  public
    class var Destroys: Integer;
    destructor Destroy; override;
    function Add(A, B: Integer): Integer;
  end;

  IMormotClock = interface
    ['{33333333-0000-0000-0000-000000000002}']
    function Tick: Integer;
  end;

  INoGuidIntf = interface
    procedure Ping;
  end;

  IZeroGuidIntf = interface
    ['{00000000-0000-0000-0000-000000000000}']
    procedure Ping;
  end;

  { 计数新建次数（transient 类注册用）。注意：mORMot 对普通 TInterfacedObject
    后代的类注册走 _New_Object → TClass.Create（静态绑定 TObject.Create），
    自定义 constructor 体不会执行——计数钩子必须放在 NewInstance（虚方法，
    经 VMT 分派，构造必经之路）。 }
  TMormotClockImpl = class(TInterfacedObject, IMormotClock)
  public
    class var Creates: Integer;
    class function NewInstance: TObject; override;
    function Tick: Integer;
  end;
  CalcConsumerPlugin = class(TOasisPlugin)
  strict private
    [Inject] FCalc: IMormotCalc;
  public
    constructor Create;
    procedure Apply(const Ctx: IContext); override;
    function SumViaField(A, B: Integer): Integer;
    function FieldAssigned: Boolean;
  end;

  [TestFixture]
  TMormotBridgeTests = class
  public
    [Test] procedure Shared_Instance_Mirror_Resolves;
    [Test] procedure Transient_Class_Mirror_New_Every_Resolve;
    [Test] procedure Unload_Bridge_Cascades_Consumer;
    [Test] procedure Resolve_Failure_Raises_FactoryError;
    [Test] procedure Repeated_Resolve_No_Refcount_Leak;
    [Test] procedure OwnsResolver_True_Frees_Container;
    [Test] procedure OwnsResolver_False_Keeps_Container;
    [Test] procedure Reverse_Bridge_Resolves_Oasis_Service_Into_Mormot;
    [Test] procedure Reverse_Bridge_Failure_Path_Returns_False;
    [Test] procedure Reverse_Bridge_TryResolve_Overwrite_And_NilGuards_NoLeak;
    [Test] procedure Guid_Guards_Reject_NoGuid_And_ZeroGuid_Allow_IInterface;
    [Test] procedure Reverse_Bridge_Nil_Resolved_Instance_Returns_False;
  end;

implementation

uses
  Oasis.Effects;

type
  TNilInstanceRegistry = class(TInterfacedObject, IServiceRegistry)
  public
    procedure Register(const AGUID: TGUID; AInstance: IInterface);
    procedure RegisterFactory(const AGUID: TGUID; AFactory: TFunc<IInterface>);
    procedure RegisterTransient(const AGUID: TGUID; AFactory: TFunc<IInterface>);
    function Unregister(const AGUID: TGUID): Boolean;
    function Get(const AGUID: TGUID): IInterface;
    function Resolve(const AGUID: TGUID; out AInstance: IInterface): Boolean;
    function Has(const AGUID: TGUID): Boolean;
    procedure SetOnServiceAdded(AHandler: TServiceAddedEvent);
    procedure SetOnServiceRemoved(AHandler: TServiceRemovedEvent);
    procedure SetOwnerScope(AScope: IEffectScope);
  end;

procedure TNilInstanceRegistry.Register(const AGUID: TGUID; AInstance: IInterface);
begin
end;

procedure TNilInstanceRegistry.RegisterFactory(const AGUID: TGUID; AFactory: TFunc<IInterface>);
begin
end;

procedure TNilInstanceRegistry.RegisterTransient(const AGUID: TGUID; AFactory: TFunc<IInterface>);
begin
end;

function TNilInstanceRegistry.Unregister(const AGUID: TGUID): Boolean;
begin
  Result := False;
end;

function TNilInstanceRegistry.Get(const AGUID: TGUID): IInterface;
begin
  Result := nil;
end;

function TNilInstanceRegistry.Resolve(const AGUID: TGUID; out AInstance: IInterface): Boolean;
begin
  AInstance := nil;
  Result := True;
end;

function TNilInstanceRegistry.Has(const AGUID: TGUID): Boolean;
begin
  Result := True;
end;

procedure TNilInstanceRegistry.SetOnServiceAdded(AHandler: TServiceAddedEvent);
begin
end;

procedure TNilInstanceRegistry.SetOnServiceRemoved(AHandler: TServiceRemovedEvent);
begin
end;

procedure TNilInstanceRegistry.SetOwnerScope(AScope: IEffectScope);
begin
end;

function TMormotCalcImpl.Add(A, B: Integer): Integer;
begin
  Result := A + B;
end;

destructor TTrackedCalcImpl.Destroy;
begin
  Inc(Destroys);
  inherited Destroy;
end;

function TTrackedCalcImpl.Add(A, B: Integer): Integer;
begin
  Result := A + B;
end;

class function TMormotClockImpl.NewInstance: TObject;
begin
  Inc(Creates);
  Result := inherited NewInstance;
end;

function TMormotClockImpl.Tick: Integer;
begin
  Result := Creates;
end;

constructor CalcConsumerPlugin.Create;
begin
  inherited Create('calc-consumer');
end;

procedure CalcConsumerPlugin.Apply(const Ctx: IContext);
begin
  if FCalc = nil then
    raise EOasisError.Create('calc not injected');
end;

function CalcConsumerPlugin.SumViaField(A, B: Integer): Integer;
begin
  Result := FCalc.Add(A, B);
end;

function CalcConsumerPlugin.FieldAssigned: Boolean;
begin
  Result := FCalc <> nil;
end;

procedure TMormotBridgeTests.Shared_Instance_Mirror_Resolves;
var
  Host: THost;
  List: TInterfaceResolverList;
  P: CalcConsumerPlugin;
begin
  Host := THost.Create;
  try
    List := TInterfaceResolverList.Create;
    List.Add(TypeInfo(IMormotCalc), TMormotCalcImpl.Create);
    Host.Mount(TMormotServicesPlugin.Create(List,
      [TypeInfo(IMormotCalc)], {AOwnsResolver=}True));
    P := CalcConsumerPlugin.Create;
    Host.Mount(P);
    Host.Start;
    Assert.AreEqual(7, P.SumViaField(3, 4));
    Host.Shutdown;
  finally
    Host.Free;
  end;
end;

procedure TMormotBridgeTests.Transient_Class_Mirror_New_Every_Resolve;
var
  Ctx: IContext;
  List: TInterfaceResolverList;
  Bridge: IPlugin;
  A, B: IMormotClock;
begin
  TMormotClockImpl.Creates := 0;
  Bridge := nil;
  Ctx := TContext.Create('t');
  try
    List := TInterfaceResolverList.Create;
    List.Add(TypeInfo(IMormotClock), TMormotClockImpl);
    { 桥对象保活到 Ctx.Dispose 之后：解析闭包捕获 resolver（对象引用），而
      AOwnsResolver=True 的析构会释放 List——注册条目随 Ctx.Dispose 先释放，
      再释放桥，顺序安全（brief 更正版，以此为准）。 }
    Bridge := TMormotServicesPlugin.Create(List, [TypeInfo(IMormotClock)], True);
    Bridge.Apply(Ctx);
    A := Ctx.Services.Get(IMormotClock) as IMormotClock;
    Assert.AreEqual(1, A.Tick);   { creation #1, observed through the mirror itself }
    B := Ctx.Services.Get(IMormotClock) as IMormotClock;
    Assert.AreEqual(2, B.Tick);   { per-resolve factory: every Get = a new instance }
    Assert.AreEqual(2, TMormotClockImpl.Creates);
    Assert.IsFalse(A = B);
  finally
    try
      Ctx.Dispose;
    finally
      Bridge := nil;
    end;
  end;
end;

procedure TMormotBridgeTests.Unload_Bridge_Cascades_Consumer;
var
  Host: THost;
  List: TInterfaceResolverList;
  P: CalcConsumerPlugin;
begin
  Host := THost.Create;
  try
    List := TInterfaceResolverList.Create;
    List.Add(TypeInfo(IMormotCalc), TMormotCalcImpl.Create);
    Host.Mount(TMormotServicesPlugin.Create(List, [TypeInfo(IMormotCalc)], True));
    P := CalcConsumerPlugin.Create;
    Host.Mount(P);
    Host.Start;
    Assert.IsTrue(P.FieldAssigned);
    Host.Root.Unload('mormot-services');
    Assert.IsFalse(P.FieldAssigned);   { 级联去活 → 字段清空 }
    Host.Shutdown;
  finally
    Host.Free;
  end;
end;

procedure TMormotBridgeTests.Resolve_Failure_Raises_FactoryError;
var
  Ctx: IContext;
  List: TInterfaceResolverList;
  Bridge: IPlugin;
begin
  Bridge := nil;
  Ctx := TContext.Create('t');
  try
    List := TInterfaceResolverList.Create;   { 空容器：什么都解析不到 }
    Bridge := TMormotServicesPlugin.Create(List, [TypeInfo(IMormotCalc)], True);
    Bridge.Apply(Ctx);
    Assert.WillRaise(
      procedure var X: IInterface; begin X := Ctx.Services.Get(IMormotCalc); end,
      EOasisServiceFactoryError);
  finally
    try
      Ctx.Dispose;
    finally
      Bridge := nil;
    end;
  end;
end;

procedure TMormotBridgeTests.Repeated_Resolve_No_Refcount_Leak;
var
  Ctx: IContext;
  List: TInterfaceResolverList;
  Bridge: IPlugin;
  I: Integer;
  X: IInterface;
begin
  { 共享实例连续解析 N 次：接收即接管纪律下计数恒平衡（泄漏兜底靠
    ReportMemoryLeaksOnShutdown，本用例验证行为不炸） }
  Bridge := nil;
  Ctx := TContext.Create('t');
  try
    List := TInterfaceResolverList.Create;
    List.Add(TypeInfo(IMormotCalc), TMormotCalcImpl.Create);
    Bridge := TMormotServicesPlugin.Create(List, [TypeInfo(IMormotCalc)], True);
    Bridge.Apply(Ctx);
    for I := 1 to 5 do
      X := Ctx.Services.Get(IMormotCalc);
    X := nil;
  finally
    try
      Ctx.Dispose;
    finally
      Bridge := nil;
    end;
  end;
end;

procedure TMormotBridgeTests.OwnsResolver_True_Frees_Container;
var
  List: TInterfaceResolverList;
  Bridge: IPlugin;
begin
  List := TInterfaceResolverList.Create;
  Bridge := TMormotServicesPlugin.Create(List, [TypeInfo(IMormotCalc)], True);
  Bridge := nil;   { 若未释放 List，ReportMemoryLeaksOnShutdown 报 TInterfaceResolverList 泄漏 }
  Assert.Pass;
end;

procedure TMormotBridgeTests.OwnsResolver_False_Keeps_Container;
var
  List: TInterfaceResolverList;
  Bridge: IPlugin;
begin
  List := TInterfaceResolverList.Create;
  try
    Bridge := TMormotServicesPlugin.Create(List, [TypeInfo(IMormotCalc)], False);
    Bridge := nil;
  finally
    List.Free;   { 调用方自己释放——若桥误释放，此处 double-free 炸 }
  end;
  Assert.Pass;
end;

procedure TMormotBridgeTests.Reverse_Bridge_Resolves_Oasis_Service_Into_Mormot;
var
  Ctx: IContext;
  Inj: TInterfaceResolverInjected;
  Calc: IMormotCalc;
begin
  Ctx := TContext.Create('t');
  try
    Ctx.Services.Register(IMormotCalc, TMormotCalcImpl.Create);
    { mORMot DI 内核挂上 Oasis 解析源，再经 mORMot 自己的 Resolve 取回 }
    Inj := TInterfaceResolverInjected.Create;
    try
      Inj.InjectResolver([TOasisResolver.Create(Ctx.Services)], {OwnOtherResolvers=}True);
      Assert.IsTrue(Inj.Resolve(TypeInfo(IMormotCalc), Calc));
      Assert.AreEqual(9, Calc.Add(4, 5));
    finally
      Inj.Free;
    end;
  finally
    Ctx.Dispose;
  end;
end;

procedure TMormotBridgeTests.Reverse_Bridge_Failure_Path_Returns_False;
var
  Ctx: IContext;
  Res: TOasisResolver;
  Obj: IInterface;
begin
  { 反向桥失败路径：未注册 GUID 必须干净地返回 False（不抛异常、
    不留下半初始化的 out 参数）；注册后同一调用翻转为 True }
  Ctx := TContext.Create('t');
  try
    Res := TOasisResolver.Create(Ctx.Services);
    try
      Assert.IsFalse(Res.Implements(TypeInfo(IMormotCalc)));
      Assert.IsFalse(Res.TryResolve(TypeInfo(IMormotCalc), Obj));
      Ctx.Services.Register(IMormotCalc, TMormotCalcImpl.Create);
      Assert.IsTrue(Res.Implements(TypeInfo(IMormotCalc)));
      Assert.IsTrue(Res.TryResolve(TypeInfo(IMormotCalc), Obj));
      Assert.IsNotNull(Pointer(Obj));
    finally
      Res.Free;
    end;
  finally
    Ctx.Dispose;
  end;
end;

procedure TMormotBridgeTests.Reverse_Bridge_TryResolve_Overwrite_And_NilGuards_NoLeak;
var
  Ctx: IContext;
  Res, NilRes: TOasisResolver;
  Slot: IMormotCalc;
  Obj: IInterface;
  List: TInterfaceResolverList;
  Bridge: IPlugin;
begin
  TTrackedCalcImpl.Destroys := 0;
  Ctx := TContext.Create('t');
  try
    Ctx.Services.Register(IMormotCalc, TMormotCalcImpl.Create);
    Res := TOasisResolver.Create(Ctx.Services);
    try
      { Overwrite populated slot on success: old instance must be released }
      Slot := TTrackedCalcImpl.Create;
      Assert.AreEqual<Integer>(0, TTrackedCalcImpl.Destroys);
      Res.ResolveByPair([TypeInfo(IMormotCalc), @Slot], True);
      Assert.AreEqual<Integer>(1, TTrackedCalcImpl.Destroys);
      Assert.IsNotNull(Pointer(Slot));
      Assert.AreEqual<Integer>(11, Slot.Add(5, 6));

      { Overwrite populated slot on failure: old instance released and slot cleared }
      Slot := TTrackedCalcImpl.Create;
      Res.ResolveByPair([TypeInfo(IMormotClock), @Slot], False);
      Assert.AreEqual<Integer>(2, TTrackedCalcImpl.Destroys);
      Assert.IsNull(Pointer(Slot));

      { TOasisResolver nil & non-interface (nil InterfaceGuid) guards }
      Obj := nil;
      Assert.IsFalse(Res.Implements(nil));
      Assert.IsFalse(Res.Implements(TypeInfo(Integer)));
      Assert.IsFalse(Res.TryResolve(nil, Obj));
      Assert.IsNull(Pointer(Obj));
      Assert.IsFalse(Res.TryResolve(TypeInfo(Integer), Obj));
      Assert.IsNull(Pointer(Obj));
    finally
      Res.Free;
    end;

    NilRes := TOasisResolver.Create(nil);
    try
      Assert.IsFalse(NilRes.Implements(TypeInfo(IMormotCalc)));
      Assert.IsFalse(NilRes.TryResolve(TypeInfo(IMormotCalc), Obj));
      Assert.IsNull(Pointer(Obj));
    finally
      NilRes.Free;
    end;

    { TMormotServicesPlugin.Apply nil & nil InterfaceGuid guards }
    Bridge := TMormotServicesPlugin.Create(nil, [TypeInfo(IMormotCalc)], False);
    try
      Assert.WillRaise(
        procedure begin Bridge.Apply(Ctx); end,
        EOasisError);
    finally
      Bridge := nil;
    end;

    List := TInterfaceResolverList.Create;
    try
      Bridge := TMormotServicesPlugin.Create(List, [nil], False);
      try
        Assert.WillRaise(
          procedure begin Bridge.Apply(Ctx); end,
          EOasisError);
      finally
        Bridge := nil;
      end;

      Bridge := TMormotServicesPlugin.Create(List, [TypeInfo(Integer)], False);
      try
        Assert.WillRaise(
          procedure begin Bridge.Apply(Ctx); end,
          EOasisError);
      finally
        Bridge := nil;
      end;
    finally
      List.Free;
    end;
  finally
    Ctx.Dispose;
  end;
end;

procedure TMormotBridgeTests.Guid_Guards_Reject_NoGuid_And_ZeroGuid_Allow_IInterface;
var
  Ctx, FwdCtx: IContext;
  Res: TOasisResolver;
  List: TInterfaceResolverList;
  Bridge: IPlugin;
  Obj: IInterface;
begin
  Ctx := TContext.Create('t');
  try
    Res := TOasisResolver.Create(Ctx.Services);
    try
      { No-GUID interface must be rejected by both Implements and TryResolve }
      Obj := nil;
      Assert.IsFalse(Res.Implements(TypeInfo(INoGuidIntf)));
      Assert.IsFalse(Res.TryResolve(TypeInfo(INoGuidIntf), Obj));
      Assert.IsNull(Pointer(Obj));

      { Explicit all-zero GUID interface must be rejected }
      Assert.IsFalse(Res.Implements(TypeInfo(IZeroGuidIntf)));
      Assert.IsFalse(Res.TryResolve(TypeInfo(IZeroGuidIntf), Obj));
      Assert.IsNull(Pointer(Obj));

      { IInterface has a valid non-zero GUID and must NOT be rejected }
      Ctx.Services.Register(IInterface, TMormotCalcImpl.Create);
      Assert.IsTrue(Res.Implements(TypeInfo(IInterface)));
      Assert.IsTrue(Res.TryResolve(TypeInfo(IInterface), Obj));
      Assert.IsNotNull(Pointer(Obj));
      Obj := nil;
    finally
      Res.Free;
    end;

    List := TInterfaceResolverList.Create;
    try
      Bridge := TMormotServicesPlugin.Create(List, [TypeInfo(INoGuidIntf)], False);
      try
        Assert.WillRaise(
          procedure begin Bridge.Apply(Ctx); end,
          EOasisError);
      finally
        Bridge := nil;
      end;

      Bridge := TMormotServicesPlugin.Create(List, [TypeInfo(IZeroGuidIntf)], False);
      try
        Assert.WillRaise(
          procedure begin Bridge.Apply(Ctx); end,
          EOasisError);
      finally
        Bridge := nil;
      end;

      { Forward bridge must accept IInterface without raising }
      List.Add(TypeInfo(IInterface), TMormotCalcImpl.Create);
      FwdCtx := TContext.Create('fwd-iintf');
      try
        Bridge := TMormotServicesPlugin.Create(List, [TypeInfo(IInterface)], False);
        try
          Bridge.Apply(FwdCtx);
          Obj := FwdCtx.Services.Get(IInterface);
          Assert.IsNotNull(Pointer(Obj));
          Obj := nil;
        finally
          try
            FwdCtx.Dispose;
          finally
            Bridge := nil;
          end;
        end;
      finally
        FwdCtx := nil;
      end;
    finally
      List.Free;
    end;
  finally
    Ctx.Dispose;
  end;
end;

procedure TMormotBridgeTests.Reverse_Bridge_Nil_Resolved_Instance_Returns_False;
var
  Res: TOasisResolver;
  Obj: IInterface;
begin
  TTrackedCalcImpl.Destroys := 0;
  Res := TOasisResolver.Create(TNilInstanceRegistry.Create);
  try
    { Pre-populate out slot to verify clear + False return + zero leak }
    Obj := TTrackedCalcImpl.Create;
    Assert.IsFalse(Res.TryResolve(TypeInfo(IMormotCalc), Obj));
    Assert.IsNull(Pointer(Obj));
    Assert.AreEqual<Integer>(1, TTrackedCalcImpl.Destroys);
  finally
    Res.Free;
  end;
end;

initialization
  TDUnitX.RegisterTestFixture(TMormotBridgeTests);

end.
