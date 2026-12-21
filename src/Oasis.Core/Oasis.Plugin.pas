unit Oasis.Plugin;

{ Oasis framework - plugin authoring helper. IPlugin lives in Oasis.Context;
  this unit provides the TOasisPlugin convenience base class, which merges
  dependencies declared via AddInject and [Inject] fields. }

interface

uses
  System.SysUtils,
  Oasis.Context, Oasis.Inject;

type
  /// <summary>Convenience base class implementing IPlugin; declare dependencies via AddInject or [Inject] fields and override Apply.</summary>
  TOasisPlugin = class(TInterfacedObject, IPlugin)
  strict private
    FName: string;
    FInject: TArray<TGUID>;
    FInjectMerged: TArray<TGUID>;   { manual ∪ [Inject]-field GUIDs, built once }
    FInjectComputed: Boolean;       { guards the one-time merge above }
  protected
    /// <summary>Registers a manual service dependency GUID and invalidates the cached merged list.</summary>
    procedure AddInject(const AGUID: TGUID);
    /// <summary>Logical plugin name returned by PluginName.</summary>
    property Name: string read FName write FName;
  public
    /// <summary>Initializes the plugin with the given logical name.</summary>
    constructor Create(const AName: string);
    /// <summary>Returns the logical plugin name.</summary>
    function PluginName: string; virtual;
    /// <summary>Returns the deduplicated union of manual AddInject GUIDs and [Inject] field GUIDs (computed once until AddInject is called again).</summary>
    function Inject: TArray<TGUID>; virtual;
    /// <summary>Registers the plugin's services, event listeners, and side effects on Ctx.</summary>
    procedure Apply(const Ctx: IContext); virtual; abstract;
  end;

implementation

{ TOasisPlugin }

constructor TOasisPlugin.Create(const AName: string);
begin
  inherited Create;
  FName := AName;
end;

procedure TOasisPlugin.AddInject(const AGUID: TGUID);
begin
  SetLength(FInject, Length(FInject) + 1);
  FInject[High(FInject)] := AGUID;
  FInjectComputed := False;
end;
function TOasisPlugin.PluginName: string;
begin
  Result := FName;
end;

function TOasisPlugin.Inject: TArray<TGUID>;
var
  I, J, LCount: Integer;
  LFields, LMerged: TArray<TGUID>;
  LDup: Boolean;
begin
  if not FInjectComputed then
  begin
    { manual AddInject (constructor-time) ∪ [Inject] fields (scan cache),
      deduplicated by GUID. Built once: DepsSatisfied calls Inject on every
      plugin at every service registration (spec 3.3/N3), so zero-dependency
      plugins must not re-enter this branch either. }
    LFields := TOasisInjector.FieldGuids(ClassType);
    SetLength(LMerged, Length(FInject) + Length(LFields));
    LCount := 0;
    for I := 0 to High(FInject) do
    begin
      LMerged[LCount] := FInject[I];
      Inc(LCount);
    end;
    for I := 0 to High(LFields) do
    begin
      LDup := False;
      for J := 0 to LCount - 1 do
        if IsEqualGUID(LMerged[J], LFields[I]) then
        begin
          LDup := True;
          Break;
        end;
      if not LDup then
      begin
        LMerged[LCount] := LFields[I];
        Inc(LCount);
      end;
    end;
    SetLength(LMerged, LCount);
    FInjectMerged := LMerged;
    FInjectComputed := True;
  end;
  Result := FInjectMerged;
end;

end.
