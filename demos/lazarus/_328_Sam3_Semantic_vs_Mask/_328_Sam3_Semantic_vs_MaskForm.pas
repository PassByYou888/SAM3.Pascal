unit _328_Sam3_Semantic_vs_MaskForm;

{ Demo 328 - the coarse semantic map against the exact mask (LCL port).

  What the user sees
    One picture in the result pane: the photo dimmed to a third, then green where
    the semantic map and the mask agree, purple where only the semantic map claims
    the pixel (over-estimated ring), orange where only the mask does (missed by the
    coarse map).  The table above reports, for each of the three thresholds, the
    semantic area, intersection, union, IoU and both error columns - which is what
    turns "the map is coarse" into a number.

  Why the comparison is the point
    A 288x288 map cannot have pixel edges: one cell covers roughly 3x2 pixels of a
    904x600 photo.  So an IoU below 1.0 is expected and is NOT a model failure; the
    demo states the cell size so nobody reads it as one.  What matters is the size
    of the over-estimated ring, and whether it grows as the threshold drops.

  What the port changed
    * TPaintBox -> one TDrawEngine_OpenGL surface, render bound in FormCreate,
      class registered in initialization
    * TStopwatch -> GetTickCount64
    * the per-pixel inner loop no longer calls Round() three times per pixel: the
      three thresholds become precomputed byte levels (same numbers, Round's
      banker rounding included), which keeps the 542k pixel scan cheap
    * one branch per threshold instead of the FMX demo's area/inter/union helper
      triple - identical arithmetic, readable
    * the dimmed photo comes from PixelRed/Green/Blue, not bit math
    * Sam3_Boot -> Sam3BootOrLaunch, so a lone exe can start the service itself

  Files, all beside the exe:
    _328_Sam3_Semantic_vs_Mask_data.jpg       in
    _328_Sam3_Semantic_vs_Mask_compare.png    three colour comparison
    _328_Sam3_Semantic_vs_Mask_semantic.png   the 288x288 map as returned
    _328_Sam3_Semantic_vs_Mask_mask.png       the full resolution mask
    _328_Sam3_Semantic_vs_Mask_result.json    the numbers in the table
    _328_Sam3_Semantic_vs_Mask_run.log        log
    _328_Sam3_Semantic_vs_Mask_service.log    service stdout, when launched here
    _328_Sam3_Semantic_vs_Mask_screen.png     screenshot of this window }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Math, StdCtrls, ExtCtrls, Forms, Controls, Graphics,
  LCLType, LCLIntf,
  Z.Core, Z.UnicodeMixedLib, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime,
  Sam3Port.Kit, Sam3Port.Audit;

const
  C_Demo_Prefix   = '_328_Sam3_Semantic_vs_Mask';
  C_Data_File     = '_328_Sam3_Semantic_vs_Mask_data.jpg';
  C_Log_File      = '_328_Sam3_Semantic_vs_Mask_run.log';
  C_Shot_File     = '_328_Sam3_Semantic_vs_Mask_screen.png';
  C_Json_File     = '_328_Sam3_Semantic_vs_Mask_result.json';
  C_Preview_File  = '_328_Sam3_Semantic_vs_Mask_compare.png';
  C_Sem_File      = '_328_Sam3_Semantic_vs_Mask_semantic.png';
  C_Mask_File     = '_328_Sam3_Semantic_vs_Mask_mask.png';
  C_Thr_Count     = 3;
  C_Thr           : array[0..C_Thr_Count - 1] of Single = (0.50, 0.30, 0.20);
  { Which threshold the preview is painted at; 1 = 0.30. }
  C_Paint_Index   = 1;
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;

type
  T328SemanticVsMaskForm = class(TForm)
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
    FAuto_Prompt: string;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FPrompt: string;
    FPresence: Single;
    FThreshold: Single;
    FSem_W: Integer;
    FSem_H: Integer;
    FMask_Px: Int64;
    FSem_Px: array[0..2] of Int64;
    FInter: array[0..2] of Int64;
    FUnion: array[0..2] of Int64;
    FTotal_Ms: Int64;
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
    procedure Compare_Worker;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3SemanticVsMaskForm: T328SemanticVsMaskForm;

implementation

{$R *.lfm}

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

procedure T328SemanticVsMaskForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T328SemanticVsMaskForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T328SemanticVsMaskForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：一次富提示同时取语义图和精确掩膜，把语义图按 0.50/0.30/0.20 三档二值化，和掩膜逐像素比 IoU。');
    memoIntro.Lines.Add('操作路径：在「提示词」里填概念 → 点【开始比较】→ 三色图与表格看三档语义阈值的 IoU 变化。');
    memoIntro.Lines.Add('为什么要看：语义图只有 288x288，它回答「大概在哪」；掩膜是全分辨率，回答「到底是哪些像素」。');
    memoIntro.Lines.Add('怎么看：绿色是两者都说有，紫色只有语义图有（被高估的边缘），橙色只有掩膜有（被粗格漏掉）。');
    memoIntro.Lines.Add('结论方向：阈值越低语义面积越大、IoU 越差；这一档的 IoU 上限由格子大小决定，不是模型错。');
    memoIntro.Lines.Add('产物：compare.png 三色对比图 + semantic.png + mask.png + 结果 JSON + 截图。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T328SemanticVsMaskForm.Show_Table;
var
  total_px, sem_total: Int64;
  rows: TStringList;
  i: Integer;
begin
  if FSource = nil then
    Exit;
  total_px := Int64(FSource.Width) * Int64(FSource.Height);
  if total_px <= 0 then
    total_px := 1;
  sem_total := Int64(FSem_W) * Int64(FSem_H);
  if sem_total <= 0 then
    sem_total := 1;

  rows := TStringList.Create;
  try
    rows.LineBreak := #13#10;
    if not FRan then
      rows.Add('本次没有跑出结果（服务未就绪或出错），详见下方日志。')
    else
      begin
        rows.Add(Format('提示词 "%s"  画面 %dx%d  presence %.4f  端到端 %d ms',
          [FPrompt, FSource.Width, FSource.Height, FPresence, FTotal_Ms]));
        rows.Add(Format('精确掩膜 %d px（占画面 %.2f%%）   语义图 %dx%d（原图 1/%.1f）',
          [FMask_Px, FMask_Px * 100.0 / total_px, FSem_W, FSem_H,
           FSource.Width / Max(1, FSem_W)]));
        rows.Add('');
        rows.Add('阈值   语义 px     交集      并集     IoU    只语义    只掩膜');
        for i := 0 to C_Thr_Count - 1 do
          rows.Add(Format('%.2f  %9d  %9d  %9d  %.4f  %9d  %9d',
            [C_Thr[i], FSem_Px[i], FInter[i], FUnion[i],
             FInter[i] / Max(1, FUnion[i]),
             FSem_Px[i] - FInter[i], FMask_Px - FInter[i]]));
        rows.Add('');
        rows.Add(Format('读法：IoU 到不了 1 是分辨率决定的（%dx%d 格铺到 %dx%d，一格约 %.1fx%.1f 像素），不是模型错。',
          [FSem_W, FSem_H, FSource.Width, FSource.Height,
           FSource.Width / Max(1, FSem_W), FSource.Height / Max(1, FSem_H)]));
        rows.Add('「只语义」列就是被高估的那圈边，要精确边界必须走掩膜（flag 1+8）。');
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

procedure T328SemanticVsMaskForm.FormCreate(Sender: TObject);
var
  i: Integer;
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _328  SAM3 semantic map vs exact mask ===');

  FAuto := HasCmd('auto');
  FAuto_Prompt := CmdValue('auto', 'person');
  edWords.Text := FAuto_Prompt;
  FPrompt := Trim(edWords.Text);
  if FPrompt = '' then
    FPrompt := 'person';

  FRan := False;
  FPresence := 0;
  FThreshold := -1;
  FSem_W := 0;
  FSem_H := 0;
  FMask_Px := 0;
  FTotal_Ms := 0;
  for i := 0 to C_Thr_Count - 1 do
    begin
      FSem_Px[i] := 0;
      FInter[i] := 0;
      FUnion[i] := 0;
    end;

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_328_sem_client');
  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : binarise the 288x288 semantic map, compare it with the mask');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log('prompt      : ' + FPrompt);
  Log(Format('thresholds  : %.2f / %.2f / %.2f   preview painted at %.2f',
    [C_Thr[0], C_Thr[1], C_Thr[2], C_Thr[C_Paint_Index]]));
  Log('auto mode   : ' + Str_Bool(FAuto));

  if not FileExists(Sam3SideFile('_data.jpg')) then
    begin
      Log('source image missing: ' + Sam3SideFile('_data.jpg'));
      Set_Status('缺少素材图: ' + C_Data_File);
      if FAuto then
        FExit_At := GetTickCount64 + 1200;
      Exit;
    end;
  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T328SemanticVsMaskForm.FormClose(Sender: TObject;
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

procedure T328SemanticVsMaskForm.Load_Source_Image;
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

procedure T328SemanticVsMaskForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T328SemanticVsMaskForm.Boot_Worker;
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

procedure T328SemanticVsMaskForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T328SemanticVsMaskForm.Start_Run;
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

  FPrompt := Trim(edWords.Text);
  if FPrompt = '' then
    begin
      Set_Status('提示词不能为空，例如 person');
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
  Set_Status('正在取语义图与掩膜...');
  Log(Format('request: "%s" masks=on semantic=on overlay=off max_keep=1', [FPrompt]));
  TCompute.RunM_NP(@Compare_Worker);
end;

{ One request, two pictures of the same concept, three threshold comparisons.

  The semantic map is 288x288 and the photo is 904x600, so every photo pixel maps
  to a map cell by integer division (nearest neighbour, the same rule the FMX demo
  used).  Smoothing would be a different experiment: it would blur exactly the edge
  this demo exists to measure. }
procedure T328SemanticVsMaskForm.Compare_Worker;
var
  p: TSam3_Rich_Prompt;
  job: TSam3_Job;
  t0: UInt64;
  ok: Boolean;
  err: string;
  mi: Integer;
  mask, sem, sheet: TMRaster;
  x, y, sw_, sh_, sx, sy: Integer;
  mv, pv, th: Integer;
  thr_lv: array[0..C_Thr_Count - 1] of Integer;
  sem_on, mask_on: Boolean;
  sem_saved, sem_ok: Boolean;
begin
  err := '';
  t0 := GetTickCount64;

  for th := 0 to C_Thr_Count - 1 do
    thr_lv[th] := Round(C_Thr[th] * 255);

  p := Sam3_Default_Rich_Prompt;
  p.Text := FPrompt;
  p.Threshold := -1;
  p.Max_Keep := 1;
  p.Want_Semantic := True;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := False;
  p.Session_Mode := C_Sam3_Session_None;

  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  FTotal_Ms := Int64(GetTickCount64 - t0);

  if not ok then
    begin
      Log('transport failed: ' + FClient.Last_Error);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;
  if not job.Ok then
    begin
      Log('service error: ' + job.Error_);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  FPresence := job.Presence;
  FThreshold := job.Threshold;
  FSem_W := job.Semantic_W;
  FSem_H := job.Semantic_H;

  mi := job.Find_Detection_Mask(0);
  if mi < 0 then
    begin
      Log('the service pushed no mask (are flags 1 and 8 both set?)');
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;
  mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
  if mask = nil then
    begin
      Log('mask decode failed: ' + err);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  mi := job.Find_Semantic;
  if mi < 0 then
    begin
      Log('the service pushed no semantic map (was Want_Semantic set?)');
      DisposeObject([mask]);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;
  sem := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
  if sem = nil then
    begin
      Log('semantic map decode failed: ' + err);
      DisposeObject([mask]);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  if FSem_W = 0 then
    FSem_W := sem.Width;
  if FSem_H = 0 then
    FSem_H := sem.Height;
  sw_ := sem.Width;
  sh_ := sem.Height;
  if (sw_ <= 0) or (sh_ <= 0) then
    begin
      Log(Format('the semantic map is %dx%d, nothing to compare', [sw_, sh_]));
      DisposeObject([mask, sem]);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  sem_saved := True;
  try
    mask.SaveToPNGFile(Sam3SideFile('_mask.png'));
    sem.SaveToPNGFile(Sam3SideFile('_semantic.png'));
  except
    on e: Exception do
      begin
        sem_saved := False;
        Log('saving the source pictures failed: ' + e.Message);
      end;
  end;
  if sem_saved then
    Log('mask and semantic map saved: ' + C_Mask_File + ', ' + C_Sem_File);

  sheet := NewRaster();
  sheet.SetSize(FSource.Width, FSource.Height, RColor(0, 0, 0));

  FMask_Px := 0;
  for x := 0 to C_Thr_Count - 1 do
    begin
      FSem_Px[x] := 0;
      FInter[x] := 0;
      FUnion[x] := 0;
    end;

  for y := 0 to FSource.Height - 1 do
    begin
      sy := y * sh_ div FSource.Height;
      if sy > sh_ - 1 then
        sy := sh_ - 1;
      for x := 0 to FSource.Width - 1 do
        begin
          sx := x * sw_ div FSource.Width;
          if sx > sw_ - 1 then
            sx := sw_ - 1;

          mv := mask.PixelRed[x, y];
          pv := sem.PixelRed[sx, sy];
          mask_on := mv >= 128;
          if mask_on then
            Inc(FMask_Px);

          for th := 0 to C_Thr_Count - 1 do
            begin
              sem_on := pv >= thr_lv[th];
              if sem_on then
                Inc(FSem_Px[th]);
              if sem_on and mask_on then
                Inc(FInter[th]);
              if sem_on or mask_on then
                Inc(FUnion[th]);
            end;

          { Preview at C_Paint_Index: both / semantic only / mask only / dim
            photo.  The purple and orange bands are the two kinds of error, so the
            picture itself is the diagnosis. }
          if mask_on and (pv >= thr_lv[C_Paint_Index]) then
            sheet.PixelDirect[x, y] := RColor(90, 230, 140, 255)
          else if pv >= thr_lv[C_Paint_Index] then
            sheet.PixelDirect[x, y] := RColor(200, 120, 255, 255)
          else if mask_on then
            sheet.PixelDirect[x, y] := RColor(255, 150, 60, 255)
          else
            sheet.PixelDirect[x, y] := RColor(FSource.PixelRed[x, y] div 3,
              FSource.PixelGreen[x, y] div 3, FSource.PixelBlue[x, y] div 3, 255);
        end;
    end;

  sem_ok := True;
  try
    sheet.SaveToPNGFile(Sam3SideFile('_compare.png'));
  except
    on e: Exception do
      begin
        sem_ok := False;
        Log('saving the comparison picture failed: ' + e.Message);
      end;
  end;
  if sem_ok then
    Log('comparison saved: ' + C_Preview_File);

  DisposeObject([mask, sem]);

  Log(Format('mask %d px, semantic map %dx%d', [FMask_Px, sw_, sh_]));
  for x := 0 to C_Thr_Count - 1 do
    Log(Format('threshold %.2f (level %d): sem %d px, inter %d, union %d, IoU %.4f, ' +
      'sem_only %d, mask_only %d',
      [C_Thr[x], thr_lv[x], FSem_Px[x], FInter[x], FUnion[x],
       FInter[x] / Max(1, FUnion[x]), FSem_Px[x] - FInter[x],
       FMask_Px - FInter[x]]));
  Log(Format('done: presence %.4f, end to end %d ms', [FPresence, FTotal_Ms]));

  FRan := True;
  FWorker_Preview := sheet;
  FWorker_Done := True;
end;

procedure T328SemanticVsMaskForm.glResultRender(Sender: TObject);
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

procedure T328SemanticVsMaskForm.Timer1Timer(Sender: TObject);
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
      Set_Status(Format('服务就绪 - "%s"', [FPrompt]));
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
      Set_Status(Format('完成：掩膜 %d px，0.30 档 IoU %.4f', [FMask_Px,
        FInter[C_Paint_Index] / Max(1, FUnion[C_Paint_Index])]));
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

procedure T328SemanticVsMaskForm.Save_Exit_Files;
var
  json: TStringList;
  i: Integer;
begin
  if FRan then
    begin
      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "prompt": "%s",', [FPrompt]));
        json.Add(Format('  "presence": %.4f,', [FPresence]));
        json.Add(Format('  "mask_px": %d,', [FMask_Px]));
        json.Add(Format('  "semantic_w": %d,', [FSem_W]));
        json.Add(Format('  "semantic_h": %d,', [FSem_H]));
        json.Add('  "thresholds": [');
        for i := 0 to C_Thr_Count - 1 do
          begin
            if i < C_Thr_Count - 1 then
              json.Add(Format('    {"threshold": %.2f, "sem_px": %d, "inter": %d, ' +
                '"union": %d, "iou": %.4f, "sem_only": %d, "mask_only": %d},',
                [C_Thr[i], FSem_Px[i], FInter[i], FUnion[i],
                 FInter[i] / Max(1, FUnion[i]),
                 FSem_Px[i] - FInter[i], FMask_Px - FInter[i]]))
            else
              json.Add(Format('    {"threshold": %.2f, "sem_px": %d, "inter": %d, ' +
                '"union": %d, "iou": %.4f, "sem_only": %d, "mask_only": %d}',
                [C_Thr[i], FSem_Px[i], FInter[i], FUnion[i],
                 FInter[i] / Max(1, FUnion[i]),
                 FSem_Px[i] - FInter[i], FMask_Px - FInter[i]]));
          end;
        json.Add('  ],');
        json.Add(Format('  "total_ms": %d', [FTotal_Ms]));
        json.Add('}');
        if Sam3WriteFileText(Sam3SideFile('_result.json'), json.Text) then
          Log('result saved: ' + C_Json_File)
        else
          Log('result could not be written');
      finally
        json.Free;
      end;
    end;

  if Sam3CaptureForm(Self, Sam3SideFile('_screen.png'), FDetail) then
    Log('screenshot saved: ' + C_Shot_File)
  else
    Log('screenshot failed: ' + FDetail);
  Log('=== demo _328 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
