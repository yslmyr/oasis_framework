unit Oasis.Types;

{ Oasis framework - shared callback and value types, truthiness helper. }

interface

uses
  System.Rtti;

type
  /// <summary>Idempotent cleanup callback returned by side-effect registrations; also invoked by the owning scope on teardown.</summary>
  TDisposer = reference to procedure;

  /// <summary>Side-effect factory that performs a side effect and returns its cleanup callback.</summary>
  TEffectFn = reference to function: TDisposer;

  /// <summary>Event name in a flat namespace (convention: 'namespace/action').</summary>
  TEventKey = type string;

  /// <summary>Listener callback for Emit and Serial dispatch.</summary>
  TEventHandler = reference to procedure(const AArgs: array of const);

  /// <summary>Waterfall continuation callback that proceeds to the next listener.</summary>
  TWaterfallNext = reference to procedure(const AArgs: array of const);

  /// <summary>Waterfall middleware listener; omit calling ANext to short-circuit the chain.</summary>
  TWaterfallHandler = reference to procedure(const AArgs: array of const;
                                             const ANext: TWaterfallNext);

  /// <summary>Bail listener returning a value; the first truthy result wins and stops the chain.</summary>
  TBailHandler = reference to function(const AArgs: array of const): TValue;

  /// <summary>Lifecycle state of a mounted plugin fiber (Cordis state machine).</summary>
  /// <remarks>fsPending is Host-level (waiting for dependencies); fsLoading/fsActive/fsUnloading/fsFailed apply to mounted fibers; fsDisposed covers removed or unknown plugins.</remarks>
  TFiberState = (fsPending, fsLoading, fsActive, fsUnloading, fsFailed,
    fsDisposed);

  /// <summary>Strongly-typed event bridge listener carrying the payload internally as TValue.</summary>
  TValueHandler = reference to procedure(const AValue: TValue);

  /// <summary>Delphi/Oasis truthiness: TValue.Empty (incl. nil TClass/Pointer/method/dynarray), False (Boolean, ByteBool/WordBool/LongBool, Variant False/0/Unassigned), nil object, and nil interface are falsy; Integer(0), '', and Variant(Null) are truthy.</summary>
function OasisIsTruthy(const AValue: TValue): Boolean;
implementation

function OasisIsTruthy(const AValue: TValue): Boolean;
begin
  if AValue.IsEmpty then
    Exit(False);
  if AValue.IsType<Boolean> then
    Exit(AValue.AsBoolean);
  if AValue.IsObject then
    Exit(AValue.AsObject <> nil);
  if AValue.IsType<IInterface> then
    Exit(AValue.AsType<IInterface> <> nil);
  Result := True;
end;

end.
