# Oasis

A Delphi plugin framework inspired by [Cordis](https://github.com/cordiverse/cordis).

Oasis brings Cordis's core design ideas to Delphi:

- **Context** — a shared service/event host; plugins mount on it and share a
  GUID-keyed service registry, so dependency injection works across plugins.
- **Reversible effects** — every registration (`Effect`, `On`) has a paired
  disposer that runs automatically (LIFO) on teardown; a cleanup that raises
  does not abort the rest (failures aggregate into `EOasisDisposeError`).
- **Fibers** — each plugin runs under its own `IEffectScope` ("fiber") so it can
  unload independently; side effects registered during `Apply` attach to the
  active fiber.
- **Services** — strongly-typed, GUID-keyed registry with parent-chain lookup
  and child-shadowing (`Ctx.Services.Register(IConfig, inst)` /
  `Ctx.Services.Get(IConfig) as IConfig`).
- **Events** — `Emit` / `Serial` / `Waterfall` / `Bail` (first truthy result
  wins and stops the chain) with per-listener fault isolation and bubbling;
  `Waterfall` short-circuits when a listener skips `Next`. **Async**
  `Parallel` / `SerialAsync` (concurrent / sequential on the OmniThreadLibrary
  pool) via the optional `Oasis.Otl` package. **Strongly-typed** events via
  `TOasisEvent<TPayload>` (compile-time payload safety both ends).
- **Fiber states** — `PluginState(name)` exposes the Cordis lifecycle machine:
  `fsPending` (Host: dependency not yet available) → `fsLoading` → `fsActive`
  → `fsUnloading` → `fsDisposed`, plus `fsFailed` for Apply-time failures
  (queryable; the failed entry is kept).
- **Dependency activation** — a plugin declares the service GUIDs it needs
  (`Inject`); it activates as soon as they are resolvable. Mount order does not
  matter — the host rescans the pending queue on every service registration.
- **Loaders** — pluggable `IPluginLoader` abstraction: in-process (`TInProcPluginLoader`)
  and dynamic BPL (`TBplPluginLoader`, phase 3) with the same contract.
- **Reload** — `IContext.Reload` (phase 4): tears down every plugin's effects +
  listeners and re-runs all `Apply` calls (hot-restart the context);
  `Reload(name)` / `Unload(name)` do it for a single plugin.
- **Dependency cascade** — services registered during Apply are fiber-owned:
  unloading a provider unregisters its services, the Host deactivates the
  affected consumers (re-queued), and they re-activate when the dependency
  returns.
- **IoC/DI** — `[Inject]` attribute field injection (declare the field, the
  host fills it before `Apply` and nils it on deactivate/reload — declaration
  merges with `AddInject`); factory lifetimes `RegisterFactory` (lazy
  singleton: dependency probes never trigger builds) / `RegisterTransient`;
  typed pull helper `TOasisDI.Need<T>`. A transient service injected into a
  field gives the plugin ONE fresh instance per activation (Apply), held
  until its fiber tears down — not a new instance per access. Optional
  **mORMot2 bridge** unit `Oasis.Mormot` (MIT/MPL boundary: uses-only, zero
  copied code): `TMormotServicesPlugin` mirrors a mORMot container into
  Oasis as per-resolve factories (the container keeps owning sic* lifetimes;
  unload cascades), `TOasisResolver` exposes the Oasis registry
  to mORMot-side DI. Constraint (spec §3.4/N4): a field-injected plugin
  instance must be mounted at most once.
- **Config** — `TJsonConfigPlugin` registers an `IOasisConfig` service
  (`disabled` flag + per-plugin values) and accepts an optional plugin name
  parameter `AName` (default `'json-config'`); `Host.TryMount` skips disabled
  plugins (cordis.yml semantics, JSON edition). Optional **env layers** merge
  overrides on top of the base config (`Create(path, 'production')`); typed
  readers `Int`/`Bool`/`Float` fall back to defaults on missing/unparseable
  values.
- **UI marshaling** — `Oasis.UI` (optional package): `TUIInvokerPlugin`
  registers an `IUIInvoker` service with `Queue`/`Sync` closures marshaled to
  the mounting (main) thread. RTL-only implementation (`TThread.Queue/
  Synchronize`), so the same package serves VCL and FMX hosts; console hosts
  must pump `CheckSynchronize`.

## Status

| Phase | Scope | Status |
|---|---|---|
| MVP | `Oasis.Core` + `Oasis.Hosting` (in-process loader + `THost`) | **Done** — covered by core suite (`141/141`), demo runs |
| Phase 2 | `Oasis.Otl` — async `Parallel`/`SerialAsync` via OTL | **Done** — `9/9` tests, async demo runs |
| Phase 3 | `Oasis.Bpl` — dynamic BPL loading | **Done** — `7/7` BPL tests, sample BPL loads, demo runs |
| Phase 4 | `Context.Reload` hot-reload | **Done** — tests |
| Roadmap 1 | per-plugin `Reload(name)` / `Unload(name)`, fiber-owned listeners | **Done** — tests |
| Roadmap 2 | dependency deactivation cascade (`Unregister`/`OnServiceRemoved`) | **Done** — tests |
| Roadmap 4 | JSON config plugin (`AName` default `'json-config'`) + `Host.TryMount` | **Done** — tests |
| Hardening | Apply-failure visibility (`FailedPlugins` + `EV_HOST_PLUGIN_FAILED`); `{$RUNONLY}` runtime packages + one-click Win32/Win64 `build.cmd` + Linux64 17-unit clean compile | **Done** |
| Roadmap 3 | `Oasis.UI` — `IUIInvoker` (`Queue`/`Sync`) main-thread marshaling bridge (RTL-only, VCL/FMX-agnostic) | **Done** — tests |
| Roadmap 4b | Config env layers (base + override) + typed readers (`Int`/`Bool`/`Float`) | **Done** — tests |
| Parity | `bail` dispatch (first truthy wins); strongly-typed `TOasisEvent<TPayload>`; `Fiber.State` machine (`PluginState`) | **Done** — covered by core suite (`141/141`) |
| IoC/DI | `[Inject]` field injection (`IPluginActivator`); factory lifetimes; mORMot2 bridge (`Oasis.Mormot`, optional) | **Done** — `141/141` core tests (`+9/9` OTL, `+7/7` BPL, `+10/10` mORMot when mormot2 present; `32/32` Showroom; `12/12` SuiteHost) |
| Future | — | — |

## Requirements

- Delphi 10.4 Sydney or newer (built/tested on **Delphi 13 Florence**).
- DUnitX (ships with RAD Studio) for tests.

## Layout

```
src/
  Oasis.Core/      zero-dependency core: Types, Errors, Oasis.Spin (spinlocks),
                   Oasis.TypedEvents (TOasisEvent<TPayload>), Effects, Services,
                   Events, Context (IContext+IPlugin+TContext), Oasis.Inject
                   ([Inject] DI + TOasisDI), Plugin base
                   + Oasis.Core.dpk ({$RUNONLY} runtime package)
  Oasis.Hosting/   IPluginLoader + TInProcPluginLoader, THost, Oasis.Config
                   (JSON config plugin + TryMount)
                   + Oasis.Hosting.dpk ({$RUNONLY} runtime package)
  Oasis.Otl/       (phase 2) IAsyncEventBus + TAsyncEventBus — Parallel/SerialAsync
                   via OmniThreadLibrary; inherits TEventBus
                   + Oasis.Otl.dpk ({$RUNONLY} runtime package)
  Oasis.Bpl/       (phase 3) TBplPluginLoader + IOasisPluginFactory contract
                   + Oasis.Bpl.dpk ({$RUNONLY} runtime package)
  Oasis.UI/        (roadmap 3) IUIInvoker + TUIInvokerPlugin — main-thread
                   marshaling (Queue/Sync), RTL-only
                   + Oasis.UI.dpk ({$RUNONLY} runtime package)
  Oasis.Mormot/    optional mORMot2 DI bridge (Oasis.Mormot.pas — TMormotServicesPlugin
                   + TOasisResolver, uses-only boundary)
build.cmd          one-click Win32 build/test/demo + isolated Win64 smoke script
Oasis.groupproj    RAD Studio IDE project group + per-package/test .dproj files
samples/BplPlugin/ (phase 3) a sample BPL plugin (.dpk/.pas) + shared contract
tests/             DUnitX core/hosting unit tests (Oasis.Tests.dpr — 141/141, OTL-free)
                   + OasisBench.dpr micro-benchmark
tests/otl/         OTL test runner (Oasis.Otl.Tests.dpr — 9/9, needs OmniThreadLibrary)
tests/bpl/         BPL loader test suite (ProbePlugin.dpk + Oasis.Bpl.Tests.dpr — 7/7,
                   runtime-package linked)
tests/mormot/      mORMot2 bridge test runner (Oasis.Mormot.Tests.dpr — 10/10, needs mormot2)
demos/ConsoleDemo/ 3-plugin dependency chain + lifecycle event (OTL-free)
demos/OtlDemo/     async Parallel demo (needs OmniThreadLibrary)
demos/BplDemo/     dynamic BPL-loading demo (needs rtl.bpl on PATH; writes bpldemo_out.txt)
demos/CascadeDemo/ dependency cascade + per-plugin Reload/Unload (4 phases)
demos/ConfigDemo/  config-driven assembly: disabled skip, env layers, typed values
                   (run with no args = base layer; `ConfigDemo production` = env layer)
demos/MormotBridgeDemo/ mORMot2 DI bridge both directions (needs local mormot2 checkout)
demos/WaterfallDemo/ middleware pipeline: logging/auth-veto/rate-limit/handler
demos/UiMarshalDemo/ background workers -> main-thread rendering via IUIInvoker
demos/VclHostDemo/  **VCL plugin-manager GUI** - the Windows-app showcase:
                   plugin list w/ status, plugin-contributed tabs, mount /
                   unload / reload buttons, Load-BPL-from-disk, event log.
                   `HostApp.exe /selftest` = headless end-to-end verification
demos/VclShowroom/  **Cordis 架构优势展示间** - six clickable scenario cards,
                   one per advantage: mount-order independence (live
                   PENDING→ACTIVE), failure isolation + Reload heal, two-hop
                   dependency cascade, config gating via TryMount, Fork scope
                   tree with service shadowing + event bubbling, worker-thread
                   →IUIInvoker marshaling; dispatch playground with call
                   counters for emit/bail/waterfall. Statically linked (no BPLs).
                   `Showroom.exe /selftest` = 32-check headless report
demos/BplSuiteDemo/ **Tangram-style BPL suite** - host EXE + three feature BPL
                   modules (SuiteCore services / SuiteDashboard / SuiteOrders)
                   coupled ONLY through the shared SuiteContract interfaces:
                   sub-UIs dock as host tabs via IShellHost, cross-BPL deps via
                   [Inject] fields, a transient service with per-resolve
                   instances, settings-change events, cascade unload of the
                   service module and in-process remount. Multi-BPL factory
                   protocol: unique factory class names + Mount('bpl:...;
                   factory=T...Factory'). `SuiteHost.exe /selftest` = 12-check
                   headless report
samples/VclBplPlugin/ VCL BPL plugin adding a tab to the running host app
docs/superpowers/  design spec + implementation plan
```

## Build & run

**One click** (builds runtime packages + runs all Win32 test suites, demos, and isolated Win64 smoke):

```bash
build.cmd        # expect: ALL GREEN (Win32 & Win64: Oasis.Tests 141/141,
                 #  Oasis.Otl.Tests 9/9, Oasis.Bpl.Tests 7/7, Oasis.Mormot.Tests 10/10;
                 #  Showroom 32/32; SuiteHost 12/12; HostApp /selftest + BplDemo;
                 #  OTL and mORMot2 steps auto-SKIP cleanly when absent)
```

The Delphi 13 toolchain is used directly (`dcc32` / `dcc64` / `dcclinux64`). From the respective folder:

```bash
# tests (DUnitX console runner) — from tests/
dcc32 -B -U"<BDS>\source\DunitX" Oasis.Tests.dpr
Oasis.Tests.exe            # expect: Tests Passed: 141, Failed: 0, Errored: 0

# demo — from demos/ConsoleDemo/
dcc32 -B ConsoleDemo.dpr
ConsoleDemo.exe            # expect: "OasisDemo is running." / Pending: 0 / Failed: 0

# Linux64 cross-compile (all 17 non-Windows src/ units; object-only, no sysroot link)
dcclinux64 -B -NSSystem;Posix ^
  -U"<repo>/src/Oasis.Core" -U"<repo>/src/Oasis.Hosting" ^
  -U"<repo>/src/Oasis.Bpl" -U"<repo>/src/Oasis.UI" ^
  -U"<repo>/src/Oasis.Mormot" -U"<mormot2>/src/core" ^
  -NU"<tmp>" src/<UnitFolder>/<Unit>.pas
# Note: use -NU for DCU output (avoid the redundant -N0 alias, digit zero);
# -NO (letter O, used on Win64 in build.cmd) sets the .obj output directory and is distinct from -N0.
```

**Phase 2 (async, needs OmniThreadLibrary)** — add OTL to the search path and the
`Winapi` namespace:

```bash
# OTL tests — from tests/otl/  (OTL at D:\code\awesome-pascal\OmniThreadLibrary)
dcc32 -B -NSWinapi;System;System.Win;Vcl \
  -U"<DUnitX>" -U"<OTL>" -U"<OTL>\src" Oasis.Otl.Tests.dpr
Oasis.Otl.Tests.exe        # expect: Tests Passed: 9

# async demo — from demos/OtlDemo/
dcc32 -B -NSWinapi;System;System.Win;Vcl -U"<OTL>" -U"<OTL>\src" OasisOtlDemo.dpr
OasisOtlDemo.exe           # expect: 5 listeners across 5 distinct worker threads
```

**Phase 3 (BPL plugin, dynamic loading)** — build the sample BPL, then the host
(the host must use the RTL runtime package so it shares `rtl.bpl`'s class list
with the BPL; `rtl.bpl` and the Oasis `.bpl`s must be on PATH at run time):

```bash
# runtime packages first (produces .bpl/.dcp in bin/; all 5 core .dpk are {$RUNONLY})
dcc32 -B -NSWinapi;System;System.Win;Vcl;System.Classes \
  -U"<repo>/src/Oasis.Core" -LE"<repo>/bin" -LN"<repo>/bin" \
  src/Oasis.Core/Oasis.Core.dpk
# ... likewise Oasis.Hosting.dpk, Oasis.Otl.dpk, Oasis.Bpl.dpk, and Oasis.UI.dpk
# (or just run build.cmd; Oasis.Otl.dpk explicitly lists its OTL units and
#  builds with {$IMPLICITBUILD OFF} and 0 W1033 warnings)

# sample BPL — from samples/BplPlugin/ (requires Oasis.Core + Oasis.Bpl)
dcc32 -B -NSWinapi;System;System.Win;Vcl;System.Classes \
  -U"<repo>/src/Oasis.Core" -U"<repo>/src/Oasis.Bpl" \
  -U"<repo>/src/Oasis.Hosting" -U"<repo>/bin" -U. SamplePlugin.dpk
# -> SamplePlugin.bpl

# host — from demos/BplDemo/  (note shared runtime packages -LUrtl..-LUOasis.Bpl)
dcc32 -B -NSWinapi;System;System.Win;Vcl;System.Classes \
  -U"<repo>/src/Oasis.Core" -U"<repo>/src/Oasis.Hosting" \
  -U"<repo>/src/Oasis.Bpl" -U"<repo>/bin" \
  -LUrtl -LUOasis.Core -LUOasis.Hosting -LUOasis.Bpl BplDemo.dpr
BplDemo.exe                # writes bpldemo_out.txt: "Hello from BPL, world" / 0/0
```

**VCL host demo (plugin-manager GUI)** — the Windows-app showcase. Build via
`build.cmd` (step `[+]`), or by hand:

```bash
# host (uses rtl+vcl+Oasis runtime packages; needs VclPluginContract on the path)
dcc32 -B -NSWinapi;System;System.Win;Vcl;System.Classes \
  -U"<repo>/src/Oasis.Core" -U"<repo>/src/Oasis.Hosting" \
  -U"<repo>/src/Oasis.Bpl" -U"<repo>/src/Oasis.UI" -U"<repo>/bin" \
  -U"<repo>/samples/VclBplPlugin" \
  -LUrtl -LUvcl -LUOasis.Core -LUOasis.Hosting -LUOasis.Bpl -LUOasis.UI HostApp.dpr
# VCL BPL plugin (requires rtl + vcl + Oasis.Core + Oasis.Bpl packages; 0 warnings)
dcc32 -B -NSWinapi;System;System.Win;Vcl;System.Classes \
  -U"<repo>/src/Oasis.Core" -U"<repo>/src/Oasis.Hosting" \
  -U"<repo>/src/Oasis.Bpl" -U"<repo>/bin" -U. \
  VclBplPlugin.dpk
```

Run `HostApp.exe` interactively (buttons: add Settings/Clock/Greet plugins,
load the BPL from disk, reload/unload a selected plugin; watch the Greet tab
disappear when Settings is unloaded = dependency cascade in the UI), or
`HostApp.exe /selftest` headless — writes `vclhost_selftest.txt`:

```
mounted-inproc / mounted-bpl / views:4
after-unload:pending=1,views=2     <- Settings unloaded: Greet cascade-deactivated
after-remount:pending=0,views=4    <- Settings back: Greet re-activated, tab returns
```

Run-time PATH needs `rtl370.bpl`, `vcl370.bpl` (RAD Studio `bin`) and
`Oasis.Core.bpl`, `Oasis.Hosting.bpl`, `Oasis.Bpl.bpl`, `Oasis.UI.bpl` (repo `bin\`) — or copy them next to `HostApp.exe`.

## A plugin in 30 seconds

```pascal
type
  IGreeter = interface
    ['{...}']
    function Greet(const AWho: string): string;
  end;

  TGreeterPlugin = class(TOasisPlugin)
  public
    constructor Create;
    procedure Apply(const Ctx: IContext); override;
  end;

constructor TGreeterPlugin.Create;
begin
  inherited Create('greeter');
end;

procedure TGreeterPlugin.Apply(const Ctx: IContext);
begin
  Ctx.Services.Register(IGreeter, TGreeterImpl.Create);
end;

// host
Host := THost.Create;
try
  Host.Mount(TConsumerPlugin.Create);   // injects IGreeter - stays pending until ready
  Host.Mount(TGreeterPlugin.Create);    // provides IGreeter -> consumer activates
  Host.Start;
  Host.Shutdown;
finally
  Host.Free;
end;
```

## Breaking change (DI release)

`IServiceRegistry` gained `RegisterFactory`/`RegisterTransient` and its
`Has` became a pure existence check (never triggers a factory build); the
interface GUID changed — **BPL plugins compiled against older Oasis.Core
must be recompiled** (run `build.cmd`, it rebuilds everything).

## Upgrade changelog (mORMot2-style audit hardening, `BC-1`–`BC-5`)

The following observable behavior changes and stricter contracts were introduced
during the audit-hardening waves:

- **`BC-1` — `THost.ShutdownInternal` (`Oasis.Host.pas`)**: Commits `LWasStarted := FStarted; FStarted := False; FShuttingDown := True; FDeferredRescan := False; FDeferredRemoved.Clear;` under `FPendingLock` **before** broadcasting `EV_HOST_STOPPING`, and wraps teardown in `try..finally` so `UnregisterHost`, callback unbinding, `FRoot.Dispose`, table cleanup, and `FlushDeferredUnloads` (when `FActivateDepth = 0`) always run. Calling `Mount`/`Start` inside an `EV_HOST_STOPPING` listener now raises `EOasisError('Host has been shut down')`. `EOasisDisposeError` remains swallowed by default, the `procedure Shutdown;` signature is unchanged, and with `ACheckThread = True` an exception from `EV_HOST_STOPPING` still propagates without skipping teardown.
- **`BC-2` — `TAsyncEventBus.BubbleAsync` (`Oasis.OtlEvents.pas`)**: Keeps `IAsyncEventBus` GUID/vtable and `Create(AOwner, AParent)` unchanged, records `FAsyncParent: IAsyncEventBus`, and adds class property `BubbleAsync: Boolean` (default `False`). With default `False`, existing behavior is unchanged; only when set to `True` do `Parallel`/`SerialAsync` bubble to the parent bus and aggregate counts and `EOasisEventError` (even when the child bus has `LArr = nil`).
- **`BC-3` — `TOasisRWSpinLock` writer-preferring contract (`Oasis.Spin.pas`)**: Keeps the 4-byte `FState: Integer` layout unchanged (ABI-safe) and switches to writer-preferring semantics (bit 0 = writer active/waiting gate, bits 1.. = reader count × 2; `EnterWrite` acquires bit 0 to block new readers before waiting for `FState = 1`; TTAS with progressive backoff: 32 yields → 224 `Sleep(0)` → `Sleep(1)`; `inline` fast paths with `System.SyncObjs` in `interface uses`, 0 `H2445`). Under sustained writer contention, waiting threads can incur timer-granularity tail latency (`Sleep(1)` ≈ 15.6 ms on Windows) and lower reader throughput. **Hard contract:** same-thread nested `EnterRead` is strictly forbidden.
- **`BC-4` — Silent errors / inconsistencies converted to explicit errors or unified semantics**:
  - **`BC-4(1)`**: `TServiceRegistry.Register(AGUID, nil)` (`Oasis.Services.pas`) now raises `EOasisError`.
  - **`BC-4(2)`**: `TJsonConfigPlugin.Apply` / `LoadSection` (`Oasis.Config.pas`) now raises `EOasisConfigError` when an entry under `plugins` is not a JSON object.
  - **`BC-4(3)`**: `TMormotServicesPlugin.Apply` and `TOasisResolver.TryResolve` / `Implements` (`Oasis.Mormot.pas`) jointly validate `AInfo <> nil`, `rkInterface`, `ifHasGuid in IntfFlags`, `InterfaceGuid <> nil`, and `not IsNullGuid(InterfaceGuid^)` (plus `LInst <> nil` in `TryResolve`); `Apply` raises `EOasisError`, `TryResolve`/`Implements` return `False`, and `IInterface` (`{00000000-0000-0000-C000-000000000046}`) continues to pass.
  - **`BC-4(4)`**: `TConfigImpl.SetValue` (`Oasis.Config.pas`) unifies per-plugin config key dictionaries on `TIStringComparer.Ordinal` (**case-insensitive**, consistent with plugin-name maps `FDisabled`/`FValues`; e.g. `"Port"` overwrites `"port"`).
- **`BC-5` — Additional observable behavior changes**:
  - **`BC-5(1)`**: `THost.Mount(APlugin)`: when `DepsSatisfied` or `PluginName` raises, records `FailedPlugins` (falling back to `(APlugin as TObject).ClassName` when `PluginName` fails) and emits `EV_HOST_PLUGIN_FAILED` instead of letting the exception escape raw. `Mount(ASource)` raises `EOasisLoaderError` on empty plugin names; when no same-name sibling exists in `FRoot`, it rolls back `FLoaded` and unloads the BPL only when the plugin never entered `FRoot` or bounded `FRoot.Unload(LPluginName)` reaches `FRoot.PluginState(LPluginName) = fsDisposed` (demoting the `FFailed` entry to `InRoot := False` under `FPendingLock` before rollback so `FailedPlugins` retains the name until `Unload` or remount; if `fsDisposed` is not reached, keeps the binding and does not unload). When a pre-existing same-name sibling exists in `FRoot`, rollback never drain-unloads the sibling: if the failed mount never appended an entry to `FRoot` (e.g., `DepsSatisfied` or pre-append `PluginName` raised), it leaves the sibling untouched and rolls back the failed binding; if `FRoot.Plugin` appended a tail entry (`fsActive` or `fsFailed`), it runs strictly one tail `FRoot.Unload(LPluginName)` to remove only the newly appended entry and rolls back the failed binding when the remaining sibling is not `fsUnloading`.
  - **`BC-5(2)`**: `THost.Unload`: when called during `Apply` or service-removal cascade (`FActivateDepth > 0`), `Loader.Unload` is deferred until the outermost `Mount`/`RescanPending`/`CascadeServiceRemoved` returns (the BPL remains loaded when `Unload` returns).
  - **`BC-5(3)`**: `TEventBus.Bail`: non-`EOasisEventError` exceptions raised by the parent bus are now aggregated into `LErrors` (no longer aborting or escaping aggregation), consistent with `Emit`/`EmitValue`/`Waterfall` (synced in `tests/Oasis.Parity.Tests.pas`).
  - **`BC-5(4)`**: `FindZeroArgCtor` (`Oasis.Loader.pas`): inspects RTTI-visible `mvPublic`/`mvPublished` `Create` constructors and no longer falls back to a base-class parameterless constructor when a derived class declares only RTTI-visible parameterized `Create` constructors (returns `nil`). Note: constructors invisible to RTTI (such as default-RTTI private/protected constructors or constructors not named `Create`) are not seen by `GetDeclaredMethods` and still fall through to `TObject.Create`.
  - **`BC-5(5)`**: `TInProcPluginLoader.Register`: empty or whitespace-only `AName` (checked via `TCharHelper.IsWhiteSpace`, including Unicode whitespace such as NBSP `U+00A0` and ideographic space `U+3000`) raises `EOasisLoaderError`.
  - **`BC-5(6)`**: `THostReconcileDispatcher.PumpMainThread`: a single host's `Reconcile` exception no longer starves subsequent hosts; exceptions are collected and raised at the end of the loop as an aggregated `EOasisError`.
- **Additional minor behavior & source-compatibility notes**:
  - `OasisIsTruthy` (`Oasis.Types.pas`): preserves baseline semantics (`TValue.Empty` including nil `TClass`/`Pointer`/method/dynarray, `Boolean`/`ByteBool`/`WordBool`/`LongBool` `False`, `Variant` `False`/`0`/`Unassigned`, nil object, and nil interface are falsy; `Integer(0)`, `''`, and `Variant(Null)` are truthy).
  - `TOasisDI.TryNeed<T>` (`Oasis.Inject.pas`): raises `EOasisInjectError` when invoked with an interface type lacking a non-empty GUID (previously returned `False`).
  - `TJsonConfigPlugin.Apply` (`Oasis.Config.pas`): parses raw UTF-8 bytes via `TFile.ReadAllBytes` + `TJSONObject.ParseJSONValue(LBytes, 0, True)`, so invalid UTF-8 / UTF-16 BOM files raise `EOasisConfigError` instead of `EEncodingError`.
  - Pruned/demoted `interface uses` (`Oasis.Types`, `System.SysUtils`, `System.Classes` across Core/Mormot/OTL/UI units): ABI-neutral for compiled BPLs, but external plugins recompiled from source that relied on transitive imports must add those units explicitly.

## Lifetime & thread-model note

Interface reference cycles exist between an event bus and its owning effect
scope (and between a context and its fibers). They are broken by calling
`Dispose` — `THost.Shutdown` / `TContext.Dispose` / `IEffectScope.Dispose` all
do this. Always dispose contexts/hosts; do not rely solely on interface
refcounting to reclaim them.

**Thread model & deadlock red-line:** runtime service lookups/registrations
(`IServiceRegistry`), event dispatch/subscriptions (`IEventBus`/`IAsyncEventBus`),
and effect scopes (`IEffectScope`) are thread-safe, whereas `TContext` lifecycle
methods (`Plugin`, `Fork`, `Dispose`, `Reload`, `Unload`, `PluginState`,
`SetOnPluginFailed`) and `THost` lifecycle/query methods (`Use`, `Mount`,
`TryMount`, `Unload`, `Reconcile`, `Start`, `Shutdown`, `PendingPlugins`,
`FailedPlugins`, `PluginState`) have strict **owner-thread affinity** (bound to
the thread that created them) and raise `EOasisError` if called cross-thread.
Always call `THost.Shutdown` on the owning thread before `Destroy`. Off-thread
`Services.Register` and `Services.Unregister` never fail pending plugins; once a
main-thread `THost` is started, off-thread additions/removals automatically queue
`THost.Reconcile` via `TThread.Queue` (requiring `CheckSynchronize` / app
message loop, or an explicit `Host.Reconcile` call). **Deadlock red-line:**
because `TAsyncEventBus.Parallel` and `SerialAsync` block the calling thread until
all OTL futures finish, **never** call `IUIInvoker.Sync` (or
`TThread.Synchronize`) from a worker/async listener while the main/UI thread is
blocked inside `Parallel` or `SerialAsync` — that deadlocks immediately; use
`IUIInvoker.Queue` instead (or invoke `Parallel`/`SerialAsync` from a background
thread). `TContext` class-plugin activation is decoupled from `[Inject]` field
injection via `IPluginActivator` (`TContext.SetPluginActivator`, populated
automatically when `Oasis.Inject` is linked).

## Documentation

- [Design spec](docs/superpowers/specs/2026-08-14-oasis-plugin-framework-design.md)
- [MVP implementation plan](docs/superpowers/plans/2026-08-14-oasis-mvp.md)
