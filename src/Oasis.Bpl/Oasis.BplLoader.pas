unit Oasis.BplLoader;

{ Oasis framework - phase 3: BPL plugin loader. Implements IPluginLoader
  (Kind = 'bpl') with the same contract as TInProcPluginLoader, so the Host and
  Context are unchanged: Host.Mount('bpl:<path>') routes here. Load() loads the
  package (and its required runtime packages), resolves the exported
  OasisCreatePlugin entry, and returns a factory that constructs the IPlugin.
  Unload() unloads the package. }

interface

uses
  System.SysUtils, System.SyncObjs, System.Generics.Collections,
  System.Classes,
  Oasis.Types, Oasis.Errors, Oasis.Context, Oasis.Loader, Oasis.BplContract;

type
  TBplPluginLoader = class(TInterfacedObject, IPluginLoader)
  private type
    IBplFactorySlot = interface
      function  CreatePlugin: IPlugin;
      procedure Detach;
    end;
  strict private type
    TBplEntry = record
      Factory: TPluginFactory;
      Slot: IBplFactorySlot;
      Handle: NativeUInt;
    end;
  strict private
    FLock: TCriticalSection;
    FEntries: TList<TBplEntry>;
  public
    constructor Create;
    destructor Destroy; override;
    function  Kind: string;
    function  Load(const ASource: string): TPluginFactory;
    procedure Unload(const AFactory: TPluginFactory);
  end;

implementation

type
  TBplFactorySlot = class(TInterfacedObject, TBplPluginLoader.IBplFactorySlot)
  strict private
    FLock: TCriticalSection;
    FFact: IOasisPluginFactory;
  public
    constructor Create(const AFact: IOasisPluginFactory);
    destructor Destroy; override;
    function  CreatePlugin: IPlugin;
    procedure Detach;
  end;

function MakeSlotFactory(const ASlot: TBplPluginLoader.IBplFactorySlot): TPluginFactory;
begin
  { Standalone function so the returned closure captures ONLY the host-side
    slot, never TBplPluginLoader or the BPL-side IOasisPluginFactory. }
  Result := function: IPlugin
            begin
              Result := ASlot.CreatePlugin;
            end;
end;

{ TBplFactorySlot }

constructor TBplFactorySlot.Create(const AFact: IOasisPluginFactory);
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FFact := AFact;
end;

destructor TBplFactorySlot.Destroy;
begin
  FFact := nil;
  FLock.Free;
  inherited Destroy;
end;

function TBplFactorySlot.CreatePlugin: IPlugin;
var
  LFact: IOasisPluginFactory;
begin
  FLock.Enter;
  try
    LFact := FFact;
  finally
    FLock.Leave;
  end;
  if LFact = nil then
    raise EOasisLoaderError.Create('BPL plugin factory has been unloaded');
  Result := LFact.CreatePlugin;
end;

procedure TBplFactorySlot.Detach;
begin
  FLock.Enter;
  try
    FFact := nil;
  finally
    FLock.Leave;
  end;
end;

{ TBplPluginLoader }

constructor TBplPluginLoader.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FEntries := TList<TBplEntry>.Create;
end;

destructor TBplPluginLoader.Destroy;
var
  I: Integer;
begin
  { Release factory slots (and the BPL factory objects they hold) while the
    BPLs are still loaded. We deliberately do NOT UnloadPackage here: runtime
    BPL unloading is fragile (plugin/factory objects may still reference BPL
    code via their destructors) and BPLs are reclaimed at process exit. Call
    Unload(factory) explicitly for a deliberate unload. }
  for I := 0 to FEntries.Count - 1 do
    if FEntries[I].Slot <> nil then
      FEntries[I].Slot.Detach;
  FEntries.Clear;
  FEntries.Free;
  FLock.Free;
  inherited Destroy;
end;

function TBplPluginLoader.Kind: string;
begin
  Result := 'bpl';
end;

function TBplPluginLoader.Load(const ASource: string): TPluginFactory;
var
  LPath, LFactoryName: string;
  LSemi: Integer;
  LHandle: NativeUInt;
  LClass: TPersistentClass;
  LObj: TObject;
  LFact: IOasisPluginFactory;
  LSlot: IBplFactorySlot;
  LEntry: TBplEntry;
begin
  { source grammar: '<path-to-bpl>' or '<path>;factory=<ClassName>' - see the
    multi-BPL protocol note in Oasis.BplContract. ';' is not a legal path char
    on Windows, so the split is unambiguous. }
  LSemi := Pos(';', ASource);
  if LSemi > 0 then
  begin
    LPath := Copy(ASource, 1, LSemi - 1);
    LFactoryName := Copy(ASource, LSemi + 1, MaxInt);
    if not LFactoryName.StartsWith('factory=', True) then
      raise EOasisLoaderError.CreateFmt(
        'Malformed BPL source "%s" (only ";factory=<ClassName>" is supported after ";")',
        [ASource]);
    Delete(LFactoryName, 1, Length('factory='));
    if LFactoryName = '' then
      raise EOasisLoaderError.CreateFmt(
        'Malformed BPL source "%s" (empty factory class name)', [ASource]);
  end
  else
  begin
    LPath := ASource;
    LFactoryName := OASIS_BPL_FACTORY_CLASS;
  end;
  LHandle := LoadPackage(LPath);   { runs the BPL initialization, which
    registers the factory into the shared (rtl.bpl) class list }
  try
    LClass := FindClass(LFactoryName);
  except
    on E: EClassNotFound do
    begin
      UnloadPackage(LHandle);
      raise EOasisLoaderError.CreateFmt('BPL "%s" does not register factory "%s"',
        [LPath, LFactoryName]);
    end;
  end;
  try
    LObj := LClass.Create;   { TInterfacedPersistent; once we hold it via the
      interface below, refcounting owns it }
  except
    UnloadPackage(LHandle);
    raise;
  end;
  if not Supports(LObj, IOasisPluginFactory, LFact) then
  begin
    LObj.Free;
    UnloadPackage(LHandle);
    raise EOasisLoaderError.CreateFmt('BPL "%s" factory does not implement IOasisPluginFactory',
      [ASource]);
  end;
  LSlot := TBplFactorySlot.Create(LFact);
  LFact := nil;
  LEntry.Handle := LHandle;
  LEntry.Slot := LSlot;
  LEntry.Factory := MakeSlotFactory(LSlot);
  FLock.Enter;
  try
    FEntries.Add(LEntry);
  finally
    FLock.Leave;
  end;
  Result := LEntry.Factory;
end;

procedure TBplPluginLoader.Unload(const AFactory: TPluginFactory);
var
  I: Integer;
  LHandle: NativeUInt;
  LSlot: IBplFactorySlot;
  LFactory: TPluginFactory;
  LFound: Boolean;
begin
  if not Assigned(AFactory) then
    Exit;
  LFound := False;
  LHandle := 0;
  LSlot := nil;
  FLock.Enter;
  try
    for I := 0 to FEntries.Count - 1 do
    begin
      LFactory := FEntries[I].Factory;
      { Compare the underlying anonymous-method interface pointers directly;
        a bare "LFactory = AFactory" invokes both zero-arg TPluginFactory
        functions and compares the returned IPlugin instances (always False!). }
      if PPointer(@LFactory)^ = PPointer(@AFactory)^ then
      begin
        LHandle := FEntries[I].Handle;
        LSlot := FEntries[I].Slot;
        FEntries.Delete(I);
        LFound := True;
        Break;
      end;
    end;
  finally
    FLock.Leave;
  end;
  LFactory := nil;
  if not LFound then
    Exit;
  { Release the BPL-side IOasisPluginFactory BEFORE UnloadPackage unmaps the BPL. }
  if LSlot <> nil then
    LSlot.Detach;
  LSlot := nil;
  try
    UnloadPackage(LHandle);
  except
    on E: Exception do
      raise EOasisLoaderError.CreateFmt('Failed to unload BPL package: %s', [E.Message]);
  end;
end;

end.
