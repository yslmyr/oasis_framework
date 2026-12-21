unit Oasis.Config;

(* Oasis framework - JSON configuration plugin (cordis.yml-style, JSON edition).

  A TJsonConfigPlugin reads a JSON file and registers an IOasisConfig service:

    {
      "plugins": {
        "greeter": {
          "disabled": true,          <- Host.TryMount skips disabled plugins
          "config": { "prefix": "Hi", "retries": 3, "verbose": true }
        }
      },
      "env": {                                   <- optional override layers
        "production": {
          "plugins": {
            "greeter": { "config": { "retries": 5 } }
          }
        }
      }
    }

  Create(APath) loads the base layer only. Create(APath, 'production') merges
  that env layer ON TOP: per plugin, "disabled" overrides when present (either
  way), and "config" keys override individually - keys not mentioned survive
  from the base layer (cordis.yml override semantics).

  Values are stored as their JSON text and read typed: Value (string), Int,
  Bool, Float - each falling back to its default when the key is missing or
  not parseable. A missing file raises EOasisConfigError at Apply time (fail
  loud - a plugin must not run on bad config). *)

interface

uses
  System.SysUtils, System.Generics.Collections,
  Oasis.Errors, Oasis.Context, Oasis.Plugin;

type
  /// <summary>Read-only merged plugin configuration service (case-insensitive plugin and key lookup).</summary>
  IOasisConfig = interface
    ['{88888888-0000-0000-0000-000000000008}']
    /// <summary>True when the merged plugin section sets "disabled": true.</summary>
    function  Disabled(const APluginName: string): Boolean;
    /// <summary>Per-plugin string value; returns ADefault when plugin or key is absent.</summary>
    function  Value(const APluginName, AKey, ADefault: string): string;
    /// <summary>Returns True when the plugin section defines AKey.</summary>
    function  HasValue(const APluginName, AKey: string): Boolean;
    /// <summary>Parses AKey as Integer; returns ADefault when missing or unparseable.</summary>
    function  Int(const APluginName, AKey: string; ADefault: Integer): Integer;
    /// <summary>Parses AKey as Boolean ('true'/'false'); returns ADefault when missing or unparseable.</summary>
    function  Bool(const APluginName, AKey: string; ADefault: Boolean): Boolean;
    /// <summary>Parses AKey as invariant Double; returns ADefault when missing or unparseable.</summary>
    function  Float(const APluginName, AKey: string; ADefault: Double): Double;
  end;

  /// <summary>Raised when a configuration file is missing, unreadable, or structurally invalid.</summary>
  EOasisConfigError = class(EOasisError);

  /// <summary>
  /// Config provider plugin. Mount before consumers so IOasisConfig satisfies their Inject.
  /// </summary>
  TJsonConfigPlugin = class(TOasisPlugin)
  strict private
    FPath: string;
    FEnv: string;
  public
    /// <summary>
    /// AEnv = '' loads the base layer only; a non-empty AEnv merges that env
    /// layer ON TOP. AName customizes the plugin name (defaults to 'json-config'
    /// when omitted or empty).
    /// </summary>
    constructor Create(const APath: string; const AEnv: string = '';
      const AName: string = 'json-config');
    /// <summary>Parses APath (and optional AEnv override layer) and registers IOasisConfig on Ctx.Services.</summary>
    procedure Apply(const Ctx: IContext); override;
  end;

implementation

uses
  System.IOUtils, System.Json, System.Generics.Defaults;

type
  TConfigImpl = class(TInterfacedObject, IOasisConfig)
  strict private
    FDisabled: TDictionary<string, Boolean>;
    FValues: TObjectDictionary<string, TDictionary<string, string>>;
  public
    constructor Create;
    destructor Destroy; override;
    procedure SetDisabled(const APluginName: string; ADisabled: Boolean);
    procedure SetValue(const APluginName, AKey, AValue: string);
    function  Disabled(const APluginName: string): Boolean;
    function  Value(const APluginName, AKey, ADefault: string): string;
    function  HasValue(const APluginName, AKey: string): Boolean;
    function  Int(const APluginName, AKey: string; ADefault: Integer): Integer;
    function  Bool(const APluginName, AKey: string; ADefault: Boolean): Boolean;
    function  Float(const APluginName, AKey: string; ADefault: Double): Double;
  end;

{ TConfigImpl }

constructor TConfigImpl.Create;
begin
  inherited Create;
  FDisabled := TDictionary<string, Boolean>.Create(TIStringComparer.Ordinal);
  FValues := TObjectDictionary<string, TDictionary<string, string>>.Create(
    [doOwnsValues], TIStringComparer.Ordinal);
end;

destructor TConfigImpl.Destroy;
begin
  FValues.Free;
  FDisabled.Free;
  inherited Destroy;
end;

procedure TConfigImpl.SetDisabled(const APluginName: string; ADisabled: Boolean);
begin
  FDisabled.AddOrSetValue(APluginName, ADisabled);
end;

procedure TConfigImpl.SetValue(const APluginName, AKey, AValue: string);
var
  LSection: TDictionary<string, string>;
begin
  if not FValues.TryGetValue(APluginName, LSection) then
  begin
    { BC-4(4): case-insensitive keys matching plugin-name policy (e.g. "Port"
      overrides "port"). }
    LSection := TDictionary<string, string>.Create(TIStringComparer.Ordinal);
    FValues.Add(APluginName, LSection);
  end;
  LSection.AddOrSetValue(AKey, AValue);
end;

function TConfigImpl.Disabled(const APluginName: string): Boolean;
begin
  if not FDisabled.TryGetValue(APluginName, Result) then
    Result := False;
end;

function TConfigImpl.Value(const APluginName, AKey, ADefault: string): string;
var
  LSection: TDictionary<string, string>;
begin
  if (not FValues.TryGetValue(APluginName, LSection)) or
     (not LSection.TryGetValue(AKey, Result)) then
    Result := ADefault;
end;

function TConfigImpl.HasValue(const APluginName, AKey: string): Boolean;
var
  LSection: TDictionary<string, string>;
begin
  Result := FValues.TryGetValue(APluginName, LSection) and LSection.ContainsKey(AKey);
end;

function TConfigImpl.Int(const APluginName, AKey: string; ADefault: Integer): Integer;
var
  LText: string;
begin
  LText := Value(APluginName, AKey, '');
  if not TryStrToInt(LText, Result) then
    Result := ADefault;
end;

function TConfigImpl.Bool(const APluginName, AKey: string; ADefault: Boolean): Boolean;
var
  LText: string;
begin
  LText := Value(APluginName, AKey, '');
  if SameText(LText, 'true') then
    Result := True
  else if SameText(LText, 'false') then
    Result := False
  else
    Result := ADefault;
end;

function TConfigImpl.Float(const APluginName, AKey: string; ADefault: Double): Double;
var
  LText: string;
begin
  LText := Value(APluginName, AKey, '');
  if not TryStrToFloat(LText, Result, TFormatSettings.Invariant) then
    Result := ADefault;
end;

{ TJsonConfigPlugin }

constructor TJsonConfigPlugin.Create(const APath, AEnv, AName: string);
begin
  if AName <> '' then
    inherited Create(AName)
  else
    inherited Create('json-config');
  FPath := APath;
  FEnv := AEnv;
end;

procedure TJsonConfigPlugin.Apply(const Ctx: IContext);
var
  LBytes: TBytes;
  LVal: TJSONValue;
  LRoot, LEnvSection: TJSONObject;
  LEnvMapVal, LEnvVal: TJSONValue;
  LImpl: TConfigImpl;
  LConfig: IOasisConfig;

  { Merge one layer of the "plugins" section - per-plugin "disabled" flag and
    "config" key/values - into LImpl. }
  procedure LoadSection(ASection: TJSONObject);
  var
    LPluginsVal, LDisabledVal, LConfigVal: TJSONValue;
    LPlugins, LConfigObj, LCfgSub: TJSONObject;
    LPair, LCfgPair: TJSONPair;
    I, J: Integer;
    LValText: string;
  begin
    LPluginsVal := ASection.FindValue('plugins');
    if LPluginsVal = nil then
      Exit;
    if not (LPluginsVal is TJSONObject) then
      raise EOasisConfigError.Create('Config "plugins" section must be a JSON object');
    LPlugins := TJSONObject(LPluginsVal);
    for I := 0 to LPlugins.Count - 1 do
    begin
      LPair := LPlugins.Pairs[I];
      if not (LPair.JsonValue is TJSONObject) then
        raise EOasisConfigError.CreateFmt(
          'Config section for plugin "%s" must be a JSON object',
          [LPair.JsonString.Value]);
      LConfigObj := LPair.JsonValue as TJSONObject;
      LDisabledVal := LConfigObj.FindValue('disabled');
      if LDisabledVal <> nil then
      begin
        if LDisabledVal is TJSONBool then
          LImpl.SetDisabled(LPair.JsonString.Value, TJSONBool(LDisabledVal).AsBoolean)
        else
          raise EOasisConfigError.CreateFmt(
            'Config "disabled" for plugin "%s" must be a boolean',
            [LPair.JsonString.Value]);
      end;
      LConfigVal := LConfigObj.FindValue('config');
      if LConfigVal <> nil then
      begin
        if not (LConfigVal is TJSONObject) then
          raise EOasisConfigError.CreateFmt(
            'Config "config" for plugin "%s" must be a JSON object',
            [LPair.JsonString.Value]);
        LCfgSub := TJSONObject(LConfigVal);
        for J := 0 to LCfgSub.Count - 1 do
        begin
          LCfgPair := LCfgSub.Pairs[J];
          if LCfgPair.JsonValue is TJSONNull then
            Continue;
          if (LCfgPair.JsonValue is TJSONObject) or (LCfgPair.JsonValue is TJSONArray) then
            LValText := LCfgPair.JsonValue.ToJSON
          else
            LValText := LCfgPair.JsonValue.Value;
          LImpl.SetValue(LPair.JsonString.Value, LCfgPair.JsonString.Value, LValText);
        end;
      end;
    end;
  end;

begin
  if not TFile.Exists(FPath) then
    raise EOasisConfigError.CreateFmt('Config file not found: %s', [FPath]);
  LVal := nil;
  try
    try
      { L-2: Parse UTF-8 bytes directly; offset 0 tolerates an optional BOM. }
      LBytes := TFile.ReadAllBytes(FPath);
      LVal := TJSONObject.ParseJSONValue(LBytes, 0, True);
    except
      on E: Exception do
        raise EOasisConfigError.CreateFmt('Config file cannot be read: %s (%s)', [FPath, E.Message]);
    end;
    if not (LVal is TJSONObject) then
      raise EOasisConfigError.CreateFmt('Config file is not a JSON object: %s', [FPath]);
    LRoot := TJSONObject(LVal);

    LImpl := TConfigImpl.Create;
    LConfig := LImpl;   { refcounted: auto-freed if any exception raises before Register }
    try
      LoadSection(LRoot);   { base layer }
      if FEnv <> '' then
      begin
        LEnvSection := nil;
        LEnvMapVal := LRoot.FindValue('env');
        if LEnvMapVal is TJSONObject then
        begin
          LEnvVal := TJSONObject(LEnvMapVal).GetValue(FEnv);
          if LEnvVal is TJSONObject then
            LEnvSection := TJSONObject(LEnvVal);
        end;
        if LEnvSection <> nil then
          LoadSection(LEnvSection)   { env layer ON TOP (overrides) }
        else
          raise EOasisConfigError.CreateFmt('Config env layer not found: %s (%s)', [FPath, FEnv]);
      end;
      Ctx.Services.Register(IOasisConfig, LConfig);  { registry/fiber own it now }
    except
      on E: EOasisConfigError do
        raise;
      on E: Exception do
        raise EOasisConfigError.CreateFmt('Config file structure invalid: %s (%s)', [FPath, E.Message]);
    end;
  finally
    LVal.Free;
  end;
end;

end.
