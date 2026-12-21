program OasisBench;

{$APPTYPE CONSOLE}

{ Oasis micro-benchmark for the hot paths touched by the perf work:
    - Emit with 1 listener / 0 listeners
    - Service Resolve (hit)
    - On churn (mutation path, prebuilt keys)
  Uses only baf0116 public APIs so baseline and post-change builds share the
  exact same harness. Timing runs unhooked on native FastMM (warmup + 5 rounds,
  min/median/max ops/s and ns/op); allocation counts come from a separate
  TMemoryManagerEx hook pass outside timing. Supports --smoke for quick checks. }

uses
  System.SysUtils, System.Math, System.Diagnostics,
  Oasis.Types in '..\src\Oasis.Core\Oasis.Types.pas',
  Oasis.Spin in '..\src\Oasis.Core\Oasis.Spin.pas',
  Oasis.Errors in '..\src\Oasis.Core\Oasis.Errors.pas',
  Oasis.Effects in '..\src\Oasis.Core\Oasis.Effects.pas',
  Oasis.Services in '..\src\Oasis.Core\Oasis.Services.pas',
  Oasis.Events in '..\src\Oasis.Core\Oasis.Events.pas';

const
  TIMED_ROUNDS = 5;

type
  IBenchSvc = interface
    ['{ABEC0001-0000-0000-0000-000000000001}']
  end;

  TBench = class
  public
    class procedure Emit1(N, AWarmup: Integer);
    class procedure Emit0(N, AWarmup: Integer);
    class procedure ResolveHit(N, AWarmup: Integer);
    class procedure Churn(N, AWarmup: Integer);
  end;

var
  GCounter: Int64;
  GPrevMM: TMemoryManagerEx;
  GAllocs: Int64;

function HookGetMem(ASize: NativeInt): Pointer;
begin
  AtomicIncrement(GAllocs);
  Result := GPrevMM.GetMem(ASize);
end;

function HookAllocMem(ASize: NativeInt): Pointer;
begin
  AtomicIncrement(GAllocs);
  Result := GPrevMM.AllocMem(ASize);
end;

function HookReallocMem(AP: Pointer; ASize: NativeInt): Pointer;
begin
  if ASize > 0 then
    AtomicIncrement(GAllocs);
  Result := GPrevMM.ReallocMem(AP, ASize);
end;

procedure BeginAllocCount;
var
  LHook: TMemoryManagerEx;
begin
  GAllocs := 0;
  GetMemoryManager(GPrevMM);
  LHook := GPrevMM;
  LHook.GetMem := HookGetMem;
  LHook.AllocMem := HookAllocMem;
  LHook.ReallocMem := HookReallocMem;
  SetMemoryManager(LHook);
end;

function EndAllocCount: Int64;
begin
  SetMemoryManager(GPrevMM);
  Result := GAllocs;
end;

function HasSmokeFlag: Boolean;
var
  I: Integer;
  S: string;
begin
  for I := 1 to ParamCount do
  begin
    S := ParamStr(I);
    if SameText(S, '--smoke') or SameText(S, '-smoke') or SameText(S, '/smoke') then
      Exit(True);
  end;
  Result := False;
end;

function ElapsedSec(const ASw: TStopwatch): Double;
begin
  Result := ASw.ElapsedTicks / TStopwatch.Frequency;
  if Result < 1e-9 then
    Result := 1e-9;
end;

procedure Report(const AName: string; AN: Int64; const ARates: array of Double;
  ATotalAllocs: Int64);
var
  LSorted: TArray<Double>;
  I, J: Integer;
  LTmp, LMinOps, LMedOps, LMaxOps, LNsPerOp, LAllocsPerOp: Double;
  LFS: TFormatSettings;
begin
  LFS := TFormatSettings.Invariant;
  SetLength(LSorted, Length(ARates));
  for I := 0 to High(ARates) do
    LSorted[I] := ARates[I];
  for I := 1 to High(LSorted) do
  begin
    LTmp := LSorted[I];
    J := I - 1;
    while (J >= 0) and (LSorted[J] > LTmp) do
    begin
      LSorted[J + 1] := LSorted[J];
      Dec(J);
    end;
    LSorted[J + 1] := LTmp;
  end;
  LMinOps := LSorted[0];
  LMedOps := LSorted[Length(LSorted) div 2];
  LMaxOps := LSorted[High(LSorted)];
  LNsPerOp := 1e9 / Max(LMedOps, 1e-9);
  LAllocsPerOp := ATotalAllocs / Max(AN, Int64(1));
  Writeln(Format(
    '%-22s %10d ops -> %10.0f ops/s (median; min=%.0f max=%.0f; %.1f ns/op; allocs/op=%.3f; total_allocs=%d)',
    [AName, AN, LMedOps, LMinOps, LMaxOps, LNsPerOp, LAllocsPerOp, ATotalAllocs],
    LFS));
end;

{ TBench }

class procedure TBench.Emit1(N, AWarmup: Integer);
var
  LScope: IEffectScope;
  LBus: IEventBus;
  LSw: TStopwatch;
  LRates: array[0..TIMED_ROUNDS - 1] of Double;
  LCount, LTotalAllocs: Int64;
  R, I: Integer;
begin
  LCount := 0;
  LScope := TEffectScope.Create;
  LBus := TEventBus.Create(LScope, nil);
  try
    LBus.On('bench',
      procedure(const A: array of const)
      begin
        Inc(LCount);
      end);
    for I := 1 to AWarmup do
      LBus.Emit('bench', []);
    for R := 0 to TIMED_ROUNDS - 1 do
    begin
      LSw := TStopwatch.StartNew;
      for I := 1 to N do
        LBus.Emit('bench', []);
      LSw.Stop;
      LRates[R] := N / ElapsedSec(LSw);
    end;
    BeginAllocCount;
    try
      for I := 1 to N do
        LBus.Emit('bench', []);
    finally
      LTotalAllocs := EndAllocCount;
    end;
    GCounter := GCounter + LCount;
  finally
    LScope.Dispose;
  end;
  Report('Emit (1 listener)', N, LRates, LTotalAllocs);
end;

class procedure TBench.Emit0(N, AWarmup: Integer);
var
  LScope: IEffectScope;
  LBus: IEventBus;
  LSw: TStopwatch;
  LRates: array[0..TIMED_ROUNDS - 1] of Double;
  LTotalAllocs: Int64;
  R, I: Integer;
begin
  LScope := TEffectScope.Create;
  LBus := TEventBus.Create(LScope, nil);
  try
    for I := 1 to AWarmup do
      LBus.Emit('nobody-listening', []);
    for R := 0 to TIMED_ROUNDS - 1 do
    begin
      LSw := TStopwatch.StartNew;
      for I := 1 to N do
        LBus.Emit('nobody-listening', []);
      LSw.Stop;
      LRates[R] := N / ElapsedSec(LSw);
    end;
    BeginAllocCount;
    try
      for I := 1 to N do
        LBus.Emit('nobody-listening', []);
    finally
      LTotalAllocs := EndAllocCount;
    end;
  finally
    LScope.Dispose;
  end;
  Report('Emit (0 listeners)', N, LRates, LTotalAllocs);
end;

class procedure TBench.ResolveHit(N, AWarmup: Integer);
var
  LReg: IServiceRegistry;
  LSw: TStopwatch;
  LRates: array[0..TIMED_ROUNDS - 1] of Double;
  LInst: IInterface;
  LTotalAllocs: Int64;
  R, I: Integer;
begin
  LReg := TServiceRegistry.Create(nil);
  LReg.Register(IBenchSvc, TInterfacedObject.Create);
  for I := 1 to AWarmup do
    if not LReg.Resolve(IBenchSvc, LInst) then
      raise Exception.Create('resolve failed');
  for R := 0 to TIMED_ROUNDS - 1 do
  begin
    LSw := TStopwatch.StartNew;
    for I := 1 to N do
      if not LReg.Resolve(IBenchSvc, LInst) then
        raise Exception.Create('resolve failed');
    LSw.Stop;
    LRates[R] := N / ElapsedSec(LSw);
  end;
  BeginAllocCount;
  try
    for I := 1 to N do
      if not LReg.Resolve(IBenchSvc, LInst) then
        raise Exception.Create('resolve failed');
  finally
    LTotalAllocs := EndAllocCount;
  end;
  LInst := nil;
  Report('Resolve (hit)', N, LRates, LTotalAllocs);
end;

class procedure TBench.Churn(N, AWarmup: Integer);
var
  LKeys: TArray<string>;
  LScope: IEffectScope;
  LBus: IEventBus;
  LSw: TStopwatch;
  LRates: array[0..TIMED_ROUNDS - 1] of Double;
  LCount, LTotalAllocs: Int64;
  R, I: Integer;
begin
  SetLength(LKeys, N);
  for I := 0 to N - 1 do
    LKeys[I] := 'churn/' + IntToStr(I + 1);
  LCount := 0;

  LScope := TEffectScope.Create;
  LBus := TEventBus.Create(LScope, nil);
  try
    for I := 0 to AWarmup - 1 do
      LBus.On(LKeys[I],
        procedure(const A: array of const)
        begin
          Inc(LCount);
        end);
  finally
    LScope.Dispose;
  end;

  for R := 0 to TIMED_ROUNDS - 1 do
  begin
    LScope := TEffectScope.Create;
    LBus := TEventBus.Create(LScope, nil);
    try
      LSw := TStopwatch.StartNew;
      for I := 0 to N - 1 do
        LBus.On(LKeys[I],
          procedure(const A: array of const)
          begin
            Inc(LCount);
          end);
      LSw.Stop;
      LRates[R] := N / ElapsedSec(LSw);
    finally
      LScope.Dispose;
    end;
  end;

  LScope := TEffectScope.Create;
  LBus := TEventBus.Create(LScope, nil);
  try
    BeginAllocCount;
    try
      for I := 0 to N - 1 do
        LBus.On(LKeys[I],
          procedure(const A: array of const)
          begin
            Inc(LCount);
          end);
    finally
      LTotalAllocs := EndAllocCount;
    end;
  finally
    LScope.Dispose;
  end;

  GCounter := GCounter + LCount;
  Report('On (distinct keys)', N, LRates, LTotalAllocs);
end;

var
  GSmoke: Boolean;
  GHotN, GHotWarmup, GChurnN, GChurnWarmup: Integer;
begin
  ReportMemoryLeaksOnShutdown := True;
  GSmoke := HasSmokeFlag;
  if GSmoke then
  begin
    GHotN := 50000;
    GHotWarmup := 5000;
    GChurnN := 5000;
    GChurnWarmup := 500;
  end
  else
  begin
    GHotN := 2000000;
    GHotWarmup := 20000;
    GChurnN := 200000;
    GChurnWarmup := 2000;
  end;
  TBench.Emit1(GHotN, GHotWarmup);
  TBench.Emit0(GHotN, GHotWarmup);
  TBench.ResolveHit(GHotN, GHotWarmup);
  TBench.Churn(GChurnN, GChurnWarmup);
  Writeln('counter=', GCounter);
end.
