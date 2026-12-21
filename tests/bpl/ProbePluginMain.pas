unit ProbePluginMain;

{ BPL probe package for automated TBplPluginLoader tests:
  - TProbePluginFactory (default TOasisPluginFactory, non-refcounted)
  - TRefCountedProbeFactory (real refcounted IOasisPluginFactory)
  - TNoZeroArgFactory (parameterized constructor only)
  Factory ctor/dtor counts are recorded in a PID-scoped Win32 named page-file
  mapping created by the test runner so unload/leak assertions remain accurate
  even when ReportMemoryLeaksOnShutdown cannot attribute freed vs leaked BPL
  objects across runtime packages. }

interface

uses
  System.SysUtils, System.Classes, Winapi.Windows,
  Oasis.Types, Oasis.Context, Oasis.Plugin, Oasis.BplContract;

type
  TProbePlugin = class(TOasisPlugin)
  public
    constructor Create;
    procedure Apply(const Ctx: IContext); override;
  end;

  TProbePluginFactory = class(TOasisPluginFactory)
  public
    constructor Create;
    destructor Destroy; override;
    function CreatePlugin: IPlugin; override;
  end;

  TRefCountedProbeFactory = class(TPersistent, IInterface, IOasisPluginFactory)
  strict private
    FRefCount: Integer;
  public
    constructor Create;
    destructor Destroy; override;
    function QueryInterface(const IID: TGUID; out Obj): HResult; stdcall;
    function _AddRef: Integer; stdcall;
    function _Release: Integer; stdcall;
    function CreatePlugin: IPlugin;
  end;

  TNoZeroArgFactory = class(TOasisPluginFactory)
  strict private
    FMarker: Integer;
  public
    constructor Create(AMarker: Integer);
    function CreatePlugin: IPlugin; override;
    property Marker: Integer read FMarker;
  end;

  TBplProbeException = class(Exception);

  TRaisingCtorProbeFactory = class(TOasisPluginFactory)
  public
    constructor Create;
    function CreatePlugin: IPlugin; override;
  end;

  TRaisingNameProbePlugin = class(TOasisPlugin)
  public
    constructor Create;
    function PluginName: string; override;
    procedure Apply(const Ctx: IContext); override;
  end;

  TRaisingNameProbeFactory = class(TOasisPluginFactory)
  public
    function CreatePlugin: IPlugin; override;
  end;

  TDupNameProbePlugin = class(TOasisPlugin)
  public
    constructor Create;
    procedure Apply(const Ctx: IContext); override;
  end;

  TDupNameProbeFactoryA = class(TOasisPluginFactory)
  public
    function CreatePlugin: IPlugin; override;
  end;

  TDupNameProbeFactoryB = class(TOasisPluginFactory)
  public
    function CreatePlugin: IPlugin; override;
  end;

implementation

uses
  Oasis.Events;

type
  TProbeCounters = packed record
    NonRefCtorCount: Integer;
    NonRefDtorCount: Integer;
    RefCtorCount: Integer;
    RefDtorCount: Integer;
  end;
  PProbeCounters = ^TProbeCounters;

  TProbeCounterKind = (ckNonRefCtor, ckNonRefDtor, ckRefCtor, ckRefDtor);

procedure BumpProbeCounter(AKind: TProbeCounterKind);
var
  LMapName: string;
  LHandle: THandle;
  LView: PProbeCounters;
begin
  LMapName := 'Local\Oasis.BplTests.FactoryCounters.' +
    UIntToStr(GetCurrentProcessId);
  LHandle := OpenFileMapping(FILE_MAP_WRITE, False, PChar(LMapName));
  if LHandle = 0 then
    Exit;
  try
    LView := PProbeCounters(MapViewOfFile(LHandle, FILE_MAP_WRITE, 0, 0,
      SizeOf(TProbeCounters)));
    if LView <> nil then
    try
      case AKind of
        ckNonRefCtor: AtomicIncrement(LView^.NonRefCtorCount);
        ckNonRefDtor: AtomicIncrement(LView^.NonRefDtorCount);
        ckRefCtor:    AtomicIncrement(LView^.RefCtorCount);
        ckRefDtor:    AtomicIncrement(LView^.RefDtorCount);
      end;
    finally
      UnmapViewOfFile(LView);
    end;
  finally
    CloseHandle(LHandle);
  end;
end;

{ TProbePlugin }

constructor TProbePlugin.Create;
begin
  inherited Create('probe-bpl');
end;

procedure TProbePlugin.Apply(const Ctx: IContext);
begin
  Ctx.Events.Emit('probe.applied', []);
end;

{ TProbePluginFactory }

constructor TProbePluginFactory.Create;
begin
  inherited Create;
  BumpProbeCounter(ckNonRefCtor);
end;

destructor TProbePluginFactory.Destroy;
begin
  BumpProbeCounter(ckNonRefDtor);
  inherited Destroy;
end;

function TProbePluginFactory.CreatePlugin: IPlugin;
begin
  Result := TProbePlugin.Create;
end;

{ TRefCountedProbeFactory }

constructor TRefCountedProbeFactory.Create;
begin
  inherited Create;
  BumpProbeCounter(ckRefCtor);
end;

destructor TRefCountedProbeFactory.Destroy;
begin
  BumpProbeCounter(ckRefDtor);
  inherited Destroy;
end;

function TRefCountedProbeFactory.QueryInterface(const IID: TGUID;
  out Obj): HResult;
begin
  if GetInterface(IID, Obj) then
    Result := S_OK
  else
    Result := E_NOINTERFACE;
end;

function TRefCountedProbeFactory._AddRef: Integer;
begin
  Result := AtomicIncrement(FRefCount);
end;

function TRefCountedProbeFactory._Release: Integer;
begin
  Result := AtomicDecrement(FRefCount);
  if Result = 0 then
    Destroy;
end;

function TRefCountedProbeFactory.CreatePlugin: IPlugin;
begin
  Result := TProbePlugin.Create;
end;

{ TNoZeroArgFactory }

constructor TNoZeroArgFactory.Create(AMarker: Integer);
begin
  inherited Create;
  FMarker := AMarker;
end;

function TNoZeroArgFactory.CreatePlugin: IPlugin;
begin
  Result := TProbePlugin.Create;
end;

{ TRaisingCtorProbeFactory }

constructor TRaisingCtorProbeFactory.Create;
begin
  inherited Create;
  raise TBplProbeException.Create('probe ctor boom');
end;

function TRaisingCtorProbeFactory.CreatePlugin: IPlugin;
begin
  Result := nil;
end;

{ TRaisingNameProbePlugin }

constructor TRaisingNameProbePlugin.Create;
begin
  inherited Create('raising-name-probe');
end;

function TRaisingNameProbePlugin.PluginName: string;
begin
  raise TBplProbeException.Create('probe name boom');
end;

procedure TRaisingNameProbePlugin.Apply(const Ctx: IContext);
begin
end;

{ TRaisingNameProbeFactory }

function TRaisingNameProbeFactory.CreatePlugin: IPlugin;
begin
  Result := TRaisingNameProbePlugin.Create;
end;

{ TDupNameProbePlugin }

constructor TDupNameProbePlugin.Create;
begin
  inherited Create('dup-probe-bpl');
end;

procedure TDupNameProbePlugin.Apply(const Ctx: IContext);
var
  LEvents: IEventBus;
begin
  LEvents := Ctx.Events;
  LEvents.Emit('probe.dup.applied', []);
  Ctx.Effects.AddCleanup(
    procedure
    begin
      LEvents.Emit('probe.dup.cleanup', []);
    end);
end;

{ TDupNameProbeFactoryA }

function TDupNameProbeFactoryA.CreatePlugin: IPlugin;
begin
  Result := TDupNameProbePlugin.Create;
end;

{ TDupNameProbeFactoryB }

function TDupNameProbeFactoryB.CreatePlugin: IPlugin;
begin
  Result := TDupNameProbePlugin.Create;
end;

initialization
  System.Classes.RegisterClass(TProbePluginFactory);
  System.Classes.RegisterClass(TRefCountedProbeFactory);
  System.Classes.RegisterClass(TNoZeroArgFactory);
  System.Classes.RegisterClass(TRaisingCtorProbeFactory);
  System.Classes.RegisterClass(TRaisingNameProbeFactory);
  System.Classes.RegisterClass(TDupNameProbeFactoryA);
  System.Classes.RegisterClass(TDupNameProbeFactoryB);

finalization
  System.Classes.UnregisterClass(TDupNameProbeFactoryB);
  System.Classes.UnregisterClass(TDupNameProbeFactoryA);
  System.Classes.UnregisterClass(TRaisingNameProbeFactory);
  System.Classes.UnregisterClass(TRaisingCtorProbeFactory);
  System.Classes.UnregisterClass(TNoZeroArgFactory);
  System.Classes.UnregisterClass(TRefCountedProbeFactory);
  System.Classes.UnregisterClass(TProbePluginFactory);

end.
