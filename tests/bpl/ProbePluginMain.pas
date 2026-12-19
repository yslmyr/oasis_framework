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

implementation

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

initialization
  System.Classes.RegisterClass(TProbePluginFactory);
  System.Classes.RegisterClass(TRefCountedProbeFactory);
  System.Classes.RegisterClass(TNoZeroArgFactory);

finalization
  System.Classes.UnregisterClass(TNoZeroArgFactory);
  System.Classes.UnregisterClass(TRefCountedProbeFactory);
  System.Classes.UnregisterClass(TProbePluginFactory);

end.
