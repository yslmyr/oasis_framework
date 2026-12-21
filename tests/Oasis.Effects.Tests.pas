unit Oasis.Effects.Tests;

interface

uses
  DUnitX.TestFramework, System.SysUtils, System.Classes, System.SyncObjs,
  System.Generics.Collections,
  Oasis.Types, Oasis.Errors, Oasis.Effects;

type
  [TestFixture]
  TEffectsTests = class
  public
    [Test]
    procedure Dispose_Runs_Cleanups_In_Reverse_Registration_Order;

    [Test]
    procedure Dispose_Continues_After_A_Cleanup_Raises_And_Aggregates;

    [Test]
    procedure Dispose_Is_Idempotent;

    [Test]
    procedure Manual_Dispose_Removes_And_Runs_Once;

    [Test]
    procedure Disposer_Called_After_Scope_Dispose_And_Release_Is_Safe;

    [Test]
    procedure AddCleanup_On_Disposed_Scope_Runs_Outside_Lock_No_Deadlock;

    [Test]
    procedure Long_Lived_Scope_Compacts_Claimed_Entries_Bounded;

    [Test]
    procedure AddDisposable_Releases_On_Dispose_And_After_Dispose;

    [Test]
    procedure AggregateError_Messages_Copies_Input_Array;
  end;

implementation

uses
  System.Diagnostics;

const
  CThreadWaitTimeoutMs = 5000;

type
  TFakeLayout = class
  public
    P: Pointer;
    Flag: Boolean;
  end;
procedure TEffectsTests.Dispose_Runs_Cleanups_In_Reverse_Registration_Order;
var
  LScope: IEffectScope;
  LOrder: TList<Integer>;
begin
  LOrder := TList<Integer>.Create;
  try
    LScope := TEffectScope.Create;
    LScope.AddCleanup(procedure begin LOrder.Add(1); end);
    LScope.AddCleanup(procedure begin LOrder.Add(2); end);
    LScope.AddCleanup(procedure begin LOrder.Add(3); end);
    LScope.Dispose;

    Assert.AreEqual<Integer>(3, Integer(LOrder.Count));
    Assert.AreEqual(3, LOrder[0]);   // last registered runs first (LIFO)
    Assert.AreEqual(2, LOrder[1]);
    Assert.AreEqual(1, LOrder[2]);
  finally
    LOrder.Free;
  end;
end;

procedure TEffectsTests.Dispose_Continues_After_A_Cleanup_Raises_And_Aggregates;
var
  LScope: IEffectScope;
 LRanSecond: Boolean;
begin
  LRanSecond := False;
  LScope := TEffectScope.Create;
  LScope.AddCleanup(
    procedure
    begin
      raise Exception.Create('boom');
    end);
  LScope.AddCleanup(procedure begin LRanSecond := True; end);  // registered last -> runs first

  Assert.WillRaise(
    procedure begin LScope.Dispose; end,
    EOasisDisposeError);
  Assert.IsTrue(LRanSecond, 'second cleanup (LIFO) must run even though first raised');
end;

procedure TEffectsTests.Dispose_Is_Idempotent;
var
  LScope: IEffectScope;
  LCount: Integer;
begin
  LCount := 0;
  LScope := TEffectScope.Create;
  LScope.AddCleanup(procedure begin Inc(LCount); end);
  LScope.Dispose;
  LScope.Dispose;   // second call must be a no-op
  Assert.AreEqual(1, LCount);
end;

procedure TEffectsTests.Manual_Dispose_Removes_And_Runs_Once;
var
  LScope: IEffectScope;
  LCount: Integer;
  LDisposer: TDisposer;
begin
  LCount := 0;
  LScope := TEffectScope.Create;
  LDisposer := LScope.AddCleanup(procedure begin Inc(LCount); end);
  LDisposer();        // manual early dispose
  LDisposer();        // must NOT run again (idempotent)
  LScope.Dispose;     // must NOT run it again (already claimed)
  Assert.AreEqual(1, LCount);
end;

procedure TEffectsTests.Disposer_Called_After_Scope_Dispose_And_Release_Is_Safe;
var
  LScope: IEffectScope;
  LCount, I, LSize: Integer;
  LDisposer, LDisposer2: TDisposer;
  LFakes: array[0..63] of TFakeLayout;
  LRaw: array[0..31] of Pointer;
begin
  LCount := 0;
  LScope := TEffectScope.Create;
  LDisposer := LScope.AddCleanup(procedure begin Inc(LCount); end);
  LDisposer2 := LScope.AddCleanup(procedure begin Inc(LCount); end);
  LScope.Dispose;
  LScope := nil;

  for I := 0 to High(LFakes) do
  begin
    LFakes[I] := TFakeLayout.Create;
    LFakes[I].Flag := False;
  end;
  for I := 0 to High(LRaw) do
  begin
    LSize := 16 + I * 4;
    GetMem(LRaw[I], LSize);
    FillChar(LRaw[I]^, LSize, $AA);
  end;
  try
    LDisposer();
    LDisposer();
    LDisposer2();
    LDisposer2();
    Assert.AreEqual(2, LCount);
    for I := 0 to High(LFakes) do
      Assert.IsFalse(LFakes[I].Flag, 'stale disposer must not corrupt reused memory');
  finally
    for I := 0 to High(LRaw) do
      FreeMem(LRaw[I]);
    for I := 0 to High(LFakes) do
      LFakes[I].Free;
  end;
  LDisposer := nil;
  LDisposer2 := nil;
end;

procedure TEffectsTests.AddCleanup_On_Disposed_Scope_Runs_Outside_Lock_No_Deadlock;
var
  LScope: IEffectScope;
  LCount: Integer;
  LDone: TEvent;
  LThread: TThread;
  LWatch: TStopwatch;
  LWait: TWaitResult;
  LFinished: Boolean;
begin
  LCount := 0;
  LScope := TEffectScope.Create;
  LScope.Dispose;

  LDone := TEvent.Create(nil, True, False, '');
  LThread := TThread.CreateAnonymousThread(
    procedure
    begin
      LScope.AddCleanup(
        procedure
        begin
          Inc(LCount);
          LScope.AddCleanup(procedure begin Inc(LCount); end);
        end);
      LDone.SetEvent;
    end);
  LThread.FreeOnTerminate := False;
  try
    LThread.Start;
  except
    LThread.Free;
    LDone.Free;
    raise;
  end;
  LWatch := TStopwatch.StartNew;
  LWait := LDone.WaitFor(CThreadWaitTimeoutMs);
  while (not LThread.Finished) and
    (LWatch.ElapsedMilliseconds < CThreadWaitTimeoutMs) do
    TThread.Sleep(5);
  LFinished := LThread.Finished;
  if LFinished then
  begin
    LThread.WaitFor;
    LThread.Free;
    LDone.Free;
  end
  else
  begin
    { Skip WaitFor/Free and keep LDone alive on timeout so a deadlocked
      thread cannot hang the runner or touch a freed TEvent. }
    LDone := nil;
    Assert.Fail('AddCleanup_On_Disposed_Scope_Runs_Outside_Lock_No_Deadlock timed out after 5000ms');
  end;
  Assert.AreEqual(Ord(wrSignaled), Ord(LWait),
    're-entering AddCleanup from a disposed-scope cleanup must not deadlock');
  Assert.AreEqual(2, LCount);

  Assert.WillRaise(
    procedure
    begin
      LScope.AddCleanup(procedure begin raise Exception.Create('disp-err'); end);
    end,
    Exception);
end;

function MakeOrderAppendDisposer(AOrder: TList<Integer>;
  AValue: Integer): TDisposer;
begin
  Result := procedure begin AOrder.Add(AValue); end;
end;

function MakeCountDisposer(ACount: PInteger): TDisposer;
begin
  Result := procedure begin Inc(ACount^); end;
end;

procedure TEffectsTests.Long_Lived_Scope_Compacts_Claimed_Entries_Bounded;
var
  LScopeObj: TEffectScope;
  LScope: IEffectScope;
  LOrder: TList<Integer>;
  LDisp, LPrevDisp: TDisposer;
  I, LClaimedRuns: Integer;
begin
  LClaimedRuns := 0;
  LOrder := TList<Integer>.Create;
  try
    LScopeObj := TEffectScope.Create;
    LScope := LScopeObj;
    LPrevDisp := nil;
    for I := 1 to 1000 do
    begin
      if (I mod 200) = 1 then
        LScope.AddCleanup(MakeOrderAppendDisposer(LOrder, (I div 200) + 1));
      LDisp := LScope.AddCleanup(MakeCountDisposer(@LClaimedRuns));
      LDisp();
    end;
    for I := 1 to 1000 do
    begin
      LDisp := LScope.AddCleanup(MakeCountDisposer(@LClaimedRuns));
      if Assigned(LPrevDisp) then
        LPrevDisp();
      LPrevDisp := LDisp;
    end;
    if Assigned(LPrevDisp) then
      LPrevDisp();
    LDisp := nil;
    LPrevDisp := nil;

    Assert.AreEqual(2000, LClaimedRuns);
    Assert.IsTrue(LScopeObj.EntryCount <= 65,
      'claimed entries must compact so long-lived scopes stay bounded');
    LScope.Dispose;
    Assert.AreEqual(2000, LClaimedRuns);
    Assert.AreEqual<Integer>(5, Integer(LOrder.Count));
    Assert.AreEqual(5, LOrder[0]);
    Assert.AreEqual(4, LOrder[1]);
    Assert.AreEqual(3, LOrder[2]);
    Assert.AreEqual(2, LOrder[3]);
    Assert.AreEqual(1, LOrder[4]);
  finally
    LOrder.Free;
  end;
end;

type
  TTrackedDisposable = class(TInterfacedObject)
  strict private
    FOnDestroy: TProc;
  public
    constructor Create(AOnDestroy: TProc);
    destructor Destroy; override;
  end;

constructor TTrackedDisposable.Create(AOnDestroy: TProc);
begin
  inherited Create;
  FOnDestroy := AOnDestroy;
end;

destructor TTrackedDisposable.Destroy;
begin
  if Assigned(FOnDestroy) then
    FOnDestroy();
  inherited Destroy;
end;

function MakeTrackedDisposable(ACount: PInteger; AScope: IEffectScope): IInterface;
begin
  Result := TTrackedDisposable.Create(
    procedure
    begin
      Inc(ACount^);
      if AScope <> nil then
        AScope.IsActive;
    end);
end;

procedure TEffectsTests.AddDisposable_Releases_On_Dispose_And_After_Dispose;
var
  LScope: IEffectScope;
  LObj: IInterface;
  LReleased: Integer;
begin
  LReleased := 0;
  LScope := TEffectScope.Create;
  LScope.AddDisposable(nil);

  LObj := MakeTrackedDisposable(@LReleased, LScope);
  LScope.AddDisposable(LObj);
  LObj := nil;
  Assert.AreEqual<Integer>(0, LReleased, 'active scope must retain disposable');

  LScope.Dispose;
  Assert.AreEqual<Integer>(1, LReleased, 'Dispose must release disposable once');
  LScope.Dispose;
  Assert.AreEqual<Integer>(1, LReleased);

  LObj := MakeTrackedDisposable(@LReleased, LScope);
  LScope.AddDisposable(LObj);
  LObj := nil;
  Assert.AreEqual<Integer>(2, LReleased,
    'AddDisposable on disposed scope must release immediately outside lock');
end;

procedure TEffectsTests.AggregateError_Messages_Copies_Input_Array;
var
  LSrc: TArray<string>;
  LDisposeErr: EOasisDisposeError;
  LEventErr: EOasisEventError;
begin
  SetLength(LSrc, 2);
  LSrc[0] := 'first';
  LSrc[1] := 'second';
  LDisposeErr := EOasisDisposeError.Create(LSrc);
  LEventErr := EOasisEventError.Create(LSrc);
  try
    LSrc[0] := 'mutated';
    LSrc[1] := 'changed';
    Assert.AreEqual<Integer>(2, Length(LDisposeErr.Messages));
    Assert.AreEqual('first', LDisposeErr.Messages[0]);
    Assert.AreEqual('second', LDisposeErr.Messages[1]);
    Assert.AreEqual<Integer>(2, Length(LEventErr.Messages));
    Assert.AreEqual('first', LEventErr.Messages[0]);
    Assert.AreEqual('second', LEventErr.Messages[1]);
  finally
    LDisposeErr.Free;
    LEventErr.Free;
  end;
end;

initialization
  TDUnitX.RegisterTestFixture(TEffectsTests);

end.
