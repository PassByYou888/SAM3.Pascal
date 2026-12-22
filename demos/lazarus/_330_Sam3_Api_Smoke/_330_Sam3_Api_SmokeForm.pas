unit _330_Sam3_Api_SmokeForm;

{ Demo 330 - a deployment self check for the whole SAM3 chain (LCL port).

  What the user sees
    Six rows, each PASS or FAIL with its own wall clock and the service's own words
    when it fails.  The overlay returned by the rich request is drawn below, so a
    green table with a picture that makes sense is the whole answer to "does this
    machine run SAM3 at all".

  Why it is six checks and not one
    "The demo does not work" hides four different failures: the service is not up,
    the protocol or the model rejects the prompt, the artifact channel does not push,
    or the post processing layer breaks.  The order here is the order a deployment is
    verified, so the first FAIL names the layer and everything below it is suspect.

  What the port changed
    * TStopwatch -> GetTickCount64 per check
    * geometry check keeps the mask of check 5 and says "skipped" instead of
      pretending, when check 5 produced nothing
    * the rich prompt is written out field by field, with Want_Semantic off: this
      demo measures the artifact channel, and a 288x288 map would only add bytes
    * TPaintBox -> one TDrawEngine_OpenGL surface, render bound in code (OnRender is
      not a published property in this build, so it cannot live in the .lfm)
    * the deployment detail lines go through the shared kit logger, which writes
      CRLF and UTF-8 and never raises
    * Sam3_Boot -> Sam3BootOrLaunch, so a lone exe can start the service itself

  Files, all beside the exe: _330_Sam3_Api_Smoke_result.json, _run.log, _service.log,
  _screen.png. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Math, StrUtils, StdCtrls, ExtCtrls, Forms, Controls,
  Graphics, LCLType, LCLIntf,
  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Geometry,
  Sam3Port.Kit, Sam3Port.Audit;

const
  C_Demo_Prefix   = '_330_Sam3_Api_Smoke';
  C_Log_File      = '_330_Sam3_Api_Smoke_run.log';
  C_Shot_File     = '_330_Sam3_Api_Smoke_screen.png';
  C_Json_File     = '_330_Sam3_Api_Smoke_result.json';
  C_Check_Count   = 6;
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  { The post processing defaults this demo reports with.  Not tuned here: the check
    asks whether the layer runs, not what the best shape is. }
  C_Geo_Reduction = 0.75;
  C_Geo_Noise     = 32;

type
  TSmoke_Row = record
    Name: string;
    Detail: string;
    Ok: Boolean;
    Ms: Int64;
  end;

  T330ApiSmokeForm = class(TForm)
    pnlTop: TPanel;
    btnRun: TButton;
    lblStatus: TLabel;
    memoIntro: TMemo;
    pnlLog: TPanel;
    memoLog: TMemo;
    pnlResult: TPanel;
    glResult: TDrawEngine_OpenGL;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure btnRunClick(Sender: TObject);
    procedure glResultRender(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FRows: array of TSmoke_Row;
    FModel_Info: string;
    FTotal_Ms: Int64;
    FPassed: Integer;
    FRan: Boolean;
    FClient: TSam3_Client;
    FBoot_Started: Boolean;
    FBooted: Boolean;
    FBoot_Error: string;
    FBusy: Boolean;
    FAuto_Queued: Boolean;
    FRequest_Image: TBytes;
    FWorker_Preview: TMRaster;
    FWorker_Done: Boolean;
    FApplied: Boolean;
    FExit_At: UInt64;
    FFinished: Boolean;
    FAudit_Done: Boolean;
    FLog: TSam3PortLog;
    FDetail: string;
    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Smoke_Worker;
    procedure Add_Row(const AName, ADetail: string; AOk: Boolean; AMs: Int64);
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3ApiSmokeForm: T330ApiSmokeForm;

implementation

{$R *.lfm}

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

function Pass_Word(AOk: Boolean): string;
begin
  if AOk then
    Result := 'PASS'
  else
    Result := 'FAIL';
end;

function Pad_R(const S: string; N: Integer): string;
begin
  Result := S;
  while Length(Result) < N do
    Result := Result + ' ';
end;

function Pad_L(const S: string; N: Integer): string;
begin
  Result := S;
  while Length(Result) < N do
    Result := ' ' + Result;
end;

procedure T330ApiSmokeForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T330ApiSmokeForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

{ Records one check.  The PASS count lives here, so a check that is skipped shows
  up as "5 / 6" instead of quietly rounding up to success. }
procedure T330ApiSmokeForm.Add_Row(const AName, ADetail: string;
  AOk: Boolean; AMs: Int64);
var
  n: Integer;
begin
  n := Length(FRows);
  SetLength(FRows, n + 1);
  FRows[n].Name := AName;
  FRows[n].Detail := ADetail;
  FRows[n].Ok := AOk;
  FRows[n].Ms := AMs;
  if AOk then
    Inc(FPassed);
  Log(Format('[%s] %s  %d ms  %s', [Pass_Word(AOk), AName, AMs, ADetail]));
end;

procedure T330ApiSmokeForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：按部署验证的顺序跑六道检查——info / 文本 / 点 / 框 / 富提示掩膜 / 掩膜转几何。');
    memoIntro.Lines.Add('操作路径：不用填任何东西，直接点【开始自检】→ 六行 PASS/FAIL 逐层点名（--auto 时程序自己点这一次）。');
    memoIntro.Lines.Add('为什么要看：重建服务或换机器后，先跑这一页，哪一层坏了当场就能点名，不用靠猜。');
    memoIntro.Lines.Add('怎么看：每行 PASS 或 FAIL 加耗时；FAIL 行会给出服务端原话（超时、缺 artifact、协议错）。');
    memoIntro.Lines.Add('预期：六项全 PASS；CPU 上单次推理 40~115 s，整页 5~8 分钟（四次真实推理）。');
    memoIntro.Lines.Add('产物：result.json（逐项结果）+ 截图 + 日志；富提示那一步的叠加图显示在下方。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T330ApiSmokeForm.Show_Table;
var
  i: Integer;
  rows: TStringList;
begin
  rows := TStringList.Create;
  try
    rows.LineBreak := #13#10;
    if not FRan then
      rows.Add('本次没有跑完自检（服务未就绪或出错），详见下方日志。')
    else
      begin
        rows.Add(Format('自检结果：%d / %d 项 PASS，总耗时 %d ms',
          [FPassed, C_Check_Count, FTotal_Ms]));
        if FModel_Info <> '' then
          rows.Add('服务信息：model=' + FModel_Info);
        rows.Add('');
        rows.Add(Pad_R('结果', 6) + Pad_R('检查项', 22) + Pad_L('耗时', 10) + '  说明');
        for i := 0 to High(FRows) do
          rows.Add(Pad_R(Pass_Word(FRows[i].Ok), 6) + Pad_R(FRows[i].Name, 22) +
            Pad_L(IntToStr(FRows[i].Ms) + ' ms', 10) + '  ' + FRows[i].Detail);
        rows.Add('');
        rows.Add('读法：FAIL 在第 1 行是服务没起；在 2~4 行是协议或模型问题；');
        rows.Add('只有第 5 行 FAIL 说明 artifact 通道没通（flag 没置）；只有第 6 行 FAIL 是后处理层的问题。');
      end;

    memoIntro.Lines.BeginUpdate;
    try
      memoIntro.Lines.Clear;
      memoIntro.Lines.AddStrings(rows);
    finally
      memoIntro.Lines.EndUpdate;
    end;
    for i := 0 to rows.Count - 1 do
      if rows[i] <> '' then
        Log('table: ' + rows[i]);
  finally
    rows.Free;
  end;
end;

procedure T330ApiSmokeForm.FormCreate(Sender: TObject);
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _330  SAM3 API smoke test ===');

  FAuto := HasCmd('auto');

  FRan := False;
  FTotal_Ms := 0;
  FPassed := 0;
  FModel_Info := '';
  SetLength(FRows, 0);

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_330_smoke_client');
  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : six checks over info / text / point / box / mask / geometry');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log(Format('geometry    : reduction %.2f, noise %d px', [C_Geo_Reduction, C_Geo_Noise]));
  Log('auto mode   : ' + Str_Bool(FAuto));

  if not FileExists(Sam3SideFile('_data.jpg')) then
    begin
      Log('source image missing: ' + Sam3SideFile('_data.jpg'));
      Set_Status('缺少素材图: ' + C_Demo_Prefix + '_data.jpg');
      if FAuto then
        FExit_At := GetTickCount64 + 1200;
      Exit;
    end;
  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T330ApiSmokeForm.FormClose(Sender: TObject;
  var CloseAction: TCloseAction);
var
  guard: UInt64;
begin
  guard := GetTickCount64 + 5000;
  while FBusy and (GetTickCount64 < guard) do
    begin
      Application.ProcessMessages;
      Sleep(20);
    end;

  Log('closing demo, busy=' + Str_Bool(FBusy));
  Save_Exit_Files;

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  Sam3_Shutdown;

  EnginePool.Clear;
  DisposeObject([FBackdrop, FSource]);
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);

  FLog.CloseFile;
  FreeAndNil(FLog);
end;

procedure T330ApiSmokeForm.Load_Source_Image;
var
  err, img_path: string;
begin
  if FSource <> nil then
    FreeAndNil(FSource);
  img_path := Sam3SideFile('_data.jpg');
  FSource := Sam3_Raster_From_File(img_path, err);
  if FSource = nil then
    begin
      Log('source image failed: ' + err);
      Set_Status('缺少素材图: ' + ExtractFileName(img_path));
      if FAuto then
        FExit_At := GetTickCount64 + 1200;
      Exit;
    end;
  Log(Format('source image: %s (%dx%d)', [ExtractFileName(img_path),
    FSource.Width, FSource.Height]));
  Set_Status(Format('图片已载入 %dx%d', [FSource.Width, FSource.Height]));
end;

procedure T330ApiSmokeForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T330ApiSmokeForm.Boot_Worker;
begin
  if Sam3BootOrLaunch(FClient, Sam3_Endpoint, Sam3SideFile('_service.log'),
    60000, FDetail) then
    begin
      FBooted := True;
      Log('probe: ' + FDetail);
    end
  else
    begin
      FBoot_Error := FDetail;
      Log('probe failed: ' + FDetail);
    end;
end;

procedure T330ApiSmokeForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T330ApiSmokeForm.Start_Run;
begin
  if FBusy then
    Exit;
  if not FBooted then
    begin
      if FBoot_Error <> '' then
        Set_Status('服务未就绪: ' + FBoot_Error)
      else
        Set_Status('服务还在连接，请稍候...');
      Exit;
    end;
  if FSource = nil then
    begin
      Load_Source_Image;
      if FSource = nil then
        Exit;
    end;

  FRequest_Image := Sam3ReadFileBytes(Sam3SideFile('_data.jpg'));
  if Length(FRequest_Image) = 0 then
    begin
      Log('reading the source image returned nothing');
      Set_Status('读取素材图失败');
      Exit;
    end;

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FRan := False;
  FPassed := 0;
  SetLength(FRows, 0);
  Set_Status('正在跑六道检查...');
  Log(Format('request: start the %d checks', [C_Check_Count]));
  TCompute.RunM_NP(@Smoke_Worker);
end;

{ The six checks, in order.  Four of them are real inferences, so this runs for
  minutes on a CPU - which is why it is on a worker thread and why every row is
  logged as soon as it lands. }
procedure T330ApiSmokeForm.Smoke_Worker;
var
  t_check, t_all: UInt64;
  ok: Boolean;
  js, err: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  mask, overlay: TMRaster;
  mi, i, j: Integer;
  graph: T2DPolygonGraph;
  stats: TSam3_Geo_Stats;
begin
  err := '';
  t_all := GetTickCount64;

  { 1. info }
  t_check := GetTickCount64;
  ok := FClient.Query_Info(js);
  if ok and (Length(js) > 0) then
    begin
      i := Pos('"model":"', js);
      if i > 0 then
        begin
          j := PosEx('"', js, i + 9);
          if j > i then
            FModel_Info := StringReplace(Copy(js, i + 9, j - i - 9), '\\', '\',
              [rfReplaceAll])
          else
            FModel_Info := 'unparsed';
        end
      else
        FModel_Info := 'unparsed';
      Add_Row('sam3_info', 'model=' + FModel_Info + ', reply ' + IntToStr(Length(js)) +
        ' bytes', True, Int64(GetTickCount64 - t_check));
    end
  else
    Add_Row('sam3_info', 'no reply: ' + FClient.Last_Error, False,
      Int64(GetTickCount64 - t_check));

  { 2. text prompt }
  t_check := GetTickCount64;
  ok := FClient.Segment_Text('person', FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  if ok and job.Ok then
    Add_Row('sam3_text_segment', Format('person, %d instance(s)',
      [Length(job.Detections)]), True, Int64(GetTickCount64 - t_check))
  else if ok then
    Add_Row('sam3_text_segment', 'service error: ' + job.Error_, False,
      Int64(GetTickCount64 - t_check))
  else
    Add_Row('sam3_text_segment', 'transport failed: ' + FClient.Last_Error, False,
      Int64(GetTickCount64 - t_check));

  { 3. point prompt }
  t_check := GetTickCount64;
  ok := FClient.Segment_Point('0.50,0.50', FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  if ok and job.Ok then
    Add_Row('sam3_segment(point)', Format('point (0.50,0.50), %d instance(s)',
      [Length(job.Detections)]), True, Int64(GetTickCount64 - t_check))
  else if ok then
    Add_Row('sam3_segment(point)', 'service error: ' + job.Error_, False,
      Int64(GetTickCount64 - t_check))
  else
    Add_Row('sam3_segment(point)', 'transport failed: ' + FClient.Last_Error, False,
      Int64(GetTickCount64 - t_check));

  { 4. box prompt }
  t_check := GetTickCount64;
  ok := FClient.Segment_Box('0.10,0.10,0.90,0.90', FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  if ok and job.Ok then
    Add_Row('sam3_segment(box)', Format('box (0.1,0.1,0.9,0.9), %d instance(s)',
      [Length(job.Detections)]), True, Int64(GetTickCount64 - t_check))
  else if ok then
    Add_Row('sam3_segment(box)', 'service error: ' + job.Error_, False,
      Int64(GetTickCount64 - t_check))
  else
    Add_Row('sam3_segment(box)', 'transport failed: ' + FClient.Last_Error, False,
      Int64(GetTickCount64 - t_check));

  { 5. rich prompt with a mask artifact.  Want_Semantic stays off on purpose: this
       check is about the artifact channel, and the 288x288 map would only add
       bytes to a reply that already carries two PNGs. }
  t_check := GetTickCount64;
  p := Sam3_Default_Rich_Prompt;
  p.Text := 'person';
  p.Threshold := -1;
  p.Max_Keep := 1;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := True;
  p.Session_Mode := C_Sam3_Session_None;
  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout, C_Artifact_Wait, job);
  mask := nil;
  overlay := nil;
  if ok and job.Ok then
    begin
      mi := job.Find_Detection_Mask(0);
      if mi >= 0 then
        mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
      mi := job.Find_Artifact('overlay.png');
      if mi >= 0 then
        overlay := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
      if mask <> nil then
        Add_Row('sam3_rich(mask)', Format('mask %dx%d, %d artifact(s)',
          [mask.Width, mask.Height, Length(job.Artifacts)]), True,
          Int64(GetTickCount64 - t_check))
      else
        Add_Row('sam3_rich(mask)',
          'reply OK but det_0.mask.png is missing (flag not set?)', False,
          Int64(GetTickCount64 - t_check));
    end
  else if ok then
    Add_Row('sam3_rich(mask)', 'service error: ' + job.Error_, False,
      Int64(GetTickCount64 - t_check))
  else
    Add_Row('sam3_rich(mask)', 'transport failed: ' + FClient.Last_Error, False,
      Int64(GetTickCount64 - t_check));

  { 6. post processing: mask -> polygon graph.  Skipped honestly when check 5 gave
       nothing - a FAIL that says "skipped" is more useful than a fake PASS. }
  t_check := GetTickCount64;
  if mask <> nil then
    begin
      ok := Sam3_Geometry_From_Mask(mask, C_Geo_Reduction, C_Geo_Noise, graph, stats);
      if ok and stats.Valid then
        Add_Row('geometry', Format('vertices %d, holes %d, area %.0f px2',
          [stats.Vertices, stats.Holes, stats.Poly_Area]), True,
          Int64(GetTickCount64 - t_check))
      else
        Add_Row('geometry', 'mask to polygon failed', False,
          Int64(GetTickCount64 - t_check));
    end
  else
    Add_Row('geometry', 'no mask from the previous check, skipped', False,
      Int64(GetTickCount64 - t_check));

  if mask <> nil then
    DisposeObject([mask]);

  FTotal_Ms := Int64(GetTickCount64 - t_all);

  { The overlay becomes the preview; without it the empty pane keeps the earlier
    frame instead of a black hole. }
  if overlay = nil then
    FWorker_Preview := nil
  else
    FWorker_Preview := overlay;

  Log(Format('done: %d / %d PASS, total %d ms', [FPassed, C_Check_Count, FTotal_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T330ApiSmokeForm.glResultRender(Sender: TObject);
var
  d: TDrawEngine;
begin
  d := glResult.Engine;
  if d = nil then
    Exit;
  d.ViewOptions := [];
  Sam3PaintRaster(d, FPreview, d.ScreenRect, FBackdrop);
  d.Flush;
end;

procedure T330ApiSmokeForm.Timer1Timer(Sender: TObject);
begin
  CheckThread;
  EnginePool.Progress();

  if not FAudit_Done then
    begin
      FAudit_Done := True;
      Sam3AuditLayout(Self, 'window', FLog);
      Sam3AuditResize(Self, 'window', FLog);
    end;

  FLog.DrainTo(memoLog);

  if (not FBooted) and (FBoot_Error <> '') then
    begin
      if not FAuto_Queued then
        begin
          FAuto_Queued := True;
          Set_Status('服务出错: ' + FBoot_Error);
          if FAuto then
            FExit_At := GetTickCount64 + 800;
        end;
    end
  else if FBooted and (not FBusy) and (not FApplied) and (not FAuto_Queued) then
    begin
      Set_Status('服务就绪 - 可开始自检');
      if FAuto then
        begin
          FAuto_Queued := True;
          Start_Run;
        end;
    end;

  if FWorker_Done and (not FApplied) then
    begin
      FApplied := True;
      FBusy := False;
      if FPreview <> nil then
        FreeAndNil(FPreview);
      if FWorker_Preview <> nil then
        begin
          FPreview := FWorker_Preview;
          FWorker_Preview := nil;
        end;
      Show_Table;
      Set_Status(Format('自检完成：%d / %d PASS', [FPassed, C_Check_Count]));
      glResult.InvalidateGL;
    end;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1500;
      Log('auto mode: demo done, closing');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T330ApiSmokeForm.Save_Exit_Files;
var
  json: TStringList;
  i: Integer;
  detail: string;
begin
  if FRan then
    begin
      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "checks": %d,', [C_Check_Count]));
        json.Add(Format('  "passed": %d,', [FPassed]));
        json.Add(Format('  "model": "%s",', [FModel_Info]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add('  "rows": [');
        for i := 0 to High(FRows) do
          begin
            { A detail line is a sentence from the service; quotes and line breaks
              would break the JSON, so they are replaced, not escaped. }
            detail := StringReplace(FRows[i].Detail, '"', '''', [rfReplaceAll]);
            detail := StringReplace(detail, #13, ' ', [rfReplaceAll]);
            detail := StringReplace(detail, #10, ' ', [rfReplaceAll]);
            if i < High(FRows) then
              json.Add(Format('    {"name": "%s", "ok": %s, "ms": %d, "detail": "%s"},',
                [FRows[i].Name, Str_Bool(FRows[i].Ok), FRows[i].Ms, detail]))
            else
              json.Add(Format('    {"name": "%s", "ok": %s, "ms": %d, "detail": "%s"}',
                [FRows[i].Name, Str_Bool(FRows[i].Ok), FRows[i].Ms, detail]));
          end;
        json.Add('  ]');
        json.Add('}');
        if Sam3WriteFileText(Sam3SideFile('_result.json'), json.Text) then
          Log('result saved: ' + C_Json_File)
        else
          Log('the result could not be written');
      finally
        json.Free;
      end;
    end;

  if Sam3CaptureForm(Self, Sam3SideFile('_screen.png'), FDetail) then
    Log('screenshot saved: ' + C_Shot_File)
  else
    Log('screenshot failed: ' + FDetail);
  Log('=== demo _330 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
