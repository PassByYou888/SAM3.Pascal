unit _316_Sam3_Geometry_Roi_Frm;

{ ******************************************************************************
  Demo _316 - geometry drives the next step, not the mask.

  After a mask has become a polygon graph it can answer questions the raster
  could not answer cheaply:

    * where is the object, exactly - BoundBox in image pixels;
    * is a given point inside the object - InHere, holes respected;
    * how much of its bounding box does it actually fill - Rect_Fill;
    * what is the smallest crop that still contains it - the padded BoundBox.

  The demo uses the last one to cut a real ROI out of the photo and shows the
  cut beside the full frame. Nothing in the crop path touches the mask pixels:
  the rectangle comes from the graph, so it stays valid after simplification.

  Command line:
    _316_Sam3_Geometry_Roi.exe          interactive
    _316_Sam3_Geometry_Roi.exe --auto   segment "person", cut ROI, exit
  ****************************************************************************** }

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.SyncObjs, System.IOUtils, System.Diagnostics, System.Math, System.StrUtils,
  {$IFDEF MSWINDOWS}Windows,{$ENDIF}
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.StdCtrls,
  FMX.Memo, FMX.Memo.Types, FMX.Objects, FMX.Controls.Presentation,
  FMX.ScrollBox,

  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.DrawEngine, Z.MemoryRaster,
  Z.DrawEngine.SlowFMX,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Geometry, Z.Sam3.Morph,
  Z.Sam3.MorphUI, Z.Sam3.FMX;

type
  T_316_Sam3_Geometry_Roi_Form = class(TForm)
    PanelTop: TPanel;
    BtnSegment: TButton;
    BtnSave: TButton;
    LblHint: TLabel;
    LblStatus: TLabel;
    PanelLog: TPanel;
    MemoLog: TMemo;
    PanelSource: TPanel;
    BoxOriginal: TPaintBox;
    PanelResult: TPanel;
    BoxRoi: TPaintBox;
    LblStats: TLabel;
    LblMorph: TLabel;
    ChkMorphOpen: TCheckBox;
    ChkMorphClose: TCheckBox;
    ChkMorphErode: TCheckBox;
    ChkMorphDilate: TCheckBox;
    LblMorphInfo: TLabel;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure BtnSegmentClick(Sender: TObject);
    procedure BtnSaveClick(Sender: TObject);
    procedure BoxOriginalPaint(Sender: TObject);
    procedure BoxRoiPaint(Sender: TObject);
    procedure ChkMorphChange(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAuto_Morph: string;
    FMorph_Switch: TSam3_Morph_Switch;
    FRequest_Morph: TSam3_Morph_Options;
    FDraw_Left: TDrawEngineInterface_FMX;
    FDraw_Right: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FCrop: TMRaster;
    FCrop_Rect: TRectV2;
    FStats: TSam3_Geo_Stats;
    FHit_Centre: Boolean;
    FHit_Corner: Boolean;
    FGeom_Ms: Int64;
    FClient: TSam3_Client;
    FBoot_Started: Boolean;
    FBooted: Boolean;
    FBoot_Error: string;
    FBusy: Boolean;
    FApplied: Boolean;
    FAuto_Queued: Boolean;
    FFinished: Boolean;
    FExit_At: UInt64;
    FRequest_Image: TBytes;
    FWorker_Preview: TMRaster;
    FWorker_Crop: TMRaster;
    FWorker_Crop_Rect: TRectV2;
    FWorker_Stats: TSam3_Geo_Stats;
    FWorker_Hit_Centre: Boolean;
    FWorker_Hit_Corner: Boolean;
    FWorker_Ms: Int64;
    FWorker_Error: string;
    FWorker_Done: Boolean;
    FLog_Lock: TCriticalSection;
    FLog_Buffer: TStringList;
    FLog_File: TStringList;
    FLog_Path: string;
    FShot_Path: string;
    FRoi_Path: string;
    FJson_Path: string;
    FImage_Path: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Segment;
    procedure Segment_Worker;
    procedure Apply_Result;
    procedure Update_Stats_Text;
    procedure Save_Artifacts;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
    procedure Save_Exit_Files;
  public
  end;

var
  _316_Sam3_Geometry_Roi_Form: T_316_Sam3_Geometry_Roi_Form;

implementation

{$R *.fmx}

const
  C_Data_File = '_316_Sam3_Geometry_Roi_data.jpg';
  C_Roi_File = '_316_Sam3_Geometry_Roi_roi.png';
  C_Json_File = '_316_Sam3_Geometry_Roi_roi.json';
  C_Log_File = '_316_Sam3_Geometry_Roi_run.log';
  C_Shot_File = '_316_Sam3_Geometry_Roi_screen.png';
  C_Infer_Timeout = 300000;
  C_Noise_Px = 400;
  C_Hole_Min = 64;
  C_Reduction = 1.0;
  C_Pad = 14;             { pixels of air around the object in the crop }
  C_Prompt = 'swimming pool';

function Demo_Dir: string;
begin
  Result := IncludeTrailingPathDelimiter(Sam3_Exe_Dir);
end;

{ --------------------------------------------------------------------------
  logging
  -------------------------------------------------------------------------- }
procedure T_316_Sam3_Geometry_Roi_Form.Log(const S: string);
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

procedure T_316_Sam3_Geometry_Roi_Form.Flush_Log_To_Memo;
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

procedure T_316_Sam3_Geometry_Roi_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T_316_Sam3_Geometry_Roi_Form.FormCreate(Sender: TObject);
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
  FRoi_Path := Demo_Dir + C_Roi_File;
  FJson_Path := Demo_Dir + C_Json_File;
  FImage_Path := Demo_Dir + C_Data_File;

  FAuto := False;
  FAuto_Morph := '';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if (Length(arg) > 8) and SameText(Copy(arg, 1, 8), '--morph=') then
        FAuto_Morph := Copy(arg, 9, MaxInt);
    end;

  FDraw_Left := TDrawEngineInterface_FMX.Create;
  FDraw_Right := TDrawEngineInterface_FMX.Create;

  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_316_roi_client');

  { Mask clean-up switches: the ROI is fitted to the mask outline, so cleaning
    the mask also moves and resizes the returned crop. }
  FMorph_Switch := TSam3_Morph_Switch.Create(ChkMorphOpen, ChkMorphClose,
    ChkMorphErode, ChkMorphDilate, LblMorphInfo);
  FMorph_Switch.Reset(FAuto_Morph);
  FRequest_Morph := FMorph_Switch.Options;

  Log('=== 演示 _316  SAM3 几何 ROI ===');

  Log('演示作用：只在 ROI 窗口内做分割与测量，说明图像坐标系、裁剪窗口与掩膜度量之间的对应关系。');

  Log('操作：拖动/填写 ROI 框 → 点「测量」；--auto 跑完自动退出。');
  Log('程序目录   : ' + Sam3_Exe_Dir);
  Log('自动模式 : ' + BoolToStr(FAuto, True));

  Update_Stats_Text;
  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_316_Sam3_Geometry_Roi_Form.FormClose(Sender: TObject;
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

  Log('关闭演示，忙=' + BoolToStr(FBusy, True));
  Save_Exit_Files;

  if FMorph_Switch <> nil then
    FreeAndNil(FMorph_Switch);

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  { ROI demo: one tunnel, one teardown. Keeps the process image clean so the
    demo can be relaunched immediately by a copy of the same folder. }
  Sam3_Shutdown;

  EnginePool.Clear;
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  if FWorker_Crop <> nil then
    FreeAndNil(FWorker_Crop);
  DisposeObject([FDraw_Left, FDraw_Right, FBackdrop, FSource, FPreview, FCrop]);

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

procedure T_316_Sam3_Geometry_Roi_Form.Load_Source_Image;
var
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
  Set_Status('图片已载入 - 点“分割 pool”');
  BoxOriginal.Repaint;
end;

procedure T_316_Sam3_Geometry_Roi_Form.Update_Stats_Text;
begin
  if not FStats.Valid then
    begin
      LblStats.Text := 'ROI: 无'#13#10 +
        'The rectangle is taken from the polygon graph, never from the mask.';
      Exit;
    end;
  LblStats.Text :=
    Format('ROI  (graph %.1f)', [C_Reduction]) + #13#10 +
    Format('bbox %.0f, %.0f - %.0f, %.0f', [FStats.Bounds[0][0],
      FStats.Bounds[0][1], FStats.Bounds[1][0], FStats.Bounds[1][1]]) + #13#10 +
    Format('crop %.0f x %.0f  (pad %d px)', [FCrop_Rect[1][0] - FCrop_Rect[0][0],
      FCrop_Rect[1][1] - FCrop_Rect[0][1], C_Pad]) + #13#10 +
    Format('area %.0f px2   rect fill %.3f', [Abs(FStats.Poly_Area),
      FStats.Rect_Fill]) + #13#10 +
    Format('in here(centroid) = %s', [BoolToStr(FHit_Centre, True)]) + #13#10 +
    Format('in here(bbox corner) = %s', [BoolToStr(FHit_Corner, True)]) + #13#10 +
    Format('graph %d ms', [FGeom_Ms]);
end;

{ --------------------------------------------------------------------------
  boot + inference
  -------------------------------------------------------------------------- }
procedure T_316_Sam3_Geometry_Roi_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_316_Sam3_Geometry_Roi_Form.Boot_Worker;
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

procedure T_316_Sam3_Geometry_Roi_Form.BtnSegmentClick(Sender: TObject);
begin
  Start_Segment;
end;

procedure T_316_Sam3_Geometry_Roi_Form.Start_Segment;
begin
  if FBusy then
    Exit;
  if not FBooted then
    begin
      if FBoot_Error <> '' then
        Set_Status('服务未就绪: ' + FBoot_Error)
      else
        Set_Status('服务还在启动，请稍候...');
      Exit;
    end;
  if FSource = nil then
    Exit;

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
  FWorker_Error := '';
  FRequest_Morph := FMorph_Switch.Options;
  Set_Status('正在分割并裁剪 ROI...');
  Log('分段: 提示词=' + C_Prompt);
  TCompute.RunM_NP(Segment_Worker);
end;

procedure T_316_Sam3_Geometry_Roi_Form.Segment_Worker;
var
  job: TSam3_Job;
  mask, clean: TMRaster;
  graph: T2DPolygonGraph;
  stats: TSam3_Geo_Stats;
  idx, x1, y1, x2, y2: Integer;
  pts_before: Integer;
  sw: TStopwatch;
  work: TMRaster;
  roi: TRectV2;
begin
  graph := nil;
  FWorker_Preview := nil;
  FWorker_Crop := nil;
  FWorker_Error := '';
  sw := TStopwatch.StartNew;

  if not FClient.Segment_Text(C_Prompt, FRequest_Image, C_Infer_Timeout, 3000,
    job) then
    begin
      FWorker_Error := 'transport: ' + FClient.Last_Error;
      FWorker_Done := True;
      Exit;
    end;
  if (not job.Ok) or (Length(job.Detections) = 0) then
    begin
      if job.Ok then
        FWorker_Error := 'no detection'
      else
        FWorker_Error := 'service: ' + job.Error_;
      FWorker_Done := True;
      Exit;
    end;
  Log(Format('推理完成，用时 %d ms', [sw.ElapsedMilliseconds]));

  idx := job.Find_Artifact('det_0.mask.png');
  if idx < 0 then
    begin
      FWorker_Error := 'mask artifact missing';
      FWorker_Done := True;
      Exit;
    end;
  mask := Sam3_Raster_From_Bytes(job.Artifacts[idx].Data, FWorker_Error);
  if mask = nil then
    begin
      FWorker_Done := True;
      Exit;
    end;
  { Mask clean-up before polygon tracing: the ROI and the stats both follow the
    outline, so this is the one place where it has to happen. }
  if Sam3_Morph_Active(FRequest_Morph) then
    begin
      clean := Sam3_Morph_Apply(mask, FRequest_Morph);
      if clean <> nil then
        begin
          FreeAndNil(mask);
          mask := clean;
          Log('掩膜形态: ' + Sam3_Morph_Summary(FRequest_Morph));
        end;
    end;
  try
    sw := TStopwatch.StartNew;
    if not Sam3_Geometry_From_Mask(mask, C_Reduction, C_Noise_Px, graph, stats) then
      begin
        FWorker_Error := 'mask produced no polygon';
        FWorker_Done := True;
        Exit;
      end;
    Sam3_Geo_Prune_Small_Holes(graph, C_Hole_Min);
    { Vector half of the clean-up chain: smooth the outline before the bounds are
      read, so the ROI follows a soft contour instead of the pixel staircase. }
    if FRequest_Morph.Smooth_Contour then
      begin
        pts_before := graph.Surround.Count;
        Sam3_Morph_Smooth_Graph(graph);
        Log(Format('轮廓平滑: %d -> %d 点',
          [pts_before, graph.Surround.Count]));
      end;
    FWorker_Ms := sw.ElapsedMilliseconds;

    { Padded, image-clipped ROI straight from the graph bounds. }
    x1 := Floor(stats.Bounds[0][0]) - C_Pad;
    y1 := Floor(stats.Bounds[0][1]) - C_Pad;
    x2 := Ceil(stats.Bounds[1][0]) + C_Pad;
    y2 := Ceil(stats.Bounds[1][1]) + C_Pad;
    if x1 < 0 then
      x1 := 0;
    if y1 < 0 then
      y1 := 0;
    if x2 > mask.Width - 1 then
      x2 := mask.Width - 1;
    if y2 > mask.Height - 1 then
      y2 := mask.Height - 1;
    roi := MakeRectV2(x1, y1, x2, y2);
    FWorker_Crop_Rect := roi;

    { Containment is the cheap semantic test the raster could not give: the
      centroid must be inside, a bbox corner normally is not. }
    FWorker_Hit_Centre := graph.InHere(stats.Centroid);
    FWorker_Hit_Corner := graph.InHere(MakeVec2(x1, y1));

    work := FSource.Clone;
    if work <> nil then
      begin
        Sam3_Blend_Mask(work, mask, Sam3_RGBA(0, 170, 255, 255), 78);
        work.OpenAgg;
        work.Agg.LineWidth := 2;
        work.DrawPolygon(graph, Sam3_RGBA(255, 255, 255, 255));
        Sam3_Draw_Box(work, x1, y1, x2, y2, Sam3_RGBA(255, 196, 0, 255), 2);
        Sam3_Draw_Box(work, Round(stats.Centroid[0]) - 5,
          Round(stats.Centroid[1]) - 5, Round(stats.Centroid[0]) + 5,
          Round(stats.Centroid[1]) + 5, Sam3_RGBA(255, 64, 64, 255), 1);
        FWorker_Preview := work;
      end;

    { Cut the ROI with the generic projection path, so the crop is a real
      resample of the photo and not a second copy of the mask. }
    FWorker_Crop := NewRaster;
    FWorker_Crop.SetSize(x2 - x1 + 1, y2 - y1 + 1, Sam3_RGBA(0, 0, 0, 255));
    FWorker_Crop.Projection(FSource, roi, FWorker_Crop.BoundsRectV2, True, 1.0);

    FWorker_Stats := stats;
  finally
    if graph <> nil then
      FreeAndNil(graph);
    FreeAndNil(mask);
  end;
  FWorker_Done := True;
end;

procedure T_316_Sam3_Geometry_Roi_Form.Apply_Result;
begin
  FBusy := False;
  FApplied := True;

  if (FWorker_Error <> '') or (FWorker_Crop = nil) then
    begin
      Log('应用: ' + FWorker_Error);
      Set_Status('ROI 失败: ' + FWorker_Error);
      if FWorker_Preview <> nil then
        FreeAndNil(FWorker_Preview);
      if FWorker_Crop <> nil then
        FreeAndNil(FWorker_Crop);
      Exit;
    end;

  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FCrop <> nil then
    FreeAndNil(FCrop);

  FPreview := FWorker_Preview;
  FWorker_Preview := nil;
  FCrop := FWorker_Crop;
  FWorker_Crop := nil;
  FStats := FWorker_Stats;
  FCrop_Rect := FWorker_Crop_Rect;
  FHit_Centre := FWorker_Hit_Centre;
  FHit_Corner := FWorker_Hit_Corner;
  FGeom_Ms := FWorker_Ms;

  Log(Format('ROI: %.0f,%.0f - %.0f,%.0f  裁剪 %dx%d  中心=%s 角点=%s',
    [FCrop_Rect[0][0], FCrop_Rect[0][1], FCrop_Rect[1][0], FCrop_Rect[1][1],
    FCrop.Width, FCrop.Height, BoolToStr(FHit_Centre, True),
    BoolToStr(FHit_Corner, True)]));

  try
    FCrop.SaveToPNGFile(FRoi_Path);
    Log('ROI 已保存: ' + ExtractFileName(FRoi_Path));
  except
    on e: Exception do
      Log('ROI 保存失败: ' + e.Message);
  end;

  Update_Stats_Text;
  Set_Status(Format('ROI %dx%d 就绪', [FCrop.Width, FCrop.Height]));
  BoxOriginal.Repaint;
  BoxRoi.Repaint;
end;

{ --------------------------------------------------------------------------
  save
  -------------------------------------------------------------------------- }
procedure T_316_Sam3_Geometry_Roi_Form.BtnSaveClick(Sender: TObject);
begin
  Save_Artifacts;
end;

procedure T_316_Sam3_Geometry_Roi_Form.Save_Artifacts;
var
  json: string;
begin
  if not FApplied or (FCrop = nil) then
    begin
      Set_Status('没有可保存的内容 - 请先分割');
      Exit;
    end;
  json := Format('{"image":"%s","prompt":"%s","crop":[%.0f,%.0f,%.0f,%.0f],' +
    '"crop_size":[%d,%d],"pad":%d,"area":%.1f,"rect_fill":%.4f,' +
    '"solidity":%.4f,"centroid":[%.1f,%.1f],"hit_centroid":%s,"hit_corner":%s}',
    [ExtractFileName(FImage_Path), C_Prompt, FCrop_Rect[0][0], FCrop_Rect[0][1],
    FCrop_Rect[1][0], FCrop_Rect[1][1], FCrop.Width, FCrop.Height, C_Pad,
    Abs(FStats.Poly_Area), FStats.Rect_Fill, FStats.Solidity,
    FStats.Centroid[0], FStats.Centroid[1],
    IfThen(FHit_Centre, 'true', 'false'), IfThen(FHit_Corner, 'true', 'false')]);
  try
    TFile.WriteAllText(FJson_Path, json, TEncoding.UTF8);
    Log('JSON 已保存: ' + ExtractFileName(FJson_Path));
    Set_Status('已保存 ROI 与 JSON');
  except
    on e: Exception do
      Log('JSON 保存失败: ' + e.Message);
  end;
end;

{ --------------------------------------------------------------------------
  painting
  -------------------------------------------------------------------------- }
procedure T_316_Sam3_Geometry_Roi_Form.Draw_One(Box: TPaintBox;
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

procedure T_316_Sam3_Geometry_Roi_Form.BoxOriginalPaint(Sender: TObject);
begin
  if FPreview <> nil then
    Draw_One(BoxOriginal, FDraw_Left, FPreview)
  else
    Draw_One(BoxOriginal, FDraw_Left, FSource);
end;

procedure T_316_Sam3_Geometry_Roi_Form.BoxRoiPaint(Sender: TObject);
begin
  Draw_One(BoxRoi, FDraw_Right, FCrop);
end;

{ --------------------------------------------------------------------------
  timer + auto driver
  -------------------------------------------------------------------------- }
procedure T_316_Sam3_Geometry_Roi_Form.ChkMorphChange(Sender: TObject);
begin
  if (FMorph_Switch = nil) or (not FMorph_Switch.Sync) then
    Exit;
  Log('掩膜开关: ' + Sam3_Morph_Summary(FMorph_Switch.Options) +
    ' (applies to the next segment)');
end;

procedure T_316_Sam3_Geometry_Roi_Form.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 点“分割 pool”');
      if FAuto then
        begin
          FAuto_Queued := True;
          Log('自动: 排队文本提示');
          Start_Segment;
        end;
    end;

  if FWorker_Done and (not FApplied) then
    Apply_Result;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      Save_Artifacts;
      FExit_At := GetTickCount64 + 1400;
      Log('自动: ROI 已应用，即将关闭');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T_316_Sam3_Geometry_Roi_Form.Save_Exit_Files;
begin
  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _316 结束 ===');
end;

end.
