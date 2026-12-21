unit Oasis.Spin;

(* Oasis framework - lightweight spin locks for very short critical sections
  (independent Oasis MIT implementation; NOT derived from third-party code).

  - TOasisSpinLock: exclusive, NON-reentrant, one Integer of state (4 bytes).
  - TOasisRWSpinLock: writer-preferring, multiple concurrent readers / single
    writer, NON-reentrant and non-upgradable, one Integer of state (4 bytes).
    Bit 0 = writer gate (claimed by a waiting or active writer to block new
    readers); bits 1.. = active reader count * 2.

  Fast paths are inline and use TInterlocked; contended slow paths are
  non-inline TTAS loops with progressive backoff (SwitchToThread on Windows /
  TThread.Yield elsewhere -> Sleep(0) -> Sleep(1)). They are meant for critical
  sections lasting a few CPU cycles - exactly the profile of the
  event/service/effect hot paths. For long sections keep TCriticalSection.

  WARNING:
  - Calling Enter or EnterWrite twice on the same thread deadlocks.
  - NEVER call EnterRead twice (nested) on the same thread: a waiting writer
    holding bit 0 blocks the second EnterRead and deadlocks against the outer
    reader. *)

interface

uses
  System.SyncObjs;

type
  /// <summary>Exclusive, non-reentrant 4-byte spin lock for very short critical sections.</summary>
  TOasisSpinLock = record
  strict private
    FLocked: Integer;
    procedure EnterSpin;
  public
    /// <summary>Acquires the spin lock; re-entering on the same thread deadlocks.</summary>
    procedure Enter; inline;
    /// <summary>Releases the spin lock.</summary>
    procedure Leave; inline;
  end;

  /// <summary>Writer-preferring, non-reentrant, non-upgradable 4-byte read-write spin lock.</summary>
  /// <remarks>Do not call EnterRead recursively on the same thread; a waiting writer holding bit 0 will deadlock against the outer reader.</remarks>
  TOasisRWSpinLock = record
  strict private
    FState: Integer;   { bit 0 = writer gate; bits 1.. = reader count * 2 }
    procedure EnterReadSpin;
    procedure EnterWriteSpin;
  public
    /// <summary>Acquires a shared read lock; never nest on the same thread.</summary>
    procedure EnterRead; inline;
    /// <summary>Releases a shared read lock.</summary>
    procedure LeaveRead; inline;
    /// <summary>Acquires an exclusive write lock, blocking new readers via the writer gate.</summary>
    procedure EnterWrite; inline;
    /// <summary>Releases the exclusive write lock.</summary>
    procedure LeaveWrite; inline;
  end;

{$IFDEF MSWINDOWS}
function OasisWinGetCurrentThreadId: Cardinal; stdcall;
  external 'kernel32.dll' name 'GetCurrentThreadId';
/// <summary>Returns the calling OS thread identifier.</summary>
function OasisCurrentThreadID: TThreadID; inline;
{$ELSE}
/// <summary>Returns the calling OS thread identifier.</summary>
function OasisCurrentThreadID: TThreadID;
{$ENDIF}

implementation

uses
  {$IFDEF MSWINDOWS}
  Winapi.Windows;
  {$ELSE}
  System.SysUtils, System.Classes, Posix.Pthread;
  {$ENDIF}

procedure SpinBackoff(var ASpins: Integer);
begin
  Inc(ASpins);
  if ASpins <= 32 then
  begin
    {$IFDEF MSWINDOWS}
    SwitchToThread;
    {$ELSE}
    TThread.Yield;
    {$ENDIF}
  end
  else if ASpins <= 256 then
    Sleep(0)
  else
    Sleep(1);
end;

{ TOasisSpinLock }

procedure TOasisSpinLock.EnterSpin;
var
  LSpins: Integer;
begin
  LSpins := 0;
  repeat
    if (FLocked = 0) and (TInterlocked.CompareExchange(FLocked, 1, 0) = 0) then
      Exit;
    SpinBackoff(LSpins);
  until False;
end;

procedure TOasisSpinLock.Enter;
begin
  if AtomicCmpExchange(FLocked, 1, 0) <> 0 then
    EnterSpin;
end;

procedure TOasisSpinLock.Leave;
begin
  AtomicExchange(FLocked, 0);
end;

{ TOasisRWSpinLock }

procedure TOasisRWSpinLock.EnterReadSpin;
var
  LState: Integer;
  LSpins: Integer;
begin
  LSpins := 0;
  repeat
    LState := FState;
    if (LState and 1) = 0 then
    begin
      if TInterlocked.CompareExchange(FState, LState + 2, LState) = LState then
        Exit;
    end;
    SpinBackoff(LSpins);
  until False;
end;

procedure TOasisRWSpinLock.EnterRead;
begin
  if AtomicCmpExchange(FState, 2, 0) <> 0 then
    EnterReadSpin;
end;

procedure TOasisRWSpinLock.LeaveRead;
begin
  AtomicIncrement(FState, -2);
end;

procedure TOasisRWSpinLock.EnterWriteSpin;
var
  LState: Integer;
  LSpins: Integer;
begin
  LSpins := 0;
  { Phase 1: acquire writer gate (bit 0) to block all new readers. }
  repeat
    LState := FState;
    if (LState and 1) = 0 then
    begin
      if TInterlocked.CompareExchange(FState, LState or 1, LState) = LState then
      begin
        if LState = 0 then
          Exit;
        Break;
      end;
    end;
    SpinBackoff(LSpins);
  until False;

  { Phase 2: hold writer gate until active readers drain (FState = 1). }
  LSpins := 0;
  repeat
    if (FState = 1) and (TInterlocked.CompareExchange(FState, 1, 1) = 1) then
      Exit;
    SpinBackoff(LSpins);
  until False;
end;

procedure TOasisRWSpinLock.EnterWrite;
begin
  if AtomicCmpExchange(FState, 1, 0) <> 0 then
    EnterWriteSpin;
end;

procedure TOasisRWSpinLock.LeaveWrite;
begin
  AtomicExchange(FState, 0);
end;

function OasisCurrentThreadID: TThreadID;
begin
  {$IFDEF MSWINDOWS}
  Result := OasisWinGetCurrentThreadId;
  {$ELSE}
  Result := TThreadID(pthread_self);
  {$ENDIF}
end;

end.
