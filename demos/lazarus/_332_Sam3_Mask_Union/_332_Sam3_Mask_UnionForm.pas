unit _332_Sam3_Mask_UnionForm;

{ Demo 332 - merge every instance of one prompt into a single union mask (LCL port).

  What the user sees
    Point, threshold and a reporting label in the top bar.  The table reports the
    union area, the largest instance and its share of the union, then one row per
    instance.  The pane shows the union painted over the dimmed photo, so the shape
    that was built is the shape that is visible.

  What the port changed, and why
    * two pictures are written, not one.  `_union.png` is white on black - what a
      downstream matte wants - and `_preview.png` is the union over the dimmed photo
      - what a human wants.  The FMX demo wrote only the first and showed the
      service's overlay, so the thing it actually built was never on screen
    * the per instance area is the **measured** one, and it is compared with the
      area the service reported.  The FMX demo logged the measured value and wrote
      the reported one into the CSV, which is two numbers for one fact; now a
      disagreement is counted and reported instead of being papered over
    * the table stops at eight instance rows and says how many are left, since
      Max_Keep is 12 and a twelve row table would push the reading notes off the
      pane
    * `--prompt` never reached the request in the FMX demo (the request is built from
      the point), yet it was printed in the JSON as if it had.  It is now labelled
      and logged as "reporting label only", which is what it always was
    * TStopwatch -> GetTickCount64; the union pass counts white pixels in one scan
      instead of two
    * TPaintBox -> one TDrawEngine_OpenGL surface, render bound in code (OnRender is
      not a published property in this build, so it cannot live in the .lfm)
    * Sam3_Boot -> Sam3BootOrLaunch, so one exe copied anywhere can start the service

  Files are listed in the .lpr header; all of them live beside the exe. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Math, StrUtils, StdCtrls, ExtCtrls, Forms, Controls,
  Graphics, LCLType, LCLIntf,
  Z.Core, Z.UnicodeMixedLib, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime,
  Sam3Port.Kit, Sam3Port.Audit;

const
  C_Demo_Prefix   = '_332_Sam3_Mask_Union';
  C_Log_File      = '_332_Sam3_Mask_Union_run.log';
  C_Shot_File     = '_332_Sam3_Mask_Union_screen.png';
  C_Json_File     = '_332_Sam3_Mask_Union_result.json';
  C_Union_File    = '_332_Sam3_Mask_Union_union.png';
  C_Preview_File  = '_332_Sam3_Mask_Union_preview.png';
  C_Csv_File      = '_332_Sam3_Mask_Union_instances.csv';
  C_Infer_Timeout = 300000;
  { Twelve instances can carry twelve masks; give the artifact channel longer than
    the usual six seconds to deliver them all. }
  C_Artifact_Wait = 8000;
  C_Mask_Gray     = 128;
  C_Max_Keep      = 12;
  C_Table_Rows    = 8;

type
  TInst_Row = record
    Index: Integer;
    Score: Single;
    Area: Integer;
    Reported_Area: Integer;
    BBox: string;
    Got_Mask: Boolean;
  end;

  T332MaskUnionForm = class(TForm)
    pnlTop: TPanel;
    lblPoint: TLabel;
    edPoint: TEdit;
    lblThr: TLabel;
    edThr: TEdit;
    lblLabel: TLabel;
    edLabel: TEdit;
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
    FPoint_X: Single;
    FPoint_Y: Single;
    FThreshold: Single;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FUnion: TMRaster;
    FRows: array of TInst_Row;
    FUnion_Area: Integer;
    FUnion_BBox: string;
    FInstances: Integer;
    FBest_Index: Integer;
    FBest_Area: Integer;
    FMismatch: Integer;
    FInfer_Ms: Int64;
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
    FWorker_Union: TMRaster;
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
    procedure Union_Worker;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3MaskUnionForm: T332MaskUnionForm;

implementation

{$R *.lfm}

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

procedure T332MaskUnionForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T332MaskUnionForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T332MaskUnionForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：点提示 + 低阈值，把回来的每个候选掩膜逐张解码，合并成一张 union 掩膜并落盘。');
    memoIntro.Lines.Add('操作路径：「点 x,y」填归一化坐标、「阈值」填 0.00~1.00、「标签」只进报告 → 点【开始合并】→ 看低阈值下多个候选并成一张掩膜。');
    memoIntro.Lines.Add('为什么要看：数据集导出、抠图、ROI 统计要的是「这块前景的全部」，而不是最高分那一个候选。');
    memoIntro.Lines.Add('怎么看：先看「最大实例占并集」的比例。接近 100% 说明合并没用（一个候选已经盖住全部），必须先调阈值；明显偏低才说明合并有收益。');
    memoIntro.Lines.Add('产物：union.png（白前景黑背景，可直接喂下游）+ preview.png（并集盖在压暗照片上，给人看）+ instances.csv + result.json。');
    memoIntro.Lines.Add('下方显示的是 preview.png 的内容，也就是这张并集掩膜到底盖住了哪里。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T332MaskUnionForm.Show_Table;
var
  i, shown: Integer;
  rows: TStringList;
begin
  rows := TStringList.Create;
  try
    rows.LineBreak := #13#10;
    if not FRan then
      rows.Add('本次没有跑完（服务未就绪或出错），详见下方日志。')
    else
      begin
        rows.Add(Format('点 (%.2f,%.2f)，阈值 %.2f：%d 个实例，推理 %d ms，端到端 %d ms',
          [FPoint_X, FPoint_Y, FThreshold, FInstances, FInfer_Ms, FTotal_Ms]));
        rows.Add(Format('并集 %d px（%s），最大实例 #%d 为 %d px，占并集 %.2f%%',
          [FUnion_Area, FUnion_BBox, FBest_Index, FBest_Area,
           (FBest_Area * 100.0) / Max(1, FUnion_Area)]));
        rows.Add('');
        rows.Add('实例   分数    解出px    服务报px   包围盒');
        shown := 0;
        for i := 0 to High(FRows) do
          begin
            if shown >= C_Table_Rows then
              Break;
            if FRows[i].Got_Mask then
              rows.Add(Format('#%-4d  %.4f  %8d  %8d   %s',
                [FRows[i].Index, FRows[i].Score, FRows[i].Area,
                 FRows[i].Reported_Area, FRows[i].BBox]))
            else
              rows.Add(Format('#%-4d  %.4f  %8d  %8d   mask not decoded',
                [FRows[i].Index, FRows[i].Score, FRows[i].Area,
                 FRows[i].Reported_Area]));
            Inc(shown);
          end;
        if Length(FRows) > C_Table_Rows then
          rows.Add(Format('… 还有 %d 个实例，全部在 instances.csv 里',
            [Length(FRows) - C_Table_Rows]));
        rows.Add('');
        if FMismatch = 0 then
          rows.Add('一致性：解码出来的面积与服务报的面积完全吻合（0 次不一致）')
        else
          rows.Add(Format('一致性：解码面积与服务报面积不同 %d 次（以解码值为准，服务值只用于对照）',
            [FMismatch]));
        rows.Add('读法：占比接近 100% 说明这一档合并等于白做，要调阈值或换提示方式；明显低于 100% 才说明合并有收益。');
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

procedure T332MaskUnionForm.FormCreate(Sender: TObject);
var
  pt_txt, thr_txt: string;
  comma_pos: Integer;
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _332  instance union mask ===');

  FAuto := HasCmd('auto');
  FPoint_X := 0.62;
  FPoint_Y := 0.42;
  FThreshold := 0.25;

  pt_txt := CmdValue('pt', '');
  comma_pos := Pos(',', pt_txt);
  if comma_pos > 1 then
    begin
      FPoint_X := StrToFloatDef(Trim(Copy(pt_txt, 1, comma_pos - 1)), 0.62);
      FPoint_Y := StrToFloatDef(Trim(Copy(pt_txt, comma_pos + 1, MaxInt)), 0.42);
    end;

  { "0.25" and "25" must both work: the FMX demo documented "--thr=0.2", and a shell
    user is as likely to type the percentage.  A decimal point decides which one it
    is, and the resolved value is echoed in the log so there is no doubt. }
  thr_txt := Trim(CmdValue('thr', ''));
  if thr_txt <> '' then
    begin
      if Pos('.', thr_txt) > 0 then
        FThreshold := StrToFloatDef(thr_txt, 0.25)
      else
        FThreshold := StrToIntDef(thr_txt, 25) / 100.0;
    end;

  edPoint.Text := Format('%.2f,%.2f', [FPoint_X, FPoint_Y]);
  edThr.Text := Format('%.2f', [FThreshold]);
  edLabel.Text := CmdValue('prompt', 'person');

  FRan := False;
  FTotal_Ms := 0;
  FInfer_Ms := 0;
  FInstances := 0;
  FUnion_Area := 0;
  FBest_Index := -1;
  FBest_Area := 0;
  FMismatch := 0;
  FUnion_BBox := '';
  SetLength(FRows, 0);

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_332_union_client');
  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : decode every instance mask, merge into one union, measure it');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log(Format('point / thr : (%.2f,%.2f) / %.2f', [FPoint_X, FPoint_Y, FThreshold]));
  Log('label       : ' + edLabel.Text + '  (reporting label only, the point drives inference)');
  Log(Format('limits      : max_keep %d, artifact wait %d ms', [C_Max_Keep, C_Artifact_Wait]));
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

procedure T332MaskUnionForm.FormClose(Sender: TObject;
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
  DisposeObject([FBackdrop, FSource, FUnion]);
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  if FWorker_Union <> nil then
    FreeAndNil(FWorker_Union);

  FLog.CloseFile;
  FreeAndNil(FLog);
end;

procedure T332MaskUnionForm.Load_Source_Image;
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

procedure T332MaskUnionForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T332MaskUnionForm.Boot_Worker;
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

procedure T332MaskUnionForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T332MaskUnionForm.Start_Run;
var
  pt_txt: string;
  comma_pos: Integer;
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

  pt_txt := Trim(edPoint.Text);
  comma_pos := Pos(',', pt_txt);
  if comma_pos <= 1 then
    begin
      Set_Status('点请写成 x,y，例如 0.62,0.42');
      Exit;
    end;
  FPoint_X := StrToFloatDef(Trim(Copy(pt_txt, 1, comma_pos - 1)), -1);
  FPoint_Y := StrToFloatDef(Trim(Copy(pt_txt, comma_pos + 1, MaxInt)), -1);
  if (FPoint_X < 0) or (FPoint_X > 1) or (FPoint_Y < 0) or (FPoint_Y > 1) then
    begin
      Set_Status('点必须落在 0..1 之间');
      Exit;
    end;
  FThreshold := StrToFloatDef(Trim(edThr.Text), 0.25);
  if (FThreshold <= 0) or (FThreshold > 1) then
    begin
      Set_Status('阈值必须落在 0..1 之间');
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
  FMismatch := 0;
  SetLength(FRows, 0);
  Set_Status('正在取多实例并合并...');
  Log(Format('request: point (%.2f,%.2f), threshold %.2f, max_keep %d',
    [FPoint_X, FPoint_Y, FThreshold, C_Max_Keep]));
  TCompute.RunM_NP(@Union_Worker);
end;

{ One request, N masks, one union.

  The union is built at the job's own size (the photo's), so a mask that comes back
  in a different size is clipped rather than rescaled: rescaling would blur the very
  boundary this demo is about, and a size mismatch is worth seeing in the log
  instead of being smoothed away. }
procedure T332MaskUnionForm.Union_Worker;
var
  t_all, t_infer: UInt64;
  ok: Boolean;
  err: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  overlay, mask, union_, preview: TMRaster;
  mi, i, x, y, n, w, h: Integer;
  minx, miny, maxx, maxy: Integer;
  area, union_area: Integer;
  save_ok: Boolean;
begin
  err := '';
  t_all := GetTickCount64;
  overlay := nil;
  FUnion_Area := 0;
  FBest_Index := -1;
  FBest_Area := 0;
  FUnion_BBox := '';

  p := Sam3_Default_Rich_Prompt;
  p.Text := '';
  SetLength(p.Points_XY, 2);
  p.Points_XY[0] := FPoint_X;
  p.Points_XY[1] := FPoint_Y;
  SetLength(p.Point_Labels, 1);
  p.Point_Labels[0] := 1;
  p.Threshold := FThreshold;
  p.Max_Keep := C_Max_Keep;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := True;
  p.Session_Mode := C_Sam3_Session_None;

  t_infer := GetTickCount64;
  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout, C_Artifact_Wait, job);
  FInfer_Ms := Int64(GetTickCount64 - t_infer);

  if not (ok and job.Ok) then
    begin
      if ok then
        Log('service error: ' + job.Error_)
      else
        Log('transport failed: ' + FClient.Last_Error);
      FTotal_Ms := Int64(GetTickCount64 - t_all);
      FWorker_Done := True;
      Exit;
    end;

  n := Length(job.Detections);
  FInstances := n;
  Log(Format('inference: presence %.4f, %d instance(s), %d artifact(s), %d ms',
    [job.Presence, n, Length(job.Artifacts), FInfer_Ms]));

  mi := job.Find_Artifact('overlay.png');
  if mi >= 0 then
    overlay := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);

  SetLength(FRows, n);

  w := job.Width;
  h := job.Height;
  if (w <= 0) or (h <= 0) then
    begin
      w := FSource.Width;
      h := FSource.Height;
    end;
  union_ := NewRaster();
  union_.SetSize(w, h, RColor(0, 0, 0, 255));

  minx := w;
  miny := h;
  maxx := -1;
  maxy := -1;

  for i := 0 to n - 1 do
    begin
      FRows[i].Index := i;
      FRows[i].Score := job.Detections[i].Score;
      FRows[i].Reported_Area := job.Detections[i].Mask_Area;
      FRows[i].Area := job.Detections[i].Mask_Area;
      FRows[i].BBox := Format('[%d,%d,%d,%d]', [job.Detections[i].Mask_BBox[0],
        job.Detections[i].Mask_BBox[1], job.Detections[i].Mask_BBox[2],
        job.Detections[i].Mask_BBox[3]]);
      FRows[i].Got_Mask := False;

      mi := job.Find_Detection_Mask(i);
      mask := nil;
      if mi >= 0 then
        mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
      if mask = nil then
        begin
          Log(Format('instance #%d: det_%d.mask.png was not delivered', [i, i]));
          Continue;
        end;

      if (mask.Width <> w) or (mask.Height <> h) then
        Log(Format('instance #%d: mask is %dx%d but the union is %dx%d, ' +
          'the overlap is clipped, not rescaled',
          [i, mask.Width, mask.Height, w, h]));

      FRows[i].Got_Mask := True;
      area := 0;
      for y := 0 to Min(h, mask.Height) - 1 do
        for x := 0 to Min(w, mask.Width) - 1 do
          if mask.PixelRed[x, y] >= C_Mask_Gray then
            begin
              Inc(area);
              union_.PixelDirect[x, y] := RColor(255, 255, 255, 255);
              if x < minx then
                minx := x;
              if y < miny then
                miny := y;
              if x > maxx then
                maxx := x;
              if y > maxy then
                maxy := y;
            end;

      FRows[i].Area := area;
      if area <> FRows[i].Reported_Area then
        begin
          Inc(FMismatch);
          Log(Format('instance #%d: decoded %d px but the service reported %d px',
            [i, area, FRows[i].Reported_Area]));
        end;

      if area > FBest_Area then
        begin
          FBest_Area := area;
          FBest_Index := i;
        end;
      Log(Format('instance #%d: score %.4f, mask %d px, bbox %s',
        [i, FRows[i].Score, area, FRows[i].BBox]));
      DisposeObject([mask]);
    end;

  { Union area in the same pass shape as the union was built: count white pixels. }
  union_area := 0;
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      if union_.PixelRed[x, y] >= C_Mask_Gray then
        Inc(union_area);
  FUnion_Area := union_area;
  if maxx >= minx then
    FUnion_BBox := Format('[%d,%d,%d,%d]  %dx%d', [minx, miny, maxx, maxy,
      maxx - minx + 1, maxy - miny + 1])
  else
    FUnion_BBox := 'empty';

  save_ok := True;
  try
    union_.SaveToPNGFile(Sam3SideFile('_union.png'));
  except
    on e: Exception do
      begin
        save_ok := False;
        Log('saving the union failed: ' + e.Message);
      end;
  end;
  if save_ok then
    Log('union saved: ' + C_Union_File + ' (white = foreground)');

  { The human picture: the union painted over the photo dimmed to a third.  Same
    rule as every other demo in this suite, so two previews side by side mean the
    same thing. }
  preview := NewRaster();
  preview.SetSize(w, h, RColor(0, 0, 0));
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      begin
        if union_.PixelRed[x, y] >= C_Mask_Gray then
          preview.PixelDirect[x, y] := RColor(255, 150, 60, 255)
        else if (x < FSource.Width) and (y < FSource.Height) then
          preview.PixelDirect[x, y] := RColor(FSource.PixelRed[x, y] div 3,
            FSource.PixelGreen[x, y] div 3, FSource.PixelBlue[x, y] div 3, 255);
      end;
  save_ok := True;
  try
    preview.SaveToPNGFile(Sam3SideFile('_preview.png'));
  except
    on e: Exception do
      begin
        save_ok := False;
        Log('saving the preview failed: ' + e.Message);
      end;
  end;
  if save_ok then
    Log('preview saved: ' + C_Preview_File + ' (union over the dimmed photo)');

  FWorker_Union := union_;
  FWorker_Preview := preview;
  if overlay <> nil then
    DisposeObject([overlay]);

  FTotal_Ms := Int64(GetTickCount64 - t_all);
  Log(Format('union: %d px, %s; largest instance #%d covers %.2f%%',
    [FUnion_Area, FUnion_BBox, FBest_Index,
     (FBest_Area * 100.0) / Max(1, FUnion_Area)]));
  Log(Format('done: total %d ms (inference %d ms)', [FTotal_Ms, FInfer_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T332MaskUnionForm.glResultRender(Sender: TObject);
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

procedure T332MaskUnionForm.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 可开始合并');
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
      if FUnion <> nil then
        FreeAndNil(FUnion);
      if FWorker_Union <> nil then
        begin
          FUnion := FWorker_Union;
          FWorker_Union := nil;
        end;
      Show_Table;
      { Kept short on purpose: the status label shares the top bar with three edit
        boxes and the button, so at the 1150 px minimum width it only has about
        246 px.  A long sentence there would be silently clipped. }
      Set_Status(Format('完成 %d 实例 / %d px', [FInstances, FUnion_Area]));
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

procedure T332MaskUnionForm.Save_Exit_Files;
var
  json, csv: TStringList;
  i: Integer;
begin
  if FRan then
    begin
      csv := TStringList.Create;
      try
        csv.LineBreak := #13#10;
        csv.Add('instance,score,mask_area_px,reported_area_px,bbox,got_mask');
        for i := 0 to High(FRows) do
          csv.Add(Format('%d,%.4f,%d,%d,"%s",%s',
            [FRows[i].Index, FRows[i].Score, FRows[i].Area,
             FRows[i].Reported_Area, FRows[i].BBox, Str_Bool(FRows[i].Got_Mask)]));
        if Sam3WriteFileText(Sam3SideFile('_instances.csv'), csv.Text) then
          Log('instances saved: ' + C_Csv_File)
        else
          Log('the instance table could not be written');
      finally
        csv.Free;
      end;

      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "label": "%s",', [Trim(edLabel.Text)]));
        json.Add(Format('  "point": [%.2f, %.2f],', [FPoint_X, FPoint_Y]));
        json.Add(Format('  "threshold": %.2f,', [FThreshold]));
        json.Add(Format('  "instances": %d,', [FInstances]));
        json.Add(Format('  "union_area": %d,', [FUnion_Area]));
        json.Add(Format('  "union_bbox": "%s",', [FUnion_BBox]));
        json.Add(Format('  "best_index": %d,', [FBest_Index]));
        json.Add(Format('  "best_area": %d,', [FBest_Area]));
        json.Add(Format('  "area_mismatches": %d,', [FMismatch]));
        json.Add(Format('  "infer_ms": %d,', [FInfer_Ms]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add('  "rows": [');
        for i := 0 to High(FRows) do
          begin
            if i < High(FRows) then
              json.Add(Format('    {"index": %d, "score": %.4f, "mask_area": %d, ' +
                '"reported_area": %d, "bbox": "%s", "got_mask": %s},',
                [FRows[i].Index, FRows[i].Score, FRows[i].Area,
                 FRows[i].Reported_Area, FRows[i].BBox, Str_Bool(FRows[i].Got_Mask)]))
            else
              json.Add(Format('    {"index": %d, "score": %.4f, "mask_area": %d, ' +
                '"reported_area": %d, "bbox": "%s", "got_mask": %s}',
                [FRows[i].Index, FRows[i].Score, FRows[i].Area,
                 FRows[i].Reported_Area, FRows[i].BBox, Str_Bool(FRows[i].Got_Mask)]));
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
  Log('=== demo _332 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
