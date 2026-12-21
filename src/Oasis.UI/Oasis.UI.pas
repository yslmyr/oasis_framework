unit Oasis.UI;

(* Oasis framework - UI thread marshaling bridge.

  Background threads (TTask workers, raw threads, OTL workers) must not touch
  UI state directly. IUIInvoker marshals a closure to the MAIN thread:

    - Queue(AProc): asynchronous - returns immediately; AProc runs on the main
      thread the next time it pumps (Application.Idle in VCL/FMX, or an explicit
      CheckSynchronize in console/services). Calling Queue from the main thread
      executes AProc synchronously inline.
    - Sync(AProc): blocking - waits until AProc has run on the main thread.

  Implementation is plain RTL (System.Classes.TThread.Queue/Synchronize with a
  nil thread), so the same unit serves VCL and FMX apps without depending on
  either UI framework.

  LIFECYCLE & CONCURRENCY CONTRACTS:
    - Queued closures are NOT automatically cancelled on BPL unload or form
      destruction: TThread.Queue(nil, ...) holds no thread handle for selective
      removal. Callers MUST stop worker producers and drain pending closures
      (e.g. CheckSynchronize(0) after workers join, or guard captured targets)
      BEFORE unloading a BPL or freeing UI controls captured by AProc.
    - DEADLOCK RED-LINE: Never call IUIInvoker.Sync from a worker thread while
      the main thread is blocked in TAsyncEventBus.Parallel / SerialAsync (or
      waiting on that worker without pumping CheckSynchronize) - instant deadlock.
    - Console and service hosts must call CheckSynchronize periodically so
      queued/synchronized closures can run.
    - Both Queue and Sync raise EOasisError when AProc is nil.

  TUIInvokerPlugin registers the IUIInvoker service; consumers Inject it like
  any service. *)

interface

uses
  System.SysUtils,
  Oasis.Context, Oasis.Plugin;

type
  /// <summary>Marshals closures from background threads onto the main/UI thread.</summary>
  IUIInvoker = interface
    ['{99999999-0000-0000-0000-000000000009}']
    /// <summary>
    /// Run AProc on the main thread asynchronously (returns immediately from
    /// worker threads; executes synchronously inline on the main thread).
    /// Raises EOasisError if AProc is nil. Pending closures do not auto-cancel.
    /// </summary>
    procedure Queue(AProc: TProc);
    /// <summary>
    /// Run AProc on the main thread and block until it completes.
    /// Raises EOasisError if AProc is nil. Never call while the main thread
    /// blocks in TAsyncEventBus.Parallel / SerialAsync (deadlock).
    /// </summary>
    procedure Sync(AProc: TProc);
  end;

  /// <summary>Plugin that registers the default RTL-based IUIInvoker service.</summary>
  TUIInvokerPlugin = class(TOasisPlugin)
  public
    /// <summary>Creates the 'ui-invoker' plugin.</summary>
    constructor Create;
    /// <summary>Registers TUIInvokerImpl as IUIInvoker on Ctx.Services.</summary>
    procedure Apply(const Ctx: IContext); override;
  end;

implementation

uses
  System.Classes, Oasis.Errors;
type
  TUIInvokerImpl = class(TInterfacedObject, IUIInvoker)
  public
    procedure Queue(AProc: TProc);
    procedure Sync(AProc: TProc);
  end;

{ TUIInvokerImpl }

procedure TUIInvokerImpl.Queue(AProc: TProc);
begin
  if not Assigned(AProc) then
    raise EOasisError.Create('UI marshal proc cannot be nil');
  TThread.Queue(nil,
    procedure
    begin
      AProc;
    end);
end;

procedure TUIInvokerImpl.Sync(AProc: TProc);
begin
  if not Assigned(AProc) then
    raise EOasisError.Create('UI marshal proc cannot be nil');
  TThread.Synchronize(nil,
    procedure
    begin
      AProc;
    end);
end;

{ TUIInvokerPlugin }

constructor TUIInvokerPlugin.Create;
begin
  inherited Create('ui-invoker');
end;

procedure TUIInvokerPlugin.Apply(const Ctx: IContext);
begin
  Ctx.Services.Register(IUIInvoker, TUIInvokerImpl.Create);
end;

end.
