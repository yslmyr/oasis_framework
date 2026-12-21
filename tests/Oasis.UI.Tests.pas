unit Oasis.UI.Tests;

interface

uses
  DUnitX.TestFramework, System.SysUtils, System.Classes,
  Oasis.Errors, Oasis.Context, Oasis.Plugin, Oasis.UI;

type
  [TestFixture]
  TUITests = class
  public
    [Test]
    procedure Queue_Marshals_To_Main_Thread;

    [Test]
    procedure Sync_Marshals_To_Main_Thread;

    [Test]
    procedure Queue_And_Sync_Nil_Raises_EOasisError;
  end;

implementation

uses
  System.Diagnostics;

const
  CThreadWaitTimeoutMs = 5000;

{ Console-host contract: the "main" thread (this one) must pump CheckSynchronize
  so queued/synchronized closures can run here. }

procedure TUITests.Queue_Marshals_To_Main_Thread;
var
  Ctx: IContext;
  LInvoker: IUIInvoker;
  LDone: Boolean;
  LSeen: TThreadID;
  LThread: TThread;
  LWatch: TStopwatch;
  LFinished: Boolean;
begin
  Ctx := TContext.Create('root');
  try
    Ctx.Plugin(TUIInvokerPlugin.Create);
    LInvoker := Ctx.Services.Get(IUIInvoker) as IUIInvoker;
    LDone := False;
    LSeen := 0;

    LThread := TThread.CreateAnonymousThread(
      procedure
      begin
        LInvoker.Queue(
          procedure
          begin
            LSeen := TThread.CurrentThread.ThreadID;
            LDone := True;
          end);
      end);
    LThread.FreeOnTerminate := False;
    try
      LThread.Start;
    except
      LThread.Free;
      raise;
    end;
    LWatch := TStopwatch.StartNew;
    while (not (LDone and LThread.Finished)) and
      (LWatch.ElapsedMilliseconds < CThreadWaitTimeoutMs) do
    begin
      CheckSynchronize;
      Sleep(5);
    end;
    LFinished := LThread.Finished;
    if LFinished then
    begin
      LThread.WaitFor;
      LThread.Free;
    end
    else
    begin
      { Skip WaitFor/Free on timeout so a hung thread cannot deadlock the runner. }
      Assert.Fail('Queue_Marshals_To_Main_Thread timed out after 5000ms');
    end;

    Assert.IsTrue(LDone, 'queued closure never ran (pump timeout)');
    Assert.AreEqual(MainThreadID, LSeen, 'closure ran on the wrong thread');
  finally
    Ctx.Dispose;
  end;
end;

procedure TUITests.Sync_Marshals_To_Main_Thread;
var
  Ctx: IContext;
  LInvoker: IUIInvoker;
  LDone: Boolean;
  LSeen: TThreadID;
  LThread: TThread;
  LWatch: TStopwatch;
  LFinished: Boolean;
begin
  Ctx := TContext.Create('root');
  try
    Ctx.Plugin(TUIInvokerPlugin.Create);
    LInvoker := Ctx.Services.Get(IUIInvoker) as IUIInvoker;
    LDone := False;
    LSeen := 0;

    LThread := TThread.CreateAnonymousThread(
      procedure
      begin
        LInvoker.Sync(
          procedure
          begin
            LSeen := TThread.CurrentThread.ThreadID;
            LDone := True;
          end);
      end);
    LThread.FreeOnTerminate := False;
    try
      LThread.Start;
    except
      LThread.Free;
      raise;
    end;
    { Pump while the worker is inside Sync - otherwise it would deadlock:
      Sync waits for the main thread to process the closure. }
    LWatch := TStopwatch.StartNew;
    while (not (LDone and LThread.Finished)) and
      (LWatch.ElapsedMilliseconds < CThreadWaitTimeoutMs) do
    begin
      CheckSynchronize;
      Sleep(5);
    end;
    LFinished := LThread.Finished;
    if LFinished then
    begin
      LThread.WaitFor;
      LThread.Free;
    end
    else
    begin
      { Skip WaitFor/Free on timeout so a hung thread cannot deadlock the runner. }
      Assert.Fail('Sync_Marshals_To_Main_Thread timed out after 5000ms');
    end;

    Assert.IsTrue(LDone, 'Sync returned before the closure ran');
    Assert.AreEqual(MainThreadID, LSeen, 'closure ran on the wrong thread');
  finally
    Ctx.Dispose;
  end;
end;

procedure TUITests.Queue_And_Sync_Nil_Raises_EOasisError;
var
  Ctx: IContext;
  LInvoker: IUIInvoker;
begin
  Ctx := TContext.Create('root');
  try
    Ctx.Plugin(TUIInvokerPlugin.Create);
    LInvoker := Ctx.Services.Get(IUIInvoker) as IUIInvoker;
    Assert.WillRaise(
      procedure begin LInvoker.Queue(nil); end,
      EOasisError);
    Assert.WillRaise(
      procedure begin LInvoker.Sync(nil); end,
      EOasisError);
  finally
    Ctx.Dispose;
  end;
end;

initialization
  TDUnitX.RegisterTestFixture(TUITests);

end.
