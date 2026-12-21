unit Oasis.BplContract;

{ Oasis framework - phase 3: the contract a BPL plugin package must satisfy.

  Delphi packages do not support an `exports` clause, so a BPL cannot export a
  free function. Instead the package registers a factory OBJECT under a
  conventional alias (OASIS_BPL_FACTORY_CLASS) via RegisterClassAlias in its
  initialization section. This works across the host/BPL boundary because both
  share the Delphi RTL runtime package (rtl.bpl), whose global class list is
  therefore shared.

  The factory is a TInterfacedPersistent (RegisterClass-compatible, since it
  must descend from TPersistent) that implements IOasisPluginFactory. The host
  casts the located object to IOasisPluginFactory by GUID; in this framework
  Oasis.BplContract is bundled inside the Oasis.Bpl runtime package together
  with Oasis.BplLoader, so hosts and plugin BPLs that require Oasis.Bpl share
  this single packaged unit (do not duplicate it statically inside BPLs).

  MULTI-BPL PROTOCOL: the rtl class list rejects duplicate registrations
  ('Duplicates not allowed'), so TWO BPLs can never both register the
  conventional alias - that form serves one plugin BPL per process. A host that
  loads several plugin BPLs mounts them with an explicit factory class name:
  Host.Mount('bpl:<path>;factory=<TFactoryClassName>'). Such a module registers
  its factory under its UNIQUE class name (plain RegisterClass) and removes it
  in its finalization (UnregisterClass), so the BPL can be unloaded and loaded
  again in the same process. }

interface

uses
  System.Classes,
  Oasis.Context;

const
  OASIS_BPL_FACTORY_CLASS = 'OasisPluginFactory';

type
  IOasisPluginFactory = interface
    ['{77777777-0000-0000-0000-000000000007}']
    function CreatePlugin: IPlugin;
  end;

  { Base factory a BPL registers under OASIS_BPL_FACTORY_CLASS. Subclass and
    override CreatePlugin. TInterfacedPersistent is TPersistent-derived
    (RegisterClass accepts it), and without an owner it is NON-reference-counted
    (_AddRef/_Release return -1): factory object lifetime is explicitly owned by
    the host TBplPluginLoader slot and freed before UnloadPackage.
    Contract: factory subclasses' parameterless constructors MUST remain visible
    to default Delphi RTTI (do not suppress constructor RTTI via explicit RTTI
    directives, otherwise FindZeroArgCtor falls back to TObject.Create and skips
    subclass custom construction). }
  TOasisPluginFactory = class(TInterfacedPersistent, IOasisPluginFactory)
  public
    function CreatePlugin: IPlugin; virtual; abstract;
  end;

implementation

end.
