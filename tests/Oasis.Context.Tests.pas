unit Oasis.Context.Tests;

interface

uses
  DUnitX.TestFramework, System.SysUtils, System.Classes, System.Generics.Collections,
  Oasis.Types, Oasis.Errors, Oasis.Effects, Oasis.Services, Oasis.Events,
  Oasis.Context;

type
  ICounter = interface
    ['{22222222-0000-0000-0000-000000000002}']
    function Value: Integer;
  end;

  [TestFixture]
  TContextTests = class
  public
    [Test]
    procedure Plugin_Effects_Are_Isolated_Per_Plugin;

    [Test]
    procedure Closure_Plugin_Mounts_And_Unloads;

    [Test]
    procedure Dispose_Tears_Down_Fibers_In_Reverse_Order;

    [Test]
    procedure Fork_Creates_Isolated_Scope_But_Sees_Parent_Services;

    [Test]
    procedure Apply_Returned_Disposer_Runs_On_Dispose;

    [Test]
    procedure Failed_Plugin_Does_Not_Stop_Others;

    [Test]
    procedure Reload_Re_Runs_And_Tears_Down_Effects_And_Listeners;

    [Test]
    procedure Reload_By_Name_Re_Runs_Only_That_Plugin;

    [Test]
    procedure Reload_By_Name_Unknown_Returns_False;

    [Test]
    procedure Reload_All_Succeeds_When_Failed_Plugin_Present;

    [Test]
    procedure Reload_All_Rewires_Services_Owner_Scope;

    [Test]
    procedure Apply_Unloading_Earlier_Plugin_Keeps_Current_State_Active;

    [Test]
    procedure Reload_By_Name_Preserves_Plugin_Teardown_Order;

    [Test]
    procedure Cross_Thread_Lifecycle_Call_Raises;

    [Test]
    procedure Cross_Thread_Final_Release_Of_Undisposed_Context_No_Raise_Or_Leak;

    [Test]
    procedure Reload_By_Name_Preserves_Order_When_Earlier_Plugin_Unloaded_During_Dispose;

    [Test]
    procedure Off_Thread_Service_And_Event_Registrations_During_Apply_Do_Not_Attach_To_Plugin_Fiber;

    [Test]
    procedure Custom_PluginActivator_Intercepts_Class_Plugin_Activation;

    [Test]
    procedure Fork_Dispose_Detaches_Child_From_LongLived_Parent;

    [Test]
    procedure Reload_All_SelfRemounting_Cleanup_Terminates_With_Single_Entry;

    [Test]
    procedure Reload_All_Disposes_Plugin_Mounted_During_Teardown;

    [Test]
    procedure Duplicate_Name_Reload_And_Unload_Target_Last_Matching_Entry;

    [Test]
    procedure EventBusFactory_Getter_Returns_Current_Factory;

    [Test]
    procedure Reload_Disposed_During_Teardown_Or_Remount_Exits_Cleanly;
  end;

implementation

uses
  System.Diagnostics;

const
  CThreadWaitTimeoutMs = 5000;

procedure JoinAndFreeThread(var AThread: TThread; const ALabel: string;
  ATimeoutMs: Int64 = CThreadWaitTimeoutMs);
var
  LWatch: TStopwatch;
begin
  LWatch := TStopwatch.StartNew;
  while (not AThread.Finished) and (LWatch.ElapsedMilliseconds < ATimeoutMs) do
    TThread.Sleep(5);
  if AThread.Finished then
  begin
    AThread.WaitFor;
    AThread.Free;
    AThread := nil;
  end
  else
  begin
    { Skip WaitFor/Free on timeout so a hung thread cannot deadlock the runner. }
    AThread := nil;
    Assert.Fail(ALabel + ' timed out after ' + IntToStr(ATimeoutMs) + 'ms');
  end;
end;

type
  TCountingContext = class(TContext)
  public
    class var AliveCount: Integer;
    constructor Create(const AName: string; AParent: IContext = nil);
    destructor Destroy; override;
  end;

  TCounterImpl = class(TInterfacedObject, ICounter)
  strict private
    FValue: Integer;
  public
    constructor Create(AValue: Integer);
    function Value: Integer;
  end;

  TRecordingPlugin = class(TInterfacedObject, IPlugin)
  strict private
    FName: string;
    FTrace: TList<string>;
  public
    constructor Create(const AName: string; ATrace: TList<string>);
    function PluginName: string;
    function Inject: TArray<TGUID>;
    procedure Apply(const Ctx: IContext);
  end;

  TStubActivator = class(TInterfacedObject, IPluginActivator)
  strict private
    FTarget: Pointer;
    FTrace: TList<string>;
  public
    constructor Create(ATrace: TList<string>);
    procedure Activate(APluginObj: TObject; const Ctx: IContext);
    property Target: Pointer read FTarget;
  end;

{ TCounterImpl }

constructor TCounterImpl.Create(AValue: Integer);
begin
  inherited Create;
  FValue := AValue;
end;

function TCounterImpl.Value: Integer;
begin
  Result := FValue;
end;

{ TRecordingPlugin }

constructor TRecordingPlugin.Create(const AName: string; ATrace: TList<string>);
begin
  inherited Create;
  FName := AName;
  FTrace := ATrace;
end;

function TRecordingPlugin.PluginName: string;
begin
  Result := FName;
end;

function TRecordingPlugin.Inject: TArray<TGUID>;
begin
  Result := nil;
end;

procedure TRecordingPlugin.Apply(const Ctx: IContext);
begin
  FTrace.Add(FName + '.apply');
  Ctx.Effects.AddCleanup(procedure begin FTrace.Add(FName + '.unload'); end);
end;

{ TStubActivator }

constructor TStubActivator.Create(ATrace: TList<string>);
begin
  inherited Create;
  FTrace := ATrace;
end;

procedure TStubActivator.Activate(APluginObj: TObject; const Ctx: IContext);
begin
  FTarget := APluginObj;
  FTrace.Add('activator.activate');
  Ctx.Effects.AddCleanup(procedure begin FTrace.Add('activator.cleanup'); end);
end;

{ TContextTests }

procedure TContextTests.Plugin_Effects_Are_Isolated_Per_Plugin;
var
  Ctx: IContext;
  LTrace: TList<string>;
begin
  LTrace := TList<string>.Create;
  try
    Ctx := TContext.Create('root');
    Ctx.Plugin(TRecordingPlugin.Create('a', LTrace));
    Ctx.Plugin(TRecordingPlugin.Create('b', LTrace));
    Ctx.Dispose;
    Assert.IsTrue(LTrace.Contains('a.apply'));
    Assert.IsTrue(LTrace.Contains('b.apply'));
    Assert.IsTrue(LTrace.Contains('a.unload'));
    Assert.IsTrue(LTrace.Contains('b.unload'));
  finally
    LTrace.Free;
  end;
end;

procedure TContextTests.Closure_Plugin_Mounts_And_Unloads;
var
  Ctx: IContext;
  LRan: Boolean;
begin
  LRan := False;
  Ctx := TContext.Create('root');
  Ctx.Plugin('closer',
    procedure(C: IContext)
    begin
      LRan := True;
      C.Effects.AddCleanup(procedure begin LRan := False; end);
    end);
  Assert.IsTrue(LRan);
  Ctx.Dispose;
  Assert.IsFalse(LRan);
end;

procedure TContextTests.Dispose_Tears_Down_Fibers_In_Reverse_Order;
var
  Ctx: IContext;
  LTrace: TList<string>;
begin
  LTrace := TList<string>.Create;
  try
    Ctx := TContext.Create('root');
    Ctx.Plugin(TRecordingPlugin.Create('a', LTrace));
    Ctx.Plugin(TRecordingPlugin.Create('b', LTrace));
    Ctx.Plugin(TRecordingPlugin.Create('c', LTrace));
    Ctx.Dispose;
    // fibers unload in reverse mount order: c, b, a (indices 3,4,5)
    Assert.AreEqual('c.unload', LTrace[3]);
    Assert.AreEqual('b.unload', LTrace[4]);
    Assert.AreEqual('a.unload', LTrace[5]);
  finally
    LTrace.Free;
  end;
end;

procedure TContextTests.Fork_Creates_Isolated_Scope_But_Sees_Parent_Services;
var
  Ctx, LFork: IContext;
begin
  Ctx := TContext.Create('root');
  Ctx.Services.Register(ICounter, TCounterImpl.Create(5));
  LFork := Ctx.Fork('child');
  Assert.AreEqual(5, (LFork.Services.Get(ICounter) as ICounter).Value);
  Ctx.Dispose;
end;

procedure TContextTests.Apply_Returned_Disposer_Runs_On_Dispose;
var
  Ctx: IContext;
  LRan: Boolean;
begin
  LRan := False;
  Ctx := TContext.Create('root');
  Ctx.Plugin('p',
    function(C: IContext): TDisposer
    begin
      Result := procedure begin LRan := True; end;
    end);
  Ctx.Dispose;
  Assert.IsTrue(LRan);
end;

procedure TContextTests.Failed_Plugin_Does_Not_Stop_Others;
var
  Ctx: IContext;
  LTrace: TList<string>;
begin
  LTrace := TList<string>.Create;
  try
    Ctx := TContext.Create('root');
    Ctx.Plugin('bad',
      procedure(C: IContext)
      begin
        LTrace.Add('bad.apply');
        raise Exception.Create('apply fails');
      end);
    Ctx.Plugin('good',
      procedure(C: IContext)
      begin
        LTrace.Add('good.apply');
      end);
    Ctx.Dispose;
    Assert.IsTrue(LTrace.Contains('bad.apply'));
    Assert.IsTrue(LTrace.Contains('good.apply'));
  finally
    LTrace.Free;
  end;
end;

procedure TContextTests.Reload_Re_Runs_And_Tears_Down_Effects_And_Listeners;
var
  Ctx: IContext;
  LApply, LTeardown, LHeard: Integer;
begin
  LApply := 0;
  LTeardown := 0;
  LHeard := 0;
  Ctx := TContext.Create('root');
  Ctx.Plugin('p',
    procedure(C: IContext)
    begin
      Inc(LApply);
      C.Effects.AddCleanup(procedure begin Inc(LTeardown); end);
      C.Events.On('ping', procedure(const A: array of const) begin Inc(LHeard); end);
    end);
  Ctx.Events.Emit('ping', []);
  Assert.AreEqual(1, LApply);
  Assert.AreEqual(1, LHeard);
  Assert.AreEqual(0, LTeardown);
  Ctx.Reload;
  Assert.AreEqual(2, LApply);      // Apply re-ran
  Assert.AreEqual(1, LTeardown);   // old effect cleaned up between runs
  Ctx.Events.Emit('ping', []);
  Assert.AreEqual(2, LHeard);      // old listener removed (not duplicated)
  Ctx.Dispose;
end;

procedure TContextTests.Reload_By_Name_Re_Runs_Only_That_Plugin;
var
  Ctx: IContext;
  LTargetApply, LOtherApply, LTargetHeard, LOtherHeard: Integer;
begin
  LTargetApply := 0;
  LOtherApply := 0;
  LTargetHeard := 0;
  LOtherHeard := 0;
  Ctx := TContext.Create('root');
  Ctx.Plugin('target',
    procedure(C: IContext)
    begin
      Inc(LTargetApply);
      C.Events.On('ping', procedure(const A: array of const) begin Inc(LTargetHeard); end);
    end);
  Ctx.Plugin('other',
    procedure(C: IContext)
    begin
      Inc(LOtherApply);
      C.Events.On('ping', procedure(const A: array of const) begin Inc(LOtherHeard); end);
    end);
  Ctx.Events.Emit('ping', []);
  Assert.AreEqual(1, LTargetApply);
  Assert.AreEqual(1, LOtherApply);
  Assert.AreEqual(1, LTargetHeard);
  Assert.AreEqual(1, LOtherHeard);

  Assert.IsTrue(Ctx.Reload('target'));
  Assert.AreEqual(2, LTargetApply);   // only target re-applied
  Assert.AreEqual(1, LOtherApply);    // other untouched
  Ctx.Events.Emit('ping', []);
  Assert.AreEqual(2, LTargetHeard);   // target listener reset, not duplicated
  Assert.AreEqual(2, LOtherHeard);    // other listener still attached
  Ctx.Dispose;
end;

procedure TContextTests.Reload_By_Name_Unknown_Returns_False;
var
  Ctx: IContext;
begin
  Ctx := TContext.Create('root');
  Assert.IsFalse(Ctx.Reload('no-such-plugin'));
  Ctx.Dispose;
end;

procedure TContextTests.Reload_All_Succeeds_When_Failed_Plugin_Present;
var
  Ctx: IContext;
  LShouldFail: Boolean;
  LGoodRuns, LGoodDisposed: Integer;
begin
  LShouldFail := True;
  LGoodRuns := 0;
  LGoodDisposed := 0;
  Ctx := TContext.Create('root');
  Ctx.Plugin('bad',
    procedure(C: IContext)
    begin
      if LShouldFail then
        raise Exception.Create('boom');
    end);
  Ctx.Plugin('good',
    procedure(C: IContext)
    begin
      Inc(LGoodRuns);
      C.Effects.AddCleanup(procedure begin Inc(LGoodDisposed); end);
    end);
  Assert.AreEqual(fsFailed, Ctx.PluginState('bad'));
  Assert.AreEqual(fsActive, Ctx.PluginState('good'));

  LShouldFail := False;
  Ctx.Reload;
  Assert.AreEqual(fsActive, Ctx.PluginState('bad'));
  Assert.AreEqual(fsActive, Ctx.PluginState('good'));
  Assert.AreEqual(2, LGoodRuns);
  Assert.AreEqual(1, LGoodDisposed);
  Ctx.Dispose;
end;

procedure TContextTests.Reload_All_Rewires_Services_Owner_Scope;
var
  Ctx: IContext;
begin
  Ctx := TContext.Create('root');
  Ctx.Plugin('p', procedure(C: IContext) begin end);
  Ctx.Reload;
  { Context-level service registered after Reload must attach to the new
    FContextEffects scope and unregister on the subsequent Reload. }
  Ctx.Services.Register(ICounter, TCounterImpl.Create(9));
  Assert.IsTrue(Ctx.Services.Has(ICounter));
  Ctx.Reload;
  Assert.IsFalse(Ctx.Services.Has(ICounter));
  Ctx.Dispose;
end;

procedure TContextTests.Apply_Unloading_Earlier_Plugin_Keeps_Current_State_Active;
var
  Ctx: IContext;
begin
  Ctx := TContext.Create('root');
  Ctx.Plugin('a', procedure(C: IContext) begin end);
  Ctx.Plugin('b',
    procedure(C: IContext)
    begin
      Assert.IsTrue(C.Unload('a'));
    end);
  Assert.AreEqual(fsDisposed, Ctx.PluginState('a'));
  Assert.AreEqual(fsActive, Ctx.PluginState('b'));
  Ctx.Dispose;
end;

procedure TContextTests.Reload_By_Name_Preserves_Plugin_Teardown_Order;
var
  Ctx: IContext;
  LTrace: TList<string>;
begin
  LTrace := TList<string>.Create;
  try
    Ctx := TContext.Create('root');
    Ctx.Plugin(TRecordingPlugin.Create('a', LTrace));
    Ctx.Plugin(TRecordingPlugin.Create('b', LTrace));
    Assert.IsTrue(Ctx.Reload('a'));
    LTrace.Clear;
    Ctx.Dispose;
    Assert.AreEqual<Integer>(2, Integer(LTrace.Count));
    Assert.AreEqual('b.unload', LTrace[0]);
    Assert.AreEqual('a.unload', LTrace[1]);
  finally
    LTrace.Free;
  end;
end;

procedure TContextTests.Cross_Thread_Lifecycle_Call_Raises;
var
  Ctx: IContext;
  LRaised: Boolean;
  LThread: TThread;
begin
  LRaised := False;
  Ctx := TContext.Create('root');
  try
    LThread := TThread.CreateAnonymousThread(
      procedure
      begin
        try
          Ctx.Plugin('offthread', procedure(C: IContext) begin end);
        except
          on E: EOasisError do
            LRaised := True;
        end;
      end);
    LThread.FreeOnTerminate := False;
    try
      LThread.Start;
    except
      LThread.Free;
      LThread := nil;
      raise;
    end;
    JoinAndFreeThread(LThread, 'Cross_Thread_Lifecycle_Call_Raises');
    Assert.IsTrue(LRaised);
  finally
    Ctx.Dispose;
  end;
end;

type
  PThreadID = ^TThreadID;

  IExtraSvc = interface
    ['{22222222-0000-0000-0000-000000000099}']
    function Ping: Integer;
  end;

  TExtraSvcImpl = class(TInterfacedObject, IExtraSvc)
  public
    function Ping: Integer;
  end;

function TExtraSvcImpl.Ping: Integer;
begin
  Result := 42;
end;

procedure AttachTidCleanup(const Ctx: IContext; ACount: PInteger; ATid: PThreadID);
begin
  Ctx.Effects.AddCleanup(
    procedure
    begin
      Inc(ACount^);
      ATid^ := TThread.CurrentThread.ThreadID;
    end);
end;

procedure AttachPluginTidCleanup(const Ctx: IContext; ACount: PInteger; ATid: PThreadID);
begin
  Ctx.Plugin('p',
    procedure(C: IContext)
    begin
      C.Effects.AddCleanup(
        procedure
        begin
          Inc(ACount^);
          ATid^ := TThread.CurrentThread.ThreadID;
        end);
    end);
end;

procedure TContextTests.Cross_Thread_Final_Release_Of_Undisposed_Context_No_Raise_Or_Leak;
var
  LCtx: IContext;
  LRootCount, LPluginCount: Integer;
  LRootTid, LPluginTid, LWorkerTid, LMainTid: TThreadID;
  LWorkerErr: string;
  LThread: TThread;
begin
  LRootCount := 0;
  LPluginCount := 0;
  LRootTid := 0;
  LPluginTid := 0;
  LWorkerTid := 0;
  LMainTid := TThread.CurrentThread.ThreadID;
  LWorkerErr := '';

  LCtx := TContext.Create('root');
  AttachTidCleanup(LCtx, @LRootCount, @LRootTid);
  AttachPluginTidCleanup(LCtx, @LPluginCount, @LPluginTid);

  LThread := TThread.CreateAnonymousThread(
    procedure
    begin
      LWorkerTid := TThread.CurrentThread.ThreadID;
      try
        LCtx := nil;
      except
        on E: Exception do
          LWorkerErr := E.ClassName + ': ' + E.Message;
      end;
    end);
  LThread.FreeOnTerminate := False;
  try
    LThread.Start;
  except
    LThread.Free;
    LThread := nil;
    raise;
  end;
  JoinAndFreeThread(LThread,
    'Cross_Thread_Final_Release_Of_Undisposed_Context_No_Raise_Or_Leak');

  Assert.AreEqual('', LWorkerErr);
  Assert.AreEqual(1, LRootCount);
  Assert.AreEqual(1, LPluginCount);
  Assert.IsTrue((LWorkerTid <> 0) and (LWorkerTid <> LMainTid));
  Assert.AreEqual(LWorkerTid, LRootTid);
  Assert.AreEqual(LWorkerTid, LPluginTid);
end;

procedure TContextTests.Reload_By_Name_Preserves_Order_When_Earlier_Plugin_Unloaded_During_Dispose;
var
  Ctx: IContext;
  LTrace: TList<string>;
  LCascaded: Boolean;
begin
  LTrace := TList<string>.Create;
  try
    LCascaded := False;
    Ctx := TContext.Create('root');
    Ctx.Plugin(TRecordingPlugin.Create('a', LTrace));
    Ctx.Plugin('b',
      procedure(C: IContext)
      begin
        LTrace.Add('b.apply');
        C.Effects.AddCleanup(
          procedure
          begin
            LTrace.Add('b.unload');
            if not LCascaded then
            begin
              LCascaded := True;
              C.Unload('a');
            end;
          end);
      end);
    Ctx.Plugin(TRecordingPlugin.Create('c', LTrace));

    Assert.IsTrue(Ctx.Reload('b'));
    Assert.AreEqual(fsDisposed, Ctx.PluginState('a'));
    Assert.AreEqual(fsActive, Ctx.PluginState('b'));
    Assert.AreEqual(fsActive, Ctx.PluginState('c'));

    LTrace.Clear;
    Ctx.Dispose;
    Assert.AreEqual<Integer>(2, Integer(LTrace.Count));
    Assert.AreEqual('c.unload', LTrace[0]);
    Assert.AreEqual('b.unload', LTrace[1]);
  finally
    LTrace.Free;
  end;
end;

procedure TContextTests.Off_Thread_Service_And_Event_Registrations_During_Apply_Do_Not_Attach_To_Plugin_Fiber;
var
  Ctx: IContext;
  LFgCount, LBgCount: Integer;
begin
  LFgCount := 0;
  LBgCount := 0;
  Ctx := TContext.Create('root');
  try
    Ctx.Plugin('p',
      procedure(C: IContext)
      var
        LThread: TThread;
      begin
        C.Services.Register(ICounter, TCounterImpl.Create(1));
        C.Events.On('fg', procedure(const A: array of const) begin Inc(LFgCount); end);
        LThread := TThread.CreateAnonymousThread(
          procedure
          begin
            C.Services.Register(IExtraSvc, TExtraSvcImpl.Create);
            C.Events.On('bg', procedure(const A: array of const) begin Inc(LBgCount); end);
          end);
        LThread.FreeOnTerminate := False;
        try
          LThread.Start;
        except
          LThread.Free;
          LThread := nil;
          raise;
        end;
        JoinAndFreeThread(LThread,
          'Off_Thread_Service_And_Event_Registrations_During_Apply_Do_Not_Attach_To_Plugin_Fiber');
      end);

    Assert.IsTrue(Ctx.Services.Has(ICounter));
    Assert.IsTrue(Ctx.Services.Has(IExtraSvc));
    Assert.IsTrue(Ctx.Unload('p'));

    { Foreground fiber-owned registrations vanished on Unload('p') }
    Assert.IsFalse(Ctx.Services.Has(ICounter));
    Ctx.Events.Emit('fg', []);
    Assert.AreEqual(0, LFgCount);

    { Background registrations stayed attached to context scope, not 'p' fiber }
    Assert.IsTrue(Ctx.Services.Has(IExtraSvc));
    Ctx.Events.Emit('bg', []);
    Assert.AreEqual(1, LBgCount);

    { Still cleaned up when context itself disposes }
    Ctx.Dispose;
    Assert.IsFalse(Ctx.Services.Has(IExtraSvc));
    Ctx.Events.Emit('bg', []);
    Assert.AreEqual(1, LBgCount);
  finally
    Ctx.Dispose;
  end;
end;

{ TCountingContext }

constructor TCountingContext.Create(const AName: string; AParent: IContext);
begin
  inherited Create(AName, AParent);
  Inc(AliveCount);
end;

destructor TCountingContext.Destroy;
begin
  Dec(AliveCount);
  inherited Destroy;
end;

procedure TContextTests.Custom_PluginActivator_Intercepts_Class_Plugin_Activation;
var
  LPrev: IPluginActivator;
  LTrace: TList<string>;
  LStub: TStubActivator;
  LAct: IPluginActivator;
  Ctx: IContext;
  LPluginObj: TRecordingPlugin;
  LPluginPtr: Pointer;
begin
  LTrace := TList<string>.Create;
  try
    LPrev := TContext.PluginActivator;
    try
      LStub := TStubActivator.Create(LTrace);
      LAct := LStub;
      TContext.SetPluginActivator(LAct);

      Ctx := TContext.Create('root');
      LPluginObj := TRecordingPlugin.Create('p', LTrace);
      LPluginPtr := LPluginObj;
      Ctx.Plugin(LPluginObj);

      Assert.AreEqual(LPluginPtr, LStub.Target);
      Assert.AreEqual<Integer>(2, Integer(LTrace.Count));
      Assert.AreEqual('activator.activate', LTrace[0]);
      Assert.AreEqual('p.apply', LTrace[1]);

      Assert.IsTrue(Ctx.Unload('p'));
      Assert.AreEqual<Integer>(4, Integer(LTrace.Count));
      Assert.AreEqual('p.unload', LTrace[2]);
      Assert.AreEqual('activator.cleanup', LTrace[3]);

      TContext.SetPluginActivator(nil);
      LTrace.Clear;
      Ctx.Plugin(TRecordingPlugin.Create('q', LTrace));
      Assert.AreEqual(fsActive, Ctx.PluginState('q'));
      Assert.AreEqual<Integer>(1, Integer(LTrace.Count));
      Assert.AreEqual('q.apply', LTrace[0]);

      Ctx.Dispose;
      Assert.AreEqual<Integer>(2, Integer(LTrace.Count));
      Assert.AreEqual('q.unload', LTrace[1]);
    finally
      TContext.SetPluginActivator(LPrev);
    end;
  finally
    LTrace.Free;
  end;
end;

procedure TContextTests.Fork_Dispose_Detaches_Child_From_LongLived_Parent;

  procedure RunNormalDetach;
  var
    LParent, LChild: IContext;
    I: Integer;
  begin
    LParent := TCountingContext.Create('parent');
    for I := 1 to 50 do
    begin
      LChild := LParent.Fork('c');
      LChild.Dispose;
      LChild := nil;
    end;
    { Release without calling LParent.Dispose - only works if disposed children detached }
    LParent := nil;
  end;

  procedure RunExceptionPathDetach;
  var
    LParent, LChild: IContext;
    LRaised: Boolean;
  begin
    LRaised := False;
    LParent := TCountingContext.Create('parent-exc');
    LChild := LParent.Fork('c-exc');
    LChild.Effects.AddCleanup(
      procedure
      begin
        raise Exception.Create('cleanup-boom');
      end);
    try
      LChild.Dispose;
    except
      on EOasisDisposeError do
        LRaised := True;
    end;
    Assert.IsTrue(LRaised, 'expected EOasisDisposeError from throwing child cleanup');
    LChild := nil;
    LParent := nil;
  end;

begin
  TCountingContext.AliveCount := 0;
  RunNormalDetach;
  Assert.AreEqual<Integer>(0, TCountingContext.AliveCount,
    'disposed fork children must detach from parent on normal Dispose');

  RunExceptionPathDetach;
  Assert.AreEqual<Integer>(0, TCountingContext.AliveCount,
    'disposed fork child must detach from parent even when cleanup raises');
end;

procedure TContextTests.Reload_All_SelfRemounting_Cleanup_Terminates_With_Single_Entry;
var
  Ctx: IContext;
  LMountCount: Integer;
  LAllowRemount: Boolean;
  LApply: TProc<IContext>;
begin
  LMountCount := 0;
  LAllowRemount := True;
  Ctx := TContext.Create('root');
  LApply :=
    procedure(C: IContext)
    begin
      Inc(LMountCount);
      C.Effects.AddCleanup(
        procedure
        begin
          if LAllowRemount and (LMountCount < 50) then
            C.Plugin('self', LApply);
        end);
    end;
  try
    Ctx.Plugin('self', LApply);
    Assert.AreEqual<Integer>(1, LMountCount);
    Ctx.Reload;
    Assert.IsTrue(LMountCount <= 3,
      'bounded teardown draining must prevent remount storm; MountCount=' + IntToStr(LMountCount));
    Assert.AreEqual(fsActive, Ctx.PluginState('self'));
    LAllowRemount := False;
    Assert.IsTrue(Ctx.Unload('self'));
    Assert.AreEqual(fsDisposed, Ctx.PluginState('self'));
  finally
    LAllowRemount := False;
    if Ctx <> nil then
      Ctx.Dispose;
    LApply := nil;
  end;
end;

procedure TContextTests.Reload_All_Disposes_Plugin_Mounted_During_Teardown;
var
  Ctx: IContext;
  LBFiber: IEffectScope;
  LBDisposed, LTriggered: Boolean;
begin
  LBFiber := nil;
  LBDisposed := False;
  LTriggered := False;
  Ctx := TContext.Create('root');
  try
    Ctx.Plugin('a',
      procedure(C: IContext)
      begin
        C.Effects.AddCleanup(
          procedure
          begin
            if not LTriggered then
            begin
              LTriggered := True;
              C.Plugin('b',
                procedure(C2: IContext)
                begin
                  LBFiber := C2.Effects;
                  C2.Effects.AddCleanup(
                    procedure
                    begin
                      LBDisposed := True;
                    end);
                end);
            end;
          end);
      end);
    Ctx.Reload;
    Assert.IsTrue(LBDisposed, 'plugin mounted during Reload teardown must be disposed');
    Assert.IsNotNull(LBFiber);
    Assert.IsFalse(LBFiber.IsActive, 'plugin B fiber must be inactive after Reload');
  finally
    LBFiber := nil;
    Ctx.Dispose;
  end;
end;

procedure TContextTests.Duplicate_Name_Reload_And_Unload_Target_Last_Matching_Entry;
var
  Ctx: IContext;
  LFirstRuns, LFirstUnloads, LSecondRuns, LSecondUnloads: Integer;
begin
  LFirstRuns := 0;
  LFirstUnloads := 0;
  LSecondRuns := 0;
  LSecondUnloads := 0;
  Ctx := TContext.Create('root');
  try
    Ctx.Plugin('dup',
      procedure(C: IContext)
      begin
        Inc(LFirstRuns);
        C.Effects.AddCleanup(procedure begin Inc(LFirstUnloads); end);
      end);
    Ctx.Plugin('dup',
      procedure(C: IContext)
      begin
        Inc(LSecondRuns);
        C.Effects.AddCleanup(procedure begin Inc(LSecondUnloads); end);
      end);
    Assert.IsTrue(Ctx.Reload('dup'));
    Assert.AreEqual<Integer>(1, LFirstRuns);
    Assert.AreEqual<Integer>(0, LFirstUnloads);
    Assert.AreEqual<Integer>(2, LSecondRuns);
    Assert.AreEqual<Integer>(1, LSecondUnloads);

    Assert.IsTrue(Ctx.Unload('dup'));
    Assert.AreEqual<Integer>(0, LFirstUnloads);
    Assert.AreEqual<Integer>(2, LSecondUnloads);
    Assert.AreEqual(fsActive, Ctx.PluginState('dup'));

    Assert.IsTrue(Ctx.Unload('dup'));
    Assert.AreEqual<Integer>(1, LFirstUnloads);
    Assert.AreEqual(fsDisposed, Ctx.PluginState('dup'));
  finally
    Ctx.Dispose;
  end;
end;

procedure TContextTests.EventBusFactory_Getter_Returns_Current_Factory;
var
  LPrev, LGot: TEventBusFactory;
  LCalls: Integer;
  LScope: IEffectScope;
  LBus: IEventBus;
  Ctx: IContext;
begin
  LPrev := TContext.EventBusFactory();
  LCalls := 0;
  try
    TContext.SetEventBusFactory(nil);
    LGot := TContext.EventBusFactory();
    Assert.IsFalse(Assigned(LGot));

    TContext.SetEventBusFactory(
      function(AOwner: IEffectScope; AParent: IEventBus): IEventBus
      begin
        Inc(LCalls);
        Result := TEventBus.Create(AOwner, AParent);
      end);
    LGot := TContext.EventBusFactory();
    Assert.IsTrue(Assigned(LGot));

    LScope := TEffectScope.Create;
    try
      LBus := LGot(LScope, nil);
      Assert.IsNotNull(LBus);
      Assert.AreEqual<Integer>(1, LCalls);
      LBus := nil;
    finally
      LScope.Dispose;
    end;

    Ctx := TContext.Create('factory-test');
    try
      Assert.AreEqual<Integer>(2, LCalls);
    finally
      Ctx.Dispose;
    end;
  finally
    TContext.SetEventBusFactory(LPrev);
  end;
  LGot := TContext.EventBusFactory();
  Assert.AreEqual(Assigned(LPrev), Assigned(LGot));
end;

procedure TContextTests.Reload_Disposed_During_Teardown_Or_Remount_Exits_Cleanly;
var
  Ctx: IContext;
  LBeforeScope: IEffectScope;
  LApplyCount, LACount, LBCount: Integer;
begin
  { Subcase A: Dispose triggered from plugin cleanup (Reload step 1) }
  LApplyCount := 0;
  Ctx := TContext.Create('reload-dispose-step1');
  LBeforeScope := Ctx.Effects;
  Ctx.Plugin('a',
    procedure(C: IContext)
    begin
      Inc(LApplyCount);
      C.Effects.AddCleanup(procedure begin C.Dispose; end);
    end);
  Ctx.Reload;
  Assert.IsFalse(Ctx.IsActive, 'context must stay disposed after step-1 Dispose');
  Assert.AreEqual<Integer>(1, LApplyCount, 'plugin must not remount after step-1 Dispose');
  Assert.IsTrue(LBeforeScope = Ctx.Effects, 'step-3 must not replace disposed FContextEffects');
  Assert.IsFalse(Ctx.Effects.IsActive, 'context scope must remain inactive');
  LBeforeScope := nil;
  Ctx := nil;

  { Subcase B: Dispose triggered from context-level cleanup (Reload step 2) }
  LApplyCount := 0;
  Ctx := TContext.Create('reload-dispose-step2');
  LBeforeScope := Ctx.Effects;
  Ctx.Plugin('a',
    procedure(C: IContext)
    begin
      Inc(LApplyCount);
    end);
  Ctx.Effects.AddCleanup(procedure begin Ctx.Dispose; end);
  Ctx.Reload;
  Assert.IsFalse(Ctx.IsActive, 'context must stay disposed after step-2 Dispose');
  Assert.AreEqual<Integer>(1, LApplyCount, 'plugin must not remount after step-2 Dispose');
  Assert.IsTrue(LBeforeScope = Ctx.Effects, 'step-3 must not replace disposed FContextEffects');
  Assert.IsFalse(Ctx.Effects.IsActive, 'context scope must remain inactive');
  LBeforeScope := nil;
  Ctx := nil;

  { Subcase C: Dispose triggered from first plugin Apply during step-4 loop }
  LACount := 0;
  LBCount := 0;
  Ctx := TContext.Create('reload-dispose-step4');
  Ctx.Plugin('a',
    procedure(C: IContext)
    begin
      Inc(LACount);
      if LACount = 2 then
        C.Dispose;
    end);
  Ctx.Plugin('b',
    procedure(C: IContext)
    begin
      Inc(LBCount);
    end);
  Ctx.Reload;
  Assert.IsFalse(Ctx.IsActive, 'context must stay disposed after step-4 Dispose');
  Assert.AreEqual<Integer>(2, LACount, 'first plugin ran on reload before disposing context');
  Assert.AreEqual<Integer>(1, LBCount, 'second plugin must not mount after step-4 Dispose');
  Ctx := nil;
end;

initialization
  TDUnitX.RegisterTestFixture(TContextTests);

end.
