unit Oasis.Config.Tests;

interface

uses
  DUnitX.TestFramework, System.SysUtils, System.IOUtils,
  Oasis.Types, Oasis.Errors, Oasis.Context, Oasis.Plugin, Oasis.Loader, Oasis.Host, Oasis.Config;

type
  TNamedPlugin = class(TOasisPlugin)
  public
    constructor Create(const AName: string); reintroduce;
    procedure Apply(const Ctx: IContext); override;
  end;

  [TestFixture]
  TConfigTests = class
  public
    [Test]
    procedure JsonConfig_Exposes_Disabled_And_Values;

    [Test]
    procedure TryMount_Skips_Disabled_Plugin;

    [Test]
    procedure Missing_File_Fails_The_Plugin;

    [Test]
    procedure Env_Layer_Overrides_Base_Without_Erasing_It;

    [Test]
    procedure Typed_Readers_Int_Bool_Float_With_Fallbacks;

    [Test]
    procedure Float_Parses_Json_Dot_Regardless_Of_Locale;

    [Test]
    procedure Plugin_Names_Are_Case_Insensitive_And_Nested_Json_Preserved;

    [Test]
    procedure Invalid_Config_Types_Fail_The_Plugin;

    [Test]
    procedure Env_Layer_Supports_Dotted_Name;

    [Test]
    procedure Json_Array_Root_Raises_EOasisConfigError_Without_Leak;

    [Test]
    procedure Null_Config_Entry_Falls_Back_To_Default_And_HasValue_False;

    [Test]
    procedure Custom_Plugin_Name_And_Default_Name_Compatibility;

    [Test]
    procedure Utf8_Bom_And_NoBom_Json_Both_Parse;

    [Test]
    procedure NonObject_Plugin_Section_Raises_EOasisConfigError;

    [Test]
    procedure Config_Keys_Are_Case_Insensitive_And_Override;
  end;

implementation

{ TNamedPlugin }

constructor TNamedPlugin.Create(const AName: string);
begin
  inherited Create(AName);
end;

procedure TNamedPlugin.Apply(const Ctx: IContext);
begin
  { nothing - only the name matters for these tests }
end;

{ TConfigTests }

procedure TConfigTests.JsonConfig_Exposes_Disabled_And_Values;
var
  Ctx: IContext;
  LPath: string;
  LCfg: IOasisConfig;
begin
  LPath := TPath.Combine(TPath.GetTempPath, 'oasis_cfg_test.json');
  TFile.WriteAllText(LPath,
    '{"plugins":{' +
    '"greeter":{"disabled":true,"config":{"prefix":"Hi"}},' +
    '"server":{"config":{"port":"8080"}}}}');
  try
    Ctx := TContext.Create('root');
    Ctx.Plugin(TJsonConfigPlugin.Create(LPath));
    LCfg := Ctx.Services.Get(IOasisConfig) as IOasisConfig;
    Assert.IsTrue(LCfg.Disabled('greeter'));
    Assert.IsFalse(LCfg.Disabled('server'));
    Assert.IsFalse(LCfg.Disabled('unknown'));
    Assert.AreEqual('Hi', LCfg.Value('greeter', 'prefix', 'dflt'));
    Assert.AreEqual('8080', LCfg.Value('server', 'port', '0'));
    Assert.AreEqual('dflt', LCfg.Value('server', 'missing', 'dflt'));
    Assert.IsTrue(LCfg.HasValue('server', 'port'));
    Assert.IsFalse(LCfg.HasValue('server', 'missing'));
    Ctx.Dispose;
  finally
    TFile.Delete(LPath);
  end;
end;

procedure TConfigTests.TryMount_Skips_Disabled_Plugin;
var
  Host: THost;
  LPath: string;
begin
  LPath := TPath.Combine(TPath.GetTempPath, 'oasis_cfg_trymount.json');
  TFile.WriteAllText(LPath,
    '{"plugins":{"off-plugin":{"disabled":true},"on-plugin":{}}}');
  try
    Host := THost.Create;
    try
      Host.Mount(TJsonConfigPlugin.Create(LPath));
      Host.Start;
      Assert.IsFalse(Host.TryMount(TNamedPlugin.Create('off-plugin')));
      Assert.IsTrue(Host.TryMount(TNamedPlugin.Create('on-plugin')));
      Assert.AreEqual<Integer>(0, Integer(Length(Host.PendingPlugins)));
      Assert.AreEqual<Integer>(0, Integer(Length(Host.FailedPlugins)));
    finally
      Host.Free;
    end;
  finally
    TFile.Delete(LPath);
  end;
end;

procedure TConfigTests.Missing_File_Fails_The_Plugin;
var
  Host: THost;
  LConsumer: TNamedPlugin;
  LFailEvent: Integer;
begin
  { A bad config file now surfaces BOTH ways: FailedPlugins records the name
    (via the OnPluginFailed hook) + EV_HOST_PLUGIN_FAILED fires, AND consumers
    that inject IOasisConfig stay PENDING instead of running on defaults. }
  Host := THost.Create;
  try
    LFailEvent := 0;
    Host.Root.Events.On(EV_HOST_PLUGIN_FAILED,
      procedure(const A: array of const) begin Inc(LFailEvent); end);
    LConsumer := TNamedPlugin.Create('needs-config');
    LConsumer.AddInject(IOasisConfig);
    Host.Mount(LConsumer);
    Host.Mount(TJsonConfigPlugin.Create(
      TPath.Combine(TPath.GetTempPath, 'oasis_nonexistent_config_test.json')));
    Host.Start;
    Assert.IsFalse(Host.Root.Services.Has(IOasisConfig));
    Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));
    Assert.AreEqual('json-config', Host.FailedPlugins[0]);
    Assert.AreEqual(1, LFailEvent);
    Assert.AreEqual<Integer>(1, Integer(Length(Host.PendingPlugins)));
    Assert.AreEqual('needs-config', Host.PendingPlugins[0]);
  finally
    Host.Free;
  end;
end;

procedure TConfigTests.Env_Layer_Overrides_Base_Without_Erasing_It;
var
  Ctx: IContext;
  LPath: string;
  LCfg: IOasisConfig;
begin
  LPath := TPath.Combine(TPath.GetTempPath, 'oasis_cfg_layers.json');
  TFile.WriteAllText(LPath,
    '{"plugins":{' +
    '"api":{"disabled":false,"config":{"port":"8080","prefix":"Hi"}}},' +
    '"env":{' +
    '"production":{"plugins":{' +
    '"api":{"disabled":true,"config":{"port":"9090"}},' +
    '"extra":{"config":{"only":"env"}}}}}}');
  try
    { with the env layer: overrides apply, unmentioned base keys survive }
    Ctx := TContext.Create('root');
    Ctx.Plugin(TJsonConfigPlugin.Create(LPath, 'production'));
    LCfg := Ctx.Services.Get(IOasisConfig) as IOasisConfig;
    Assert.IsTrue(LCfg.Disabled('api'));                 { env overrode false->true }
    Assert.AreEqual('9090', LCfg.Value('api', 'port', ''));   { env value }
    Assert.AreEqual('Hi', LCfg.Value('api', 'prefix', ''));   { base survives }
    Assert.AreEqual('env', LCfg.Value('extra', 'only', ''));  { env-only plugin }
    Ctx.Dispose;

    { without the env layer: base values intact }
    Ctx := TContext.Create('root2');
    Ctx.Plugin(TJsonConfigPlugin.Create(LPath));
    LCfg := Ctx.Services.Get(IOasisConfig) as IOasisConfig;
    Assert.IsFalse(LCfg.Disabled('api'));
    Assert.AreEqual('8080', LCfg.Value('api', 'port', ''));
    Assert.IsFalse(LCfg.HasValue('extra', 'only'));
    Ctx.Dispose;
  finally
    TFile.Delete(LPath);
  end;
end;

procedure TConfigTests.Typed_Readers_Int_Bool_Float_With_Fallbacks;
var
  Ctx: IContext;
  LPath: string;
  LCfg: IOasisConfig;
begin
  LPath := TPath.Combine(TPath.GetTempPath, 'oasis_cfg_typed.json');
  TFile.WriteAllText(LPath,
    '{"plugins":{"app":{"config":{' +
    '"port":"8080","verbose":"true","ratio":"1.5",' +
    '"badint":"nope","badbool":"yes","badfloat":"x"}}}}');
  try
    Ctx := TContext.Create('root');
    Ctx.Plugin(TJsonConfigPlugin.Create(LPath));
    LCfg := Ctx.Services.Get(IOasisConfig) as IOasisConfig;
    Assert.AreEqual(8080, LCfg.Int('app', 'port', 0));
    Assert.IsTrue(LCfg.Bool('app', 'verbose', False));
    Assert.AreEqual(Double(1.5), LCfg.Float('app', 'ratio', 0));
    { missing keys -> defaults }
    Assert.AreEqual(42, LCfg.Int('app', 'missing', 42));
    Assert.IsTrue(LCfg.Bool('app', 'missing', True));
    { unparseable -> defaults }
    Assert.AreEqual(7, LCfg.Int('app', 'badint', 7));
    Assert.IsTrue(LCfg.Bool('app', 'badbool', True));
    Assert.AreEqual(Double(0.25), LCfg.Float('app', 'badfloat', 0.25));
    Ctx.Dispose;
  finally
    TFile.Delete(LPath);
  end;
end;

procedure TConfigTests.Float_Parses_Json_Dot_Regardless_Of_Locale;
var
  Ctx: IContext;
  LPath: string;
  LCfg: IOasisConfig;
  LOldSep: Char;
begin
  LPath := TPath.Combine(TPath.GetTempPath, 'oasis_cfg_locale.json');
  TFile.WriteAllText(LPath, '{"plugins":{"app":{"config":{"x":1.5}}}}');
  try
    Ctx := TContext.Create('root');
    Ctx.Plugin(TJsonConfigPlugin.Create(LPath));
    LCfg := Ctx.Services.Get(IOasisConfig) as IOasisConfig;
    LOldSep := FormatSettings.DecimalSeparator;
    FormatSettings.DecimalSeparator := ',';
    try
      Assert.AreEqual(Double(1.5), LCfg.Float('app', 'x', -1));
    finally
      FormatSettings.DecimalSeparator := LOldSep;
    end;
    Ctx.Dispose;
  finally
    TFile.Delete(LPath);
  end;
end;

procedure TConfigTests.Plugin_Names_Are_Case_Insensitive_And_Nested_Json_Preserved;
var
  Host: THost;
  LPath: string;
  LCfg: IOasisConfig;
begin
  LPath := TPath.Combine(TPath.GetTempPath, 'oasis_cfg_case_nested.json');
  TFile.WriteAllText(LPath,
    '{"plugins":{"Greeter":{"disabled":true,"config":{"nested":{"a":1},"arr":[1,2]}}}}');
  try
    Host := THost.Create;
    try
      Host.Mount(TJsonConfigPlugin.Create(LPath));
      Host.Start;
      LCfg := Host.Root.Services.Get(IOasisConfig) as IOasisConfig;
      Assert.IsTrue(LCfg.Disabled('greeter'));
      Assert.IsTrue(LCfg.Disabled('GREETER'));
      Assert.AreEqual('{"a":1}', LCfg.Value('greeter', 'nested', ''));
      Assert.AreEqual('[1,2]', LCfg.Value('GREETER', 'arr', ''));
      Assert.IsFalse(Host.TryMount(TNamedPlugin.Create('greeter')));
    finally
      Host.Free;
    end;
  finally
    TFile.Delete(LPath);
  end;
end;

procedure TConfigTests.Invalid_Config_Types_Fail_The_Plugin;
const
  CInvalidCases: array[0..2] of string = (
    '{"plugins":[1,2]}',
    '{"plugins":{"a":{"disabled":"yes"}}}',
    '{"plugins":{"a":{"config":"bad"}}}'
  );
var
  LPath: string;
  I: Integer;
  Host: THost;
  Ctx: IContext;
  LFailCount: Integer;
begin
  LPath := TPath.Combine(TPath.GetTempPath, 'oasis_cfg_invalid.json');
  try
    for I := 0 to High(CInvalidCases) do
    begin
      TFile.WriteAllText(LPath, CInvalidCases[I]);
      LFailCount := 0;
      Host := THost.Create;
      try
        Host.Root.Events.On(EV_HOST_PLUGIN_FAILED,
          procedure(const A: array of const) begin Inc(LFailCount); end);
        Host.Mount(TJsonConfigPlugin.Create(LPath));
        Assert.AreEqual(1, LFailCount);
        Assert.AreEqual(fsFailed, Host.PluginState('json-config'));
        Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));
        Assert.IsFalse(Host.Root.Services.Has(IOasisConfig));
      finally
        Host.Free;
      end;
    end;

    { Empty root object (no "plugins" section) is valid and registers empty config }
    TFile.WriteAllText(LPath, '{}');
    Ctx := TContext.Create('root');
    Ctx.Plugin(TJsonConfigPlugin.Create(LPath));
    Assert.AreEqual(fsActive, Ctx.PluginState('json-config'));
    Assert.IsTrue(Ctx.Services.Has(IOasisConfig));
    Ctx.Dispose;
  finally
    if TFile.Exists(LPath) then
      TFile.Delete(LPath);
  end;
end;

procedure TConfigTests.Env_Layer_Supports_Dotted_Name;
var
  Ctx: IContext;
  LPath: string;
  LCfg: IOasisConfig;
begin
  LPath := TPath.Combine(TPath.GetTempPath, 'oasis_cfg_dotted_env.json');
  TFile.WriteAllText(LPath,
    '{"plugins":{"api":{"config":{"port":"8080","prefix":"Hi"}}},' +
    '"env":{"prod.eu":{"plugins":{"api":{"config":{"port":"9443"}}}}}}');
  try
    Ctx := TContext.Create('root');
    try
      Ctx.Plugin(TJsonConfigPlugin.Create(LPath, 'prod.eu'));
      Assert.AreEqual(fsActive, Ctx.PluginState('json-config'));
      LCfg := Ctx.Services.Get(IOasisConfig) as IOasisConfig;
      Assert.AreEqual('9443', LCfg.Value('api', 'port', ''));
      Assert.AreEqual('Hi', LCfg.Value('api', 'prefix', ''));
    finally
      Ctx.Dispose;
    end;
  finally
    if TFile.Exists(LPath) then
      TFile.Delete(LPath);
  end;
end;

procedure TConfigTests.Json_Array_Root_Raises_EOasisConfigError_Without_Leak;
var
  LPath: string;
  Ctx: IContext;
  LPlugin: IPlugin;
  LRaised: Boolean;
  Host: THost;
begin
  LPath := TPath.Combine(TPath.GetTempPath, 'oasis_cfg_array_root.json');
  TFile.WriteAllText(LPath, '[1,2]');
  try
    LRaised := False;
    Ctx := TContext.Create('root');
    try
      LPlugin := TJsonConfigPlugin.Create(LPath);
      try
        LPlugin.Apply(Ctx);
      except
        on E: Exception do
        begin
          LRaised := True;
          Assert.IsTrue(E is EOasisConfigError, 'expected EOasisConfigError');
          Assert.IsTrue(E is EOasisError, 'EOasisConfigError must inherit EOasisError');
        end;
      end;
      Assert.IsTrue(LRaised, 'JSON array root must raise EOasisConfigError');
    finally
      LPlugin := nil;
      Ctx.Dispose;
    end;

    Host := THost.Create;
    try
      Host.Mount(TJsonConfigPlugin.Create(LPath));
      Assert.AreEqual(fsFailed, Host.PluginState('json-config'));
      Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));
      Assert.IsFalse(Host.Root.Services.Has(IOasisConfig));
    finally
      Host.Free;
    end;
  finally
    if TFile.Exists(LPath) then
      TFile.Delete(LPath);
  end;
end;

procedure TConfigTests.Null_Config_Entry_Falls_Back_To_Default_And_HasValue_False;
var
  Ctx: IContext;
  LPath: string;
  LCfg: IOasisConfig;
begin
  LPath := TPath.Combine(TPath.GetTempPath, 'oasis_cfg_null_entry.json');
  TFile.WriteAllText(LPath,
    '{"plugins":{"app":{"config":{"empty":null,"present":"ok"}}}}');
  try
    Ctx := TContext.Create('root');
    try
      Ctx.Plugin(TJsonConfigPlugin.Create(LPath));
      LCfg := Ctx.Services.Get(IOasisConfig) as IOasisConfig;
      Assert.IsFalse(LCfg.HasValue('app', 'empty'));
      Assert.AreEqual('fallback', LCfg.Value('app', 'empty', 'fallback'));
      Assert.AreEqual<Integer>(42, LCfg.Int('app', 'empty', 42));
      Assert.IsTrue(LCfg.Bool('app', 'empty', True));
      Assert.AreEqual(Double(1.25), LCfg.Float('app', 'empty', 1.25));
      Assert.IsTrue(LCfg.HasValue('app', 'present'));
      Assert.AreEqual('ok', LCfg.Value('app', 'present', ''));
    finally
      Ctx.Dispose;
    end;
  finally
    if TFile.Exists(LPath) then
      TFile.Delete(LPath);
  end;
end;

procedure TConfigTests.Custom_Plugin_Name_And_Default_Name_Compatibility;
var
  LPath: string;
  P1, P2, PEmpty, PCustom: IPlugin;
  Ctx: IContext;
  LCfg: IOasisConfig;
begin
  LPath := TPath.Combine(TPath.GetTempPath, 'oasis_cfg_custom_name.json');
  TFile.WriteAllText(LPath, '{"plugins":{"app":{"config":{"k":"v"}}}}');
  try
    P1 := TJsonConfigPlugin.Create(LPath);
    P2 := TJsonConfigPlugin.Create(LPath, '');
    PEmpty := TJsonConfigPlugin.Create(LPath, '', '');
    PCustom := TJsonConfigPlugin.Create(LPath, '', 'custom-cfg');
    Assert.AreEqual('json-config', P1.PluginName);
    Assert.AreEqual('json-config', P2.PluginName);
    Assert.AreEqual('json-config', PEmpty.PluginName);
    Assert.AreEqual('custom-cfg', PCustom.PluginName);
    P1 := nil;
    P2 := nil;
    PEmpty := nil;

    Ctx := TContext.Create('root');
    try
      Ctx.Plugin(PCustom);
      PCustom := nil;
      Assert.AreEqual(fsActive, Ctx.PluginState('custom-cfg'));
      Assert.AreEqual(fsDisposed, Ctx.PluginState('json-config'));
      LCfg := Ctx.Services.Get(IOasisConfig) as IOasisConfig;
      Assert.AreEqual('v', LCfg.Value('app', 'k', ''));
    finally
      Ctx.Dispose;
    end;
  finally
    if TFile.Exists(LPath) then
      TFile.Delete(LPath);
  end;
end;

procedure TConfigTests.Utf8_Bom_And_NoBom_Json_Both_Parse;
var
  LPath: string;
  LBom, LPayload, LWithBom: TBytes;
  Ctx: IContext;
  LCfg: IOasisConfig;
begin
  LPath := TPath.Combine(TPath.GetTempPath, 'oasis_cfg_utf8_bom.json');
  LPayload := TEncoding.UTF8.GetBytes('{"plugins":{"app":{"config":{"msg":"' +
    #$4F60#$597D + '"}}}}');
  LBom := TEncoding.UTF8.GetPreamble;
  SetLength(LWithBom, Length(LBom) + Length(LPayload));
  if Length(LBom) > 0 then
    Move(LBom[0], LWithBom[0], Length(LBom));
  if Length(LPayload) > 0 then
    Move(LPayload[0], LWithBom[Length(LBom)], Length(LPayload));
  try
    { UTF-8 with BOM }
    TFile.WriteAllBytes(LPath, LWithBom);
    Ctx := TContext.Create('bom');
    try
      Ctx.Plugin(TJsonConfigPlugin.Create(LPath));
      LCfg := Ctx.Services.Get(IOasisConfig) as IOasisConfig;
      Assert.AreEqual(string(#$4F60#$597D), LCfg.Value('app', 'msg', ''));
    finally
      Ctx.Dispose;
    end;

    { UTF-8 without BOM }
    TFile.WriteAllBytes(LPath, LPayload);
    Ctx := TContext.Create('nobom');
    try
      Ctx.Plugin(TJsonConfigPlugin.Create(LPath));
      LCfg := Ctx.Services.Get(IOasisConfig) as IOasisConfig;
      Assert.AreEqual(string(#$4F60#$597D), LCfg.Value('app', 'msg', ''));
    finally
      Ctx.Dispose;
    end;
  finally
    if TFile.Exists(LPath) then
      TFile.Delete(LPath);
  end;
end;

procedure TConfigTests.NonObject_Plugin_Section_Raises_EOasisConfigError;
var
  LPath: string;
  Ctx: IContext;
  LPlugin: IPlugin;
  LRaised: Boolean;
  Host: THost;
begin
  LPath := TPath.Combine(TPath.GetTempPath, 'oasis_cfg_nonobj_plugin.json');
  TFile.WriteAllText(LPath, '{"plugins":{"bad":123}}');
  try
    LRaised := False;
    Ctx := TContext.Create('root');
    try
      LPlugin := TJsonConfigPlugin.Create(LPath);
      try
        LPlugin.Apply(Ctx);
      except
        on E: EOasisConfigError do
          LRaised := True;
      end;
      Assert.IsTrue(LRaised, 'Non-object plugin section must raise EOasisConfigError');
    finally
      LPlugin := nil;
      Ctx.Dispose;
    end;

    Host := THost.Create;
    try
      Host.Mount(TJsonConfigPlugin.Create(LPath));
      Assert.AreEqual(fsFailed, Host.PluginState('json-config'));
      Assert.AreEqual<Integer>(1, Integer(Length(Host.FailedPlugins)));
      Assert.IsFalse(Host.Root.Services.Has(IOasisConfig));
    finally
      Host.Free;
    end;
  finally
    if TFile.Exists(LPath) then
      TFile.Delete(LPath);
  end;
end;

procedure TConfigTests.Config_Keys_Are_Case_Insensitive_And_Override;
var
  LPath: string;
  Ctx: IContext;
  LCfg: IOasisConfig;
begin
  LPath := TPath.Combine(TPath.GetTempPath, 'oasis_cfg_key_case.json');
  try
    { Single layer: "Port" overrides "port" }
    TFile.WriteAllText(LPath,
      '{"plugins":{"srv":{"config":{"port":"8080","Port":"9090"}}}}');
    Ctx := TContext.Create('single');
    try
      Ctx.Plugin(TJsonConfigPlugin.Create(LPath));
      LCfg := Ctx.Services.Get(IOasisConfig) as IOasisConfig;
      Assert.AreEqual('9090', LCfg.Value('srv', 'port', ''));
      Assert.AreEqual('9090', LCfg.Value('srv', 'Port', ''));
      Assert.AreEqual('9090', LCfg.Value('srv', 'PORT', ''));
      Assert.IsTrue(LCfg.HasValue('srv', 'PoRt'));
    finally
      Ctx.Dispose;
    end;

    { Env layer: "Port" overrides base "port" }
    TFile.WriteAllText(LPath,
      '{"plugins":{"srv":{"config":{"port":"8080"}}},' +
      '"env":{"prod":{"plugins":{"srv":{"config":{"Port":"9090"}}}}}}');
    Ctx := TContext.Create('env');
    try
      Ctx.Plugin(TJsonConfigPlugin.Create(LPath, 'prod'));
      LCfg := Ctx.Services.Get(IOasisConfig) as IOasisConfig;
      Assert.AreEqual('9090', LCfg.Value('srv', 'port', ''));
      Assert.AreEqual('9090', LCfg.Value('srv', 'Port', ''));
      Assert.AreEqual('9090', LCfg.Value('srv', 'PORT', ''));
      Assert.IsTrue(LCfg.HasValue('srv', 'PoRt'));
    finally
      Ctx.Dispose;
    end;
  finally
    if TFile.Exists(LPath) then
      TFile.Delete(LPath);
  end;
end;

initialization
  TDUnitX.RegisterTestFixture(TConfigTests);

end.
