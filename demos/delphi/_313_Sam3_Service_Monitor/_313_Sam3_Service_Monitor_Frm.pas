unit _313_Sam3_Service_Monitor_Frm;

{ ******************************************************************************
  Demo _313 - SAM3 service monitor.

  The inference demos (_310.._312) spend most of their life waiting, so they
  never show what the service itself is doing. This demo is the opposite: it
  polls the cheap "sam3_info" API every 700 ms and paints the answer with the Z
  draw engine, so the health of the service (alive / busy / request count /
  last inference latency) is visible at a glance.

  Everything on the panel is drawn by Z.DrawEngine; the form only owns the
  widgets declared in _313_Sam3_Service_Monitor_Frm.fmx.

  Command line:
    _313_Sam3_Service_Monitor.exe          interactive, poll only on demand
    _313_Sam3_Service_Monitor.exe --auto   boot, poll for ~9 s, screenshot, exit
  ****************************************************************************** }

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.SyncObjs, System.IOUtils, System.Diagnostics,
  {$IFDEF MSWINDOWS}Windows,{$ENDIF}
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.StdCtrls,
  FMX.Memo, FMX.Memo.Types, FMX.Objects, FMX.Controls.Presentation,
  FMX.ScrollBox,

  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.DrawEngine, Z.MemoryRaster,
  Z.DrawEngine.SlowFMX,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.FMX;

type
  { The parsed telemetry snapshot. Kept as a plain record so the UI thread can
    own a copy without touching the service object. }
  TSam3_Telemetry = record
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
    Error_: string;
    Stamp: UInt64;
  end;

  T_313_Sam3_Service_Monitor_Form = class(TForm)
    PanelTop: TPanel;
    BtnProbe: TButton;
    BtnPoll: TButton;
    LblStatus: TLabel;
    PanelLog: TPanel;
    MemoLog: TMemo;
    PanelBody: TPanel;
    BoxGauge: TPaintBox;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure BtnProbeClick(Sender: TObject);
    procedure BtnPollClick(Sender: TObject);
    procedure BoxGaugePaint(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FDraw: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FClient: TSam3_Client;
    FBoot_Started: Boolean;
    FBooted: Boolean;
    FBoot_Error: string;
    FShut: Boolean;

    { Telemetry shared with the poller threads. }
    FLock: TCriticalSection;
    FInfo_Json: string;
    FInfo_Tick: UInt64;
    FInfo_Ok: Boolean;
    FInfo_Err: string;
    FProbe_Count: Integer;

    { UI side copy, refreshed from FInfo_* by the timer. }
    FSeen_Tick: UInt64;
    FTel: TSam3_Telemetry;

    { Rolling history for the latency chart. }
    FReq_Hist: array [0 .. 59] of Integer;
    FLat_Hist: array [0 .. 59] of Integer;
    FHist_Idx: Integer;
    FHist_Count: Integer;
    FPrev_Requests: Int64;

    FExit_At: UInt64;
    FPoll_Running: Boolean;
    FPoll_Workers: Integer;

    FLog_Lock: TCriticalSection;
    FLog_Buffer: TStringList;
    FLog_File: TStringList;
    FLog_Path: string;
    FShot_Path: string;

    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Poller;
    procedure Poll_Worker;
    procedure Probe_Once;
    function Pull_Telemetry: Boolean;
    procedure Push_History(const T: TSam3_Telemetry);
    procedure Save_Exit_Files;
  public
  end;

var
  _313_Sam3_Service_Monitor_Form: T_313_Sam3_Service_Monitor_Form;

implementation

{$R *.fmx}

const
  C_Log_File = '_313_Sam3_Service_Monitor_run.log';
  C_Shot_File = '_313_Sam3_Service_Monitor_screen.png';
  C_Poll_Interval = 700;

function Demo_Dir: string;
begin
  Result := IncludeTrailingPathDelimiter(Sam3_Exe_Dir);
end;

{ --------------------------------------------------------------------------
  tiny JSON token reader

  The info answer is a flat object of strings / numbers / booleans produced by
  the service itself, so a full JSON parser would be overkill here. These four
  readers only have to survive that flat shape.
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
  { skip blanks and the colon; CharInSet keeps the WideChar comparison honest }
  while (p <= Length(J)) and CharInSet(J[p], [' ', ':', #9]) do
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
      while (q <= Length(J)) and
        (not CharInSet(J[q], [',', '}', ' ', #9, #13, #10])) do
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
procedure T_313_Sam3_Service_Monitor_Form.Log(const S: string);
var
  line: string;
begin
  line := FormatDateTime('hh:nn:ss.zzz', Now) + '  ' + S;
  FLog_Lock.Enter;
  try
    if FLog_Buffer.Count < 4000 then
      FLog_Buffer.Add(line);
    FLog_File.Add(line);
    try
      FLog_File.SaveToFile(FLog_Path);
    except
    end;
  finally
    FLog_Lock.Leave;
  end;
end;

procedure T_313_Sam3_Service_Monitor_Form.Flush_Log_To_Memo;
var
  i: Integer;
begin
  if FLog_Buffer.Count = 0 then
    Exit;
  FLog_Lock.Enter;
  try
    MemoLog.BeginUpdate;
    try
      for i := 0 to FLog_Buffer.Count - 1 do
        MemoLog.Lines.Add(FLog_Buffer[i]);
      FLog_Buffer.Clear;
      while MemoLog.Lines.Count > 600 do
        MemoLog.Lines.Delete(0);
    finally
      MemoLog.EndUpdate;
    end;
  finally
    FLog_Lock.Leave;
  end;
  MemoLog.GoToTextEnd;
end;

procedure T_313_Sam3_Service_Monitor_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T_313_Sam3_Service_Monitor_Form.FormCreate(Sender: TObject);
var
  i: Integer;
  missing: string;
begin
  FLog_Lock := TCriticalSection.Create;
  FLog_Buffer := TStringList.Create;
  FLog_File := TStringList.Create;
  FLog_File.LineBreak := #13#10;
  FLock := TCriticalSection.Create;

  FLog_Path := Demo_Dir + C_Log_File;
  FShot_Path := Demo_Dir + C_Shot_File;

  FAuto := False;
  for i := 1 to ParamCount do
    if SameText(ParamStr(i), '--auto') then
      FAuto := True;

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(18, 20, 24));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_313_monitor_client');

  for i := 0 to 59 do
    begin
      FReq_Hist[i] := 0;
      FLat_Hist[i] := 0;
    end;
  FHist_Idx := 0;
  FHist_Count := 0;
  FPrev_Requests := -1;
  FTel.Valid := False;
  FTel.Error_ := '';

  Log('=== 演示 _313  SAM3 服务监视 ===');

  Log('演示作用：轮询 sam3_info 画实时仪表盘，证明服务是常驻进程、随时可问，并给出端到端延迟，不消耗 GPU 推理。');

  Log('操作：启动即自动轮询；可调刷新间隔，看延迟柱状图与状态字段。');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  if Sam3_Service_Files_Present(missing) then
    Log('部署检查    : 通过')
  else
    Log('部署检查    : 缺少 ' + missing);
  Log('服务程序    : ' + Sam3_Service_Exe_Path);
  if FAuto then
    Log('模式        : 自动（轮询后退出）')
  else
    Log('模式        : 交互');

  Set_Status('正在连接 SAM3 服务...');
  Start_Boot_Worker;
end;

procedure T_313_Sam3_Service_Monitor_Form.FormClose(Sender: TObject;
  var Action: TCloseAction);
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

  Log('关闭演示，轮询线程=' + IntToStr(FPoll_Workers));
  Save_Exit_Files;

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  { Monitor demo: it only probes, so releasing the framework here also lets the
    service see its last peer disappear and run its own idle shutdown. }
  Sam3_Shutdown;

  EnginePool.Clear;
  DisposeObject([FDraw, FBackdrop]);

  FLog_Lock.Enter;
  try
    try
      FLog_File.SaveToFile(FLog_Path);
    except
    end;
  finally
    FLog_Lock.Leave;
  end;
  FreeAndNil(FLog_File);
  FreeAndNil(FLog_Buffer);
  FreeAndNil(FLog_Lock);
  FreeAndNil(FLock);
end;

procedure T_313_Sam3_Service_Monitor_Form.Save_Exit_Files;
begin
  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _313 结束 ===');
end;

{ --------------------------------------------------------------------------
  boot
  -------------------------------------------------------------------------- }
procedure T_313_Sam3_Service_Monitor_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_313_Sam3_Service_Monitor_Form.Boot_Worker;
var
  err: string;
  t0: UInt64;
begin
  t0 := GetTickCount64;
  Log('探测: 端点 ' + Sam3_Endpoint);
  if Sam3BootOrLaunch(FClient, Sam3_Endpoint, err) then
    begin
      FBooted := True;
      Log('探测: ' + Sam3_Boot_Note);
      Log(Format('探测: 就绪，用时 %d ms', [GetTickCount64 - t0]));
      { One immediate probe so the panel is never empty. }
      Probe_Once;
      if FAuto then
        begin
          Start_Poller;
          FExit_At := GetTickCount64 + 9000;
        end;
    end
  else
    begin
      FBoot_Error := err;
      Log('探测失败: ' + err);
      if FAuto then
        FExit_At := GetTickCount64 + 1500;
    end;
end;

{ --------------------------------------------------------------------------
  polling
  -------------------------------------------------------------------------- }
procedure T_313_Sam3_Service_Monitor_Form.BtnPollClick(Sender: TObject);
begin
  if FPoll_Running then
    begin
      FPoll_Running := False;
      BtnPoll.Text := '开始轮询';
      Set_Status('轮询已停止');
      Log('轮询: 请求停止');
      Exit;
    end;
  if not FBooted then
    begin
      if FBoot_Error <> '' then
        Set_Status('服务未就绪: ' + FBoot_Error)
      else
        Set_Status('服务还在启动，请稍候...');
      Exit;
    end;
  Start_Poller;
end;

procedure T_313_Sam3_Service_Monitor_Form.Start_Poller;
begin
  if FPoll_Running then
    Exit;
  FPoll_Running := True;
  BtnPoll.Text := '停止轮询';
  Set_Status('轮询间隔 ' + IntToStr(C_Poll_Interval) + ' ms');
  Log('轮询: 开始');
  TCompute.RunM_NP(Poll_Worker);
end;

procedure T_313_Sam3_Service_Monitor_Form.Poll_Worker;
var
  j: string;
  ok: Boolean;
begin
  AtomicIncrement(FPoll_Workers);
  try
    Log('轮询: 线程已启动');
    while FPoll_Running and (not FShut) do
      begin
        ok := FClient.Query_Info(j);
        FLock.Enter;
        try
          FInfo_Ok := ok;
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
          Log('轮询: 查询失败 - ' + FClient.Last_Error);
        Sleep(C_Poll_Interval);
      end;
    Log('轮询: 线程结束');
  finally
    AtomicDecrement(FPoll_Workers);
  end;
end;

procedure T_313_Sam3_Service_Monitor_Form.BtnProbeClick(Sender: TObject);
begin
  if not FBooted then
    begin
      if FBoot_Error <> '' then
        Set_Status('服务未就绪: ' + FBoot_Error)
      else
        Set_Status('服务还在启动，请稍候...');
      Exit;
    end;
  Log('探测: 手动请求');
  TCompute.RunM_NP(Probe_Once);
end;

procedure T_313_Sam3_Service_Monitor_Form.Probe_Once;
var
  j: string;
  ok: Boolean;
begin
  ok := FClient.Query_Info(j);
  FLock.Enter;
  try
    FInfo_Ok := ok;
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
    Log('探测: 失败 - ' + FClient.Last_Error);
end;

{ Moves the newest raw answer into FTel. Returns True when something new was
  consumed, so the timer knows whether to repaint. }
function T_313_Sam3_Service_Monitor_Form.Pull_Telemetry: Boolean;
var
  j, e: string;
  tick: UInt64;
  ok: Boolean;
begin
  Result := False;  FLock.Enter;
  try
    if FInfo_Tick = FSeen_Tick then
      Exit;
    tick := FInfo_Tick;
    ok := FInfo_Ok;
    j := FInfo_Json;
    e := FInfo_Err;
  finally
    FLock.Leave;
  end;

  FSeen_Tick := tick;
  FTel.Valid := True;
  FTel.Stamp := tick;
  FTel.Ok := ok;
  FTel.Error_ := e;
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
          Log(Format('信息: 请求=%d 忙=%s 运行=%ds 上次=%dms',
            [FTel.Requests, BoolToStr(FTel.Busy, True), FTel.Uptime_S,
            FTel.Last_Ms]));
          FPrev_Requests := FTel.Requests;
        end;
      Set_Status(Format('在线 - 已处理 %d 个请求，忙=%s',
        [FTel.Requests, BoolToStr(FTel.Busy, True)]));
    end
  else
    Set_Status('探测失败: ' + FTel.Error_);

  Result := True;
end;

procedure T_313_Sam3_Service_Monitor_Form.Push_History(const T: TSam3_Telemetry);
begin
  FReq_Hist[FHist_Idx] := Integer(T.Requests);
  FLat_Hist[FHist_Idx] := Integer(T.Last_Ms);
  FHist_Idx := (FHist_Idx + 1) mod 60;
  if FHist_Count < 60 then
    Inc(FHist_Count);
end;

{ --------------------------------------------------------------------------
  painting - the whole dashboard is Z.DrawEngine work
  -------------------------------------------------------------------------- }
procedure T_313_Sam3_Service_Monitor_Form.BoxGaugePaint(Sender: TObject);
var
  d: TDrawEngine;
  sr: TDERect;
  W, H: TDEFloat;
  lampCol, textCol, dimCol, okCol, badCol, warnCol: TDEColor;
  lamp: TDEVec;
  r: TDERect;
  chart: TDERect;
  i, n, idx, v, vmax, bw, x: Integer;
  cw, ch, baseY, bh: TDEFloat;
  s: string;
begin
  FDraw.SetSurface(BoxGauge.Canvas, BoxGauge);
  d := DrawPool(BoxGauge, FDraw);
  d.ViewOptions := [];
  d.DrawTile(FBackdrop, FBackdrop.BoundsRectV2, 1.0);

  sr := d.ScreenRect;
  W := sr[1][0];
  H := sr[1][1];

  textCol := DEColor(0.92, 0.93, 0.95, 1);
  dimCol := DEColor(0.56, 0.60, 0.66, 1);
  okCol := DEColor(0.30, 0.85, 0.45, 1);
  badCol := DEColor(0.95, 0.35, 0.30, 1);
  warnCol := DEColor(0.98, 0.76, 0.25, 1);

  { header }
  d.DrawText('SAM3 service telemetry', TDEFloat(22), DERect(24, 14, W - 24, 46),
    textCol, False);
  d.DrawText('endpoint ' + Sam3_Endpoint + '   |   probe #' +
    IntToStr(FProbe_Count) + '   |   ' + IntToStr(FHist_Count) + ' sample(s)',
    TDEFloat(13), DERect(24, 48, W - 24, 68), dimCol, False);

  { lamp }
  if FTel.Valid and FTel.Ok then
    lampCol := okCol
  else
    lampCol := badCol;
  lamp := MakeVec2(TDEFloat(48), TDEFloat(108));
  d.FillEllipse(lamp, TDEFloat(14), lampCol);
  if FTel.Valid and FTel.Ok then
    begin
      if FTel.Busy then
        begin
          s := 'ONLINE  /  BUSY';
          d.DrawText(s, TDEFloat(24), DERect(78, 92, W - 24, 126), warnCol, False);
        end
      else
        begin
          s := 'ONLINE  /  IDLE';
          d.DrawText(s, TDEFloat(24), DERect(78, 92, W - 24, 126), okCol, False);
        end;
    end
  else
    d.DrawText('OFFLINE', TDEFloat(24), DERect(78, 92, W - 24, 126), badCol, False);

  if FTel.Valid and (not FTel.Ok) and (FTel.Error_ <> '') then
    d.DrawText('last error: ' + FTel.Error_, TDEFloat(13),
      DERect(78, 128, W - 24, 148), badCol, False);

  { fact table, left column }
  r := DERect(24, 168, W * 0.52, 186);
  d.DrawText('service', TDEFloat(13), r, dimCol, False);
  d.DrawText(FTel.Service, TDEFloat(13), DERect(W * 0.16, 168, W * 0.52, 186),
    textCol, False);

  r := DERect(24, 196, W * 0.52, 214);
  d.DrawText('app', TDEFloat(13), r, dimCol, False);
  d.DrawText(FTel.App, TDEFloat(13), DERect(W * 0.16, 196, W * 0.52, 214),
    textCol, False);

  r := DERect(24, 224, W * 0.52, 242);
  d.DrawText('listen', TDEFloat(13), r, dimCol, False);
  d.DrawText(FTel.Listen, TDEFloat(13), DERect(W * 0.16, 224, W * 0.52, 242),
    textCol, False);

  r := DERect(24, 252, W * 0.52, 270);
  d.DrawText('host', TDEFloat(13), r, dimCol, False);
  d.DrawText(FTel.Host, TDEFloat(13), DERect(W * 0.16, 252, W * 0.52, 270),
    textCol, False);

  r := DERect(24, 280, W * 0.52, 298);
  d.DrawText('model', TDEFloat(13), r, dimCol, False);
  s := ExtractFileName(FTel.Model);
  d.DrawText(s, TDEFloat(13), DERect(W * 0.16, 280, W * 0.52, 298), textCol,
    False);

  r := DERect(24, 308, W * 0.52, 326);
  d.DrawText('uptime', TDEFloat(13), r, dimCol, False);
  s := Format('%d s', [FTel.Uptime_S]);
  d.DrawText(s, TDEFloat(13), DERect(W * 0.16, 308, W * 0.52, 326), textCol,
    False);

  r := DERect(24, 336, W * 0.52, 354);
  d.DrawText('requests', TDEFloat(13), r, dimCol, False);
  s := IntToStr(FTel.Requests);
  d.DrawText(s, TDEFloat(13), DERect(W * 0.16, 336, W * 0.52, 354), textCol,
    False);

  r := DERect(24, 364, W * 0.52, 382);
  d.DrawText('last infer', TDEFloat(13), r, dimCol, False);
  s := Format('%d ms', [FTel.Last_Ms]);
  d.DrawText(s, TDEFloat(13), DERect(W * 0.16, 364, W * 0.52, 382), textCol,
    False);

  { latency chart, right column }
  chart := DERect(W * 0.54, 168, W - 24, H - 40);
  d.DrawText('last_ms per probe (oldest -> newest)', TDEFloat(13),
    DERect(W * 0.54, 168, W - 24, 186), dimCol, False);

  chart[0][1] := chart[0][1] + 26;
  chart[1][1] := chart[1][1] - 10;
  cw := chart[1][0] - chart[0][0];
  ch := chart[1][1] - chart[0][1];
  { chart[0][1] is top, chart[1][1] is bottom of the plot area }
  baseY := chart[0][1] + ch;
  d.FillBox(DERect(chart[0][0], baseY - 1, chart[1][0], baseY), TDEFloat(0),
    dimCol);

  { Bars are laid out on fixed 40 slots, not on the sample count: with one or
    two samples a "fill the width" layout would paint a solid block instead of a
    chart, which reads as a rendering bug at first glance. }
  n := FHist_Count;
  if n > 40 then
    n := 40;
  vmax := 1;
  for i := 0 to n - 1 do
    begin
      idx := (FHist_Idx - n + i + 60) mod 60;
      v := FLat_Hist[idx];
      if v > vmax then
        vmax := v;
    end;
  { Latency is an absolute number: keep a 100 s ceiling so an idle service with
    one recorded inference does not look like a graph that always maxes out. }
  if vmax < 100000 then
    vmax := 100000;

  { three-quarter grid lines so an empty chart still looks like a chart }
  for i := 1 to 3 do
    begin
      bh := ch * i / 4;
      d.FillBox(DERect(chart[0][0], baseY - bh, chart[1][0], baseY - bh + 1),
        TDEFloat(0), DEColor(0.30, 0.33, 0.38, 0.55));
    end;

  if n > 0 then
    begin
      bw := Round(cw / 40 * 0.72);
      if bw < 3 then
        bw := 3;
      for i := 0 to n - 1 do
        begin
          idx := (FHist_Idx - n + i + 60) mod 60;
          v := FLat_Hist[idx];
          bh := ch * v / vmax;
          if (v > 0) and (bh < 2) then
            bh := 2;
          if bh > 0 then
            begin
              x := Round(chart[0][0] + i * (cw / 40));
              d.FillBox(DERect(x, baseY - bh, x + bw, baseY), TDEFloat(0),
                DEColor(0.35, 0.62, 0.95, 0.95));
            end;
        end;
      s := Format('peak %d ms   /   last %d ms   /   scale 0..%d ms',
        [vmax, FLat_Hist[(FHist_Idx + 59) mod 60], vmax]);
      d.DrawText(s, TDEFloat(12), DERect(chart[0][0], baseY + 6, chart[1][0],
        baseY + 24), dimCol, False);
    end
  else
    d.DrawText('no samples yet - press Start poll', TDEFloat(13),
      DERect(chart[0][0], chart[0][1] + 10, chart[1][0], chart[0][1] + 30),
      dimCol, False);

  d.Flush;
end;

{ --------------------------------------------------------------------------
  timer + auto driver
  -------------------------------------------------------------------------- }
procedure T_313_Sam3_Service_Monitor_Form.Timer1Timer(Sender: TObject);
begin
  Flush_Log_To_Memo;
  if Pull_Telemetry then
    BoxGauge.Repaint;

  if (not FBooted) and (FBoot_Error <> '') then
    begin
      Set_Status('服务出错: ' + FBoot_Error);
      if FAuto then
        BoxGauge.Repaint;
    end;

  if FAuto and (FExit_At > 0) and (GetTickCount64 >= FExit_At) then
    begin
      FExit_At := 0;
      Log('自动: 完成，即将关闭');
      Close;
    end;
end;

end.
