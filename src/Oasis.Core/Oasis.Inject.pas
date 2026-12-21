unit Oasis.Inject;

{ Oasis framework - [Inject] field-injection primitives.

  IMPLEMENTATION IS LOCKED to the compiled-and-verified recipe (spec appendix
  A.3): Supports() converts the registry's IInterface to the FIELD's GUID,
  then a refcounted write lands it at TRttiField.Offset. TValue/SetValue is
  NOT viable (EInvalidCast, spec A.1); raw interface-pointer copies without
  Supports corrupt method calls (spec A.2). Do not "improve" this.

  Oasis.Context's interface stays decoupled from concrete DI strategies; this
  unit's implementation registers a default IPluginActivator hook into TContext
  at initialization so [Inject] field injection works automatically whenever
  Oasis.Inject is linked. GetFields covers inherited fields (verified, A.10). }
interface

uses
  System.SysUtils, System.TypInfo, System.Rtti, System.Generics.Collections,
  Oasis.Errors, Oasis.Services, Oasis.Spin;

type
  /// <summary>Marks an interface-typed field for automatic dependency injection from IServiceRegistry.</summary>
  InjectAttribute = class(TCustomAttribute);

  /// <summary>Typed pull helpers for resolving interface services from IServiceRegistry (T must be an interface with a GUID).</summary>
  TOasisDI = record
    /// <summary>Resolves service T from ARegistry, raising EOasisServiceNotFound if unavailable.</summary>
    class function Need<T>(const ARegistry: IServiceRegistry): T; static;
    /// <summary>Attempts to resolve service T from ARegistry, returning False when missing or incompatible.</summary>
    class function TryNeed<T>(const ARegistry: IServiceRegistry;
      out AService: T): Boolean; static;
  end;

  /// <summary>Caches [Inject] field metadata per class (invalidated on BPL unload), populates fields, and clears them on teardown.</summary>
  TOasisInjector = class
  public
    /// <summary>Resolves and writes all [Inject] fields on APlugin from ARegistry, rolling back prior writes on failure.</summary>
    class procedure Populate(APlugin: TObject;
      const ARegistry: IServiceRegistry); static;
    /// <summary>Nils all cached [Inject] fields on APlugin.</summary>
    class procedure Clear(APlugin: TObject); static;
    /// <summary>Returns the declared service GUIDs of [Inject] fields on APluginClass.</summary>
    class function  FieldGuids(APluginClass: TClass): TArray<TGUID>; static;
    /// <summary>Removes all cached field metadata belonging to module handle AModule.</summary>
    class procedure InvalidateModule(AModule: NativeInt); static;
    /// <summary>Removes cached field metadata for AClass.</summary>
    class procedure InvalidateClass(AClass: TClass); static;
    /// <summary>Returns True if AClass currently has a cached [Inject] scan entry.</summary>
    class function  IsCached(AClass: TClass): Boolean; static;
    /// <summary>Returns the number of classes currently in the [Inject] metadata cache.</summary>
    class function  CacheCount: Integer; static;
  end;

implementation

uses
  Oasis.Context;

type
  PIInterface = ^IInterface;

  TOasisInjectActivator = class(TInterfacedObject, IPluginActivator)
  public
    procedure Activate(APluginObj: TObject; const Ctx: IContext);
  end;
  { Cached per-class scan result: offset + GUID only (never TRttiField
    objects - their lifetime is bound to a TRttiContext). }
  TInjectFieldInfo = record
    Name: string;
    Offset: Integer;
    Guid: TGUID;
  end;

  TInjectCacheEntry = record
    ModuleHandle: NativeInt;
    Fields: TArray<TInjectFieldInfo>;
  end;

  TInjectClassCache = class
  public
    class var FLock: TOasisSpinLock;
    class var FMap: TDictionary<TClass, TInjectCacheEntry>;
    class constructor Create;
    class destructor Destroy;
    class function FieldsFor(APluginClass: TClass): TArray<TInjectFieldInfo>; static;
    class procedure InvalidateModule(AModule: NativeInt); static;
    class procedure InvalidateClass(AClass: TClass); static;
    class function  IsCached(AClass: TClass): Boolean; static;
    class function  CacheCount: Integer; static;
  end;

procedure InjectModuleUnloadProc(HInstance: NativeInt);
begin
  TInjectClassCache.InvalidateModule(HInstance);
end;

class constructor TInjectClassCache.Create;
begin
  FMap := TDictionary<TClass, TInjectCacheEntry>.Create;
  AddModuleUnloadProc(InjectModuleUnloadProc);
end;

class destructor TInjectClassCache.Destroy;
begin
  RemoveModuleUnloadProc(InjectModuleUnloadProc);
  FLock.Enter;
  try
    FMap.Free;
    FMap := nil;
  finally
    FLock.Leave;
  end;
end;

class function TInjectClassCache.FieldsFor(APluginClass: TClass): TArray<TInjectFieldInfo>;
var
  Ctx: TRttiContext;
  Typ: TRttiType;
  F: TRttiField;
  A: TCustomAttribute;
  Guid: TGUID;
  LData: PTypeData;
  HasAttr: Boolean;
  Count, LCap: Integer;
  Cached, NewEntry: TInjectCacheEntry;
begin
  if APluginClass = nil then
    Exit(nil);
  FLock.Enter;
  try
    if (FMap <> nil) and FMap.TryGetValue(APluginClass, Cached) then
      Exit(Cached.Fields);
  finally
    FLock.Leave;
  end;
  { scan outside the lock; only plain data is cached }
  Count := 0;
  LCap := 0;
  SetLength(Result, 0);
  Ctx := TRttiContext.Create;
  try
    Typ := Ctx.GetType(APluginClass);
    if Typ <> nil then
      for F in Typ.GetFields do
      begin
        HasAttr := False;
        for A in F.GetAttributes do
          if A is InjectAttribute then
            HasAttr := True
          else if SameText(A.ClassName, 'InjectAttribute') then
            raise EOasisInjectError.CreateFmt(
              'Cross-package [Inject] attribute mismatch on %s.%s: host and BPL plugin must link Oasis.Core as a shared runtime package (-LUOasis.Core)',
              [APluginClass.ClassName, F.Name]);
        if not HasAttr then
          Continue;
        if (F.FieldType = nil) or (F.FieldType.TypeKind <> tkInterface) then
          raise EOasisInjectError.CreateFmt(
            '[Inject] field %s.%s is not an interface type',
            [APluginClass.ClassName, F.Name]);
        LData := GetTypeData(F.FieldType.Handle);
        if (not (ifHasGuid in LData^.IntfFlags)) or (LData^.Guid = TGUID.Empty) then
          raise EOasisInjectError.CreateFmt(
            '[Inject] field %s.%s has an interface type without a GUID',
            [APluginClass.ClassName, F.Name]);
        Guid := LData^.Guid;
        if Count = LCap then
        begin
          if LCap = 0 then
            LCap := 4
          else
            LCap := LCap * 2;
          SetLength(Result, LCap);
        end;
        Result[Count].Name := F.Name;
        Result[Count].Offset := F.Offset;
        Result[Count].Guid := Guid;
        Inc(Count);
      end;
    SetLength(Result, Count);
  finally
    Ctx.Free;
  end;
  NewEntry.ModuleHandle := NativeInt(FindClassHInstance(APluginClass));
  NewEntry.Fields := Result;
  FLock.Enter;
  try
    if FMap <> nil then
    begin
      if not FMap.TryGetValue(APluginClass, Cached) then
        FMap.Add(APluginClass, NewEntry)
      else
        Result := Cached.Fields;   { another thread won the race - use its copy }
    end;
  finally
    FLock.Leave;
  end;
end;

class procedure TInjectClassCache.InvalidateModule(AModule: NativeInt);
var
  LPair: TPair<TClass, TInjectCacheEntry>;
  LKeys: TArray<TClass>;
  LCount, LCap, I: Integer;
begin
  if AModule = 0 then
    Exit;
  FLock.Enter;
  try
    if FMap = nil then
      Exit;
    LCount := 0;
    LCap := 0;
    SetLength(LKeys, 0);
    for LPair in FMap do
      if LPair.Value.ModuleHandle = AModule then
      begin
        if LCount = LCap then
        begin
          if LCap = 0 then
            LCap := 4
          else
            LCap := LCap * 2;
          SetLength(LKeys, LCap);
        end;
        LKeys[LCount] := LPair.Key;
        Inc(LCount);
      end;
    for I := 0 to LCount - 1 do
      FMap.Remove(LKeys[I]);
  finally
    FLock.Leave;
  end;
end;

class procedure TInjectClassCache.InvalidateClass(AClass: TClass);
begin
  if AClass = nil then
    Exit;
  FLock.Enter;
  try
    if FMap <> nil then
      FMap.Remove(AClass);
  finally
    FLock.Leave;
  end;
end;

class function TInjectClassCache.IsCached(AClass: TClass): Boolean;
begin
  if AClass = nil then
    Exit(False);
  FLock.Enter;
  try
    Result := (FMap <> nil) and FMap.ContainsKey(AClass);
  finally
    FLock.Leave;
  end;
end;

class function TInjectClassCache.CacheCount: Integer;
begin
  FLock.Enter;
  try
    if FMap <> nil then
      Result := FMap.Count
    else
      Result := 0;
  finally
    FLock.Leave;
  end;
end;

{ TOasisInjector }

class procedure TOasisInjector.Populate(APlugin: TObject;
  const ARegistry: IServiceRegistry);
var
  Fields: TArray<TInjectFieldInfo>;
  I, LWritten, J: Integer;
  LInst, LConv: IInterface;
begin
  if APlugin = nil then
    Exit;
  if ARegistry = nil then
    raise EOasisInjectError.Create('TOasisInjector.Populate: service registry cannot be nil');
  Fields := TInjectClassCache.FieldsFor(APlugin.ClassType);
  LWritten := 0;
  try
    for I := 0 to Length(Fields) - 1 do
    begin
      if not ARegistry.Resolve(Fields[I].Guid, LInst) then
        raise EOasisInjectError.CreateFmt(
          'Inject failed: service %s not found for %s.%s',
          [GUIDToString(Fields[I].Guid), APlugin.ClassType.ClassName, Fields[I].Name]);
      if LInst = nil then
        raise EOasisInjectError.CreateFmt(
          'Inject failed: service %s resolved to nil for %s.%s',
          [GUIDToString(Fields[I].Guid), APlugin.ClassType.ClassName, Fields[I].Name]);
      if not Supports(LInst, Fields[I].Guid, LConv) then
        raise EOasisInjectError.CreateFmt(
          'Inject failed: instance does not implement %s (%s.%s)',
          [GUIDToString(Fields[I].Guid), APlugin.ClassType.ClassName, Fields[I].Name]);
      { verified recipe (spec A.3): refcounted offset write }
      PIInterface(PByte(APlugin) + Fields[I].Offset)^ := LConv;
      LConv := nil;   { the field owns the reference now }
      Inc(LWritten);
    end;
  except
    for J := 0 to LWritten - 1 do
      PIInterface(PByte(APlugin) + Fields[J].Offset)^ := nil;
    raise;
  end;
end;

class procedure TOasisInjector.Clear(APlugin: TObject);
var
  Fields: TArray<TInjectFieldInfo>;
  I: Integer;
begin
  if APlugin = nil then
    Exit;
  Fields := TInjectClassCache.FieldsFor(APlugin.ClassType);
  for I := 0 to Length(Fields) - 1 do
    PIInterface(PByte(APlugin) + Fields[I].Offset)^ := nil;
end;

class function TOasisInjector.FieldGuids(APluginClass: TClass): TArray<TGUID>;
var
  Fields: TArray<TInjectFieldInfo>;
  I: Integer;
begin
  if APluginClass = nil then
    Exit(nil);
  Fields := TInjectClassCache.FieldsFor(APluginClass);
  SetLength(Result, Length(Fields));
  for I := 0 to Length(Fields) - 1 do
    Result[I] := Fields[I].Guid;
end;

class procedure TOasisInjector.InvalidateModule(AModule: NativeInt);
begin
  TInjectClassCache.InvalidateModule(AModule);
end;

class procedure TOasisInjector.InvalidateClass(AClass: TClass);
begin
  TInjectClassCache.InvalidateClass(AClass);
end;

class function TOasisInjector.IsCached(AClass: TClass): Boolean;
begin
  Result := TInjectClassCache.IsCached(AClass);
end;

class function TOasisInjector.CacheCount: Integer;
begin
  Result := TInjectClassCache.CacheCount;
end;

{ TOasisDI }

class function TOasisDI.Need<T>(const ARegistry: IServiceRegistry): T;
begin
  if not TryNeed<T>(ARegistry, Result) then
    raise EOasisServiceNotFound.CreateFmt('Service not found: %s',
      [GUIDToString(GetTypeData(TypeInfo(T)).Guid)]);
end;

class function TOasisDI.TryNeed<T>(const ARegistry: IServiceRegistry;
  out AService: T): Boolean;
var
  LInfo: PTypeInfo;
  LData: PTypeData;
  LInst: IInterface;
  LGuid: TGUID;
begin
  AService := Default(T);
  if ARegistry = nil then
    raise EOasisInjectError.Create('TOasisDI.TryNeed: service registry cannot be nil');
  LInfo := TypeInfo(T);
  if (LInfo = nil) or (LInfo^.Kind <> tkInterface) then
    raise EOasisInjectError.Create('TOasisDI.TryNeed<T>: T must be an interface type');
  LData := GetTypeData(LInfo);
  if not (ifHasGuid in LData^.IntfFlags) then
    raise EOasisInjectError.CreateFmt(
      'TOasisDI.TryNeed<%s>: interface type has no GUID', [GetTypeName(LInfo)]);
  LGuid := LData^.Guid;
  if LGuid = TGUID.Empty then
    raise EOasisInjectError.CreateFmt(
      'TOasisDI.TryNeed<%s>: interface type has an empty GUID', [GetTypeName(LInfo)]);
  if not ARegistry.Resolve(LGuid, LInst) then
    Exit(False);
  if LInst = nil then
    Exit(False);
  Result := Supports(LInst, LGuid, AService);
end;

{ TOasisInjectActivator }

procedure TOasisInjectActivator.Activate(APluginObj: TObject; const Ctx: IContext);
begin
  { Field-clear BEFORE any user cleanup registration => runs AFTER them
    (LIFO): user cleanups still see injected fields, the fields are nil'd
    before the plugin object is released. Order contract: spec 3.3 / A.9. }
  Ctx.Effects.AddCleanup(procedure begin TOasisInjector.Clear(APluginObj); end);
  TOasisInjector.Populate(APluginObj, Ctx.Services);
end;

var
  GDefaultActivator: IPluginActivator;

initialization
  GDefaultActivator := TOasisInjectActivator.Create;
  TContext.SetPluginActivator(GDefaultActivator);

finalization
  if TContext.PluginActivator = GDefaultActivator then
    TContext.SetPluginActivator(nil);
  GDefaultActivator := nil;

end.
