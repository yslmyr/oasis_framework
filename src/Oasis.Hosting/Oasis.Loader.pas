unit Oasis.Loader;

{ Oasis framework - plugin loader abstraction. The MVP ships an in-process loader
  (plugins are classes compiled into the host). Phase 3 adds a BPL loader with the
  same contract. }

interface

uses
  System.SysUtils, System.Rtti, System.Generics.Collections,
  Oasis.Types, Oasis.Errors, Oasis.Context;

type
  TPluginFactory = reference to function: IPlugin;

  { Plugin loader contract.
    Unload lifetime contract: before calling Unload(AFactory), callers must
    ensure all references to objects created by the loaded module (including
    BPL-backed plugins/services) are destroyed, explicitly including Delphi
    compiler-generated hidden interface temporaries such as P := Factory() in
    the same begin..end block as Unload. Isolate Factory() instantiation into
    a helper procedure/function so temporaries are released before Unload
    (THost.Unload guarantees this internally via DetachPlugin). }
  IPluginLoader = interface
    ['{F6A7B8C9-D0E1-4F2A-3B4C-5D6E7F809102}']
    function  Kind: string;
    function  Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

  { In-process loader: plugin classes or factories registered at startup. }
  TInProcPluginLoader = class(TInterfacedObject, IPluginLoader)
  strict private
    FMap: TDictionary<string, TPluginFactory>;
  public
    constructor Create;
    destructor Destroy; override;
    function  Kind: string;
    procedure Register(const AName: string; AClass: TInterfacedClass); overload;
    procedure Register(const AName: string; AFactory: TPluginFactory); overload;
    function  Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

function FindZeroArgCtor(const AType: TRttiType): TRttiMethod;

implementation

uses
  System.TypInfo, System.Generics.Defaults;

function FindZeroArgCtor(const AType: TRttiType): TRttiMethod;
var
  LClassType: TRttiType;
  LM: TRttiMethod;
  LHasAnyCtor: Boolean;
begin
  { BC-5(4): Walk from the most-derived class upward so a base parameterless
    constructor cannot shadow a derived parameterized or non-public constructor.
    Only mvPublic/mvPublished parameterless constructors are accepted. }
  Result := nil;
  LClassType := AType;
  while LClassType <> nil do
  begin
    LHasAnyCtor := False;
    for LM in LClassType.GetDeclaredMethods do
      if LM.IsConstructor and SameText(LM.Name, 'Create') then
      begin
        LHasAnyCtor := True;
        if (Length(LM.GetParameters) = 0) and
           (LM.Visibility in [mvPublic, mvPublished]) then
          Exit(LM);
      end;
    if LHasAnyCtor then
      Exit(nil);
    LClassType := LClassType.BaseType;
  end;
end;

{ TInProcPluginLoader }

constructor TInProcPluginLoader.Create;
begin
  inherited Create;
  FMap := TDictionary<string, TPluginFactory>.Create(TIStringComparer.Ordinal);
end;

destructor TInProcPluginLoader.Destroy;
begin
  FMap.Free;
  inherited Destroy;
end;

function TInProcPluginLoader.Kind: string;
begin
  Result := 'inproc';
end;

procedure TInProcPluginLoader.Register(const AName: string; AClass: TInterfacedClass);
var
  LCtx: TRttiContext;
  LClass: TInterfacedClass;
begin
  if AClass = nil then
    raise EOasisLoaderError.Create('Plugin class cannot be nil');
  if AClass.GetInterfaceEntry(IPlugin) = nil then
    raise EOasisLoaderError.CreateFmt('Class %s does not implement IPlugin',
      [AClass.ClassName]);
  LCtx := TRttiContext.Create;
  try
    if FindZeroArgCtor(LCtx.GetType(AClass)) = nil then
      raise EOasisLoaderError.CreateFmt(
        'Plugin class %s has no parameterless constructor; register a TPluginFactory instead',
        [AClass.ClassName]);
  finally
    LCtx.Free;
  end;
  LClass := AClass;
  FMap.AddOrSetValue(AName,
    function: IPlugin
    var
      LRunCtx: TRttiContext;
      LCtor: TRttiMethod;
      LObj: TObject;
    begin
      LRunCtx := TRttiContext.Create;
      try
        LCtor := FindZeroArgCtor(LRunCtx.GetType(LClass));
        if LCtor = nil then
          raise EOasisLoaderError.CreateFmt(
            'Plugin class %s has no parameterless constructor', [LClass.ClassName]);
        LObj := LCtor.Invoke(TClass(LClass), []).AsObject;
      finally
        LRunCtx.Free;
      end;
      if not Supports(LObj, IPlugin, Result) then
      begin
        LObj.Free;
        raise EOasisLoaderError.CreateFmt('Class %s does not implement IPlugin',
          [LClass.ClassName]);
      end;
    end);
end;

procedure TInProcPluginLoader.Register(const AName: string; AFactory: TPluginFactory);
begin
  if not Assigned(AFactory) then
    raise EOasisLoaderError.Create('Plugin factory cannot be nil');
  FMap.AddOrSetValue(AName, AFactory);
end;

function TInProcPluginLoader.Load(const ASource: string): TPluginFactory;
begin
  if not FMap.TryGetValue(ASource, Result) then
    raise EOasisLoaderError.CreateFmt('Unknown in-proc plugin: %s', [ASource]);
end;

procedure TInProcPluginLoader.Unload(const AFactory: TPluginFactory);
begin
  { nothing to release for compiled-in classes }
end;

end.
