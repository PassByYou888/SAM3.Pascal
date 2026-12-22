unit _313_Sam3_Service_MonitorForm;

{ ******************************************************************************
  Demo _313 (Lazarus / FPC port) - SAM3 service monitor.

  The inference demos (_310.._312) spend their life waiting, so they never show
  what the service is doing.  This one is the opposite: it polls the cheap
  "sam3_info" API (no GPU work) and paints the answer with Z.DrawEngine, so the
  health of the service - alive / busy / request count / last inference latency -
  is visible at a glance.

  Ported from the Delphi demo tree\_313_Sam3_Service_Monitor (Delphi 13 / FMX).

  What changed for the port, and why
    * The FMX TPaintBox became a TDrawEngine_OpenGL surface declared in the
      .lfm.  The dashboard is drawn in its OnRender handler instead of OnPaint,
      and the timer only invalidates the surface when new telemetry arrived, so
      an idle monitor does not re-render 5 times a second for nothing.
    * FMX's "TDrawEngineInterface_FMX + DrawPool(BoxGauge)" pair does not exist
      here: the LCL surface already owns its engine, so FDraw is gone and the
      paint code uses glGauge.Engine directly.
    * The run log / exit screenshot come from Sam3Port.Kit, and the service is
      started from the exe folder when nothing answers it (upstream only
      connected; see Porting_KB/06_known_library_defects.md).
    * Upstream touched LblStatus and BtnPoll from the worker thread; every
      control write now happens in the timer, because in LCL a widget write from
      a non-main thread is undefined behaviour (FMX tolerated it).
    * The rolling chart is kept, but the plot area is expressed with plain
      floats instead of mutating a TRectV2 in place: same pixels, no reliance on
      how the rectangle record stores its corners.

  Command line (upstream plus the port's extra)
    _313_Sam3_Service_Monitor.exe             interactive, poll on demand
    _313_Sam3_Service_Monitor.exe --auto      boot, poll for ~9 s, shot, exit
    ... --auto --seconds=120                  same, but watch a full inference
  ****************************************************************************** }

{$mode objfpc}{$H+}
{$CODEPAGE UTF8}

interface

uses
  SysUtils, Classes, SyncObjs, Controls, Forms, StdCtrls, ExtCtrls, Graphics, Math,
  Z.Core, Z.PascalStrings, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster,
  Z.DrawEngine, Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Runtime,
  Sam3Port.Kit, Sam3Port.Audit;

type
  { The parsed telemetry snapshot.  A plain record on purpose: the UI thread
    owns a copy and never touches the service object while painting. }
  TSam3Telemetry = record
    Valid: Boolean;
    Ok: Boolean;
    Service: string;
    App: string;
    Model: string;
    Listen: string;
    Host: string;
    Uptime_S: Int64;
    Requests: Int64;
    Busy: Boolean;
    Last_Ms: Int64;
    { Round trip of the sam3_info call itself, in ms.  Kept apart from Last_Ms,
      which is the service's own (always zero) inference timer. }
    Round_Ms: Int64;
    Error_: string;
    Stamp: UInt64;
  end;

  T313ServiceMonitorForm = class(TForm)
    pnlTop: TPanel;
    btnProbe: TButton;
    btnPoll: TButton;
    lblStatus: TLabel;
    pnlLog: TPanel;
    memoLog: TMemo;
    pnlBody: TPanel;
    glGauge: TDrawEngine_OpenGL;
    timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure FormDestroy(Sender: TObject);
    procedure BtnProbeClick(Sender: TObject);
    procedure BtnPollClick(Sender: TObject);
    procedure GaugeRender(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAuto_Seconds: Integer;
    FBackdrop: TMRaster;
    FClient: TSam3_Client;
    FBoot_Started: Boolean;
    FBooted: Boolean;
    FBoot_Error: string;
    FShut: Boolean;

    { Telemetry exchanged between the poller threads and the timer. }
    FLock: SyncObjs.TCriticalSection;
    FInfo_Json: string;
    FInfo_Tick: UInt64;
    FInfo_Ok: Boolean;
    FInfo_Err: string;
    { Round trip of the newest probe, measured by this demo. }
    FInfo_Rtt_Ms: Int64;
    FProbe_Count: Integer;

    { UI side copy, refreshed from FInfo_* by the timer. }
    FSeen_Tick: UInt64;
    FTel: TSam3Telemetry;

    { Rolling history for the latency chart. }
    FReq_Hist: array [0 .. 59] of Integer;
    { Round trip of each probe, in ms: the series the chart plots. }
    FRtt_Hist: array [0 .. 59] of Integer;
    FHist_Idx: Integer;
    FHist_Count: Integer;
    FPrev_Requests: Int64;

    FExit_At: UInt64;
    FPoll_Running: Boolean;
    FPoll_Workers: Integer;
    FStatus_Text: string;
    FAudit_Done: Boolean;

    FLog: TSam3PortLog;
    FShot_Path: string;
    FService_Log_Path: string;
    FPaint_Logged: Boolean;
    FRaw_Logged: Boolean;

    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Poller;
    procedure Poll_Worker;
    procedure Probe_Once;
    function Pull_Telemetry: Boolean;
    procedure Push_History(const T: TSam3Telemetry);
    procedure Draw_Gauge;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3ServiceMonitorForm: T313ServiceMonitorForm;

implementation

{$R *.lfm}

const
  C_Poll_Interval = 700;
  C_History = 60;
  { Bars are laid out on a fixed slot count, not on the sample count: with one
    or two samples a "fill the width" layout paints a solid block instead of a
    chart, which reads as a rendering bug at first glance. }
  C_Slots = 40;
  C_Btn_Start = '开始轮询';
  C_Btn_Stop = '停止轮询';

{ --------------------------------------------------------------------------
  tiny JSON token reader

  The info answer is a flat object of strings / numbers / booleans produced by
  the service itself, so a full JSON parser would be overkill.  These four
  readers only have to survive that flat shape.

  FPC note: the argument is a byte string (UTF-8), indexing it yields a Char and
  the ASCII range is enough here.  Plain set membership is used instead of
  CharInSet so the code compiles in both Delphi and FPC without a helper unit.
  -------------------------------------------------------------------------- }
function Json_Token(const J, Key: string): string;
var
  p, q: Integer;
begin
  Result := '';
  p := Pos('"' + Key + '"', J);
  if p <= 0 then
    Exit;
  p := p + Length(Key) + 2;
  { skip blanks and the colon before the value }
  while (p <= Length(J)) and (J[p] in [' ', ':', #9]) do
    Inc(p);
  if p > Length(J) then
    Exit;
  if J[p] = '"' then
  begin
    Inc(p);
    q := p;
    while q <= Length(J) do
    begin
      if J[q] = '\' then
        Inc(q, 2)
      else if J[q] = '"' then
        Break
      else
        Inc(q);
    end;
    Result := Copy(J, p, q - p);
  end
  else
  begin
    q := p;
    while (q <= Length(J)) and (not (J[q] in [',', '}', ' ', #9, #13, #10])) do
      Inc(q);
    Result := Copy(J, p, q - p);
  end;
end;

function Json_Str(const J, Key, Def: string): string;
begin
  Result := Json_Token(J, Key);
  if Result = '' then
    Result := Def;
end;

function Json_Int(const J, Key: string; Def: Int64): Int64;
var
  s: string;
begin
  s := Json_Token(J, Key);
  if (s = '') or (s = 'null') then
    Result := Def
  else
    Result := StrToInt64Def(s, Def);
end;

function Json_Bool(const J, Key: string; Def: Boolean): Boolean;
var
  s: string;
begin
  s := Json_Token(J, Key);
  if SameText(s, 'true') then
    Result := True
  else if SameText(s, 'false') then
    Result := False
  else
    Result := Def;
end;

{ --------------------------------------------------------------------------
  logging
  -------------------------------------------------------------------------- }
procedure T313ServiceMonitorForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T313ServiceMonitorForm.Set_Status(const S: string);
begin
  { Guarded because Pull_Telemetry runs once per new sample and would otherwise
    repaint the label on every timer tick. }
  if FStatus_Text = S then
    Exit;
  FStatus_Text := S;
  lblStatus.Caption := S;
end;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T313ServiceMonitorForm.FormCreate(Sender: TObject);
var
  i: Integer;
  missing: string;
begin
  FShot_Path := Sam3SideFile('_screen.png');
  FService_Log_Path := Sam3SideFile('_service.log');
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));

  FAuto := HasCmd('--auto');
  { The auto window is a switch rather than a constant: 9 s is enough to prove
    the dashboard paints, but a run that has to observe the service while it is
    busy with an inference needs to outlive that inference (about 80-100 s). }
  FAuto_Seconds := CmdInt('--seconds', 9);
  if FAuto_Seconds < 1 then
    FAuto_Seconds := 1;
  FStatus_Text := '';

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(18, 20, 24));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FLock := SyncObjs.TCriticalSection.Create;

  glGauge.OnRender := @GaugeRender;

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_313_monitor_client');

  for i := 0 to C_History - 1 do
  begin
    FReq_Hist[i] := 0;
    FRtt_Hist[i] := 0;
  end;
  FHist_Idx := 0;
  FHist_Count := 0;
  FPrev_Requests := -1;
  FTel.Valid := False;
  FTel.Ok := False;
  FTel.Error_ := '';

  Log('=== demo _313  SAM3 service monitor ===');
  Log('Purpose: poll sam3_info and paint a live dashboard. It proves the ' +
    'service is a resident process that can be asked at any time, and reports ' +
    'end-to-end latency without spending any GPU inference.');
  Log('How to use: polling starts automatically after boot; [Probe once] takes ' +
    'one sample, [Start poll] toggles the 700 ms loop, and the chart shows how ' +
    'long one sam3_info round trip took.');
  Log('program dir : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  if Sam3_Service_Files_Present(missing) then
    Log('deployment : all service files present')
  else
    Log('deployment : missing ' + missing);
  Log('service exe : ' + Sam3_Service_Exe_Path);
  Log('auto mode   : ' + BoolWord(FAuto));

  Set_Status('正在连接 SAM3 服务...');
  Start_Boot_Worker;
end;

procedure T313ServiceMonitorForm.FormClose(Sender: TObject;
  var CloseAction: TCloseAction);
var
  guard: UInt64;
begin
  { Stop the pollers first: they own the IPC client. }
  FShut := True;
  FPoll_Running := False;
  guard := GetTickCount64 + 5000;
  while (FPoll_Workers > 0) and (GetTickCount64 < guard) do
  begin
    Application.ProcessMessages;
    Sleep(20);
  end;

  Log('closing the demo, poll workers=' + IntToStr(FPoll_Workers));
  Save_Exit_Files;

  if FClient <> nil then
  begin
    FClient.Stop;
    FreeAndNil(FClient);
  end;
  { This demo only probes, so releasing the framework here also lets the service
    notice that its last peer is gone. }
  Sam3_Shutdown;
  FLog.CloseFile;
end;

procedure T313ServiceMonitorForm.FormDestroy(Sender: TObject);
begin
  EnginePool.Clear;
  if FBackdrop <> nil then
    DisposeObject(FBackdrop);
  FreeAndNil(FLock);
  FreeAndNil(FLog);
end;

procedure T313ServiceMonitorForm.Save_Exit_Files;
var
  detail: string;
begin
  Log(Format('gl surface: drawcalls=%d err=%d',
    [glGauge.GLInterface.DrawCallCount, glGauge.GLInterface.LastGLError]));
  if Sam3CaptureForm(Self, FShot_Path, detail) then
    Log('screenshot saved: ' + ExtractFileName(FShot_Path) + ' (' + detail + ')')
  else
    Log('screenshot failed: ' + detail);
  Log('=== demo _313 done ===');
end;

{ --------------------------------------------------------------------------
  boot
  -------------------------------------------------------------------------- }
procedure T313ServiceMonitorForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  { TCompute needs an explicit @ in FPC: the method pointer is not implicit. }
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T313ServiceMonitorForm.Boot_Worker;
var
  detail: string;
  t0: UInt64;
begin
  t0 := GetTickCount64;
  Log('probe: endpoint ' + Sam3_Endpoint);
  if Sam3BootOrLaunch(FClient, Sam3_Endpoint, FService_Log_Path, 120000, detail) then
  begin
    FBooted := True;
    Log('probe: ' + detail);
    Log(Format('probe: ready, took %d ms', [GetTickCount64 - t0]));
    { One immediate sample so the panel is never empty, then the loop. }
    Probe_Once;
    if FAuto then
    begin
      Start_Poller;
      FExit_At := GetTickCount64 + UInt64(FAuto_Seconds) * 1000;
    end;
  end
  else
  begin
    FBoot_Error := detail;
    Log('probe failed: ' + detail);
    if FAuto then
      FExit_At := GetTickCount64 + 1500;
  end;
end;

{ --------------------------------------------------------------------------
  polling
  -------------------------------------------------------------------------- }
procedure T313ServiceMonitorForm.BtnPollClick(Sender: TObject);
begin
  if FPoll_Running then
  begin
    FPoll_Running := False;
    btnPoll.Caption := C_Btn_Start;
    Set_Status('轮询已停止');
    Log('poll: stop requested');
    Exit;
  end;
  if not FBooted then
  begin
    if FBoot_Error <> '' then
      Set_Status('服务未就绪，见运行日志')
    else
      Set_Status('服务还在启动，请稍候...');
    Exit;
  end;
  Start_Poller;
  btnPoll.Caption := C_Btn_Stop;
end;

procedure T313ServiceMonitorForm.Start_Poller;
begin
  if FPoll_Running then
    Exit;
  FPoll_Running := True;
  { No widget access here: this is also reached from Boot_Worker.  The timer
    keeps the button caption and the status line in sync. }
  Log(Format('poll: start, interval %d ms', [C_Poll_Interval]));
  TCompute.RunM_NP(@Poll_Worker);
end;

procedure T313ServiceMonitorForm.Poll_Worker;
var
  j: string;
  ok: Boolean;
  t0: UInt64;
begin
  InterLockedIncrement(FPoll_Workers);
  try
    Log('poll: worker up');
    while FPoll_Running and (not FShut) do
    begin
      { The round trip is measured here, not read from the answer: this service
        build reports last_ms = 0 forever (verified while idle and right after
        an 82 s inference), so a chart of that field would always be flat.  See
        Porting_KB/06_known_library_defects.md. }
      t0 := GetTickCount64;
      ok := FClient.Query_Info(j);
      FLock.Enter;
      try
        FInfo_Ok := ok;
        FInfo_Rtt_Ms := Int64(GetTickCount64 - t0);
        if ok then
        begin
          FInfo_Json := j;
          FInfo_Err := '';
        end
        else
          FInfo_Err := FClient.Last_Error;
        FInfo_Tick := GetTickCount64;
        Inc(FProbe_Count);
      finally
        FLock.Leave;
      end;
      if not ok then
        Log('poll: query failed - ' + FClient.Last_Error);
      Sleep(C_Poll_Interval);
    end;
    Log('poll: worker down');
  finally
    InterLockedDecrement(FPoll_Workers);
  end;
end;

procedure T313ServiceMonitorForm.BtnProbeClick(Sender: TObject);
begin
  if not FBooted then
  begin
    if FBoot_Error <> '' then
      Set_Status('服务未就绪，见运行日志')
    else
      Set_Status('服务还在启动，请稍候...');
    Exit;
  end;
  Log('probe: manual request');
  TCompute.RunM_NP(@Probe_Once);
end;

procedure T313ServiceMonitorForm.Probe_Once;
var
  j: string;
  ok: Boolean;
  t0: UInt64;
begin
  t0 := GetTickCount64;
  ok := FClient.Query_Info(j);
  FLock.Enter;
  try
    FInfo_Ok := ok;
    FInfo_Rtt_Ms := Int64(GetTickCount64 - t0);
    if ok then
    begin
      FInfo_Json := j;
      FInfo_Err := '';
    end
    else
      FInfo_Err := FClient.Last_Error;
    FInfo_Tick := GetTickCount64;
    Inc(FProbe_Count);
  finally
    FLock.Leave;
  end;
  if not ok then
    Log('probe: failed - ' + FClient.Last_Error);
end;

{ Moves the newest raw answer into FTel.  Returns True when something new was
  consumed, so the timer knows whether the surface needs a repaint. }
function T313ServiceMonitorForm.Pull_Telemetry: Boolean;
var
  j, e: string;
  tick: UInt64;
  ok: Boolean;
  rtt: Int64;
begin
  Result := False;
  FLock.Enter;
  try
    if FInfo_Tick = FSeen_Tick then
      Exit;
    tick := FInfo_Tick;
    ok := FInfo_Ok;
    j := FInfo_Json;
    e := FInfo_Err;
    rtt := FInfo_Rtt_Ms;
  finally
    FLock.Leave;
  end;

  FSeen_Tick := tick;
  FTel.Valid := True;
  FTel.Stamp := tick;
  FTel.Ok := ok;
  FTel.Error_ := e;
  FTel.Round_Ms := rtt;
  if ok then
  begin
    FTel.Service := Json_Str(j, 'service', '?');
    FTel.App := Json_Str(j, 'app', '?');
    FTel.Model := Json_Str(j, 'model', '?');
    FTel.Listen := Json_Str(j, 'listen', '?');
    FTel.Host := Json_Str(j, 'host', '?');
    FTel.Uptime_S := Json_Int(j, 'uptime_s', 0);
    FTel.Requests := Json_Int(j, 'requests', 0);
    FTel.Busy := Json_Bool(j, 'busy', False);
    FTel.Last_Ms := Json_Int(j, 'last_ms', 0);
    { One raw dump of the newest answer: the dashboard is only as good as the
      keys these readers guess, and a missing key shows up as a silent 0 in the
      fact table rather than as an error.  Keeping the first answer in the log
      makes that diagnosable without a debugger. }
    if not FRaw_Logged then
    begin
      FRaw_Logged := True;
      Log('info raw: ' + Copy(j, 1, 600));
    end;
  end
  else
  begin
    FTel.Service := '';
    FTel.App := '';
    FTel.Model := '';
    FTel.Listen := '';
    FTel.Host := '';
    FTel.Uptime_S := 0;
    FTel.Requests := 0;
    FTel.Busy := False;
    FTel.Last_Ms := 0;
  end;

  Push_History(FTel);
  if FTel.Ok then
  begin
    if FTel.Requests <> FPrev_Requests then
    begin
      Log(Format('info: requests=%d busy=%s uptime=%ds last=%dms rtt=%dms',
        [FTel.Requests, BoolWord(FTel.Busy), FTel.Uptime_S, FTel.Last_Ms,
        FTel.Round_Ms]));
      FPrev_Requests := FTel.Requests;
    end;
    if FTel.Busy then
      Set_Status(Format('在线 - 已处理 %d 个请求，正在推理', [FTel.Requests]))
    else
      Set_Status(Format('在线 - 已处理 %d 个请求，空闲', [FTel.Requests]));
  end
  else
    Set_Status('探测失败: ' + FTel.Error_);

  Result := True;
end;

procedure T313ServiceMonitorForm.Push_History(const T: TSam3Telemetry);
begin
  FReq_Hist[FHist_Idx] := Integer(T.Requests);
  FRtt_Hist[FHist_Idx] := Integer(T.Round_Ms);
  FHist_Idx := (FHist_Idx + 1) mod C_History;
  if FHist_Count < C_History then
    Inc(FHist_Count);
end;

{ --------------------------------------------------------------------------
  painting - the whole dashboard is Z.DrawEngine work
  -------------------------------------------------------------------------- }
procedure T313ServiceMonitorForm.GaugeRender(Sender: TObject);
begin
  if not FPaint_Logged then
  begin
    FPaint_Logged := True;
    { Both sizes are logged because the dashboard is the one demo that draws at
      absolute coordinates: if the engine's ScreenRect disagrees with the control
      in pixels, every hard coded position lands somewhere else, which is exactly
      what a lamp drawn at 48,108 showing up at 56,203 means. }
    Log(Format('paint gauge: client=%dx%d screen=%.0fx%.0f',
      [glGauge.ClientWidth, glGauge.ClientHeight,
      glGauge.Engine.ScreenRect[1, 0], glGauge.Engine.ScreenRect[1, 1]]));
  end;
  Draw_Gauge;
end;

procedure T313ServiceMonitorForm.Draw_Gauge;
var
  d: TDrawEngine;
  sr, r: TRectV2;
  W, H, chartL, chartT, chartR, chartB, cw, ch, baseY, bh, bw: TDEFloat;
  textCol, dimCol, okCol, badCol, warnCol, lampCol: TDEColor;
  i, n, idx, v, vmax, x: Integer;
  s: string;
begin
  d := glGauge.Engine;
  if d = nil then
    Exit;
  d.ViewOptions := [];
  { The source rectangle passed to DrawTile is the tile itself, so the backdrop
    covers the whole surface instead of one small block in a corner. }
  d.DrawTile(FBackdrop, FBackdrop.BoundsRectV2, 1.0);

  sr := d.ScreenRect;
  W := sr[1, 0];
  H := sr[1, 1];

  textCol := DEColor(0.92, 0.93, 0.95, 1);
  dimCol := DEColor(0.56, 0.60, 0.66, 1);
  okCol := DEColor(0.30, 0.85, 0.45, 1);
  badCol := DEColor(0.95, 0.35, 0.30, 1);
  warnCol := DEColor(0.98, 0.76, 0.25, 1);

  { header }
  d.DrawText('SAM3 service telemetry', 22, RectV2(24, 14, W - 24, 46),
    textCol, False);
  d.DrawText('endpoint ' + Sam3_Endpoint + '   |   probe #' +
    IntToStr(FProbe_Count) + '   |   ' + IntToStr(FHist_Count) + ' sample(s)',
    13, RectV2(24, 48, W - 24, 68), dimCol, False);

  { lamp }
  if FTel.Valid and FTel.Ok then
    lampCol := okCol
  else
    lampCol := badCol;
  d.FillEllipse(MakeVec2(TDEFloat(48), TDEFloat(108)), 14, lampCol);
  if FTel.Valid and FTel.Ok then
  begin
    if FTel.Busy then
      d.DrawText('ONLINE  /  BUSY', 24, RectV2(78, 92, W - 24, 126), warnCol,
        False)
    else
      d.DrawText('ONLINE  /  IDLE', 24, RectV2(78, 92, W - 24, 126), okCol,
        False);
  end
  else
    d.DrawText('OFFLINE', 24, RectV2(78, 92, W - 24, 126), badCol, False);

  if FTel.Valid and (not FTel.Ok) and (FTel.Error_ <> '') then
    d.DrawText('last error: ' + FTel.Error_, 13, RectV2(78, 128, W - 24, 148),
      badCol, False);

  { fact table, left column: label at x=24, value at 16% of the width }
  r := RectV2(24, 168, W * 0.52, 186);
  d.DrawText('service', 13, r, dimCol, False);
  d.DrawText(FTel.Service, 13, RectV2(W * 0.16, 168, W * 0.52, 186), textCol,
    False);

  r := RectV2(24, 196, W * 0.52, 214);
  d.DrawText('app', 13, r, dimCol, False);
  d.DrawText(FTel.App, 13, RectV2(W * 0.16, 196, W * 0.52, 214), textCol, False);

  r := RectV2(24, 224, W * 0.52, 242);
  d.DrawText('listen', 13, r, dimCol, False);
  d.DrawText(FTel.Listen, 13, RectV2(W * 0.16, 224, W * 0.52, 242), textCol,
    False);

  r := RectV2(24, 252, W * 0.52, 270);
  d.DrawText('host', 13, r, dimCol, False);
  d.DrawText(FTel.Host, 13, RectV2(W * 0.16, 252, W * 0.52, 270), textCol,
    False);

  r := RectV2(24, 280, W * 0.52, 298);
  d.DrawText('model', 13, r, dimCol, False);
  s := ExtractFileName(FTel.Model);
  d.DrawText(s, 13, RectV2(W * 0.16, 280, W * 0.52, 298), textCol, False);

  r := RectV2(24, 308, W * 0.52, 326);
  d.DrawText('uptime', 13, r, dimCol, False);
  s := Format('%d s', [FTel.Uptime_S]);
  d.DrawText(s, 13, RectV2(W * 0.16, 308, W * 0.52, 326), textCol, False);

  r := RectV2(24, 336, W * 0.52, 354);
  d.DrawText('requests', 13, r, dimCol, False);
  s := IntToStr(FTel.Requests);
  d.DrawText(s, 13, RectV2(W * 0.16, 336, W * 0.52, 354), textCol, False);

  r := RectV2(24, 364, W * 0.52, 382);
  d.DrawText('last infer', 13, r, dimCol, False);
  s := Format('%d ms', [FTel.Last_Ms]);
  d.DrawText(s, 13, RectV2(W * 0.16, 364, W * 0.52, 382), textCol, False);

  { latency chart, right column }
  d.DrawText('sam3_info round trip ms per probe (oldest -> newest)', 13,
    RectV2(W * 0.54, 168, W - 24, 186), dimCol, False);

  chartL := W * 0.54;
  chartR := W - 24;
  chartT := 168 + 26;
  chartB := H - 40 - 10;
  cw := chartR - chartL;
  ch := chartB - chartT;
  baseY := chartT + ch;
  if (cw <= 8) or (ch <= 8) then
    Exit;

  d.FillBox(RectV2(chartL, baseY - 1, chartR, baseY), dimCol);

  n := FHist_Count;
  if n > C_Slots then
    n := C_Slots;
  vmax := 1;
  for i := 0 to n - 1 do
  begin
    idx := (FHist_Idx - n + i + C_History) mod C_History;
    v := FRtt_Hist[idx];
    if v > vmax then
      vmax := v;
  end;
  { A round trip on a local IPC pipe is 1-10 ms, so the ceiling is derived from
    the peak instead of being a fixed number: a fixed 100 s ceiling (the
    upstream choice, meant for 80 s inferences) would flatten every bar into an
    invisible line.  A 20% headroom plus a 50 ms floor keeps the axis stable
    enough to read between repaints. }
  vmax := Round(vmax * 1.2);
  if vmax < 50 then
    vmax := 50;

  { three-quarter grid lines so an empty chart still looks like a chart }
  for i := 1 to 3 do
  begin
    bh := ch * i / 4;
    d.FillBox(RectV2(chartL, baseY - bh, chartR, baseY - bh + 1),
      DEColor(0.30, 0.33, 0.38, 0.55));
  end;

  if n > 0 then
  begin
    bw := cw / C_Slots * 0.72;
    if bw < 3 then
      bw := 3;
    for i := 0 to n - 1 do
    begin
      idx := (FHist_Idx - n + i + C_History) mod C_History;
      v := FRtt_Hist[idx];
      bh := ch * v / vmax;
      if (v > 0) and (bh < 2) then
        bh := 2;
      if bh > 0 then
      begin
        x := Round(chartL + i * (cw / C_Slots));
        d.FillBox(RectV2(x, baseY - bh, x + bw, baseY),
          DEColor(0.35, 0.62, 0.95, 0.95));
      end;
    end;
    s := Format('peak %d ms   /   last %d ms   /   scale 0..%d ms',
      [vmax, FRtt_Hist[(FHist_Idx + C_History - 1) mod C_History], vmax]);
    d.DrawText(s, 12, RectV2(chartL, baseY + 6, chartR, baseY + 24), dimCol,
      False);
  end
  else
    d.DrawText('no samples yet - press [Probe once]', 13,
      RectV2(chartL, chartT + 10, chartR, chartT + 30), dimCol, False);

  d.Flush;
end;

{ --------------------------------------------------------------------------
  timer + auto driver
  -------------------------------------------------------------------------- }
procedure T313ServiceMonitorForm.Timer1Timer(Sender: TObject);
begin
  CheckThread;
  EnginePool.Progress();
  { First tick, after the window manager has laid the form out: log the layout
    and prove the anchors move the children on a resize. }
  if not FAudit_Done then
  begin
    FAudit_Done := True;
    Sam3AuditLayout(Self, 'window', FLog);
    Sam3AuditResize(Self, 'window', FLog);
  end;

  FLog.DrainTo(memoLog);

  if Pull_Telemetry then
    glGauge.InvalidateGL;

  { Keep the button honest about the poller state, including a poller started
    from Boot_Worker. }
  if FPoll_Running then
  begin
    if btnPoll.Caption <> C_Btn_Stop then
      btnPoll.Caption := C_Btn_Stop;
  end
  else if btnPoll.Caption <> C_Btn_Start then
    btnPoll.Caption := C_Btn_Start;

  if (not FBooted) and (FBoot_Error <> '') then
    Set_Status('服务出错，见运行日志');

  if FAuto and (FExit_At > 0) and (GetTickCount64 >= FExit_At) then
  begin
    FExit_At := 0;
    Log('auto: done, closing');
    Close;
  end;
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
