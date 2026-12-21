unit Oasis.Mormot;

{ Oasis framework - mORMot2 DI bridge (OPTIONAL unit; static-link only, no
  .dpk - mORMot has unit-level global state that must not be duplicated
  across a BPL boundary).

  LICENSE BOUNDARY: this unit is original Oasis (MIT) code and only *uses*
  mORMot2 units - ZERO mORMot2 code is copied into this repository. mORMot2
  is MPL 1.1; binary redistribution including it carries the MPL terms for
  the mORMot2 parts, borne by the distributor. Project red line: borrow
  ideas, never copy MPL code into MIT Oasis.

  Refcount rule (spec 5.2/N1): mORMot Resolve hands out ONE _AddRef which the
  caller owns. The forward closure RECEIVES it into an IInterface local and
  returns it VERBATIM (no intermediate pointer/interface conversions). The
  reverse bridge must CONVERT to the requested interface entry (the Oasis
  registry hands out a bare IInterface): it passes the GUID through
  QueryInterface, which grants the caller that same single _AddRef. The two
  styles are deliberately different - never share a conversion helper
  between them.

  Concurrency and host contract: mORMot2 TInterfaceResolver is not
  reference-counted, and TServiceContainer / TInterfaceResolverInjected are
  NOT thread-safe (unlike TInterfaceResolverList, which uses TRWLightLock).
  Callers sharing those resolvers across threads must synchronize externally.
  Invoking either bridge concurrently with host unload or bridge teardown
  violates the host contract; callers must drain/stop consumers before
  unloading or destroying the resolver. }

interface

uses
  System.SysUtils,
  Oasis.Errors, Oasis.Services, Oasis.Context, Oasis.Plugin,
  mormot.core.base, mormot.core.rtti, mormot.core.interfaces;

type
  /// <summary>
  /// Mirrors a mORMot2 resolver's interfaces into the Oasis registry as
  /// per-resolve factories (RegisterTransient), preserving mORMot2 sic*
  /// lifetimes (sicShared/sicPerThread/transient). Unmounting cascades to
  /// Oasis consumers. Apply rejects nil, non-interface RTTI, interfaces
  /// lacking ifHasGuid, and explicit all-zero GUIDs with EOasisError
  /// (IInterface is allowed). TServiceContainer and TInterfaceResolverInjected
  /// are NOT thread-safe; callers must synchronize externally and drain
  /// consumers before unloading/destroying the resolver.
  /// </summary>
  TMormotServicesPlugin = class(TOasisPlugin)
  strict private
    FResolver: TInterfaceResolver;
    FOwnsResolver: Boolean;
    FInterfaces: TArray<PRttiInfo>;
  public
    /// <summary>Creates a bridge plugin mirroring AInterfaces from AResolver; frees AResolver on Destroy when AOwnsResolver is True.</summary>
    constructor Create(AResolver: TInterfaceResolver;
      const AInterfaces: array of PRttiInfo;
      AOwnsResolver: Boolean = False);
    destructor Destroy; override;
    /// <summary>Validates AResolver and interface GUIDs, then registers transient mirroring factories in Ctx.Services.</summary>
    procedure Apply(const Ctx: IContext); override;
  end;

  /// <summary>
  /// Reverse bridge exposing an Oasis IServiceRegistry as a mORMot2
  /// TInterfaceResolver for mORMot2 DI graphs. Implements maps to registry Has
  /// (existence probe; never builds), whereas TryResolve maps to Resolve
  /// (builds factories and propagates EOasisServiceFactoryError); callers must
  /// not treat Implements=True as a resolve guarantee. Both methods validate
  /// aInterface (non-nil, rkInterface, ifHasGuid, non-nil non-zero GUID;
  /// IInterface allowed). Concurrent use with host unload violates the host
  /// contract; synchronize externally when composed into non-thread-safe
  /// mORMot2 containers.
  /// </summary>
  TOasisResolver = class(TInterfaceResolver)
  strict private
    FRegistry: IServiceRegistry;
  public
    /// <summary>Creates a resolver backed by ARegistry.</summary>
    constructor Create(const ARegistry: IServiceRegistry);
    /// <summary>Resolves aInterface from Oasis and converts to the requested interface entry via QueryInterface; returns False on invalid RTTI or nil result.</summary>
    function TryResolve(aInterface: PRttiInfo; out Obj): Boolean; override;
    /// <summary>Checks whether aInterface is registered in Oasis without triggering factory builds.</summary>
    function Implements(aInterface: PRttiInfo): Boolean; override;
  end;

implementation

function TryGetValidInterfaceGuid(AInfo: PRttiInfo; out AGuid: TGUID): Boolean;
var
  LIntfType: PRttiInterfaceTypeData;
  LGuid: PGuid;
begin
  AGuid := Default(TGUID);
  if (AInfo = nil) or (AInfo^.Kind <> rkInterface) then
    Exit(False);
  LIntfType := AInfo^.InterfaceType;
  if (LIntfType = nil) or not (ifHasGuid in LIntfType^.IntfFlags) then
    Exit(False);
  LGuid := AInfo^.InterfaceGuid;
  if (LGuid = nil) or IsNullGuid(LGuid^) then
    Exit(False);
  AGuid := LGuid^;
  Result := True;
end;

{ TMormotServicesPlugin }

constructor TMormotServicesPlugin.Create(AResolver: TInterfaceResolver;
  const AInterfaces: array of PRttiInfo; AOwnsResolver: Boolean);
var
  I: Integer;
begin
  inherited Create('mormot-services');
  FResolver := AResolver;
  FOwnsResolver := AOwnsResolver;
  SetLength(FInterfaces, Length(AInterfaces));
  for I := 0 to Length(AInterfaces) - 1 do
    FInterfaces[I] := AInterfaces[I];
end;

destructor TMormotServicesPlugin.Destroy;
begin
  if FOwnsResolver then
    FreeAndNil(FResolver)
  else
    FResolver := nil;
  inherited Destroy;
end;

procedure TMormotServicesPlugin.Apply(const Ctx: IContext);

  procedure RegisterOne(const AGuid: TGUID; AInfo: PRttiInfo);
  var
    LResolver: TInterfaceResolver;   { object capture - never an interface (cycle) }
  begin
    LResolver := FResolver;
    { RegisterTransient (not RegisterFactory) so the mirror PRESERVES the
      mORMot-side lifetime (spec 7.2/2: class registration = new instance per
      resolve). RegisterFactory's lazy-singleton memo would freeze the first
      pierce result and silently turn mORMot class registrations into Oasis
      singletons. Shared instances stay shared: mORMot Resolve keeps handing
      out the same instance (+1 per resolve - balanced under the N1 rule). }
    Ctx.Services.RegisterTransient(AGuid,
      function: IInterface
      var
        LInst: IInterface;
      begin
        { receive-and-return: Resolve's single _AddRef transfers to LInst,
          then verbatim to the caller (spec 5.2/N1). }
        if not LResolver.Resolve(AInfo, LInst) then
          raise EOasisServiceFactoryError.CreateFmt(
            'mORMot resolver failed for %s', [GUIDToString(AGuid)]);
        Result := LInst;
      end);
  end;

var
  I: Integer;
  LGuids: TArray<TGUID>;
begin
  if FResolver = nil then
    raise EOasisError.Create('mORMot resolver cannot be nil');
  SetLength(LGuids, Length(FInterfaces));
  for I := 0 to Length(FInterfaces) - 1 do
    if not TryGetValidInterfaceGuid(FInterfaces[I], LGuids[I]) then
      raise EOasisError.Create('mORMot mirrored interface must have a valid GUID');
  { nested RegisterOne: value parameters give each closure its own AGuid/AInfo
    (Delphi anonymous methods capture by reference - loop vars would be shared).
    GUID validated via TryGetValidInterfaceGuid (Kind, ifHasGuid, non-nil,
    not IsNullGuid; allows IInterface). }
  for I := 0 to Length(FInterfaces) - 1 do
    RegisterOne(LGuids[I], FInterfaces[I]);
end;

{ TOasisResolver }

constructor TOasisResolver.Create(const ARegistry: IServiceRegistry);
begin
  inherited Create;
  FRegistry := ARegistry;
end;

function TOasisResolver.TryResolve(aInterface: PRttiInfo; out Obj): Boolean;
var
  LInst, LConv: IInterface;
  LGuid: TGUID;
begin
  { Reverse of the forward closure above: pull ONE instance out of the Oasis
    registry (GUID validated via TryGetValidInterfaceGuid, like Apply) and
    CONVERT it to the REQUESTED interface entry before handing it out. The
    registry stores a bare IInterface, but mORMot callers index the returned
    pointer with the target interface's vtable - a raw IInterface(Obj) := copy
    hands them the wrong entry (AV on first method call). mORMot's own
    TInterfaceResolverList only copies raw because Add() pre-converts its
    instances via GetInterfaceFromEntry; its fDependencies path converts via
    GetInterface(guid, Obj) - QueryInterface passthrough is the IInterface-
    side equivalent, and it grants the caller the single _AddRef (S_OK = 0,
    spec 5.2/N1); LInst's own take is released at scope exit.

    Clear untyped out slot first: mORMot ResolveByPair/AutoResolve pass a raw
    pointer dereference, so the compiler does not emit _IntfClear on overwrite. }
  IInterface(Obj) := nil;
  if (FRegistry = nil) or not TryGetValidInterfaceGuid(aInterface, LGuid) then
    Exit(False);
  Result := FRegistry.Resolve(LGuid, LInst) and
            (LInst <> nil) and
            (LInst.QueryInterface(LGuid, LConv) = 0);
  if Result then
    IInterface(Obj) := LConv;
end;

function TOasisResolver.Implements(aInterface: PRttiInfo): Boolean;
var
  LGuid: TGUID;
begin
  { Has never triggers a factory build - cheap probe, mirrors registry semantics. }
  if (FRegistry = nil) or not TryGetValidInterfaceGuid(aInterface, LGuid) then
    Exit(False);
  Result := FRegistry.Has(LGuid);
end;

end.
