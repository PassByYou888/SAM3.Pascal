unit _315_Sam3_Geometry_SweepForm;

{ ******************************************************************************
  Demo _315 (Lazarus / FPC port) - the same mask stream, measured three times.

  Ported from the Delphi demo tree\_315_Sam3_Geometry_Sweep (Delphi 13 / FMX).

  For every prompt the worker does, in order:

      text prompt -> mask PNG -> binary -> segmentation -> polygon graph
                  -> measurements -> silhouette raster

  All three silhouettes are drawn from the graph, not from the mask, so the
  panels show what the geometry kept.  A prompt that finds nothing contributes a
  row with zero geometry, which is exactly the signal a sweep is looking for.

  What changed for the port, and why
    * The three TPaintBox panes became TDrawEngine_OpenGL surfaces in the .lfm,
      so each panel paints the same way as every other demo of this suite.
    * FMX's TDrawEngineInterface_FMX triple is gone: each surface owns its
      engine, and one paint handler serves all three (ARender).
    * TStopwatch does not exist on FPC, so every timing is GetTickCount64.
    * TFile.ReadAllBytes / TFile.WriteAllText are System.IOUtils calls; here the
      photo comes from Sam3ReadFileBytes and the table from Sam3WriteFileText,
      both in Sam3Port.Kit (UTF-8, CR+LF).
    * The slot captions stay multi line TLabels as upstream, but they are now
      measured by Sam3Port.Audit: a label that clips its own text is the defect
      this port keeps finding, and the audit reports it in the run log.
    * The switch row is the LCL twin (Sam3Port.MorphUI), same four stages as
      upstream: denoise, open+close, prune+fill, contour smooth.
    * The geometry raster gets a three pixel stroke on top of Sam3_Geo_Render's
      one pixel edge: at 426 px wide a 904 px wide graph is scaled to 0.47 and a
      one pixel outline breaks into dashes (measured on _314).

  Command line
    _315_Sam3_Geometry_Sweep.exe              interactive
    _315_Sam3_Geometry_Sweep.exe --auto       run all three prompts, save, exit
    ... --morph=denoise,morph,prune,smooth    mask clean-up switches
  ****************************************************************************** }

{$mode objfpc}{$H+}
{$CODEPAGE UTF8}

interface

uses
  SysUtils, Classes, SyncObjs, Controls, Forms, StdCtrls, ExtCtrls, Graphics,
  Z.Core, Z.PascalStrings, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster,
  Z.DrawEngine, Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Geometry, Z.Sam3.Morph,
  Sam3Port.Kit, Sam3Port.MorphUI, Sam3Port.Audit;

type
  { One prompt's outcome. The raster is a graph rendering, kept so the UI can
    paint it without holding the graph alive. }
  T_Sweep_Slot = record
    Prompt: string;
    Ok: Boolean;
    Error_: string;
    Stats: TSam3_Geo_Stats;
    { How many graphs the slot's mask needed. A mask split into parts is measured as
      all of its parts, so this column has to be on screen next to the totals. }
    Regions: Integer;
    Infer_Ms: Int64;
    Geom_Ms: Int64;
    Geom: TMRaster;
  end;

  T315GeometrySweepForm = class(TForm)
    pnlTop: TPanel;
    btnRun: TButton;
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
    pnlA: TPanel;
    glA: TDrawEngine_OpenGL;
    lblA: TLabel;
    pnlB: TPanel;
    glB: TDrawEngine_OpenGL;
    lblB: TLabel;
    pnlC: TPanel;
    glC: TDrawEngine_OpenGL;
    lblC: TLabel;
    timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure FormDestroy(Sender: TObject);
    procedure BtnRunClick(Sender: TObject);
    procedure BtnSaveClick(Sender: TObject);
    procedure ChkMorphChange(Sender: TObject);
    procedure ARender(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAuto_Morph: string;
    FAudit_Done: Boolean;
    FMorph_Switch: TSam3MorphSwitch;
    FRequest_Morph: TSam3_Morph_Options;
    FBackdrop: TMRaster;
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
    FSlots: array [0 .. 2] of T_Sweep_Slot;
    FWorker_Slots: array [0 .. 2] of T_Sweep_Slot;
    FWorker_Done: Boolean;
    FLog: TSam3PortLog;
    FShot_Path: string;
    FImage_Path: string;
    FService_Log_Path: string;
    function Slot_Raster(const Index: Integer): TMRaster;
    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Sweep;
    procedure Sweep_Worker;
    procedure Clear_Slots(var Slots: array of T_Sweep_Slot);
    procedure Apply_Result;
    function Slot_Label(const S: T_Sweep_Slot): string;
    procedure Save_Artifacts;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3GeometrySweepForm: T315GeometrySweepForm;

implementation

{$R *.lfm}

const
  { One inference of this model takes 77 to 103 s on this machine (measured by
    _310 and _314), so the transport timeout is far above that. }
  C_Infer_Timeout = 300000;
  { Segmented islands below this size are specks, not shape. }
  C_Noise_Px = 400;
  { Enclosed pockets below this area (px2) are noise and dropped before the
    graph is measured, otherwise the outline looks hairy and holes are endless. }
  C_Hole_Min = 64;
  { Simplification tolerance, the same value _314 offers as its first step. }
  C_Reduction = 1.0;
  { A run log line has to stay on one line of an 800 line memo, and a slot
    caption on one line of a 426 px label: both are cut here, not left to the
    window manager. }
  C_Caption_Max = 44;

  { The photo has one person, a pool and very little clothing texture: three
    prompts that should not all succeed, which makes the sweep honest. }
  C_Prompts: array [0 .. 2] of string = ('person', 'swimming pool', 'shirt');

{ Cuts S down to AMax characters with a trailing ellipsis.  A transport error
  string can be long, and a caption that grows past its label would be clipped
  by the window instead of by us - the audit reports exactly that. }
function Short_Text(const S: string; const AMax: Integer): string;
begin
  Result := S;
  if Length(Result) > AMax then
    Result := Copy(Result, 1, AMax - 3) + '...';
end;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T315GeometrySweepForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T315GeometrySweepForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T315GeometrySweepForm.Clear_Slots(var Slots: array of T_Sweep_Slot);
var
  i: Integer;
begin
  for i := 0 to High(Slots) do
  begin
    if Slots[i].Geom <> nil then
      FreeAndNil(Slots[i].Geom);
    Slots[i].Ok := False;
    Slots[i].Error_ := '';
    FillChar(Slots[i].Stats, SizeOf(Slots[i].Stats), 0);
    Slots[i].Infer_Ms := 0;
    Slots[i].Geom_Ms := 0;
  end;
end;

procedure T315GeometrySweepForm.FormCreate(Sender: TObject);
var
  arg: string;
  i: Integer;
begin
  FShot_Path := Sam3SideFile('_screen.png');
  FImage_Path := Sam3SideFile('_data.jpg');
  FService_Log_Path := Sam3SideFile('_service.log');
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));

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

  for i := 0 to 2 do
  begin
    FSlots[i].Prompt := C_Prompts[i];
    FWorker_Slots[i].Prompt := C_Prompts[i];
  end;

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  glA.OnRender := @ARender;
  glB.OnRender := @ARender;
  glC.OnRender := @ARender;

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_315_sweep_client');

  { One switch set for all three slots: the geometry of every prompt is traced
    from a mask cleaned with the same operators. }
  FMorph_Switch := TSam3MorphSwitch.Create(chkDenoise, chkMorph, chkPrune,
    chkSmooth, lblMorphInfo);
  FMorph_Switch.Reset(FAuto_Morph);
  FRequest_Morph := FMorph_Switch.Options;

  Log('=== demo _315  SAM3 geometry sweep ===');
  Log('Purpose: three prompts, three silhouettes, one table. It shows that a ' +
    'detection can be compared by shape and number instead of by eyeballing ' +
    'thumbnails, and that "nothing found" is a result, not an error. Every region ' +
    'of every mask is traced and measured, not only the biggest one.');
  Log('How to use: [Start sweep] runs the three prompts one after another; ' +
    '[Save] writes the three silhouettes and the table beside the exe.');
  Log('program dir : ' + Sam3ExeDir);
  Log('service exe : ' + Sam3_Service_Exe_Path);
  Log(Format('prompts     : %s | %s | %s', [C_Prompts[0], C_Prompts[1],
    C_Prompts[2]]));
  Log('auto mode   : ' + BoolWord(FAuto));

  lblA.Caption := '  ' + C_Prompts[0] + #13#10'waiting';
  lblB.Caption := '  ' + C_Prompts[1] + #13#10'waiting';
  lblC.Caption := '  ' + C_Prompts[2] + #13#10'waiting';

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T315GeometrySweepForm.FormClose(Sender: TObject;
  var CloseAction: TCloseAction);
var
  guard: UInt64;
begin
  { The three inferences of a sweep can take five minutes; give the worker a
    fair chance to finish rather than tearing the tunnel out from under it. }
  guard := GetTickCount64 + 120000;
  while FBusy and (GetTickCount64 < guard) do
  begin
    Application.ProcessMessages;
    Sleep(50);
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

procedure T315GeometrySweepForm.FormDestroy(Sender: TObject);
begin
  EnginePool.Clear;
  Clear_Slots(FSlots);
  Clear_Slots(FWorker_Slots);
  if FBackdrop <> nil then
    DisposeObject(FBackdrop);
  FreeAndNil(FLog);
end;

procedure T315GeometrySweepForm.Load_Source_Image;
var
  r: TMRaster;
  err: string;
begin
  r := Sam3_Raster_From_File(FImage_Path, err);
  if r = nil then
  begin
    Log('source photo failed: ' + err);
    Set_Status('missing photo: ' + ExtractFileName(FImage_Path));
    Exit;
  end;
  Log(Format('source photo: %s (%dx%d)', [ExtractFileName(FImage_Path),
    r.Width, r.Height]));
  DisposeObject(r);
  Set_Status('photo loaded - press [Start sweep]');
end;

{ --------------------------------------------------------------------------
  boot + sweep
  -------------------------------------------------------------------------- }
procedure T315GeometrySweepForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('connecting to the SAM3 service...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T315GeometrySweepForm.Boot_Worker;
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

procedure T315GeometrySweepForm.BtnRunClick(Sender: TObject);
begin
  Start_Sweep;
end;

procedure T315GeometrySweepForm.Start_Sweep;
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
  if not FileExists(FImage_Path) then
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

  Clear_Slots(FWorker_Slots);
  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FRequest_Morph := FMorph_Switch.Options;
  Set_Status('sweeping three prompts...');
  Log('sweep: start, morph=' + Sam3_Morph_Summary(FRequest_Morph));
  TCompute.RunM_NP(@Sweep_Worker);
end;

{ One worker, three sequential prompts: the service serialises inferences
  anyway, and this keeps the mask/geometry work off the UI thread.

  Every slot goes through the same clean-up so the sweep compares prompts and
  not switch states; a failing prompt keeps its error and leaves an empty slot
  instead of aborting the other two. }
procedure T315GeometrySweepForm.Sweep_Worker;
var
  i, j, idx: Integer;
  job: TSam3_Job;
  mask, clean: TMRaster;
  err: string;
  t0, t1: UInt64;
  graphs: TSam3_Geo_GraphArray;
begin
  for i := 0 to 2 do
  begin
    FWorker_Slots[i].Ok := False;
    FWorker_Slots[i].Error_ := '';
    FWorker_Slots[i].Geom := nil;
    FWorker_Slots[i].Infer_Ms := 0;
    FWorker_Slots[i].Geom_Ms := 0;
    FillChar(FWorker_Slots[i].Stats, SizeOf(FWorker_Slots[i].Stats), 0);
    graphs := nil;

    t0 := GetTickCount64;
    if not FClient.Segment_Text(C_Prompts[i], FRequest_Image, C_Infer_Timeout,
      3000, job) then
    begin
      FWorker_Slots[i].Error_ := 'transport: ' + FClient.Last_Error;
      Log(Format('sweep[%d] "%s": %s', [i, C_Prompts[i],
        FWorker_Slots[i].Error_]));
      Continue;
    end;
    FWorker_Slots[i].Infer_Ms := Int64(GetTickCount64 - t0);

    if (not job.Ok) or (Length(job.Detections) = 0) then
    begin
      if job.Ok then
        FWorker_Slots[i].Error_ := 'no detection'
      else
        FWorker_Slots[i].Error_ := 'service: ' + job.Error_;
      Log(Format('sweep[%d] "%s": %s (%d ms)', [i, C_Prompts[i],
        FWorker_Slots[i].Error_, FWorker_Slots[i].Infer_Ms]));
      Continue;
    end;

    idx := job.Find_Artifact('det_0.mask.png');
    if idx < 0 then
    begin
      FWorker_Slots[i].Error_ := 'mask artifact missing';
      Log(Format('sweep[%d] "%s": mask artifact missing', [i, C_Prompts[i]]));
      Continue;
    end;
    mask := Sam3_Raster_From_Bytes(job.Artifacts[idx].Data, err);
    if mask = nil then
    begin
      FWorker_Slots[i].Error_ := 'mask decode: ' + err;
      Log(Format('sweep[%d] "%s": mask decode failed (%s)', [i, C_Prompts[i],
        err]));
      Continue;
    end;

    if Sam3_Morph_Active(FRequest_Morph) then
    begin
      clean := Sam3_Morph_Apply(mask, FRequest_Morph);
      if clean <> nil then
      begin
        FreeAndNil(mask);
        mask := clean;
      end;
    end;

    try
      t1 := GetTickCount64;
      { Every region, not only the biggest: a prompt that comes back as a body plus a
        detached piece must be measured as both, otherwise the vertices and area columns
        describe something the mask does not contain. }
      if not Sam3_Geometry_From_Mask_Multi(mask, C_Reduction, C_Noise_Px, graphs,
        FWorker_Slots[i].Stats) then
      begin
        Sam3_Geo_GraphArray_Free(graphs);
        FWorker_Slots[i].Error_ := 'empty polygon';
        Log(Format('sweep[%d] "%s": empty polygon (%d ms)', [i, C_Prompts[i],
          FWorker_Slots[i].Infer_Ms]));
        Continue;
      end;
      FWorker_Slots[i].Regions := Length(graphs);
      for j := 0 to High(graphs) do
        begin
          Sam3_Geo_Prune_Small_Holes(graphs[j], C_Hole_Min);
          { Vector half of the clean-up chain, on for every slot so the sweep keeps
            comparing prompts rather than switch states. }
          if FRequest_Morph.Smooth_Contour then
            Sam3_Morph_Smooth_Graph(graphs[j]);
        end;
      Sam3_Geo_Stats_Of_Multi(graphs, FWorker_Slots[i].Stats.Mask_Px,
        FWorker_Slots[i].Stats);
      FWorker_Slots[i].Geom_Ms := Int64(GetTickCount64 - t1);

      { Stated once per run: this demo sweeps prompts, and every slot traces the whole
        mask, one graph per region, so the totals cover detached pieces as well. }
      if i = 0 then
        Log('region note: every region of every mask is traced and measured - a body ' +
          'plus a detached piece is reported as two regions, and the totals are the sum');

      FWorker_Slots[i].Geom := Sam3_Geo_Render_Multi(graphs, mask.Width, mask.Height,
        Sam3_RGBA(16, 16, 20, 255), Sam3_RGBA(40, 120, 180, 255),
        Sam3_RGBA(120, 255, 170, 255));
      { Sam3_Geo_Render strokes one pixel; at the display scale of this panel
        that breaks into dashes, so the contour is stroked again. }
      if FWorker_Slots[i].Geom <> nil then
      begin
        FWorker_Slots[i].Geom.OpenAgg;
        FWorker_Slots[i].Geom.Agg.LineWidth := 3;
        for j := 0 to High(graphs) do
          FWorker_Slots[i].Geom.DrawPolygon(graphs[j], Sam3_RGBA(120, 255, 170, 255));
      end;

      Sam3_Geo_GraphArray_Free(graphs);
      FWorker_Slots[i].Ok := True;
      Log(Format('sweep[%d] "%s": regions=%d verts=%d area=%.0f solidity=%.3f ' +
        'infer=%d ms geom=%d ms', [i, C_Prompts[i], FWorker_Slots[i].Regions,
        FWorker_Slots[i].Stats.Vertices, Abs(FWorker_Slots[i].Stats.Poly_Area),
        FWorker_Slots[i].Stats.Solidity, FWorker_Slots[i].Infer_Ms,
        FWorker_Slots[i].Geom_Ms]));
    finally
      FreeAndNil(mask);
    end;
  end;
  FWorker_Done := True;
end;

procedure T315GeometrySweepForm.Apply_Result;
var
  i, made: Integer;
begin
  FBusy := False;
  FApplied := True;

  Clear_Slots(FSlots);
  made := 0;
  for i := 0 to 2 do
  begin
    FSlots[i].Ok := FWorker_Slots[i].Ok;
    FSlots[i].Error_ := FWorker_Slots[i].Error_;
    FSlots[i].Stats := FWorker_Slots[i].Stats;
    FSlots[i].Regions := FWorker_Slots[i].Regions;
    FSlots[i].Infer_Ms := FWorker_Slots[i].Infer_Ms;
    FSlots[i].Geom_Ms := FWorker_Slots[i].Geom_Ms;
    { Ownership moves from the worker array to the UI array, so the next sweep
      can clear the worker slots without destroying what is on screen. }
    FSlots[i].Geom := FWorker_Slots[i].Geom;
    FWorker_Slots[i].Geom := nil;
    if FSlots[i].Ok then
      Inc(made);
  end;

  lblA.Caption := Slot_Label(FSlots[0]);
  lblB.Caption := Slot_Label(FSlots[1]);
  lblC.Caption := Slot_Label(FSlots[2]);
  glA.InvalidateGL;
  glB.InvalidateGL;
  glC.InvalidateGL;

  Set_Status(Format('sweep done: %d of 3 prompts produced geometry', [made]));
end;

function T315GeometrySweepForm.Slot_Label(const S: T_Sweep_Slot): string;
begin
  Result := '  ' + S.Prompt;
  if not S.Ok then
  begin
    Result := Result + #13#10 + 'no geometry';
    if S.Error_ <> '' then
      Result := Result + #13#10 + Short_Text(S.Error_, C_Caption_Max);
    if S.Infer_Ms > 0 then
      Result := Result + Format(#13#10'infer %d ms', [S.Infer_Ms]);
    Exit;
  end;
  Result := Result + Format(#13#10'regions %d  verts %d  holes %d',
    [S.Regions, S.Stats.Vertices, S.Stats.Holes]) +
    Format(#13#10'mask %d px', [S.Stats.Mask_Px]) +
    Format(#13#10'area %.0f  perim %.0f', [Abs(S.Stats.Poly_Area),
      S.Stats.Perimeter]) +
    Format(#13#10'solidity %.3f  compact %.3f', [S.Stats.Solidity,
      S.Stats.Compactness]) +
    Format(#13#10'infer %d ms  graph %d ms', [S.Infer_Ms, S.Geom_Ms]);
end;

function T315GeometrySweepForm.Slot_Raster(const Index: Integer): TMRaster;
begin
  if (Index >= 0) and (Index <= 2) then
    Result := FSlots[Index].Geom
  else
    Result := nil;
end;

{ --------------------------------------------------------------------------
  artifacts
  -------------------------------------------------------------------------- }
procedure T315GeometrySweepForm.BtnSaveClick(Sender: TObject);
begin
  Save_Artifacts;
end;

procedure T315GeometrySweepForm.Save_Artifacts;
var
  i, n: Integer;
  path, json, e: string;
begin
  if not FApplied then
  begin
    Set_Status('nothing to save - run a sweep first');
    Exit;
  end;

  for i := 0 to 2 do
    if FSlots[i].Geom <> nil then
    begin
      path := Sam3SideFile(Format('_slot%d.png', [i]));
      try
        FSlots[i].Geom.SaveToPNGFile(path);
        Log('slot raster saved: ' + ExtractFileName(path));
      except
        on ex: Exception do
          Log('slot raster save failed: ' + ex.Message);
      end;
    end;

  { One table for all three prompts: this file is what a downstream tool would
    consume, the rasters are only for humans. }
  json := '{"image":"' + ExtractFileName(FImage_Path) + '"';
  json := json + Format(',"reduction":%.1f,"slots":[', [C_Reduction]);
  n := 0;
  for i := 0 to 2 do
  begin
    if n > 0 then
      json := json + ',';
    Inc(n);
    json := json + '{"ok":' + BoolWord(FSlots[i].Ok) + ',"prompt":"' +
      FSlots[i].Prompt + '",';
    json := json + Format('"regions":%d,"vertices":%d,"holes":%d,"mask_px":%d,' +
      '"pool_px":%d,', [FSlots[i].Regions, FSlots[i].Stats.Vertices,
      FSlots[i].Stats.Holes, FSlots[i].Stats.Mask_Px, FSlots[i].Stats.Pool_Px]);
    json := json + Format('"area":%.1f,"perimeter":%.1f,"solidity":%.4f,' +
      '"compactness":%.4f,"rect_fill":%.4f,',
      [Abs(FSlots[i].Stats.Poly_Area), FSlots[i].Stats.Perimeter,
      FSlots[i].Stats.Solidity, FSlots[i].Stats.Compactness,
      FSlots[i].Stats.Rect_Fill]);
    json := json + Format('"centroid":[%.1f,%.1f],', [FSlots[i].Stats.Centroid[0],
      FSlots[i].Stats.Centroid[1]]);
    json := json + Format('"infer_ms":%d,"graph_ms":%d', [FSlots[i].Infer_Ms,
      FSlots[i].Geom_Ms]);
    if FSlots[i].Error_ <> '' then
    begin
      e := StringReplace(FSlots[i].Error_, '"', '''', [rfReplaceAll]);
      json := json + ',"error":"' + e + '"';
    end;
    json := json + '}';
  end;
  json := json + ']}';

  path := Sam3SideFile('_table.json');
  if Sam3WriteFileText(path, json) then
    Log(Format('table saved: %s (%d chars)', [ExtractFileName(path),
      Length(json)]))
  else
    Log('table save failed: ' + ExtractFileName(path));
  Set_Status('artifacts saved beside the exe');
end;

procedure T315GeometrySweepForm.Save_Exit_Files;
var
  detail: string;
begin
  Log(Format('gl surfaces: A=%d/%d B=%d/%d C=%d/%d (drawcalls/gl error)',
    [glA.GLInterface.DrawCallCount, glA.GLInterface.LastGLError,
     glB.GLInterface.DrawCallCount, glB.GLInterface.LastGLError,
     glC.GLInterface.DrawCallCount, glC.GLInterface.LastGLError]));
  if Sam3CaptureForm(Self, FShot_Path, detail) then
    Log('screenshot saved: ' + ExtractFileName(FShot_Path) + ' (' + detail + ')')
  else
    Log('screenshot failed: ' + detail);
  Log('=== demo _315 done ===');
end;

{ --------------------------------------------------------------------------
  painting
  -------------------------------------------------------------------------- }
{ One handler for the three panels: Sender says which surface asked, so the
  raster and the engine always come from the same pane. }
procedure T315GeometrySweepForm.ARender(Sender: TObject);
var
  surf: TDrawEngine_OpenGL;
  raster: TMRaster;
begin
  if Sender = glA then
  begin
    surf := glA;
    raster := Slot_Raster(0);
  end
  else if Sender = glB then
  begin
    surf := glB;
    raster := Slot_Raster(1);
  end
  else
  begin
    surf := glC;
    raster := Slot_Raster(2);
  end;
  Sam3PaintRaster(surf.Engine, raster, surf.Engine.ScreenRect, FBackdrop);
end;

procedure T315GeometrySweepForm.ChkMorphChange(Sender: TObject);
begin
  if (FMorph_Switch = nil) or (not FMorph_Switch.Sync) then
    Exit;
  Log('mask switches: ' + Sam3_Morph_Summary(FMorph_Switch.Options) +
    ' (applies to the next sweep)');
end;

{ --------------------------------------------------------------------------
  timer + auto driver
  -------------------------------------------------------------------------- }
procedure T315GeometrySweepForm.Timer1Timer(Sender: TObject);
var
  made: Integer;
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
    Set_Status('service ready - press [Start sweep]');
    if FAuto then
    begin
      FAuto_Queued := True;
      Log('auto: queueing the sweep');
      Start_Sweep;
    end;
  end;

  if FWorker_Done and (not FApplied) then
    Apply_Result;

  if FAuto and FApplied and (not FFinished) then
  begin
    FFinished := True;
    Save_Artifacts;
    made := Ord(FSlots[0].Ok) + Ord(FSlots[1].Ok) + Ord(FSlots[2].Ok);
    Log(Format('auto: %d of 3 prompts produced geometry, closing soon', [made]));
    FExit_At := GetTickCount64 + 1600;
  end;

  if FExit_At > 0 then
  begin
    if GetTickCount64 >= FExit_At then
      Close
    else
      Invalidate;
  end;
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
