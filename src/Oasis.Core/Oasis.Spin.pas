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
  System.SysUtils, System.SyncObjs;

type
  TOasisSpinLock = record
  strict private
    FLocked: Integer;
    procedure EnterSpin;
  public
    procedure Enter; inline;
    procedure Leave; inline;
  end;

  TOasisRWSpinLock = record
  strict private
    FState: Integer;   { bit 0 = writer gate; bits 1.. = reader count * 2 }
    procedure EnterReadSpin;
    procedure EnterWriteSpin;
  public
    procedure EnterRead; inline;
    procedure LeaveRead; inline;
    procedure EnterWrite; inline;
    procedure LeaveWrite; inline;
  end;

{$IFDEF MSWINDOWS}
function OasisWinGetCurrentThreadId: Cardinal; stdcall;
  external 'kernel32.dll' name 'GetCurrentThreadId';
function OasisCurrentThreadID: TThreadID; inline;
{$ELSE}
function OasisCurrentThreadID: TThreadID;
{$ENDIF}

implementation

uses
  {$IFDEF MSWINDOWS}
  Winapi.Windows;
  {$ELSE}
  System.Classes, Posix.Pthread;
  {$ENDIF}

procedure SpinBackoff(var ASpins: Integer);
begin
  Inc(ASpins);
  if ASpins <= 16 then
  begin
    {$IFDEF MSWINDOWS}
    SwitchToThread;
    {$ELSE}
    TThread.Yield;
    {$ENDIF}
  end
  else if ASpins <= 64 then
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
