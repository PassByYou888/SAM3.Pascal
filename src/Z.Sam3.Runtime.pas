unit Z.Sam3.Runtime;

{ ******************************************************************************
  Z.Sam3.Runtime - locates and starts the SAM3 service next to the demo exe.

  Deployment contract (also documented in src\README.md). zlib is linked
  statically into the service, no zlib*.dll is shipped:

      <demo folder>
        _3xx_xxx_demo.exe
        sam3_service.exe
        LingoFuse64.dll
        mimalloc64.dll
        sam3_model.gguf
        sam3_model.gguf.tensor_map.json
        sam3_bpe.txt.gz

  Nothing outside that folder is referenced, so the whole folder can be copied
  to any machine and started. The service is launched with the demo's own
  working directory so its relative model paths resolve correctly.
  ****************************************************************************** }

{$DEFINE FPC_DELPHI_MODE}
{$I Z.Define.inc}

interface

uses
  SysUtils, Classes, SyncObjs,
  {$IFDEF MSWINDOWS} Windows,
    {$IFNDEF FPC} TlHelp32, {$ENDIF}
  {$ENDIF}
  Z.Core, Z.PascalStrings, lingofuse_import, Z.Sam3.API;

const
  C_Sam3_Service_Exe     = 'sam3_service.exe';
  C_Sam3_Service_Model   = 'sam3_model.gguf';
  C_Sam3_Service_Bpe     = 'sam3_bpe.txt.gz';
  C_Sam3_Service_Profile = 'ipc:sam3_svc';

type
  TSam3_Service_Launch = record
    Ok: Boolean;
    Error_: string;
    Started_By_Us: Boolean;
    Pid: Cardinal;
  end;

{ Folder that holds the running executable - the single root for every asset. }
function Sam3_Exe_Dir: string;

{ "<exe dir>\sam3_service.exe" }
function Sam3_Service_Exe_Path: string;

{ True when all files the service needs are present next to the exe. }
function Sam3_Service_Files_Present(out Missing: string): Boolean;

{ Endpoint this process should talk to. Defaults to the shared IPC profile, but
  honours SAM3_ENDPOINT so a service started by hand on another transport (tcp,
  another machine, a CUDA build with its own profile) can be used without
  rebuilding the demos. }
function Sam3_Endpoint: string;

{ True when a service is already running under a name that starts with
  'sam3_service' - that covers sam3_service.exe plus variant builds such as
  sam3_service_cuda.exe. Returns its pid and full image path. }
function Sam3_Service_Find(out Pid: Cardinal; out Exe_Path: string): Boolean;

{ True when a sam3_service* image is already running. A second instance would
  fight the first one for the same endpoint, so the launcher asks first. }
function Sam3_Service_Process_Running: Boolean;

{ True when the endpoint names a service on this machine. Remote endpoints are
  connected to but never spawned for. }
function Sam3_Endpoint_Is_Local(const Endpoint: string): Boolean;

{ Spawns the service executable detached from this process.

  Log_File_: when not empty, the child's stdout and stderr are redirected to
  that file (created/truncated).  A detached service has no console, so without
  this the loader's own "loading model / ready" report is lost and a start that
  never becomes ready cannot be diagnosed from the outside.  Pass '' for the
  old behaviour. }
function Sam3_Launch_Service(const Endpoint: string; out Info: TSam3_Service_Launch;
  const Log_File_: string = ''): Boolean;

{ How the boot path below found its service, for the demo log, e.g.
    '端点就绪，用时 2300 ms（本机 sam3_service 进程 pid 4100, ...\sam3_service.exe）'
    '本机未发现 sam3_service 进程' (only used inside a failure message) }
var
  Sam3_Boot_Note: string;

{ High level helper used by every demo. PROBE ONLY - it never starts anything:
    - one connection attempt with a short timeout (C_Probe_Timeout_Ms)
    - poll sam3_info on that connection until the model reports ok
  Returns True when Client is connected and the service is ready. When nothing
  is listening it fails fast and the reply tells the user how to start the
  service by hand.
  MUST NOT be called from the LingoFuse main thread (connecting there would
  turn the caller into the LF message pump and freeze the caller). The guard
  below turns that mistake into an ordinary error; use Sam3_Boot_Async when the
  caller cannot provide its own worker thread. }
function Sam3_Boot(const Client: TSam3_Client; const Endpoint: string;
  out Error_: string): Boolean;

{ Same probe, executed on a background thread owned by this unit, so a caller
  that only has the UI thread never blocks it. Usage:
    Sam3_Boot_Async(Client, Endpoint);
    ... in a timer: if Sam3_Boot_Async_Done(err) then
                      ok := Sam3_Boot_Async_Ok;
  Call Sam3_Boot_Async_Release once the result has been consumed. }
procedure Sam3_Boot_Async(const Client: TSam3_Client; const Endpoint: string);
function  Sam3_Boot_Async_Done(out Error_: string): Boolean;
function  Sam3_Boot_Async_Ok: Boolean;
function  Sam3_Boot_Async_Running: Boolean;
procedure Sam3_Boot_Async_Release;

{ Milliseconds the probe keeps polling sam3_info before it reports the service
  as unreachable. A resident service answers at once; the budget exists for a
  service that was just restarted by hand and is still loading its model. }
function  Sam3_Probe_Timeout_Ms: Integer;

{ Ordered LingoFuse teardown for a demo that is about to terminate.
  Call it once in FormClose, after TSam3_Client.Stop. Without it the
  statically linked DLL keeps its worker threads alive and the process can be
  left behind as a zombie (seen as a thread-less process after the demo
  window closed). Order matters: main thread first, then the framework. }
procedure Sam3_Shutdown;

implementation

{$IFDEF MSWINDOWS}
{$IFDEF FPC}
type
  { FPC ships no ToolHelp wrapper unit, and the library may not grow a platform
    dependency for three calls: they are declared here straight from kernel32 so
    the same body below serves both compilers. Layout mirrors PROCESSENTRY32W. }
  TSam3_Process_Entry = record
    dwSize: DWORD;
    cntUsage: DWORD;
    th32ProcessID: DWORD;
    th32DefaultHeapID: PtrUInt;
    th32ModuleID: DWORD;
    cntThreads: DWORD;
    th32ParentProcessID: DWORD;
    pcPriClassBase: LongInt;
    dwFlags: DWORD;
    szExeFile: array [0 .. MAX_PATH - 1] of WideChar;
  end;

const
  C_Sam3_Th32cs_Snapprocess = DWORD($00000002);

function CreateToolhelp32Snapshot(dwFlags, th32ProcessID: DWORD): THandle;
  stdcall; external 'kernel32' name 'CreateToolhelp32Snapshot';
function Process32FirstW(hSnapshot: THandle;
  var lppe: TSam3_Process_Entry): BOOL;
  stdcall; external 'kernel32' name 'Process32FirstW';
function Process32NextW(hSnapshot: THandle;
  var lppe: TSam3_Process_Entry): BOOL;
  stdcall; external 'kernel32' name 'Process32NextW';
function QueryFullProcessImageNameW(hProcess: THandle; dwFlags: DWORD;
  lpExeName: PWideChar; var lpdwSize: DWORD): BOOL;
  stdcall; external 'kernel32' name 'QueryFullProcessImageNameW';
{$ELSE}
type
  TSam3_Process_Entry = TProcessEntry32W;

const
  C_Sam3_Th32cs_Snapprocess = TH32CS_SNAPPROCESS;

{ Delphi's RTL does not expose this one in Winapi.Windows nor Winapi.PsApi,
  so it is pulled from kernel32 here as well. }
function QueryFullProcessImageNameW(hProcess: THandle; dwFlags: DWORD;
  lpExeName: PWideChar; var lpdwSize: DWORD): BOOL;
  stdcall; external 'kernel32' name 'QueryFullProcessImageNameW';
{$ENDIF}
{$ENDIF}

function Sam3_Exe_Dir: string;
begin
  Result := ExtractFileDir(ParamStr(0));
  if Result = '' then
    Result := GetCurrentDir;
end;

function Sam3_Service_Exe_Path: string;
begin
  Result := IncludeTrailingPathDelimiter(Sam3_Exe_Dir) + C_Sam3_Service_Exe;
end;

function Sam3_Service_Files_Present(out Missing: string): Boolean;
var
  dir: string;
  needed: array [0 .. 4] of string;
  i: Integer;
begin
  dir := IncludeTrailingPathDelimiter(Sam3_Exe_Dir);
  needed[0] := C_Sam3_Service_Exe;
  needed[1] := C_Sam3_Service_Model;
  needed[2] := C_Sam3_Service_Model + '.tensor_map.json';
  needed[3] := C_Sam3_Service_Bpe;
  needed[4] := 'LingoFuse64.dll';
  { zlib is linked statically into sam3_service.exe since 2026-12-07, so the
    deployment no longer needs zlib.dll / zlib1.dll next to the exe. }
  Missing := '';
  for i := Low(needed) to High(needed) do
    if (needed[i] <> '') and (not FileExists(dir + needed[i])) then
      begin
        if Missing <> '' then
          Missing := Missing + ', ';
        Missing := Missing + needed[i];
      end;
  Result := Missing = '';
end;

function Sam3_Launch_Service(const Endpoint: string; out Info: TSam3_Service_Launch;
  const Log_File_: string = ''): Boolean;
var
  dir, cmd, listen_addr, host_addr: string;
  { FPC defines string as a UTF-8 AnsiString, so `PWideChar(dir)` reinterprets
    the bytes instead of converting them and CreateProcessW answers
    ERROR_INVALID_NAME (123), "the directory name is invalid".  The wide copies
    are made explicitly; on Delphi this is a plain assignment. }
  dir_w, cmd_w, log_w: UnicodeString;
  log_h: THandle;
  sa: TSecurityAttributes;
  inherit_handles: BOOL;
  si: TStartupInfoW;
  pi: TProcessInformation;
  cmd_buf: array [0 .. 2047] of WideChar;
begin
  FillChar(Info, SizeOf(Info), 0);
  Result := False;

  dir := Sam3_Exe_Dir;
  if not FileExists(IncludeTrailingPathDelimiter(dir) + C_Sam3_Service_Exe) then
    begin
      Info.Error_ := 'service executable not found beside the demo';
      Exit;
    end;

  { ipc: endpoints advertise the same name for listen and host; tcp endpoints
    listen on every interface but advertise the loopback address. }
  if Pos('ipc:', LowerCase(Endpoint)) = 1 then
    begin
      listen_addr := Endpoint;
      host_addr := Endpoint;
    end
  else
    begin
      listen_addr := '0.0.0.0';
      host_addr := Endpoint;
    end;

  cmd := Format('"%s" "%s" "%s" "%s" --cpu',
    [IncludeTrailingPathDelimiter(dir) + C_Sam3_Service_Exe,
     C_Sam3_Service_Model, listen_addr, host_addr]);

  FillChar(si, SizeOf(si), 0);
  si.cb := SizeOf(si);
  FillChar(pi, SizeOf(pi), 0);
  dir_w := UnicodeString(dir);
  cmd_w := UnicodeString(cmd);
  if Length(cmd_w) >= SizeOf(cmd_buf) div SizeOf(WideChar) then
    begin
      Info.Error_ := 'service command line too long';
      Exit;
    end;
  StrPCopy(cmd_buf, cmd_w);

  log_h := 0;
  inherit_handles := False;
  if Log_File_ <> '' then
    begin
      log_w := UnicodeString(Log_File_);
      FillChar(sa, SizeOf(sa), 0);
      sa.nLength := SizeOf(sa);
      sa.bInheritHandle := True;
      log_h := CreateFileW(PWideChar(log_w), GENERIC_WRITE,
        FILE_SHARE_READ or FILE_SHARE_WRITE, @sa, CREATE_ALWAYS,
        FILE_ATTRIBUTE_NORMAL, 0);
      if (log_h = INVALID_HANDLE_VALUE) or (log_h = 0) then
        begin
          Info.Error_ := 'cannot create the service log: ' + Log_File_;
          Exit;
        end;
      { The child inherits these three: the service writes its loader progress
        into the file, which is the only outside view of a windowless service. }
      si.dwFlags := STARTF_USESTDHANDLES;
      si.hStdInput := GetStdHandle(STD_INPUT_HANDLE);
      si.hStdOutput := log_h;
      si.hStdError := log_h;
      inherit_handles := True;
    end;

  if not CreateProcessW(nil, cmd_buf, nil, nil, inherit_handles,
    CREATE_NO_WINDOW or CREATE_UNICODE_ENVIRONMENT, nil, PWideChar(dir_w), si, pi) then
    begin
      Info.Error_ := 'CreateProcess failed: ' + SysErrorMessage(GetLastError);
      if log_h <> 0 then
        CloseHandle(log_h);
      Exit;
    end;

  { The demo does not own the service lifetime: close the handles so the
    service keeps running even if the demo exits. }
  CloseHandle(pi.hThread);
  CloseHandle(pi.hProcess);
  if log_h <> 0 then
    CloseHandle(log_h);
  Info.Ok := True;
  Info.Started_By_Us := True;
  Info.Pid := pi.dwProcessId;
  Result := True;
end;

{ True when a service is already running under a name that starts with
  'sam3_service'. Variant builds (CUDA / other backends) keep the same prefix,
  so the check is a prefix match rather than an exact file name. }
function Sam3_Service_Find(out Pid: Cardinal; out Exe_Path: string): Boolean;
{$IFDEF MSWINDOWS}
const
  C_Process_Query_Limited_Information = DWORD($1000);
var
  snap: THandle;
  entry: TSam3_Process_Entry;
  wide: UnicodeString;
  exe_name: string;
  h: THandle;
  buf: array [0 .. MAX_PATH - 1] of WideChar;
  size: DWORD;
  exact_pid, any_pid: Cardinal;

  procedure Read_Path(APid: Cardinal; var APath: string);
  begin
    APath := '';
    h := OpenProcess(C_Process_Query_Limited_Information, False, APid);
    if h = 0 then
      Exit;
    try
      size := MAX_PATH;
      buf[0] := #0;
      { The buffer is NUL terminated by the API, so read it as a C string
        instead of trusting the returned length. }
      if QueryFullProcessImageNameW(h, 0, @buf[0], size) then
        APath := string(UnicodeString(PWideChar(@buf[0])));
    finally
      CloseHandle(h);
    end;
  end;

begin
  Pid := 0;
  Exe_Path := '';
  Result := False;
  exact_pid := 0;
  any_pid := 0;
  snap := CreateToolhelp32Snapshot(C_Sam3_Th32cs_Snapprocess, 0);
  if snap = INVALID_HANDLE_VALUE then
    Exit;
  try
    entry.dwSize := SizeOf(entry);
    if Process32FirstW(snap, entry) then
      repeat
        if entry.th32ProcessID = GetCurrentProcessId then
          Continue;
        wide := PWideChar(@entry.szExeFile[0]);
        exe_name := LowerCase(string(wide));
        if Pos('sam3_service', exe_name) <> 1 then
          Continue;
        { Prefer the canonical name this deployment spawns, and fall back to any
          variant (sam3_service_cuda.exe ...) so a renamed build is still found. }
        if exe_name = LowerCase(C_Sam3_Service_Exe) then
          begin
            exact_pid := entry.th32ProcessID;
            Break;
          end;
        if any_pid = 0 then
          any_pid := entry.th32ProcessID;
      until not Process32NextW(snap, entry);
  finally
    CloseHandle(snap);
  end;

  if exact_pid <> 0 then
    Pid := exact_pid
  else
    Pid := any_pid;
  if Pid = 0 then
    Exit;
  Result := True;
  Read_Path(Pid, Exe_Path);
end;
{$ELSE}
begin
  Pid := 0;
  Exe_Path := '';
  Result := False;
end;
{$ENDIF}

function Sam3_Service_Process_Running: Boolean;
var
  pid: Cardinal;
  path: string;
begin
  Result := Sam3_Service_Find(pid, path);
end;

function Sam3_Endpoint_Is_Local(const Endpoint: string): Boolean;
var
  s, host: string;
  p: Integer;
begin
  s := LowerCase(Trim(Endpoint));
  if s = '' then
    Exit(True);
  if Pos('ipc:', s) = 1 then
    Exit(True);
  if Pos('tcp:', s) = 1 then
    s := Copy(s, 5, MaxInt);
  { host:port - a bare port or an empty host means "this machine". }
  host := s;
  p := LastDelimiter(':', s);
  if p > 0 then
    host := Trim(Copy(s, 1, p - 1));
  Result := (host = '') or (host = '0.0.0.0') or (host = '127.0.0.1') or
    (host = 'localhost') or (host = '::1') or (host = '[::1]');
end;

function Sam3_Endpoint: string;
  { Delphi exposes a one-argument GetEnvironmentVariable; FPC only has the raw
    Win32 one, so ask Win32 directly and decode the buffer ourselves. }
  function Env_Get(const Name: string): string;
  var
    buf: array [0 .. 1023] of Char;
    n: DWORD;
  begin
    Result := '';
    n := GetEnvironmentVariable(PChar(Name), @buf[0], Length(buf));
    if (n > 0) and (n < Length(buf)) then
      Result := string(PChar(@buf[0]));
  end;
var
  v: string;
begin
  v := Trim(Env_Get('SAM3_ENDPOINT'));
  if v = '' then
    v := C_Sam3_Service_Profile;
  Result := v;
end;

{ Reads one environment variable as a string. Both compilers expose the three
  argument kernel32 form, while the one argument RTL helper differs, so ask Win32. }
{$IFDEF MSWINDOWS}
function Sam3_Env_Value(const Name_: string): string;
var
  buf: array [0 .. 1023] of Char;
  n: DWORD;
begin
  Result := '';
  n := GetEnvironmentVariable(PChar(Name_), @buf[0], Length(buf));
  if (n > 0) and (n < DWORD(Length(buf))) then
    Result := string(PChar(@buf[0]));
end;
{$ELSE}
function Sam3_Env_Value(const Name_: string): string;
begin
  Result := '';
end;
{$ENDIF}

function Sam3_Env_Flag(const Name_: string): Boolean;
begin
  Result := SameText(Trim(Sam3_Env_Value(Name_)), '1');
end;

{ --------------------------------------------------------------------------
  Probe-only boot.

  Design rules (2026-12 restructure):
    1. This function NEVER starts sam3_service.exe. Starting the service is a
       deployment decision, not something a demo may decide on its own: a demo
       that silently spawns a process hides ports, hides GPU choice and leaves
       the user with services they did not ask for.
    2. It NEVER runs the LingoFuse connect on the main thread. LF makes the
       calling thread its message pump, so a connect on the UI thread freezes
       the window; the guard below turns that into a plain error.
    3. The service is permanent: nothing here tracks "who is still connected",
       because the service no longer exits when clients go away.
  -------------------------------------------------------------------------- }
function Sam3_Probe_Timeout_Ms: Integer;
begin
  { 15 s is enough for a resident service to answer, and short enough that a
    demo reports "no service" instead of looking hung. }
  Result := 15000;
end;

function Sam3_Boot(const Client: TSam3_Client; const Endpoint: string;
  out Error_: string): Boolean;
const
  C_Connect_Timeout_Ms = 8000;
var
  json: string;
  deadline: UInt64;
  t0: UInt64;
  pid: Cardinal;
  exe_path: string;
  missing: string;
  note: string;
begin
  Result := False;
  Error_ := '';
  Sam3_Boot_Note := '';
  t0 := GetTickCount64;

  if LF_CheckMainThread() <> 0 then
    begin
      Error_ := '不能在 LingoFuse 主线程上建立连接：请改用工作线程调用 ' +
        '(Sam3_Boot_Async 或 TCompute.RunM_NP)；' +
        'connecting on the LF main thread would block the caller';
      Exit;
    end;

  if Sam3_Service_Find(pid, exe_path) then
    if exe_path = '' then
      note := Format('本机 sam3_service 进程 pid %d', [pid])
    else
      note := Format('本机 sam3_service 进程 pid %d, %s', [pid, exe_path])
  else
    note := '本机未发现 sam3_service 进程';

  { One connection attempt, then a bounded sam3_info poll on that connection.
    Why not retry the connect: when LF_PrepareDone fails the client wrapper
    frees the app handle and LingoFuse tears the process-wide main thread down
    with it, so every later prepare in the same process returns 0 forever. }
  LF_SetOption(PAnsiChar(AnsiString('Overlap_Connection')), PAnsiChar(AnsiString('True')));
  LF_SetOption(PAnsiChar(AnsiString('Wait_Connection_Timeout')),
    PAnsiChar(AnsiString(IntToStr(C_Connect_Timeout_Ms))));
  if not Client.Start(Error_) then
    begin
      Error_ := Format('端点 %s 上没有可用的 SAM3 服务（%s）。请先手动启动：' +
        'sam3_service.exe sam3_model.gguf %s %s [--cpu | --gpu 0]',
        [Endpoint, note, Endpoint, Endpoint]) + ' | ' + Error_;
      Exit;
    end;

  deadline := GetTickCount64 + UInt64(Sam3_Probe_Timeout_Ms);
  repeat
    if Client.Query_Info(json) and (Pos('"ok":true', json) > 0) then
      begin
        { The probe answer is all that matters; the process note is context for
          the log, because a service on another endpoint can be running too. }
        Sam3_Boot_Note := Format('端点就绪，用时 %d ms（%s）',
          [GetTickCount64 - t0, note]);
        Result := True;
        Exit;
      end;
    Sleep(500);
  until GetTickCount64 >= deadline;

  if not Sam3_Service_Files_Present(missing) then
    Error_ := Format('已连上端点 %s，但 %d ms 内 sam3_info 未返回 ok：' +
      '该服务不是本机 exe 启动的，可能仍在加载模型',
      [Endpoint, Sam3_Probe_Timeout_Ms])
  else
    Error_ := Format('已连上端点 %s，但 %d ms 内 sam3_info 未返回 ok（%s）',
      [Endpoint, Sam3_Probe_Timeout_Ms, note]);
end;

{ --------------------------------------------------------------------------
  Boot on a background thread owned by this unit, for callers that only have
  the UI thread. The demo polls Sam3_Boot_Async_Done from its timer.

  No lock object is used on purpose: FPC's SyncObjs.TCriticalSection is a plain
  TRTLCriticalSection record (no Create/Enter members), so the state lives in
  the thread instance instead. Only the owning (UI) thread reads G_Boot_Thread,
  and the worker publishes its fields before TThread sets Finished.
  -------------------------------------------------------------------------- }
type
  TSam3_Boot_Thread = class(TThread)
  private
    FClient: TSam3_Client;
    FEndpoint: string;
  public
    Boot_Ok: Boolean;
    Boot_Error: string;
  protected
    procedure Execute; override;
  end;

var
  G_Boot_Thread: TSam3_Boot_Thread;

procedure TSam3_Boot_Thread.Execute;
begin
  Boot_Ok := Sam3_Boot(FClient, FEndpoint, Boot_Error);
end;

procedure Sam3_Boot_Async(const Client: TSam3_Client; const Endpoint: string);
begin
  if Sam3_Boot_Async_Running then
    Exit;
  { Drop a finished thread from a previous run before replacing it. }
  if G_Boot_Thread <> nil then
    begin
      G_Boot_Thread.WaitFor;
      FreeAndNil(G_Boot_Thread);
    end;
  G_Boot_Thread := TSam3_Boot_Thread.Create(True);
  G_Boot_Thread.FreeOnTerminate := False;
  G_Boot_Thread.FClient := Client;
  G_Boot_Thread.FEndpoint := Endpoint;
  G_Boot_Thread.Start;
end;

function Sam3_Boot_Async_Running: Boolean;
begin
  Result := (G_Boot_Thread <> nil) and (not G_Boot_Thread.Finished);
end;

function Sam3_Boot_Async_Done(out Error_: string): Boolean;
begin
  Result := False;
  Error_ := '';
  if (G_Boot_Thread = nil) or (not G_Boot_Thread.Finished) then
    Exit;
  Error_ := G_Boot_Thread.Boot_Error;
  Result := True;
end;

function Sam3_Boot_Async_Ok: Boolean;
begin
  Result := (G_Boot_Thread <> nil) and G_Boot_Thread.Finished and G_Boot_Thread.Boot_Ok;
end;

procedure Sam3_Boot_Async_Release;
var
  t: TSam3_Boot_Thread;
begin
  t := G_Boot_Thread;
  G_Boot_Thread := nil;
  if t = nil then
    Exit;
  t.WaitFor;
  t.Free;
end;


procedure Sam3_Shutdown;
begin
  LF_ExitMainThread;
  LF_Shutdown;
end;

initialization
  { Make the client self sufficient: as soon as this unit is linked in, any
    client that is asked for a job while not connected will boot the service
    through Sam3_Boot instead of failing with 'client is not connected'. }
  Sam3_Boot_Hook := Sam3_Boot;

end.
