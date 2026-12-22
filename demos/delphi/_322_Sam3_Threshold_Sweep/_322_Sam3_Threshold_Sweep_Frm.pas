unit _322_Sam3_Threshold_Sweep_Frm;

{ ******************************************************************************
  Demo _322 - confidence threshold sweep.

  What it shows
    1. One prompt, one photo, five confidence thresholds (0.30 0.40 0.50 0.60
       0.70). Every call is a full rich request with detection masks on, so the
       client really receives the mask bytes the service produced.
    2. The table puts instance count, best score, mask pixels, mask share of the
       frame and inference time side by side. Moving the threshold up is not a
       cosmetic knob: it decides how much of the subject survives.
    3. The middle threshold (0.50) is rendered on the left, so the numbers can
       be checked against a picture at a glance.

  Why it matters
    SAM3 answers with a score per instance; the threshold decides which of them
    the caller keeps. On a real photo the same word can cover 40 percent of the
    frame at 0.30 and lose the thin parts at 0.70. This demo exists so that the
    choice is made from measurements instead of a default constant.

  Command line
    _322_Sam3_Threshold_Sweep.exe               interactive
    _322_Sam3_Threshold_Sweep.exe --auto        prompt "person", save, exit
    _322_Sam3_Threshold_Sweep.exe --auto=shirt  any single prompt
  ****************************************************************************** }

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.SyncObjs, System.IOUtils, System.Diagnostics,
  {$IFDEF MSWINDOWS}Windows,{$ENDIF}
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.StdCtrls,
  FMX.Edit, FMX.Memo, FMX.Memo.Types, FMX.Objects, FMX.Controls.Presentation,
  FMX.ScrollBox, FMX.Platform, FMX.Platform.Win,

  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.DrawEngine, Z.MemoryRaster,
  Z.DrawEngine.SlowFMX,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.FMX;

type
  T_322_Sam3_Threshold_Sweep_Form = class(TForm)
    PanelTop: TPanel;
    LblWords: TLabel;
    EdWords: TEdit;
    BtnRun: TButton;
    LblStatus: TLabel;
    MemoIntro: TMemo;
    PanelLog: TPanel;
    MemoLog: TMemo;
    PanelResult: TPanel;
    BoxResult: TPaintBox;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure BtnRunClick(Sender: TObject);
    procedure BoxResultPaint(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAutoPrompt: string;
    FPoint_X: Single;
    FPoint_Y: Single;
    FDraw: TDrawEngineInterface_FMX;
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
    FLog_Lock: TCriticalSection;
    FLog_Buffer: TStringList;
    FLog_File: TStringList;
    FLog_Path: string;
    FShot_Path: string;
    FImage_Path: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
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
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _322_Sam3_Threshold_Sweep_Form: T_322_Sam3_Threshold_Sweep_Form;

implementation

{$R *.fmx}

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

{ The five thresholds are the whole point of the demo, so they are named here
  once instead of being scattered through the worker. }
  C_Thr: array [0 .. C_Count - 1] of Single =
    (0.10, 0.15, 0.20, 0.25, 0.30);

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

function Demo_Dir: string;
begin
  Result := IncludeTrailingPathDelimiter(Sam3_Exe_Dir);
end;

procedure T_322_Sam3_Threshold_Sweep_Form.Log(const S: string);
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

procedure T_322_Sam3_Threshold_Sweep_Form.Flush_Log_To_Memo;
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
      while MemoLog.Lines.Count > 800 do
        MemoLog.Lines.Delete(0);
    finally
      MemoLog.EndUpdate;
    end;
  finally
    FLog_Lock.Leave;
  end;
  MemoLog.GoToTextEnd;
end;

procedure T_322_Sam3_Threshold_Sweep_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_322_Sam3_Threshold_Sweep_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：在同一个点上给出同一个点提示，把置信度阈值从 0.10 扫到 0.30，五档各跑一次真实分割。');
    MemoIntro.Lines.Add('为什么要看：点提示会给出一整批候选（proposal），阈值决定留下几个、各自多大。阈值抬高先砍弱候选，再砍细节，不是换个数字那么简单。');
    MemoIntro.Lines.Add('怎么看：左边是中间档（0.20）的叠加图；表格每行是一档，列出实例数、最高置信度、掩膜像素、占画面比例、服务端推理耗时。');
    MemoIntro.Lines.Add('产物：中间档叠加图 PNG + 结果 JSON（含五档全部数值），可直接贴进方案文档。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_322_Sam3_Threshold_Sweep_Form.Show_Table;
var
  i: Integer;
  total_px: Int64;
  max_px: Int64;
  pct, base_pct: Double;
  bar: string;
  n: Integer;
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

  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add(Format('提示点 (%.3f, %.3f)  服务端 CPU 推理  画面 %dx%d',
      [FPoint_X, FPoint_Y, FSource.Width, FSource.Height]));
    MemoIntro.Lines.Add('阈值   实例  最高分   掩膜像素   占画面   推理ms  面积条');
    for i := 0 to C_Count - 1 do
      begin
        if not FRan[i] then
          begin
            MemoIntro.Lines.Add(Format('%.2f   --     --       --        --       --       （未跑成）',
              [C_Thr[i]]));
            Continue;
          end;
        pct := FMask_Px[i] * 100.0 / total_px;
        n := Round(FMask_Px[i] * 30 / max_px);
        if n < 0 then
          n := 0;
        bar := StringOfChar('|', n);
        MemoIntro.Lines.Add(Format('%.2f  %5d  %.4f  %9d  %7.2f%%  %6d  %s',
          [C_Thr[i], FDet[i], FScore[i], FMask_Px[i], pct, FInfer_Ms[i], bar]));
      end;
    MemoIntro.Lines.Add('');
    if FRan[0] and (FMask_Px[0] > 0) then
      base_pct := FMask_Px[0] * 100.0 / total_px
    else
      base_pct := 0;
    MemoIntro.Lines.Add(Format('参考：最低档 0.10 覆盖 %.2f%% 画面；最高档 0.30 只剩 %.2f%%。',
      [base_pct, FMask_Px[C_Count - 1] * 100.0 / total_px]));
    MemoIntro.Lines.Add('说明：掩膜像素 = 所有实例掩膜面积之和；点提示的候选彼此重叠，所以占比可能超过 100%。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_322_Sam3_Threshold_Sweep_Form.FormCreate(Sender: TObject);
var
  arg: string;
  i: Integer;
begin
  FLog_Lock := TCriticalSection.Create;
  FLog_Buffer := TStringList.Create;
  FLog_File := TStringList.Create;
  FLog_File.LineBreak := #13#10;

  FLog_Path := Demo_Dir + C_Log_File;
  FShot_Path := Demo_Dir + C_Shot_File;
  FImage_Path := Demo_Dir + C_Data_File;

  FAuto := False;
  FAutoPrompt := '0.50,0.50';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if (Length(arg) > 7) and SameText(Copy(arg, 1, 7), '--auto=') then
        begin
          FAuto := True;
          FAutoPrompt := Copy(arg, Length('--auto=') + 1, MaxInt);
        end;
    end;
  EdWords.Text := FAutoPrompt;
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

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_322_threshold_client');

  Show_Intro;
  Log('=== 演示 _322  SAM3 阈值扫描 ===');
  Log('演示作用    : 同一提示词扫五个置信度阈值，量出实例数/掩膜面积/耗时的变化');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log(Format('提示点      : %.3f, %.3f（归一化坐标）', [FPoint_X, FPoint_Y]));
  Log('阈值档位    : 0.10 / 0.15 / 0.20 / 0.25 / 0.30');
  Log('自动模式    : ' + Str_Bool(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_322_Sam3_Threshold_Sweep_Form.FormClose(Sender: TObject;
  var Action: TCloseAction);
var
  guard: UInt64;
begin
  guard := GetTickCount64 + 5000;
  while FBusy and (GetTickCount64 < guard) do
    begin
      Application.ProcessMessages;
      Sleep(20);
    end;

  Log('关闭演示，忙=' + Str_Bool(FBusy));
  Save_Exit_Files;

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  Sam3_Shutdown;

  EnginePool.Clear;
  DisposeObject([FDraw, FBackdrop, FSource]);
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);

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
end;

procedure T_322_Sam3_Threshold_Sweep_Form.Point_From_Edit;
var
  s, a, b: string;
  p: Integer;
  x, y: Double;
begin
  s := Trim(EdWords.Text);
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
  if x < 0 then x := 0;
  if x > 1 then x := 1;
  if y < 0 then y := 0;
  if y > 1 then y := 1;
  FPoint_X := x;
  FPoint_Y := y;
end;

procedure T_322_Sam3_Threshold_Sweep_Form.Load_Source_Image;var
  err: string;
begin
  if FSource <> nil then
    FreeAndNil(FSource);
  FSource := Sam3_Raster_From_File(FImage_Path, err);
  if FSource = nil then
    begin
      Log('素材图读取失败: ' + err);
      Set_Status('缺少素材图: ' + ExtractFileName(FImage_Path));
      Exit;
    end;
  Log(Format('素材图: %s (%dx%d)', [ExtractFileName(FImage_Path),
    FSource.Width, FSource.Height]));
  Set_Status(Format('图片已载入 %dx%d', [FSource.Width, FSource.Height]));
  BoxResult.Repaint;
end;

procedure T_322_Sam3_Threshold_Sweep_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_322_Sam3_Threshold_Sweep_Form.Boot_Worker;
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
    end
  else
    begin
      FBoot_Error := err;
      Log('探测失败: ' + err);
    end;
end;

procedure T_322_Sam3_Threshold_Sweep_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_322_Sam3_Threshold_Sweep_Form.Start_Run;
var
  i: Integer;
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

  try
    FRequest_Image := TFile.ReadAllBytes(FImage_Path);
  except
    on e: Exception do
      begin
        Log('读取素材图失败: ' + e.Message);
        Set_Status('读取素材图失败');
        Exit;
      end;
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
  Log(Format('扫描: 提示点 (%.3f, %.3f) 阈值 0.10/0.15/0.20/0.25/0.30',
    [FPoint_X, FPoint_Y]));
  TCompute.RunM_NP(Sweep_Worker);
end;

procedure T_322_Sam3_Threshold_Sweep_Form.Sweep_Worker;
var
  i, k: Integer;
  p: TSam3_Rich_Prompt;
  job, last: TSam3_Job;
  sw: TStopwatch;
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
      { keep every instance the model reports at this threshold: the point is to
        see how many survive, not to trim them here. }
      p.Max_Keep := 0;
      p.Want_Overlay := True;
      p.Want_Semantic := False;
      p.Want_Detection_Masks := True;
      p.Session_Mode := C_Sam3_Session_None;

      sw := TStopwatch.StartNew;
      ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
        C_Artifact_Wait, job);
      sw.Stop;

      FMs[i] := sw.ElapsedMilliseconds;
      FRan[i] := True;
      if not ok then
        begin
          Log(Format('阈值 %.2f 传输失败: %s', [C_Thr[i], FClient.Last_Error]));
          Continue;
        end;
      if not job.Ok then
        begin
          Log(Format('阈值 %.2f 服务错误: %s', [C_Thr[i], job.Error_]));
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
      Log(Format('阈值 %.2f: 总耗时=%d ms 推理=%d ms 实例=%d 最高分=%.4f 掩膜像素=%d',
        [C_Thr[i], FMs[i], job.Infer_MS, Length(job.Detections), best, px]));

      last := job;
      { only the middle threshold is drawn, so the picture matches the table row
        the reader is most likely to trust }
      if (i = C_Mid) then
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

procedure T_322_Sam3_Threshold_Sweep_Form.Draw_One(Box: TPaintBox;
  Intf: TDrawEngineInterface_FMX; Raster: TMRaster);
var
  d: TDrawEngine;
begin
  Intf.SetSurface(Box.Canvas, Box);
  d := DrawPool(Box, Intf);
  d.ViewOptions := [];
  d.DrawTile(FBackdrop, FBackdrop.BoundsRectV2, 1.0);
  if (Raster <> nil) and (Raster.Width > 0) and (Raster.Height > 0) then
    d.FitDrawPicture(Raster, Raster.BoundsRectV2, d.ScreenRect, 0, 1.0);
  d.Flush;
end;

procedure T_322_Sam3_Threshold_Sweep_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_322_Sam3_Threshold_Sweep_Form.Timer1Timer(Sender: TObject);
begin
  CheckThread;
  EnginePool.Progress();
  Flush_Log_To_Memo;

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
            FPreview.SaveToPNGFile(Demo_Dir + C_Out_File);
            Log('中间档结果已保存: ' + C_Out_File);
          except
            on e: Exception do
              Log('结果保存失败: ' + e.Message);
          end;
        end;
      Show_Table;
      Set_Status(Format('阈值扫描完成：0.30 掩膜 %d 像素 / 0.70 掩膜 %d 像素',
        [FMask_Px[0], FMask_Px[C_Count - 1]]));
      BoxResult.Repaint;
    end;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1500;
      Log('自动模式: 扫描完成，即将关闭');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T_322_Sam3_Threshold_Sweep_Form.Save_Exit_Files;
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
        json.Add(Format('  "point": { "x": %.4f, "y": %.4f },', [FPoint_X, FPoint_Y]));
        json.Add(Format('  "frame": { "width": %d, "height": %d, "pixels": %d },',
          [FSource.Width, FSource.Height, total_px]));
        json.Add('  "sweep": [');
        for i := 0 to C_Count - 1 do
          begin
            if i < C_Count - 1 then
              sep := ','
            else
              sep := '';
            json.Add(Format('    { "threshold": %.2f, "instances": %d, "best_score": %.4f, ' +
              '"mask_px": %d, "infer_ms": %d, "total_ms": %d, "ran": %s }%s',
              [C_Thr[i], FDet[i], FScore[i], FMask_Px[i], FInfer_Ms[i], FMs[i],
               Str_Bool(FRan[i]), sep]));
          end;
        json.Add('  ]');
        json.Add('}');
        try
          json.SaveToFile(Demo_Dir + C_Json_File);
          Log('结果表已保存: ' + C_Json_File);
        except
          on e: Exception do
            Log('结果表保存失败: ' + e.Message);
        end;
      finally
        json.Free;
      end;
    end;

  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _322 结束 ===');
end;

end.
