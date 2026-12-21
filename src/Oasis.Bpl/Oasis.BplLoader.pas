unit Oasis.BplLoader;

{ Oasis framework - phase 3: BPL plugin loader. Implements IPluginLoader
  (Kind = 'bpl') with the same contract as TInProcPluginLoader, so the Host and
  Context are unchanged: Host.Mount('bpl:<path>') routes here. Load() loads the
  package (and its required runtime packages), locates the registered factory
  class (OASIS_BPL_FACTORY_CLASS or ';factory=<ClassName>') via FindClass in the
  shared rtl.bpl class list, instantiates it via RTTI parameterless constructor
  to obtain IOasisPluginFactory, and returns a slot-backed TPluginFactory.
  Unload() detaches the factory slot and unloads the package. }

interface

uses
  System.SysUtils, System.SyncObjs, System.Generics.Collections,
  System.Classes, System.Rtti,
  Oasis.Types, Oasis.Errors, Oasis.Context, Oasis.Loader, Oasis.BplContract;

type
  /// <summary>Loads Delphi runtime package (BPL) plugins implementing IOasisPluginFactory.</summary>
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
    /// <summary>Creates a BPL plugin loader.</summary>
    constructor Create;
    /// <summary>Detaches remaining factory slots without unloading packages (BPLs remain resident until process exit unless Unload is called explicitly).</summary>
    destructor Destroy; override;
    /// <summary>Returns 'bpl'.</summary>
    function  Kind: string;
    /// <summary>Loads a BPL from '&lt;path&gt;' or '&lt;path&gt;;factory=&lt;ClassName&gt;' and returns a slot-backed plugin factory.</summary>
    function  Load(const ASource: string): TPluginFactory;
    /// <summary>Detaches the factory slot for AFactory and calls UnloadPackage.</summary>
    procedure Unload(const AFactory: TPluginFactory);
  end;

implementation

type
  { Holds the BPL-side factory lifetime until Detach/UnloadPackage.
    Thread-safety constraint: CreatePlugin must not race concurrently with
    Detach/Unload (callers must finish plugin instantiation before Unload). }
  TBplFactorySlot = class(TInterfacedObject, TBplPluginLoader.IBplFactorySlot)
  strict private
    FLock: TCriticalSection;
    FFact: IOasisPluginFactory;
    FOwnedObj: TObject;
  public
    constructor Create(const AFact: IOasisPluginFactory; AOwnedObj: TObject);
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

constructor TBplFactorySlot.Create(const AFact: IOasisPluginFactory;
  AOwnedObj: TObject);
begin
  inherited Create;
  { Invariant (c): allocate FLock first before owning AFact/AOwnedObj so a
    failure here cannot trigger Destroy double-free with caller rollback. }
  FLock := TCriticalSection.Create;
  FFact := AFact;
  FOwnedObj := AOwnedObj;
end;

destructor TBplFactorySlot.Destroy;
begin
  if FLock <> nil then
    Detach;
  FLock.Free;
  inherited Destroy;
end;

function TBplFactorySlot.CreatePlugin: IPlugin;
var
  LFact: IOasisPluginFactory;
begin
  { N-4: defensive guard (unreachable under constructor invariant (c)). }
  if FLock = nil then
    raise EOasisLoaderError.Create('BPL plugin factory has been unloaded');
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
var
  LFact: IOasisPluginFactory;
  LOwned: TObject;
begin
  { N-4: defensive guard (unreachable under constructor invariant (c)). }
  if FLock = nil then
  begin
    LFact := FFact;
    LOwned := FOwnedObj;
    FFact := nil;
    FOwnedObj := nil;
  end
  else
  begin
    FLock.Enter;
    try
      LFact := FFact;
      LOwned := FOwnedObj;
      FFact := nil;
      FOwnedObj := nil;
    finally
      FLock.Leave;
    end;
  end;
  { Release interface reference first, then free any non-refcounted factory
    object OUTSIDE FLock and strictly before UnloadPackage. }
  LFact := nil;
  FreeAndNil(LOwned);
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
  LCtx: TRttiContext;
  LCtor: TRttiMethod;
  LObj: TObject;
  LFact: IOasisPluginFactory;
  LOwnedObj: TObject;
  LRef: Integer;
  LSlot: IBplFactorySlot;
  LEntry: TBplEntry;
  LFailed: Boolean;
  LErrMsg: string;
begin
  { source grammar: '<path-to-bpl>' or '<path>;factory=<ClassName>' - see the
    multi-BPL protocol note in Oasis.BplContract. Windows filenames can legally
    contain ';', so this grammar reserves ';' as the factory separator (paths
    containing ';' are not supported by this syntax). }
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
  try
    LHandle := LoadPackage(LPath);   { runs the BPL initialization, which
      registers the factory into the shared (rtl.bpl) class list }
  except
    on E: Exception do
      raise EOasisLoaderError.CreateFmt('Failed to load BPL "%s": %s',
        [LPath, E.Message]);
  end;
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
  if NativeUInt(FindClassHInstance(LClass)) <> LHandle then
  begin
    UnloadPackage(LHandle);
    raise EOasisLoaderError.CreateFmt(
      'Factory class "%s" is not owned by BPL "%s"',
      [LFactoryName, LPath]);
  end;
  LObj := nil;
  LFailed := False;
  LErrMsg := '';
  { Invariant (b): close TRttiContext strictly before any UnloadPackage call. }
  try
    LCtx := TRttiContext.Create;
    try
      LCtor := FindZeroArgCtor(LCtx.GetType(LClass));
      if LCtor = nil then
        raise EOasisLoaderError.CreateFmt(
          'BPL "%s" factory "%s" has no parameterless constructor',
          [LPath, LFactoryName]);
      LObj := LCtor.Invoke(TClass(LClass), []).AsObject;
    finally
      LCtx.Free;
    end;
  except
    on E: Exception do
    begin
      LFailed := True;
      if E.ClassType = EOasisLoaderError then
      begin
        LErrMsg := E.Message;
        if LErrMsg <> '' then
          UniqueString(LErrMsg);
      end
      else
        LErrMsg := Format(
          'BPL "%s" factory "%s" constructor failed (%s: %s)',
          [LPath, LFactoryName, E.ClassName, E.Message]);
    end;
  end;
  if LFailed then
  begin
    UnloadPackage(LHandle);
    raise EOasisLoaderError.Create(LErrMsg);
  end;
  if (LObj = nil) or (not Supports(LObj, IOasisPluginFactory, LFact)) then
  begin
    FreeAndNil(LObj);
    UnloadPackage(LHandle);
    raise EOasisLoaderError.CreateFmt('BPL "%s" factory does not implement IOasisPluginFactory',
      [ASource]);
  end;
  LRef := LFact._AddRef;
  if LRef > 0 then
  begin
    LFact._Release;
    LOwnedObj := nil;
  end
  else if LRef <= 0 then
    LOwnedObj := LObj
  else
    LOwnedObj := nil;

  LSlot := nil;
  LEntry := Default(TBplEntry);
  LFailed := False;
  LErrMsg := '';
  try
    LSlot := TBplFactorySlot.Create(LFact, LOwnedObj);
    { Invariant (a): drop stack LFact immediately before MakeSlotFactory/Add. }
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
  except
    on E: Exception do
    begin
      LFailed := True;
      if E.ClassType = EOasisLoaderError then
      begin
        LErrMsg := E.Message;
        if LErrMsg <> '' then
          UniqueString(LErrMsg);
      end
      else
        LErrMsg := Format(
          'BPL "%s" factory "%s" registration failed (%s: %s)',
          [LPath, LFactoryName, E.ClassName, E.Message]);
      LFact := nil;
      if LSlot = nil then
        FreeAndNil(LOwnedObj)
      else
      begin
        LEntry.Factory := nil;
        LEntry.Slot := nil;
        LSlot.Detach;
        LSlot := nil;
      end;
    end;
  end;
  if LFailed then
  begin
    Result := nil;
    UnloadPackage(LHandle);
    raise EOasisLoaderError.Create(LErrMsg);
  end;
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
