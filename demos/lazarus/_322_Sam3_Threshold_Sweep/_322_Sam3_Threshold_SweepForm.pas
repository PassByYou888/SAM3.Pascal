unit _322_Sam3_Threshold_SweepForm;

{ Demo 322 - confidence threshold sweep (Lazarus / LCL port).

  What the user sees
    A normalized point, five thresholds, five full rich requests.  Each row of the
    table is one threshold: instances kept, best score, total mask pixels, that
    as a percentage of the frame, the service's inference time, and a 30-cell bar
    so two rows of different magnitude are still comparable by eye.  The middle
    threshold is rendered on the left, because that is the row a reader is most
    likely to trust.

  Why the table is the deliverable
    The SAM3 answer is a score per instance and the threshold decides which ones
    survive.  Moving it is not a cosmetic knob: the same point at 0.10 can keep a
    dozen overlapping proposals (mask pixels can exceed the frame, they overlap)
    and at 0.30 keep three.  Numbers first, picture second.

  Upstream text corrected
    The FMX original's header comment speaks of 0.30..0.70 and the status line
    writes "0.30 ... 0.70", but the constant table sweeps 0.10..0.30.  The port
    follows the CONSTANT TABLE and the intro/status text now say 0.10..0.30, so
    the window cannot contradict what was measured.

  What the port changed
    * TPaintBox + TDrawEngineInterface_FMX -> TDrawEngine_OpenGL, render event
      bound in FormCreate, class registered in initialization
    * TStopwatch -> GetTickCount64
    * the intro memo is 200 px tall instead of 130: nine lines of table at 12 pt
      measure 189 px, and a table that needs scrolling hides its own last rows
    * every text measured (labels AutoSize=False, memo in Consolas) so CJK and
      the fixed-width table do not clip or drift

  Files, all beside the exe:
    _322_Sam3_Threshold_Sweep_data.jpg     in
    _322_Sam3_Threshold_Sweep_mid.png      the 0.20 overlay
    _322_Sam3_Threshold_Sweep_result.json  all five rows
    _322_Sam3_Threshold_Sweep_run.log      log
    _322_Sam3_Threshold_Sweep_service.log  service stdout, when launched here
    _322_Sam3_Threshold_Sweep_screen.png   screenshot taken by the program }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Math, StdCtrls, ExtCtrls, Forms, Controls, Graphics,
  LCLType, LCLIntf,
  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime,
  Sam3Port.Kit, Sam3Port.Audit;

const
  C_Demo_Prefix   = '_322_Sam3_Threshold_Sweep';
  C_Data_File     = '_322_Sam3_Threshold_Sweep_data.jpg';
  C_Log_File      = '_322_Sam3_Threshold_Sweep_run.log';
  C_Shot_File     = '_322_Sam3_Threshold_Sweep_screen.png';
  C_Json_File     = '_322_Sam3_Threshold_Sweep_result.json';
  C_Out_File      = '_322_Sam3_Threshold_Sweep_mid.png';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 4000;
  C_Count         = 5;
  C_Mid           = 2;

  { The five thresholds are the whole point of the demo, so they are named once
    here instead of being scattered through the worker. }
  C_Thr: array [0 .. C_Count - 1] of Single = (0.10, 0.15, 0.20, 0.25, 0.30);

type
  T322ThresholdSweepForm = class(TForm)
    pnlTop: TPanel;
    lblWords: TLabel;
    edWords: TEdit;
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
    FAutoPrompt: string;
    FPoint_X: Single;
    FPoint_Y: Single;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FMs: array [0 .. 4] of Int64;
    FInfer_Ms: array [0 .. 4] of Int64;
    FDet: array [0 .. 4] of Integer;
    FMask_Px: array [0 .. 4] of Int64;
    FScore: array [0 .. 4] of Single;
    FRan: array [0 .. 4] of Boolean;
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
    procedure Point_From_Edit;
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Sweep_Worker;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3ThresholdSweepForm: T322ThresholdSweepForm;

implementation

{$R *.lfm}

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

procedure T322ThresholdSweepForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T322ThresholdSweepForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T322ThresholdSweepForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：在同一个点上给出同一个点提示，把置信度阈值从 0.10 扫到 0.30，五档各跑一次真实分割。');
    memoIntro.Lines.Add('操作路径：在「提示点 x,y」里填归一化坐标（如 0.62,0.42）→ 点【开始扫描】→ 表格每行一档阈值，看实例数、掩膜像素、占比、耗时怎么变。');
    memoIntro.Lines.Add('为什么要看：点提示会给出一整批候选（proposal），阈值决定留下几个、各自多大。阈值抬高先砍弱候选，再砍细节，不是换个数字那么简单。');
    memoIntro.Lines.Add('怎么看：左边是中间档（0.20）的叠加图；表格每行是一档，列出实例数、最高置信度、掩膜像素、占画面比例、服务端推理耗时。');
    memoIntro.Lines.Add('产物：中间档叠加图 PNG + 结果 JSON（含五档全部数值），可直接贴进方案文档。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

{ The table.  Mask pixels are a SUM over instances, and point proposals overlap,
  so the share of the frame can pass 100% - that is stated under the table
  instead of being silently clamped. }
procedure T322ThresholdSweepForm.Show_Table;
var
  i: Integer;
  total_px, max_px: Int64;
  pct, base_pct: Double;
  bar: string;
  n: Integer;
  rows: TStringList;
begin
  if FSource = nil then
    Exit;
  total_px := Int64(FSource.Width) * Int64(FSource.Height);
  if total_px <= 0 then
    total_px := 1;
  max_px := 1;
  for i := 0 to C_Count - 1 do
    if FMask_Px[i] > max_px then
      max_px := FMask_Px[i];

  rows := TStringList.Create;
  try
    rows.LineBreak := #13#10;
    rows.Add(Format('提示点 (%.3f, %.3f)  服务端 CPU 推理  画面 %dx%d',
      [FPoint_X, FPoint_Y, FSource.Width, FSource.Height]));
    rows.Add('阈值   实例  最高分   掩膜像素   占画面   推理ms  面积条');
    for i := 0 to C_Count - 1 do
      begin
        if not FRan[i] then
          begin
            rows.Add(Format('%.2f   --     --       --        --       --       （未跑成）',
              [C_Thr[i]]));
            Continue;
          end;
        pct := FMask_Px[i] * 100.0 / total_px;
        n := Round(FMask_Px[i] * 30 / max_px);
        if n < 0 then
          n := 0;
        bar := StringOfChar('|', n);
        rows.Add(Format('%.2f  %5d  %.4f  %9d  %7.2f%%  %6d  %s',
          [C_Thr[i], FDet[i], FScore[i], FMask_Px[i], pct, FInfer_Ms[i], bar]));
      end;
    rows.Add('');
    if FRan[0] and (FMask_Px[0] > 0) then
      base_pct := FMask_Px[0] * 100.0 / total_px
    else
      base_pct := 0;
    rows.Add(Format('参考：最低档 0.10 覆盖 %.2f%% 画面；最高档 0.30 只剩 %.2f%%。',
      [base_pct, FMask_Px[C_Count - 1] * 100.0 / total_px]));
    rows.Add('说明：掩膜像素 = 所有实例掩膜面积之和；点提示的候选彼此重叠，所以占比可能超过 100%。');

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

{ "x,y" normalized.  Anything unparsable falls back to the frame centre, and both
  coordinates are clamped: a point outside the image would be a wasted 90 s
  inference. }
procedure T322ThresholdSweepForm.Point_From_Edit;
var
  s, a, b: string;
  p: Integer;
  x, y: Double;
begin
  s := Trim(edWords.Text);
  p := Pos(',', s);
  if p > 0 then
    begin
      a := Trim(Copy(s, 1, p - 1));
      b := Trim(Copy(s, p + 1, MaxInt));
    end
  else
    begin
      a := '';
      b := '';
    end;
  x := 0.5;
  y := 0.5;
  if (a <> '') and (b <> '') then
    begin
      x := StrToFloatDef(a, 0.5);
      y := StrToFloatDef(b, 0.5);
    end;
  if x < 0 then
    x := 0;
  if x > 1 then
    x := 1;
  if y < 0 then
    y := 0;
  if y > 1 then
    y := 1;
  FPoint_X := x;
  FPoint_Y := y;
end;

procedure T322ThresholdSweepForm.FormCreate(Sender: TObject);
var
  i: Integer;
  img_path: string;
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _322  SAM3 threshold sweep ===');

  FAuto := HasCmd('auto');
  FAutoPrompt := CmdValue('auto', '0.50,0.50');
  edWords.Text := FAutoPrompt;
  Point_From_Edit;

  for i := 0 to C_Count - 1 do
    begin
      FMs[i] := 0;
      FInfer_Ms[i] := 0;
      FDet[i] := 0;
      FMask_Px[i] := 0;
      FScore[i] := 0;
      FRan[i] := False;
    end;

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_322_threshold_client');
  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : five thresholds, one point, mask pixels counted per row');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log(Format('point       : %.3f, %.3f (normalized)', [FPoint_X, FPoint_Y]));
  Log('thresholds  : 0.10 / 0.15 / 0.20 / 0.25 / 0.30');
  Log('auto mode   : ' + Str_Bool(FAuto));

  img_path := Sam3SideFile('_data.jpg');
  if not FileExists(img_path) then
    begin
      Log('source image missing: ' + img_path);
      Set_Status('缺少素材图: ' + ExtractFileName(img_path));
      Exit;
    end;
  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T322ThresholdSweepForm.FormClose(Sender: TObject;
  var CloseAction: TCloseAction);
var
  guard: UInt64;
begin
  { five inferences may be in flight when a human closes the window; wait five
    seconds, then leave - the service keeps running on purpose }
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

procedure T322ThresholdSweepForm.Load_Source_Image;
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
      Exit;
    end;
  Log(Format('source image: %s (%dx%d)', [ExtractFileName(img_path),
    FSource.Width, FSource.Height]));
  Set_Status(Format('图片已载入 %dx%d', [FSource.Width, FSource.Height]));
end;

procedure T322ThresholdSweepForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T322ThresholdSweepForm.Boot_Worker;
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

procedure T322ThresholdSweepForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T322ThresholdSweepForm.Start_Run;
var
  i: Integer;
  img_path: string;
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

  Point_From_Edit;
  img_path := Sam3SideFile('_data.jpg');
  FRequest_Image := Sam3ReadFileBytes(img_path);
  if Length(FRequest_Image) = 0 then
    begin
      Log('reading the source image returned nothing: ' + img_path);
      Set_Status('读取素材图失败');
      Exit;
    end;

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  for i := 0 to C_Count - 1 do
    begin
      FRan[i] := False;
      FMs[i] := 0;
      FInfer_Ms[i] := 0;
      FDet[i] := 0;
      FMask_Px[i] := 0;
      FScore[i] := 0;
    end;

  Set_Status('正在扫五个阈值...');
  Log(Format('sweep: point (%.3f, %.3f) thresholds 0.10/0.15/0.20/0.25/0.30',
    [FPoint_X, FPoint_Y]));
  TCompute.RunM_NP(@Sweep_Worker);
end;

{ Five rich requests on the same point, no session reuse: the point of the demo
  is that each threshold is a fresh, independent decode of the same evidence.
  Max_Keep stays 0 so the service reports every instance it believes in - that
  count is the measurement. }
procedure T322ThresholdSweepForm.Sweep_Worker;
var
  i, k: Integer;
  p: TSam3_Rich_Prompt;
  job, last: TSam3_Job;
  t0: UInt64;
  ok: Boolean;
  err: string;
  composed: TMRaster;
  px: Int64;
  best: Single;
begin
  composed := nil;
  last.Ok := False;
  for i := 0 to C_Count - 1 do
    begin
      p := Sam3_Default_Rich_Prompt;
      SetLength(p.Points_XY, 2);
      p.Points_XY[0] := FPoint_X;
      p.Points_XY[1] := FPoint_Y;
      SetLength(p.Point_Labels, 1);
      p.Point_Labels[0] := 1;
      p.Threshold := C_Thr[i];
      p.Max_Keep := 0;
      p.Want_Overlay := True;
      p.Want_Semantic := False;
      p.Want_Detection_Masks := True;
      p.Session_Mode := C_Sam3_Session_None;

      t0 := GetTickCount64;
      ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
        C_Artifact_Wait, job);
      FMs[i] := Int64(GetTickCount64 - t0);

      FRan[i] := True;
      if not ok then
        begin
          Log(Format('threshold %.2f: transport failed, %s',
            [C_Thr[i], FClient.Last_Error]));
          Continue;
        end;
      if not job.Ok then
        begin
          Log(Format('threshold %.2f: service error, %s',
            [C_Thr[i], job.Error_]));
          Continue;
        end;

      px := 0;
      best := 0;
      for k := 0 to Length(job.Detections) - 1 do
        begin
          px := px + job.Detections[k].Mask_Area;
          if job.Detections[k].Score > best then
            best := job.Detections[k].Score;
        end;
      FDet[i] := Length(job.Detections);
      FMask_Px[i] := px;
      FScore[i] := best;
      FInfer_Ms[i] := job.Infer_MS;
      Log(Format('threshold %.2f: total=%d ms infer=%d ms instances=%d ' +
        'best=%.4f mask_px=%d', [C_Thr[i], FMs[i], job.Infer_MS,
        Length(job.Detections), best, px]));

      last := job;
      { only the middle threshold is drawn: one picture, the row a reader is most
        likely to trust, instead of five thumbnails nobody can compare }
      if i = C_Mid then
        begin
          if job.Find_Artifact('overlay.png') >= 0 then
            composed := Sam3_Raster_From_Bytes(
              job.Artifacts[job.Find_Artifact('overlay.png')].Data, err);
          if composed = nil then
            composed := Sam3_Compose_Preview(FSource, job,
              C_Sam3_Default_Compose);
        end;
    end;

  if (composed = nil) and last.Ok then
    composed := Sam3_Compose_Preview(FSource, last, C_Sam3_Default_Compose);

  FWorker_Preview := composed;
  FWorker_Done := True;
end;

procedure T322ThresholdSweepForm.glResultRender(Sender: TObject);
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

procedure T322ThresholdSweepForm.Timer1Timer(Sender: TObject);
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
      Set_Status(Format('服务就绪 - 提示点 %.2f,%.2f', [FPoint_X, FPoint_Y]));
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
      if FPreview <> nil then
        begin
          try
            FPreview.SaveToPNGFile(Sam3SideFile('_mid.png'));
            Log('middle-threshold overlay saved: ' + C_Out_File);
          except
            on e: Exception do
              Log('saving the overlay failed: ' + e.Message);
          end;
        end;
      Show_Table;
      Set_Status(Format('阈值扫描完成：0.10 掩膜 %d 像素 / 0.30 掩膜 %d 像素',
        [FMask_Px[0], FMask_Px[C_Count - 1]]));
      glResult.InvalidateGL;
    end;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1500;
      Log('auto mode: sweep done, closing');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T322ThresholdSweepForm.Save_Exit_Files;
var
  json: TStringList;
  i: Integer;
  sep: string;
  total_px: Int64;
begin
  if FRan[C_Count - 1] then
    begin
      if FSource <> nil then
        total_px := Int64(FSource.Width) * Int64(FSource.Height)
      else
        total_px := 0;
      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "point": { "x": %.4f, "y": %.4f },',
          [FPoint_X, FPoint_Y]));
        json.Add(Format('  "frame": { "width": %d, "height": %d, "pixels": %d },',
          [FSource.Width, FSource.Height, total_px]));
        json.Add('  "sweep": [');
        for i := 0 to C_Count - 1 do
          begin
            if i < C_Count - 1 then
              sep := ','
            else
              sep := '';
            json.Add(Format('    { "threshold": %.2f, "instances": %d, ' +
              '"best_score": %.4f, "mask_px": %d, "infer_ms": %d, ' +
              '"total_ms": %d, "ran": %s }%s',
              [C_Thr[i], FDet[i], FScore[i], FMask_Px[i], FInfer_Ms[i], FMs[i],
               Str_Bool(FRan[i]), sep]));
          end;
        json.Add('  ]');
        json.Add('}');
        if Sam3WriteFileText(Sam3SideFile('_result.json'), json.Text) then
          Log('result table saved: ' + C_Json_File)
        else
          Log('result table could not be written');
      finally
        json.Free;
      end;
    end;

  if Sam3CaptureForm(Self, Sam3SideFile('_screen.png'), FDetail) then
    Log('screenshot saved: ' + C_Shot_File)
  else
    Log('screenshot failed: ' + FDetail);
  Log('=== demo _322 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
