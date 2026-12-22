unit _314_Sam3_Mask_GeometryForm;

{ ******************************************************************************
  Demo _314 (Lazarus / FPC port) - SAM3 mask becomes Z geometry.

  Ported from the Delphi demo tree\_314_Sam3_Mask_Geometry (Delphi 13 / FMX).

  The chain this page demonstrates, unchanged from upstream:

      mask PNG -> binary -> segmentation -> polygon graph -> TSam3_Geo_Stats
               -> measurements, JSON export, two rendered panes

  What changed for the port, and why
    * The two TPaintBox panes became TDrawEngine_OpenGL surfaces in the .lfm, so
      the left pane can show the photo with the mask tinted and the graph stroked
      on top, and the right pane can show the graph alone - both through the same
      Z.DrawEngine that every other demo of this suite uses.
    * FMX's TDrawEngineInterface_FMX pair is gone: each surface owns its engine,
      so the paint handlers use glSource.Engine / glGeom.Engine.
    * TStopwatch does not exist on FPC, so every timing is GetTickCount64.
    * TFile.ReadAllBytes / TFile.WriteAllText are System.IOUtils calls; here the
      photo is read with a TFileStream and the JSON is written as bytes so the
      file keeps its UTF-8 payload.
    * The statistics block is a read-only TMemo instead of a multi line TLabel:
      LCL labels are not a reliable place for nine lines of numbers, and a memo
      keeps the text selectable, which is what a human wants from a measurement
      panel.
    * The switch row is the LCL twin (Sam3Port.MorphUI), same four stages as
      upstream: denoise, open+close, prune+fill, contour smooth.
    * The run log, the exe-relative file naming and the exit screenshot come from
      Sam3Port.Kit; the layout self check comes from Sam3Port.Audit.

  Command line
    _314_Sam3_Mask_Geometry.exe                 interactive
    _314_Sam3_Mask_Geometry.exe --auto          segment "person", build, export, exit
    ... --morph=denoise,morph,prune,smooth      mask clean-up switches
    ... --rule=minarea:64,minfill:0.1,max:3     post rules for the blob verdict
  ****************************************************************************** }

{$mode objfpc}{$H+}
{$CODEPAGE UTF8}

interface

uses
  SysUtils, Classes, SyncObjs, Controls, Forms, StdCtrls, ExtCtrls, Graphics,
  Math, StrUtils,
  Z.Core, Z.PascalStrings, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster,
  Z.DrawEngine, Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Geometry, Z.Sam3.Morph,
  Z.Sam3.Post,
  Sam3Port.Kit, Sam3Port.MorphUI, Sam3Port.Audit;

type
  T314MaskGeometryForm = class(TForm)
    pnlTop: TPanel;
    btnSegment: TButton;
    btnDetail: TButton;
    btnExport: TButton;
    btnClear: TButton;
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
    glSource: TDrawEngine_OpenGL;
    pnlResult: TPanel;
    glGeom: TDrawEngine_OpenGL;
    memoStats: TMemo;
    timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure FormDestroy(Sender: TObject);
    procedure BtnSegmentClick(Sender: TObject);
    procedure BtnDetailClick(Sender: TObject);
    procedure BtnExportClick(Sender: TObject);
    procedure BtnClearClick(Sender: TObject);
    procedure ChkMorphChange(Sender: TObject);
    procedure SourceRender(Sender: TObject);
    procedure GeomRender(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAuto_Morph: string;
    FAuto_Rule: string;
    FAudit_Done: Boolean;
    FRules: TSam3_Post_Rules;
    FMorph_Switch: TSam3MorphSwitch;
    FRequest_Morph: TSam3_Morph_Options;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;      { photo + tinted mask + vector outline }
    FGeom_Raster: TMRaster;  { the graph rasterised on an empty background }
    FMask: TMRaster;         { cached mask: the source of every rebuild }
    FGraphs: TSam3_Geo_GraphArray;
    FStats: TSam3_Geo_Stats;
    FPost: TSam3_Post_Result;
    FReduction: TGeoFloat;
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
    FWorker_Mask: TMRaster;
    FWorker_Graphs: TSam3_Geo_GraphArray;
    FWorker_Stats: TSam3_Geo_Stats;
    FWorker_Preview: TMRaster;
    FWorker_Geom: TMRaster;
    FWorker_Post: TSam3_Post_Result;
    FWorker_Ms: Int64;
    FWorker_Error: string;
    FWorker_Done: Boolean;
    FLog: TSam3PortLog;
    FShot_Path: string;
    FGeom_Path: string;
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
    procedure Detail_Rebuild_Worker;
    procedure Build_Products(Mask: TMRaster; out Graphs: TSam3_Geo_GraphArray;
      out Stats: TSam3_Geo_Stats; out Preview, Geom: TMRaster;
      out Ms: Int64; out Error_: string);
    procedure Apply_Result;
    procedure Update_Detail_Text;
    procedure Update_Stats_Text;
    procedure Export_Geometry;
    procedure Dispose_Products;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3MaskGeometryForm: T314MaskGeometryForm;

implementation

{$R *.lfm}

const
  C_Infer_Timeout = 300000;
  { Segmented islands below this size are specks, not shape. }
  C_Noise_Px = 400;
  { Enclosed pockets below this area (px2) are noise and dropped before the
    graph is measured, otherwise the outline looks hairy and holes are endless. }
  C_Hole_Min = 64;
  C_Prompt = 'person';
  { Simplification tolerances offered by the Detail button. 0 keeps every pixel
    step of the silhouette, larger values collapse it into fewer, longer edges. }
  C_Reductions: array [0 .. 3] of TGeoFloat = (0.0, 1.0, 2.0, 4.0);

{ File I/O lives in Sam3Port.Kit (Sam3ReadFileBytes / Sam3WriteFileText) so
  every demo of this port opens a file the same way; the two local helpers that
  used to sit here were promoted there when _315 needed the same two calls. }

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T314MaskGeometryForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T314MaskGeometryForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T314MaskGeometryForm.FormCreate(Sender: TObject);
var
  arg, buf: string;
  i: Integer;
begin
  FShot_Path := Sam3SideFile('_screen.png');
  FGeom_Path := Sam3SideFile('_geom.png');
  FJson_Path := Sam3SideFile('_geom.json');
  FImage_Path := Sam3SideFile('_data.jpg');
  FService_Log_Path := Sam3SideFile('_service.log');
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));

  FAuto := False;
  FAuto_Morph := '';
  FAuto_Rule := '';
  for i := 1 to ParamCount do
  begin
    arg := ParamStr(i);
    if SameText(arg, '--auto') then
      FAuto := True
    else if (Length(arg) > 8) and SameText(Copy(arg, 1, 8), '--morph=') then
      FAuto_Morph := Copy(arg, 9, MaxInt)
    else if (Length(arg) > 7) and SameText(Copy(arg, 1, 7), '--rule=') then
      FAuto_Rule := Copy(arg, 8, MaxInt);
  end;

  FReduction := 1.0;
  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  glSource.OnRender := @SourceRender;
  glGeom.OnRender := @GeomRender;

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_314_geometry_client');

  { Geometry is measured on the very mask that is displayed, so the switch row
    changes the outline and the numbers together. }
  FMorph_Switch := TSam3MorphSwitch.Create(chkDenoise, chkMorph, chkPrune,
    chkSmooth, lblMorphInfo);
  FMorph_Switch.Reset(FAuto_Morph);
  FRequest_Morph := FMorph_Switch.Options;

  { The business rules layer is data, not a constant: --rule= overrides the
    object preset and a value that does not parse is reported, not ignored. }
  FRules := C_Sam3_Post_Rules_Object;
  if Trim(FAuto_Rule) <> '' then
    if not Sam3_Post_Rules_Parse(FAuto_Rule, FRules) then
      Log('rule parse failed: "' + FAuto_Rule + '", keeping the object preset');

  Log('=== demo _314  SAM3 mask -> Z geometry ===');
  Log('Purpose: turn a pixel mask into a vector outline and measure it (area, ' +
    'perimeter, holes, solidity). It is the bridge between segmentation and ' +
    'any report, drawing or export the customer asks for.');
  Log('How to use: [Segment person] runs one inference; [Detail] rebuilds the ' +
    'graph from the cached mask at the next tolerance, with no inference; ' +
    '[Export JSON] writes the graph plus its measurements.');
  Log('program dir : ' + Sam3ExeDir);
  Log('service exe : ' + Sam3_Service_Exe_Path);
  Log('rules       : ' + Sam3_Post_Rules_Summary(FRules));
  Log('auto mode   : ' + BoolWord(FAuto));

  Update_Detail_Text;
  Update_Stats_Text;
  Load_Source_Image;
  Start_Boot_Worker;
end;

{ Releases everything the geometry side owns. Called from Clear, from Apply and
  from FormDestroy, so the ownership rules live in one place. }
procedure T314MaskGeometryForm.Dispose_Products;
begin
  Sam3_Geo_GraphArray_Free(FGraphs);
  Sam3_Post_Dispose(FPost);
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FGeom_Raster <> nil then
    FreeAndNil(FGeom_Raster);
  if FMask <> nil then
    FreeAndNil(FMask);
  FillChar(FStats, SizeOf(FStats), 0);
end;

procedure T314MaskGeometryForm.FormClose(Sender: TObject;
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

procedure T314MaskGeometryForm.FormDestroy(Sender: TObject);
begin
  EnginePool.Clear;
  Dispose_Products;
  Sam3_Post_Dispose(FWorker_Post);
  Sam3_Geo_GraphArray_Free(FWorker_Graphs);
  if FWorker_Mask <> nil then
    FreeAndNil(FWorker_Mask);
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  if FWorker_Geom <> nil then
    FreeAndNil(FWorker_Geom);
  if FSource <> nil then
    DisposeObject(FSource);
  if FBackdrop <> nil then
    DisposeObject(FBackdrop);
  FreeAndNil(FLog);
end;

procedure T314MaskGeometryForm.Load_Source_Image;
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
  Set_Status('photo loaded - press [Segment person]');
  glSource.InvalidateGL;
end;

procedure T314MaskGeometryForm.Update_Detail_Text;
begin
  btnDetail.Caption := Format('细节: %.1f', [FReduction]);
  lblHint.Caption := '掩膜 → 二值 → 分割 → 多边形图';
end;

procedure T314MaskGeometryForm.Update_Stats_Text;

  { The rules verdict is a whole-mask answer, so it gets its own words instead
    of being squeezed into a true/false token. }
  function Verdict_Word: string;
  begin
    if FPost.Pass then
      Result := 'PASS'
    else
      Result := 'FAIL';
  end;

var
  sl: TStringList;
begin
  sl := TStringList.Create;
  try
    if not FStats.Valid then
    begin
      sl.Add('geometry: none');
      sl.Add('Segment first, then the mask becomes a polygon graph.');
    end
    else
    begin
      { Ten short lines, at most ~44 characters each: the panel is 560 px wide
        at Consolas 12 pt, and a longer line would be clipped by the right edge
        with no horizontal scrollbar to reach it (measured on the first run,
        where the old 66 character post line lost "; clean ..." for good). }
      sl.Add(Format('GEOMETRY  reduction %.1f  rules %s',
        [FReduction, Sam3_Post_Rules_Short(FRules)]));
      sl.Add(Format('vertices %d  holes %d  mask %d px',
        [FStats.Vertices, FStats.Holes, FStats.Mask_Px]));
      sl.Add(Format('pool %d px  build %d ms', [FStats.Pool_Px, FGeom_Ms]));
      sl.Add(Format('area %.0f px2  perimeter %.0f px', [Abs(FStats.Poly_Area),
        FStats.Perimeter]));
      sl.Add(Format('hull %.0f px2  solidity %.3f', [FStats.Hull_Area,
        FStats.Solidity]));
      sl.Add(Format('compactness %.3f  rect fill %.3f', [FStats.Compactness,
        FStats.Rect_Fill]));
      sl.Add(Format('centroid %.0f, %.0f  bbox %.0f,%.0f-%.0f,%.0f',
        [FStats.Centroid[0], FStats.Centroid[1], FStats.Bounds[0][0],
         FStats.Bounds[0][1], FStats.Bounds[1][0], FStats.Bounds[1][1]]));
      if FPost.Ok then
      begin
        { Blob 0's own verdict used to be printed next to the blob count, so a
          mask with 36 blobs and 35 rejects still read "blobs 36 pass".  Show
          the mask-wide verdict plus how many specks the rules threw away. }
        sl.Add(Format('post blobs %d  rejected %d', [Length(FPost.Blobs),
          FPost.Dropped]));
        if Length(FPost.Blobs) > 0 then
          sl.Add(Format('verdict %s  blob[0] %d px fill %.2f', [Verdict_Word,
            FPost.Blobs[0].Area, FPost.Blobs[0].Fill]))
        else
          sl.Add(Format('verdict %s  no blob survives', [Verdict_Word]));
      end
      else
        sl.Add('post: analysis failed');
    end;
    if memoStats.Text <> sl.Text then
      memoStats.Text := sl.Text;
  finally
    sl.Free;
  end;
end;

{ --------------------------------------------------------------------------
  boot
  -------------------------------------------------------------------------- }
procedure T314MaskGeometryForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('connecting to the SAM3 service...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T314MaskGeometryForm.Boot_Worker;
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
  end
  else
  begin
    FBoot_Error := detail;
    Log('probe failed: ' + detail);
  end;
end;

{ --------------------------------------------------------------------------
  segmentation + geometry
  -------------------------------------------------------------------------- }
procedure T314MaskGeometryForm.BtnSegmentClick(Sender: TObject);
begin
  Start_Segment;
end;

procedure T314MaskGeometryForm.Start_Segment;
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
  Set_Status(Format('segmenting "%s" and building the geometry...', [C_Prompt]));
  Log('segment: prompt=' + C_Prompt + ' morph=' +
    Sam3_Morph_Summary(FRequest_Morph));
  TCompute.RunM_NP(@Segment_Worker);
end;

{ Worker thread: one inference, then the pure geometry tail. }
procedure T314MaskGeometryForm.Segment_Worker;
var
  job: TSam3_Job;
  mask, clean: TMRaster;
  idx: Integer;
  err: string;
  t0: UInt64;
begin
  t0 := GetTickCount64;
  if not FClient.Segment_Text(C_Prompt, FRequest_Image, C_Infer_Timeout, 3000,
    job) then
  begin
    FWorker_Error := 'transport: ' + FClient.Last_Error;
    FWorker_Done := True;
    Exit;
  end;
  if not job.Ok then
  begin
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
  mask := Sam3_Raster_From_Bytes(job.Artifacts[idx].Data, err);
  if mask = nil then
  begin
    FWorker_Error := 'mask decode: ' + err;
    FWorker_Done := True;
    Exit;
  end;
  Log(Format('mask raster: %dx%d', [mask.Width, mask.Height]));

  { Mask clean-up. The geometry is measured from this raster, so cleaning here
    changes the contour and every derived number, not just the tint. }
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

  Build_Products(mask, FWorker_Graphs, FWorker_Stats, FWorker_Preview,
    FWorker_Geom, FWorker_Ms, FWorker_Error);
  if Length(FWorker_Graphs) = 0 then
  begin
    FreeAndNil(mask);
    FWorker_Done := True;
    Exit;
  end;
  FWorker_Mask := mask;
  FWorker_Done := True;
end;

{ The shared tail of both paths: mask in, graph + measurements + two rasters
  out. No inference here, which is why the Detail button can call it freely. }
procedure T314MaskGeometryForm.Build_Products(Mask: TMRaster;
  out Graphs: TSam3_Geo_GraphArray; out Stats: TSam3_Geo_Stats;
  out Preview, Geom: TMRaster; out Ms: Int64; out Error_: string);
var
  t0: UInt64;
  work: TMRaster;
  pts_before, i, big: Integer;
begin
  Graphs := nil;
  Preview := nil;
  Geom := nil;
  Ms := 0;
  Error_ := '';
  FillChar(Stats, SizeOf(Stats), 0);

  t0 := GetTickCount64;
  { Every region, not only the biggest. The cleaned mask of this photo holds dozens of
    blobs, and the single-graph call kept one of them while the table read as if it
    described the whole mask. }
  if not Sam3_Geometry_From_Mask_Multi(Mask, FReduction, C_Noise_Px, Graphs, Stats) then
  begin
    Sam3_Geo_GraphArray_Free(Graphs);
    Error_ := 'mask produced no polygon (empty or too noisy)';
    Ms := Int64(GetTickCount64 - t0);
    Exit;
  end;

  for i := 0 to High(Graphs) do
  begin
    { Drop the swarm of tiny enclosed pockets before anything measures a graph,
      otherwise the outline looks hairy and the hole count is meaningless. }
    Sam3_Geo_Prune_Small_Holes(Graphs[i], C_Hole_Min);

    { Contour smoothing is the vector half of the clean-up chain: the raster mask
      was already denoised above, here the spline removes the pixel staircase so
      the measured outline stops zig-zagging. }
    if FRequest_Morph.Smooth_Contour then
    begin
      pts_before := Graphs[i].Surround.Count;
      Sam3_Morph_Smooth_Graph(Graphs[i]);
      Log(Format('contour smooth: region %d, %d -> %d points',
        [i, pts_before, Graphs[i].Surround.Count]));
    end;
  end;

  Sam3_Geo_Stats_Of_Multi(Graphs, Stats.Mask_Px, Stats);
  Log(Format('geometry: %d region(s), vertices %d, holes %d, area %.0f px2',
    [Length(Graphs), Stats.Vertices, Stats.Holes, Abs(Stats.Poly_Area)]));

  { Analysis + rules layer. The mask is already clean here, so this pass only
    measures connected components and turns them into a verdict; keeping it
    separate from the geometry means the numbers and the verdict can never
    disagree about what was segmented. }
  Sam3_Post_Dispose(FWorker_Post);
  FWorker_Post := Sam3_Post_Run(Mask, C_Sam3_Morph_Off, FRules);
  if FWorker_Post.Ok then
  begin
    Log(Sam3_Post_Report(FWorker_Post));
    Log(FWorker_Post.Notes);
  end
  else
    Log('post analysis failed: ' + FWorker_Post.Error_);

  { The geometry chain now traces every region, so the numbers describe the whole
    cleaned mask. The post pass counts blobs on its own, but it counts them before the
    tracer's noise floor, so the two counts are only comparable above C_Noise_Px - and
    that comparison is a check, not a footnote: a blob above the floor without a graph
    would mean the tracer dropped a region. }
  if FWorker_Post.Ok then
  begin
    big := 0;
    for i := 0 to High(FWorker_Post.Blobs) do
      if FWorker_Post.Blobs[i].Area >= C_Noise_Px then
        Inc(big);
    Log(Format('region note: geometry traces every region above the %d px2 noise floor - ' +
      '%d graph(s) traced; the cleaned mask holds %d blob(s), %d of them at or above ' +
      'the floor', [C_Noise_Px, Length(Graphs), Length(FWorker_Post.Blobs), big]));
    if big = Length(Graphs) then
      Log('region check: PASS - every blob above the noise floor became a graph')
    else
      Log(Format('region check: FAIL - %d blob(s) above the floor but %d graph(s)',
        [big, Length(Graphs)]));
  end;

  Ms := Int64(GetTickCount64 - t0);

  { Left pane: photo, tinted mask, vector outline and centroid cross. }
  if FSource <> nil then
  begin
    work := FSource.Clone;
    if work <> nil then
    begin
      Sam3_Blend_Mask(work, Mask, Sam3_RGBA(0, 170, 255, 255), 92);
      work.OpenAgg;
      work.Agg.LineWidth := 2;
      for i := 0 to High(Graphs) do
        work.DrawPolygon(Graphs[i], Sam3_RGBA(255, 255, 255, 255));
      Sam3_Draw_Box(work, Round(Stats.Centroid[0]) - 5,
        Round(Stats.Centroid[1]) - 5, Round(Stats.Centroid[0]) + 5,
        Round(Stats.Centroid[1]) + 5, Sam3_RGBA(255, 64, 64, 255), 1);
      Preview := work;
    end;
  end;

  { Right pane: the same graphs with nothing else in the frame.  Sam3_Geo_Render
    strokes its edge one pixel wide, which survives 1:1 but breaks into dashes
    once the 904x600 raster is letterboxed into a 560 px wide pane (measured:
    the vector outline nearly vanished).  Re-stroke the contours on top at three
    pixels so the graphs still read as polygons at display scale. }
  Geom := Sam3_Geo_Render_Multi(Graphs, Mask.Width, Mask.Height,
    Sam3_RGBA(16, 16, 20, 255), Sam3_RGBA(40, 120, 180, 255),
    Sam3_RGBA(120, 255, 170, 255));
  if Geom <> nil then
  begin
    Geom.OpenAgg;
    Geom.Agg.LineWidth := 3;
    for i := 0 to High(Graphs) do
      Geom.DrawPolygon(Graphs[i], Sam3_RGBA(120, 255, 170, 255));
  end;
end;

procedure T314MaskGeometryForm.BtnDetailClick(Sender: TObject);
begin
  if FBusy then
    Exit;
  if FMask = nil then
  begin
    Set_Status('no cached mask - segment first');
    Exit;
  end;
  { Next tolerance in the ring: 0 -> 1 -> 2 -> 4 -> 0 }
  if FReduction < 0.5 then
    FReduction := 1.0
  else if FReduction < 1.5 then
    FReduction := 2.0
  else if FReduction < 3.0 then
    FReduction := 4.0
  else
    FReduction := 0.0;

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FWorker_Error := '';
  Update_Detail_Text;
  Set_Status(Format('rebuilding the geometry at detail %.1f...', [FReduction]));
  Log(Format('detail: rebuilding from the cached mask, reduction %.1f',
    [FReduction]));
  TCompute.RunM_NP(@Detail_Rebuild_Worker);
end;

procedure T314MaskGeometryForm.Detail_Rebuild_Worker;
begin
  Build_Products(FMask, FWorker_Graphs, FWorker_Stats, FWorker_Preview,
    FWorker_Geom, FWorker_Ms, FWorker_Error);
  FWorker_Done := True;
end;

procedure T314MaskGeometryForm.Apply_Result;
begin
  FBusy := False;
  FApplied := True;

  if (FWorker_Error <> '') or (Length(FWorker_Graphs) = 0) then
  begin
    Log('apply: ' + FWorker_Error);
    Set_Status('geometry failed: ' + FWorker_Error);
    Sam3_Geo_GraphArray_Free(FWorker_Graphs);
    if FWorker_Preview <> nil then
      FreeAndNil(FWorker_Preview);
    if FWorker_Geom <> nil then
      FreeAndNil(FWorker_Geom);
    Exit;
  end;

  { Hand the finished products over, disposing only the ones they replace: the
    cached mask must survive when this was a Detail rebuild, because it is the
    input of the next one. }
  Sam3_Geo_GraphArray_Free(FGraphs);
  Sam3_Post_Dispose(FPost);
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FGeom_Raster <> nil then
    FreeAndNil(FGeom_Raster);

  FGraphs := FWorker_Graphs;
  FWorker_Graphs := nil;
  FStats := FWorker_Stats;
  FGeom_Ms := FWorker_Ms;
  { The verdict travels with the result; take it before the worker slot is
    cleared, otherwise the statistics panel would show an empty post result. }
  FPost := FWorker_Post;
  FWorker_Post := Default(TSam3_Post_Result);
  FPreview := FWorker_Preview;
  FWorker_Preview := nil;
  FGeom_Raster := FWorker_Geom;
  FWorker_Geom := nil;
  if FWorker_Mask <> nil then
  begin
    if FMask <> nil then
      FreeAndNil(FMask);
    FMask := FWorker_Mask;
    FWorker_Mask := nil;
  end;

  Log(Format('geometry: vertices=%d holes=%d area=%.0f perimeter=%.0f solidity=%.3f',
    [FStats.Vertices, FStats.Holes, Abs(FStats.Poly_Area), FStats.Perimeter,
    FStats.Solidity]));

  if FGeom_Raster <> nil then
  begin
    try
      FGeom_Raster.SaveToPNGFile(FGeom_Path);
      Log('geometry raster saved: ' + ExtractFileName(FGeom_Path));
    except
      on e: Exception do
        Log('geometry save failed: ' + e.Message);
    end;
  end;

  Update_Stats_Text;
  Set_Status(Format('geometry ready: %d vertices, %d ms',
    [FStats.Vertices, FGeom_Ms]));
  glSource.InvalidateGL;
  glGeom.InvalidateGL;
end;

{ --------------------------------------------------------------------------
  export
  -------------------------------------------------------------------------- }
procedure T314MaskGeometryForm.BtnExportClick(Sender: TObject);
begin
  Export_Geometry;
end;

procedure T314MaskGeometryForm.Export_Geometry;
var
  json: string;
  i: Integer;
  st: TSam3_Geo_Stats;
  item: string;
begin
  if Length(FGraphs) = 0 then
  begin
    Set_Status('nothing to export - segment first');
    Exit;
  end;
  { The file describes every region: one item per graph, each measured on its own, and
    the totals from the multi call on top. A single object here would have said the mask
    produced one shape. }
  json := Format('{"regions":%d,"vertices":%d,"holes":%d,"area":%.1f,' +
    '"mask_px":%d,"items":[', [Length(FGraphs), FStats.Vertices, FStats.Holes,
    FStats.Poly_Area, FStats.Mask_Px]);
  for i := 0 to High(FGraphs) do
    begin
      FillChar(st, SizeOf(st), 0);
      Sam3_Geo_Stats_Of(FGraphs[i], -1, st);
      item := Sam3_Geo_To_Json(FGraphs[i], st, 600);
      if i > 0 then
        json := json + ',';
      json := json + item;
    end;
  json := json + ']}';
  if Sam3WriteFileText(FJson_Path, json) then
  begin
    Log(Format('JSON exported: %s (%d chars)', [ExtractFileName(FJson_Path),
      Length(json)]));
    Set_Status('exported ' + ExtractFileName(FJson_Path));
  end
  else
  begin
    Log('JSON export failed');
    Set_Status('export failed');
  end;
end;

procedure T314MaskGeometryForm.BtnClearClick(Sender: TObject);
begin
  if FBusy then
    Exit;
  Dispose_Products;
  FApplied := False;
  Update_Stats_Text;
  Set_Status('cleared');
  glSource.InvalidateGL;
  glGeom.InvalidateGL;
  Log('cleared the geometry and the cached mask');
end;

{ --------------------------------------------------------------------------
  painting
  -------------------------------------------------------------------------- }
procedure T314MaskGeometryForm.SourceRender(Sender: TObject);
begin
  if FPreview <> nil then
    Sam3PaintRaster(glSource.Engine, FPreview, glSource.Engine.ScreenRect,
      FBackdrop)
  else
    Sam3PaintRaster(glSource.Engine, FSource, glSource.Engine.ScreenRect,
      FBackdrop);
end;

procedure T314MaskGeometryForm.GeomRender(Sender: TObject);
begin
  Sam3PaintRaster(glGeom.Engine, FGeom_Raster, glGeom.Engine.ScreenRect,
    FBackdrop);
end;

procedure T314MaskGeometryForm.ChkMorphChange(Sender: TObject);
begin
  if (FMorph_Switch = nil) or (not FMorph_Switch.Sync) then
    Exit;
  { Both paths rebuild from the cached mask, but that mask is already cleaned,
    so a switch change applies from the next Segment on. }
  Log('mask switches: ' + Sam3_Morph_Summary(FMorph_Switch.Options) +
    ' (applies to the next segment)');
end;

{ --------------------------------------------------------------------------
  timer + auto driver
  -------------------------------------------------------------------------- }
procedure T314MaskGeometryForm.Timer1Timer(Sender: TObject);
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
    Set_Status('service ready - press [Segment person]');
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
    { In auto mode the JSON is exported too, so a regression run leaves the
      portable artifact behind without anybody pressing the button. }
    Export_Geometry;
    FExit_At := GetTickCount64 + 1400;
    Log('auto: geometry applied, closing soon');
  end;

  if FExit_At > 0 then
  begin
    if GetTickCount64 >= FExit_At then
      Close
    else
      Invalidate;
  end;
end;

procedure T314MaskGeometryForm.Save_Exit_Files;
var
  detail: string;
begin
  Log(Format('gl surfaces: left drawcalls=%d err=%d | right drawcalls=%d err=%d',
    [glSource.GLInterface.DrawCallCount, glSource.GLInterface.LastGLError,
    glGeom.GLInterface.DrawCallCount, glGeom.GLInterface.LastGLError]));
  if Sam3CaptureForm(Self, FShot_Path, detail) then
    Log('screenshot saved: ' + ExtractFileName(FShot_Path) + ' (' + detail + ')')
  else
    Log('screenshot failed: ' + detail);
  Log('=== demo _314 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
