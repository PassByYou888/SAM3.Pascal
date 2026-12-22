unit _316_Sam3_Geometry_RoiForm;

{ ******************************************************************************
  Demo _316 (Lazarus / FPC port) - geometry drives the next step, not the mask.

  Ported from the Delphi demo tree\_316_Sam3_Geometry_Roi (Delphi 13 / FMX).

  After a mask has become a polygon graph it can answer questions the raster
  could not answer cheaply:

    * where is the object, exactly - BoundBox in image pixels;
    * is a given point inside the object - InHere, holes respected;
    * how much of its bounding box does it actually fill - Rect_Fill;
    * what is the smallest crop that still contains it - the padded BoundBox.

  The demo uses the last one to cut a real ROI out of the photo and shows the
  cut beside the full frame. Nothing in the crop path touches the mask pixels:
  the rectangle comes from the graph, so it stays valid after simplification.

  What changed for the port, and why
    * the two TPaintBox panes became TDrawEngine_OpenGL surfaces in the .lfm,
      so the left pane can show the photo with the mask tinted, the graph
      stroked, the ROI box and the centroid cross, and the right pane can show
      the crop - both through the same Z.DrawEngine as the rest of the suite;
    * FMX's TDrawEngineInterface_FMX pair is gone: each surface owns its engine;
    * TStopwatch does not exist on FPC, so every timing is GetTickCount64;
    * TFile.ReadAllBytes / TFile.WriteAllText are System.IOUtils calls; the photo
      comes from Sam3ReadFileBytes and the JSON from Sam3WriteFileText, both in
      Sam3Port.Kit (UTF-8, CR+LF);
    * IfThen(Boolean, string, string) is not used: with this FPC build it drags
      in an unspecialised generic, so the two JSON flags are written by hand;
    * the switch row is the LCL twin (Sam3Port.MorphUI); the run log, the
      exe-relative file naming and the exit screenshot come from Sam3Port.Kit;
      the layout self check comes from Sam3Port.Audit.

  Command line
    _316_Sam3_Geometry_Roi.exe              interactive
    _316_Sam3_Geometry_Roi.exe --auto       segment "swimming pool", cut, exit
    ... --prompt=text                       segment something else
    ... --pad=N                              air around the object, default 14
    ... --morph=denoise,morph,prune,smooth   mask clean-up switches
  ****************************************************************************** }

{$mode objfpc}{$H+}
{$CODEPAGE UTF8}

interface

uses
  SysUtils, Classes, SyncObjs, Controls, Forms, StdCtrls, ExtCtrls, Graphics,
  Math,
  Z.Core, Z.PascalStrings, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster,
  Z.DrawEngine, Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Geometry, Z.Sam3.Morph,
  Sam3Port.Kit, Sam3Port.MorphUI, Sam3Port.Audit;

type
  T316GeometryRoiForm = class(TForm)
    pnlTop: TPanel;
    btnSegment: TButton;
    btnSave: TButton;
    lblHint: TLabel;
    lblStatus: TLabel;
    lblMorph: TLabel;
    chkDenoise: TCheckBox;
    chkMorph: TCheckBox;
    chkPrune: TCheckBox;
    chkSmooth: TCheckBox;
    lblMorphInfo: TLabel;
    pnlLog: TPanel;
    memoLog: TMemo;
    pnlSource: TPanel;
    glOriginal: TDrawEngine_OpenGL;
    pnlResult: TPanel;
    glRoi: TDrawEngine_OpenGL;
    lblStats: TLabel;
    timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure FormDestroy(Sender: TObject);
    procedure BtnSegmentClick(Sender: TObject);
    procedure BtnSaveClick(Sender: TObject);
    procedure ChkMorphChange(Sender: TObject);
    procedure OriginalRender(Sender: TObject);
    procedure RoiRender(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAuto_Morph: string;
    FAudit_Done: Boolean;
    FPrompt: string;
    FPad: Integer;
    FMorph_Switch: TSam3MorphSwitch;
    FRequest_Morph: TSam3_Morph_Options;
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
    FLog: TSam3PortLog;
    FShot_Path: string;
    FRoi_Path: string;
    FJson_Path: string;
    FImage_Path: string;
    FService_Log_Path: string;
    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Segment;
    procedure Segment_Worker;
    procedure Apply_Result;
    procedure Update_Stats_Text;
    procedure Save_Artifacts;
    procedure Dispose_Products;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3GeometryRoiForm: T316GeometryRoiForm;

implementation

{$R *.lfm}

const
  { One inference of this model takes 77 to 103 s on this machine (measured by
    _310, _314 and _315), so the transport timeout is far above that. }
  C_Infer_Timeout = 300000;
  { Segmented islands below this size are specks, not shape. }
  C_Noise_Px = 400;
  { Enclosed pockets below this area (px2) are noise and dropped before the
    graph is measured, otherwise the bounds grow a hairy tail. }
  C_Hole_Min = 64;
  { Simplification tolerance and the air kept around the object in the crop. }
  C_Reduction = 1.0;
  C_Pad_Default = 14;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T316GeometryRoiForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T316GeometryRoiForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T316GeometryRoiForm.FormCreate(Sender: TObject);
var
  arg: string;
  i: Integer;
begin
  FShot_Path := Sam3SideFile('_screen.png');
  FRoi_Path := Sam3SideFile('_roi.png');
  FJson_Path := Sam3SideFile('_roi.json');
  FImage_Path := Sam3SideFile('_data.jpg');
  FService_Log_Path := Sam3SideFile('_service.log');
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));

  FAuto := False;
  FAuto_Morph := '';
  FPrompt := 'swimming pool';
  FPad := C_Pad_Default;
  for i := 1 to ParamCount do
  begin
    arg := ParamStr(i);
    if SameText(arg, '--auto') then
      FAuto := True
    else if (Length(arg) > 8) and SameText(Copy(arg, 1, 8), '--morph=') then
      FAuto_Morph := Copy(arg, 9, MaxInt)
    else if (Length(arg) > 9) and SameText(Copy(arg, 1, 9), '--prompt=') then
      FPrompt := Copy(arg, 10, MaxInt)
    else if (Length(arg) > 6) and SameText(Copy(arg, 1, 6), '--pad=') then
      FPad := StrToIntDef(Copy(arg, 7, MaxInt), C_Pad_Default);
  end;
  if FPad < 0 then
    FPad := 0;

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  glOriginal.OnRender := @OriginalRender;
  glRoi.OnRender := @RoiRender;

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_316_roi_client');

  { Mask clean-up switches: the ROI is fitted to the mask outline, so cleaning
    the mask also moves and resizes the returned crop. }
  FMorph_Switch := TSam3MorphSwitch.Create(chkDenoise, chkMorph, chkPrune,
    chkSmooth, lblMorphInfo);
  FMorph_Switch.Reset(FAuto_Morph);
  FRequest_Morph := FMorph_Switch.Options;

  Log('=== demo _316  SAM3 geometry ROI ===');
  Log('Purpose: take the bounding box of the polygon graph (not of the mask), ' +
    'pad it, clip it to the frame and cut a real crop out of the photo. It is ' +
    'how segmentation hands a clean region to the next stage of a pipeline.');
  Log('How to use: [Segment] runs one inference and cuts the ROI; [Save ROI] ' +
    'writes the crop and its JSON beside the exe.');
  Log('program dir : ' + Sam3ExeDir);
  Log('service exe : ' + Sam3_Service_Exe_Path);
  Log(Format('prompt      : %s   pad %d px', [FPrompt, FPad]));
  Log('auto mode   : ' + BoolWord(FAuto));

  Update_Stats_Text;
  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T316GeometryRoiForm.FormClose(Sender: TObject;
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

  Log('closing the demo, busy=' + BoolWord(FBusy));
  Save_Exit_Files;

  { The switch only holds pointers to controls, so it must go first. }
  FreeAndNil(FMorph_Switch);
  if FClient <> nil then
  begin
    FClient.Stop;
    FreeAndNil(FClient);
  end;
  { Client first, then the framework: the tunnel and the raster engine live in
    the same process here. }
  Sam3_Shutdown;
  FLog.CloseFile;
end;

procedure T316GeometryRoiForm.FormDestroy(Sender: TObject);
begin
  EnginePool.Clear;
  Dispose_Products;
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  if FWorker_Crop <> nil then
    FreeAndNil(FWorker_Crop);
  if FSource <> nil then
    DisposeObject(FSource);
  if FBackdrop <> nil then
    DisposeObject(FBackdrop);
  FreeAndNil(FLog);
end;

{ Releases everything the ROI side owns; the single release point for the UI
  copies, called from Apply, from Clear and from FormDestroy. }
procedure T316GeometryRoiForm.Dispose_Products;
begin
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FCrop <> nil then
    FreeAndNil(FCrop);
  FillChar(FStats, SizeOf(FStats), 0);
  FillChar(FCrop_Rect, SizeOf(FCrop_Rect), 0);
  FHit_Centre := False;
  FHit_Corner := False;
  FGeom_Ms := 0;
end;

procedure T316GeometryRoiForm.Load_Source_Image;
var
  err: string;
begin
  if FSource <> nil then
    DisposeObject(FSource);
  FSource := Sam3_Raster_From_File(FImage_Path, err);
  if FSource = nil then
  begin
    Log('source photo failed: ' + err);
    Set_Status('missing photo: ' + ExtractFileName(FImage_Path));
    Exit;
  end;
  Log(Format('source photo: %s (%dx%d)', [ExtractFileName(FImage_Path),
    FSource.Width, FSource.Height]));
  Set_Status('photo loaded - press [Segment]');
  glOriginal.InvalidateGL;
end;

procedure T316GeometryRoiForm.Update_Stats_Text;
var
  sl: TStringList;
begin
  sl := TStringList.Create;
  try
    if not FStats.Valid then
    begin
      sl.Add('ROI: none');
      sl.Add('The rectangle is taken from the polygon graph, never from the mask.');
    end
    else
    begin
      sl.Add(Format('ROI  (graph reduction %.1f)', [C_Reduction]));
      sl.Add(Format('bbox %.0f, %.0f - %.0f, %.0f', [FStats.Bounds[0][0],
        FStats.Bounds[0][1], FStats.Bounds[1][0], FStats.Bounds[1][1]]));
      sl.Add(Format('crop %.0f x %.0f  (pad %d px)',
        [FCrop_Rect[1][0] - FCrop_Rect[0][0], FCrop_Rect[1][1] - FCrop_Rect[0][1],
        FPad]));
      sl.Add(Format('area %.0f px2  rect fill %.3f', [Abs(FStats.Poly_Area),
        FStats.Rect_Fill]));
      sl.Add('in here (centroid)   = ' + BoolWord(FHit_Centre));
      sl.Add('in here (bbox corner) = ' + BoolWord(FHit_Corner));
      sl.Add(Format('graph %d ms', [FGeom_Ms]));
    end;
    if lblStats.Caption <> sl.Text then
      lblStats.Caption := sl.Text;
  finally
    sl.Free;
  end;
end;

{ --------------------------------------------------------------------------
  boot + inference
  -------------------------------------------------------------------------- }
procedure T316GeometryRoiForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('connecting to the SAM3 service...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T316GeometryRoiForm.Boot_Worker;
var
  detail: string;
begin
  Log('probe: endpoint ' + Sam3_Endpoint);
  if Sam3BootOrLaunch(FClient, Sam3_Endpoint, FService_Log_Path, C_Infer_Timeout,
    detail) then
  begin
    FBooted := True;
    Log('probe: ' + detail);
  end
  else
  begin
    FBoot_Error := detail;
    Log('probe failed: ' + detail);
  end;
end;

procedure T316GeometryRoiForm.BtnSegmentClick(Sender: TObject);
begin
  Start_Segment;
end;

procedure T316GeometryRoiForm.Start_Segment;
begin
  if FBusy then
    Exit;
  if not FBooted then
  begin
    if FBoot_Error <> '' then
      Set_Status('service not ready - see the log')
    else
      Set_Status('the service is still starting, please wait...');
    Exit;
  end;
  if FSource = nil then
  begin
    Set_Status('no photo loaded');
    Exit;
  end;

  { The client wants the exact bytes of the request image. }
  FRequest_Image := Sam3ReadFileBytes(FImage_Path);
  if Length(FRequest_Image) = 0 then
  begin
    Log('reading the photo failed');
    Set_Status('reading the photo failed');
    Exit;
  end;

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FWorker_Error := '';
  FRequest_Morph := FMorph_Switch.Options;
  Set_Status(Format('segmenting "%s" and cutting the ROI...', [FPrompt]));
  Log('segment: prompt=' + FPrompt + ' morph=' +
    Sam3_Morph_Summary(FRequest_Morph));
  TCompute.RunM_NP(@Segment_Worker);
end;

procedure T316GeometryRoiForm.Segment_Worker;
var
  job: TSam3_Job;
  mask, clean: TMRaster;
  graph: T2DPolygonGraph;
  stats: TSam3_Geo_Stats;
  idx, x1, y1, x2, y2: Integer;
  pts_before: Integer;
  t0, t1: UInt64;
  work: TMRaster;
  roi: TRectV2;
begin
  graph := nil;
  FWorker_Preview := nil;
  FWorker_Crop := nil;
  FWorker_Error := '';
  FWorker_Ms := 0;

  t0 := GetTickCount64;
  if not FClient.Segment_Text(FPrompt, FRequest_Image, C_Infer_Timeout, 3000,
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
  Log(Format('inference done: %d instance(s), %d ms',
    [Length(job.Detections), Int64(GetTickCount64 - t0)]));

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
      Log('mask morphology: ' + Sam3_Morph_Summary(FRequest_Morph));
    end;
  end;
  try
    t1 := GetTickCount64;
    if not Sam3_Geometry_From_Mask(mask, C_Reduction, C_Noise_Px, graph, stats)
    then
    begin
      FWorker_Error := 'mask produced no polygon';
      FWorker_Done := True;
      Exit;
    end;
    Sam3_Geo_Prune_Small_Holes(graph, C_Hole_Min);
    { Vector half of the clean-up chain: smooth the outline before the bounds
      are read, so the ROI follows a soft contour instead of the pixel
      staircase. }
    if FRequest_Morph.Smooth_Contour then
    begin
      pts_before := graph.Surround.Count;
      Sam3_Morph_Smooth_Graph(graph);
      Log(Format('contour smooth: %d -> %d points', [pts_before,
        graph.Surround.Count]));
    end;
    FWorker_Ms := Int64(GetTickCount64 - t1);

    { Padded, image-clipped ROI straight from the graph bounds. }
    x1 := Floor(stats.Bounds[0][0]) - FPad;
    y1 := Floor(stats.Bounds[0][1]) - FPad;
    x2 := Ceil(stats.Bounds[1][0]) + FPad;
    y2 := Ceil(stats.Bounds[1][1]) + FPad;
    if x1 < 0 then
      x1 := 0;
    if y1 < 0 then
      y1 := 0;
    if x2 > mask.Width - 1 then
      x2 := mask.Width - 1;
    if y2 > mask.Height - 1 then
      y2 := mask.Height - 1;
    roi := RectV2(x1, y1, x2, y2);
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
    FWorker_Crop := NewRaster();
    FWorker_Crop.SetSize(x2 - x1 + 1, y2 - y1 + 1, Sam3_RGBA(0, 0, 0, 255));
    FWorker_Crop.Projection(FSource, roi, FWorker_Crop.BoundsRectV2, True, 1.0);

    FWorker_Stats := stats;
    Log(Format('roi: %.0f,%.0f - %.0f,%.0f  crop %dx%d  centre=%s corner=%s',
      [roi[0][0], roi[0][1], roi[1][0], roi[1][1], x2 - x1 + 1, y2 - y1 + 1,
      BoolWord(FWorker_Hit_Centre), BoolWord(FWorker_Hit_Corner)]));
  finally
    if graph <> nil then
      FreeAndNil(graph);
    FreeAndNil(mask);
  end;
  FWorker_Done := True;
end;

procedure T316GeometryRoiForm.Apply_Result;
begin
  FBusy := False;
  FApplied := True;

  if (FWorker_Error <> '') or (FWorker_Crop = nil) then
  begin
    Log('apply: ' + FWorker_Error);
    Set_Status('ROI failed: ' + FWorker_Error);
    if FWorker_Preview <> nil then
      FreeAndNil(FWorker_Preview);
    if FWorker_Crop <> nil then
      FreeAndNil(FWorker_Crop);
    Exit;
  end;

  Dispose_Products;
  FPreview := FWorker_Preview;
  FWorker_Preview := nil;
  FCrop := FWorker_Crop;
  FWorker_Crop := nil;
  FStats := FWorker_Stats;
  FCrop_Rect := FWorker_Crop_Rect;
  FHit_Centre := FWorker_Hit_Centre;
  FHit_Corner := FWorker_Hit_Corner;
  FGeom_Ms := FWorker_Ms;

  Log(Format('ROI: %.0f,%.0f - %.0f,%.0f  crop %dx%d  area %.0f  rect fill %.3f',
    [FCrop_Rect[0][0], FCrop_Rect[0][1], FCrop_Rect[1][0], FCrop_Rect[1][1],
    FCrop.Width, FCrop.Height, Abs(FStats.Poly_Area), FStats.Rect_Fill]));

  { Upstream saves the crop as soon as it exists, not only from the Save button:
    the crop is the product of this page. }
  try
    FCrop.SaveToPNGFile(FRoi_Path);
    Log('ROI raster saved: ' + ExtractFileName(FRoi_Path));
  except
    on e: Exception do
      Log('ROI raster save failed: ' + e.Message);
  end;

  Update_Stats_Text;
  Set_Status(Format('ROI %dx%d ready', [FCrop.Width, FCrop.Height]));
  glOriginal.InvalidateGL;
  glRoi.InvalidateGL;
end;

{ --------------------------------------------------------------------------
  save
  -------------------------------------------------------------------------- }
procedure T316GeometryRoiForm.BtnSaveClick(Sender: TObject);
begin
  Save_Artifacts;
end;

procedure T316GeometryRoiForm.Save_Artifacts;
var
  json: string;
  hit_c, hit_k: string;
begin
  if (not FApplied) or (FCrop = nil) then
  begin
    Set_Status('nothing to save - segment first');
    Exit;
  end;

  { IfThen(Boolean, string, string) is avoided on purpose, see the unit header. }
  if FHit_Centre then
    hit_c := 'true'
  else
    hit_c := 'false';
  if FHit_Corner then
    hit_k := 'true'
  else
    hit_k := 'false';

  json := Format('{"image":"%s","prompt":"%s","crop":[%.0f,%.0f,%.0f,%.0f],' +
    '"crop_size":[%d,%d],"pad":%d,"area":%.1f,"rect_fill":%.4f,' +
    '"solidity":%.4f,"centroid":[%.1f,%.1f],"hit_centroid":%s,"hit_corner":%s}',
    [ExtractFileName(FImage_Path), FPrompt, FCrop_Rect[0][0], FCrop_Rect[0][1],
    FCrop_Rect[1][0], FCrop_Rect[1][1], FCrop.Width, FCrop.Height, FPad,
    Abs(FStats.Poly_Area), FStats.Rect_Fill, FStats.Solidity,
    FStats.Centroid[0], FStats.Centroid[1], hit_c, hit_k]);

  if Sam3WriteFileText(FJson_Path, json) then
  begin
    Log(Format('JSON saved: %s (%d chars)', [ExtractFileName(FJson_Path),
      Length(json)]));
    Set_Status('ROI and JSON saved beside the exe');
  end
  else
    Log('JSON save failed: ' + ExtractFileName(FJson_Path));
end;

{ --------------------------------------------------------------------------
  painting
  -------------------------------------------------------------------------- }
procedure T316GeometryRoiForm.OriginalRender(Sender: TObject);
begin
  if FPreview <> nil then
    Sam3PaintRaster(glOriginal.Engine, FPreview, glOriginal.Engine.ScreenRect,
      FBackdrop)
  else
    Sam3PaintRaster(glOriginal.Engine, FSource, glOriginal.Engine.ScreenRect,
      FBackdrop);
end;

procedure T316GeometryRoiForm.RoiRender(Sender: TObject);
begin
  Sam3PaintRaster(glRoi.Engine, FCrop, glRoi.Engine.ScreenRect, FBackdrop);
end;

procedure T316GeometryRoiForm.ChkMorphChange(Sender: TObject);
begin
  if (FMorph_Switch = nil) or (not FMorph_Switch.Sync) then
    Exit;
  Log('mask switches: ' + Sam3_Morph_Summary(FMorph_Switch.Options) +
    ' (applies to the next segment)');
end;

{ --------------------------------------------------------------------------
  timer + auto driver
  -------------------------------------------------------------------------- }
procedure T316GeometryRoiForm.Timer1Timer(Sender: TObject);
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

  if (not FBooted) and (FBoot_Error <> '') then
  begin
    if not FAuto_Queued then
    begin
      FAuto_Queued := True;
      Set_Status('service error - see the log');
      if FAuto then
        FExit_At := GetTickCount64 + 800;
    end;
  end
  else if FBooted and (not FBusy) and (not FApplied) and (not FAuto_Queued) then
  begin
    Set_Status('service ready - press [Segment]');
    if FAuto then
    begin
      FAuto_Queued := True;
      Log('auto: queueing the text prompt');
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
    Log('auto: ROI applied, closing soon');
  end;

  if FExit_At > 0 then
  begin
    if GetTickCount64 >= FExit_At then
      Close
    else
      Invalidate;
  end;
end;

procedure T316GeometryRoiForm.Save_Exit_Files;
var
  detail: string;
begin
  Log(Format('gl surfaces: left drawcalls=%d err=%d | right drawcalls=%d err=%d',
    [glOriginal.GLInterface.DrawCallCount, glOriginal.GLInterface.LastGLError,
    glRoi.GLInterface.DrawCallCount, glRoi.GLInterface.LastGLError]));
  if Sam3CaptureForm(Self, FShot_Path, detail) then
    Log('screenshot saved: ' + ExtractFileName(FShot_Path) + ' (' + detail + ')')
  else
    Log('screenshot failed: ' + detail);
  Log('=== demo _316 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
