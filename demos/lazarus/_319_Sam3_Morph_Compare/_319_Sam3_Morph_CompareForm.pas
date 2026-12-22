unit _319_Sam3_Morph_CompareForm;

{ ******************************************************************************
  Demo _319 (Lazarus / FPC port) - mask clean-up chain, five stages side by
  side.

  Ported from the Delphi demo tree\_319_Sam3_Morph_Compare (Delphi 13 / FMX).

  One text-prompt inference.  The very same returned mask is pushed through five
  stages of Z.Sam3.Morph, and each stage is both shown and measured:

    1  off            - the mask exactly as the model produced it
    2  median 3x3     - speckles and pinholes
    3  open + close   - a 3x3 kernel, one iteration each
    4  prune + fill   - islands under 96 px dropped, every hole filled
    5  full chain     - C_Sam3_Morph_Clean

  Why one inference matters: two model runs differ by about two percent in area
  (measured between _315 and _316 on the same photo and prompt), which is the
  same order as the change a median pass makes.  Only one mask can prove which
  chain did what.

  What changed for the port, and why
    * six TPaintBox panes became TDrawEngine_OpenGL surfaces in the .lfm: one for
      the photo, five for the stages, all drawn through Z.DrawEngine;
    * FMX's TDrawEngineInterface_FMX array is gone: every surface owns its
      engine and renders through its OnRender event;
    * TStopwatch does not exist on FPC, so every timing is GetTickCount64;
    * TFile.ReadAllBytes became Sam3ReadFileBytes, and the JSON table is written
      with Sam3WriteFileText (UTF-8, CR+LF);
    * the table pads the name column by display cells, not by characters: a CJK
      glyph takes two cells in the memo's monospaced font, so Format's %-22s
      alone left the Chinese rows shifted left;
    * the layout is 1280x820 instead of 1440x880, and the stage captions are the
      short names while the memo keeps the long ones - a 156 px column cannot
      hold "⑤ 全链（去噪+形态+剪枝+平滑）" at twelve points without wrapping
      into a 44 px tall label;
    * run log, exe-relative file names, exit screenshot, service launcher and the
      layout self check come from Sam3Port.Kit and Sam3Port.Audit.

  Command line
    _319_Sam3_Morph_Compare.exe            interactive
    ... --auto                              segment "person", five stages, exit
    ... --auto=car                          another concept
  ****************************************************************************** }

{$mode objfpc}{$H+}
{$CODEPAGE UTF8}

interface

uses
  SysUtils, Classes, Controls, Forms, StdCtrls, ExtCtrls, Graphics,
  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Morph, Z.Sam3.Geometry,
  Sam3Port.Kit, Sam3Port.Audit;

type
  T319MorphCompareForm = class(TForm)
    pnlTop: TPanel;
    lblPrompt: TLabel;
    lblStatus: TLabel;
    edPrompt: TEdit;
    btnRun: TButton;
    memoIntro: TMemo;
    pnlLog: TPanel;
    memoLog: TMemo;
    pnlSource: TPanel;
    glSource: TDrawEngine_OpenGL;
    pnlVariants: TPanel;
    lbl0: TLabel;
    lbl1: TLabel;
    lbl2: TLabel;
    lbl3: TLabel;
    lbl4: TLabel;
    gl0: TDrawEngine_OpenGL;
    gl1: TDrawEngine_OpenGL;
    gl2: TDrawEngine_OpenGL;
    gl3: TDrawEngine_OpenGL;
    gl4: TDrawEngine_OpenGL;
    timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure FormDestroy(Sender: TObject);
    procedure BtnRunClick(Sender: TObject);
    procedure SourceRender(Sender: TObject);
    procedure Var0Render(Sender: TObject);
    procedure Var1Render(Sender: TObject);
    procedure Var2Render(Sender: TObject);
    procedure Var3Render(Sender: TObject);
    procedure Var4Render(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FLog: TSam3PortLog;
    FClient: TSam3_Client;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    { FVar[i] is the composed preview of stage i, nil until a run happened. }
    FVar: array [0 .. 4] of TMRaster;
    FStat: array [0 .. 4] of TSam3_Geo_Stats;
    FVar_Ms: array [0 .. 4] of Int64;
    FVar_Scale: array [0 .. 4] of Single;
    FVariant_Ready: Boolean;

    FJob: TSam3_Job;
    FRequest_Prompt: string;
    FRequest_Image: TBytes;
    FWorker_Job: TSam3_Job;
    FWorker_Elapsed_Ms: Int64;
    FWorker_Done: Boolean;
    FApplied: Boolean;

    FBusy: Boolean;
    FBooted: Boolean;
    FBoot_Started: Boolean;
    FBoot_Error: string;
    FAudit_Done: Boolean;

    FAuto: Boolean;
    FAuto_Prompt: string;
    FAuto_Queued: Boolean;
    FFinished: Boolean;
    FExit_At: UInt64;

    FShot_Path: string;
    FImage_Path: string;
    FJson_Path: string;
    FService_Log_Path: string;

    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Segment_Worker;
    procedure Build_Variants;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Repaint_Variants;
    procedure Dispose_Products;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3MorphCompareForm: T319MorphCompareForm;

implementation

{$R *.lfm}

const
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 3000;
  { Geometry tuning: half-pixel simplification, 24 px islands are specks. }
  C_Reduction = 0.5;
  C_Noise_Px = 24;

  { Short names for the five columns; long names for the table and the log. }
  C_Var_Short: array [0 .. 4] of string = (
    '① 原始掩膜', '② 去噪 3x3', '③ 开+闭', '④ 剪枝填充', '⑤ 全链');
  C_Var_Long: array [0 .. 4] of string = (
    '1 off (model mask)', '2 median 3x3', '3 open+close 3x3',
    '4 prune+fill (island 96)', '5 full chain');

{ Options of stage i.  Stage 0 is the mask as delivered, so every other stage
  differs from it by exactly one documented step. }
function Variant_Options(Index: Integer): TSam3_Morph_Options;
begin
  Result := C_Sam3_Morph_Off;
  Result.Threshold := 128;
  case Index of
    1:
      begin
        Result.Enabled := True;
        Result.Median_Passes := 1;
      end;
    2:
      begin
        Result.Enabled := True;
        Result.Open_Iter := 1;
        Result.Close_Iter := 1;
        Result.Kernel := 3;
      end;
    3:
      begin
        Result.Enabled := True;
        Result.Fill_Holes := True;
        Result.Max_Hole_Area := 0;
        Result.Min_Island_Area := 96;
      end;
    4:
      Result := C_Sam3_Morph_Clean;
  end;
end;

{ Pads S with spaces up to Cells display cells.  A CJK glyph occupies two cells
  in the memo's monospaced font, where Format's %-Ns counts characters only, so
  a mixed table would drift. }
function Pad_Cells(const S: string; Cells: Integer): string;
var
  i, w: Integer;
  c: Integer;
begin
  w := 0;
  for i := 1 to Length(S) do
  begin
    c := Ord(S[i]);
    if c >= $2E80 then
      Inc(w, 2)
    else
      Inc(w);
  end;
  Result := S;
  while w < Cells do
  begin
    Result := Result + ' ';
    Inc(w);
  end;
end;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T319MorphCompareForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T319MorphCompareForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T319MorphCompareForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：一次文本提示分割，把同一张掩膜送进 5 个清洗档位，并排看差异。');
    memoIntro.Lines.Add('为什么这样比：只跑一次推理，五个结果都出自同一张掩膜，差异只可能来自清洗链，不会被两次推理的随机性干扰（实测两次推理面积可差约 2%）。');
    memoIntro.Lines.Add('怎么看：左边原图；右边五格依次是 原始掩膜 / 去噪 3x3 / 开+闭 3x3 / 剪枝+填充 / 全链；下面日志给出每档像素数、多边形面积、孔洞、顶点、耗时与相对变化。');
    memoIntro.Lines.Add('产物：每档一张 PNG（_v0.._v4）+ 一张对比表 JSON，都在 exe 同目录。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T319MorphCompareForm.Show_Table;
var
  i: Integer;
  base_area: Int64;
  s: string;
  delta: Single;
begin
  base_area := FStat[0].Mask_Px;
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add(Format('提示词 "%s"，%d 个实例；下表按同一张掩膜的五档清洗统计：',
      [FRequest_Prompt, Length(FJob.Detections)]));
    memoIntro.Lines.Add(Pad_Cells('档位', 26) + '像素      面积    孔洞   顶点  耗时ms   像素变化');
    for i := 0 to 4 do
    begin
      if base_area > 0 then
      begin
        delta := (FStat[i].Mask_Px - base_area) * 100 / base_area;
        { No %+ flag: this FPC's Format does not know it, and a sign is the one
          thing this column has to show. }
        s := Format('%.1f%%', [delta]);
        if delta >= 0 then
          s := '+' + s;
      end
      else
        s := '-';
      memoIntro.Lines.Add(Pad_Cells(C_Var_Long[i], 26) +
        Format('%8d %9.0f %5d %6d %7d   %s', [FStat[i].Mask_Px,
        FStat[i].Poly_Area, FStat[i].Holes, FStat[i].Vertices, FVar_Ms[i], s]));
    end;
  finally
    memoIntro.Lines.EndUpdate;
  end;
  { Read the table back out of the memo and put it in the run log: it is the same
    text a human reads on screen, so a codepage accident inside TStrings.Add
    shows up as mojibake in the file instead of hiding in the window. }
  for i := 0 to memoIntro.Lines.Count - 1 do
    Log('table[' + IntToStr(i) + ']: ' + memoIntro.Lines[i]);
end;

procedure T319MorphCompareForm.FormCreate(Sender: TObject);
var
  i: Integer;
begin
  FShot_Path := Sam3SideFile('_screen.png');
  FJson_Path := Sam3SideFile('_table.json');
  FImage_Path := Sam3SideFile('_data.jpg');
  FService_Log_Path := Sam3SideFile('_service.log');
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));

  FAuto := HasCmd('--auto') or (CmdValue('--auto', '') <> '');
  FAuto_Prompt := Trim(CmdValue('--auto', ''));
  if FAuto_Prompt = '' then
    FAuto_Prompt := 'person';
  edPrompt.Text := FAuto_Prompt;

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  glSource.OnRender := @SourceRender;
  gl0.OnRender := @Var0Render;
  gl1.OnRender := @Var1Render;
  gl2.OnRender := @Var2Render;
  gl3.OnRender := @Var3Render;
  gl4.OnRender := @Var4Render;
  for i := 0 to 4 do
    FVar[i] := nil;

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_319_morph_client');

  Show_Intro;
  Log('=== demo _319  SAM3 mask clean-up chain ===');
  Log('Purpose: one inference, then the same mask through five clean-up stages, ' +
    'measured side by side. The change on screen can only come from the chain.');
  Log('How to use: type a concept and press [Compare]. The five panes fill in ' +
    'when the single inference returns.');
  Log('program dir : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log('prompt      : ' + FAuto_Prompt);
  Log('auto mode   : ' + BoolWord(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T319MorphCompareForm.FormClose(Sender: TObject;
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

  if FClient <> nil then
  begin
    FClient.Stop;
    FreeAndNil(FClient);
  end;
  Sam3_Shutdown;
  FLog.CloseFile;
end;

procedure T319MorphCompareForm.FormDestroy(Sender: TObject);
begin
  EnginePool.Clear;
  Dispose_Products;
  if FLog <> nil then
    FreeAndNil(FLog);
end;

procedure T319MorphCompareForm.Dispose_Products;
var
  i: Integer;
begin
  for i := 0 to 4 do
    if FVar[i] <> nil then
      FreeAndNil(FVar[i]);
  if FSource <> nil then
    FreeAndNil(FSource);
  if FBackdrop <> nil then
    FreeAndNil(FBackdrop);
end;

procedure T319MorphCompareForm.Load_Source_Image;
var
  err: string;
begin
  if FSource <> nil then
    FreeAndNil(FSource);
  FSource := Sam3_Raster_From_File(FImage_Path, err);
  if FSource = nil then
  begin
    Log('photo load failed: ' + err);
    Set_Status('no photo beside the exe: ' + ExtractFileName(FImage_Path));
    Exit;
  end;
  Log(Format('photo: %s (%dx%d)', [ExtractFileName(FImage_Path),
    FSource.Width, FSource.Height]));
  Set_Status(Format('photo loaded %dx%d', [FSource.Width, FSource.Height]));
  glSource.InvalidateGL;
end;

{ --------------------------------------------------------------------------
  boot
  -------------------------------------------------------------------------- }
procedure T319MorphCompareForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('connecting to the SAM3 service...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T319MorphCompareForm.Boot_Worker;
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

{ --------------------------------------------------------------------------
  inference - one run only, that is the whole point of this page
  -------------------------------------------------------------------------- }
procedure T319MorphCompareForm.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T319MorphCompareForm.Start_Run;
begin
  if FBusy then
    Exit;
  if not FBooted then
  begin
    if FBoot_Error <> '' then
      Set_Status('service unavailable - see the log')
    else
      Set_Status('the service is still starting, please wait...');
    Exit;
  end;
  if FSource = nil then
  begin
    Load_Source_Image;
    if FSource = nil then
      Exit;
  end;

  FRequest_Prompt := Trim(edPrompt.Text);
  if FRequest_Prompt = '' then
  begin
    Set_Status('the prompt cannot be empty');
    Exit;
  end;
  FRequest_Image := Sam3ReadFileBytes(FImage_Path);
  if Length(FRequest_Image) = 0 then
  begin
    Log('reading the photo failed');
    Set_Status('reading the photo failed');
    Exit;
  end;

  FBusy := True;
  FVariant_Ready := False;
  FWorker_Done := False;
  FApplied := False;
  FWorker_Job.Ok := False;
  Set_Status(Format('segmenting "%s" ...', [FRequest_Prompt]));
  Log(Format('segment: prompt="%s" image=%d bytes (single inference)',
    [FRequest_Prompt, Length(FRequest_Image)]));
  TCompute.RunM_NP(@Segment_Worker);
end;

procedure T319MorphCompareForm.Segment_Worker;
var
  job: TSam3_Job;
  ok: Boolean;
  i: Integer;
  t0: UInt64;
begin
  t0 := GetTickCount64;
  ok := FClient.Segment_Text(FRequest_Prompt, FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  FWorker_Elapsed_Ms := Int64(GetTickCount64 - t0);

  if not ok then
  begin
    Log('segment transport error: ' + FClient.Last_Error);
    job.Ok := False;
    job.Error_ := FClient.Last_Error;
  end
  else if not job.Ok then
    Log('segment service error: ' + job.Error_)
  else
  begin
    Log(Format('inference done: %d instance(s), %d ms',
      [Length(job.Detections), FWorker_Elapsed_Ms]));
    for i := 0 to Length(job.Detections) - 1 do
      Log(Format('  instance[%d] score=%.4f area=%d', [i,
        job.Detections[i].Score, job.Detections[i].Mask_Area]));
  end;

  FWorker_Job := job;
  FWorker_Done := True;
end;

{ --------------------------------------------------------------------------
  five stages of the very same mask

  Sam3_Compose_Preview runs the chain inside and blends the result over the
  photo, so each picture is exactly what that stage would ship.  The numbers are
  measured on the mask alone (a few ms per stage) and come from the geometry
  unit: pixel count, polygon area, holes, vertices.
  -------------------------------------------------------------------------- }
procedure T319MorphCompareForm.Build_Variants;
var
  i, idx: Integer;
  opt: TSam3_Compose_Options;
  mopt: TSam3_Morph_Options;
  mask, morphed: TMRaster;
  graph: T2DPolygonGraph;
  stats: TSam3_Geo_Stats;
  err: string;
  t0: UInt64;
  base_area: Int64;
begin
  if not FWorker_Job.Ok then
    Exit;
  if Length(FWorker_Job.Detections) = 0 then
  begin
    Log('no detection in this photo: nothing to compare');
    Show_Intro;
    Set_Status('no detection - nothing to compare');
    Exit;
  end;

  idx := FWorker_Job.Find_Detection_Mask(0);
  if idx < 0 then
  begin
    Log('the service returned no mask artifact: cannot compare chains');
    Set_Status('mask artifact missing');
    Exit;
  end;

  base_area := FWorker_Job.Detections[0].Mask_Area;
  for i := 0 to 4 do
  begin
    mopt := Variant_Options(i);
    t0 := GetTickCount64;
    opt := C_Sam3_Default_Compose;
    opt.Morph := mopt;
    if FVar[i] <> nil then
      FreeAndNil(FVar[i]);
    FVar[i] := Sam3_Compose_Preview(FSource, FWorker_Job, opt);

    FStat[i].Valid := False;
    FStat[i].Mask_Px := 0;
    FStat[i].Poly_Area := 0;
    FStat[i].Holes := 0;
    FStat[i].Vertices := 0;
    err := '';
    mask := Sam3_Raster_From_Bytes(FWorker_Job.Artifacts[idx].Data, err);
    if mask <> nil then
    begin
      morphed := Sam3_Morph_Apply(mask, mopt);
      if morphed <> nil then
      begin
        graph := nil;
        if Sam3_Geometry_From_Mask(morphed, C_Reduction, C_Noise_Px, graph,
          stats) then
          FStat[i] := stats
        else
          Log(Format('stage %d: geometry failed (mask may be too small)', [i]));
        if graph <> nil then
          DisposeObject(graph);
        FreeAndNil(morphed);
      end;
      FreeAndNil(mask);
    end
    else
      Log(Format('stage %d: mask decode failed: %s', [i, err]));

    FVar_Ms[i] := Int64(GetTickCount64 - t0);
    if base_area > 0 then
      FVar_Scale[i] := (FStat[i].Mask_Px - base_area) / base_area
    else
      FVar_Scale[i] := 0;
    Log(Format('stage %s: mask_px=%d poly_area=%.0f holes=%d vertices=%d ' +
      'ms=%d delta=%.4f', [C_Var_Long[i], FStat[i].Mask_Px,
      FStat[i].Poly_Area, FStat[i].Holes, FStat[i].Vertices, FVar_Ms[i],
      FVar_Scale[i]]));
  end;

  FVariant_Ready := True;
  Repaint_Variants;
  Show_Table;
  Set_Status(Format('five stages ready (inference %d ms, %d instance(s))',
    [FWorker_Elapsed_Ms, Length(FWorker_Job.Detections)]));
end;

procedure T319MorphCompareForm.Repaint_Variants;
begin
  gl0.InvalidateGL;
  gl1.InvalidateGL;
  gl2.InvalidateGL;
  gl3.InvalidateGL;
  gl4.InvalidateGL;
end;

{ --------------------------------------------------------------------------
  painting
  -------------------------------------------------------------------------- }
procedure T319MorphCompareForm.SourceRender(Sender: TObject);
begin
  Sam3PaintRaster(glSource.Engine, FSource, glSource.Engine.ScreenRect,
    FBackdrop);
end;

procedure T319MorphCompareForm.Var0Render(Sender: TObject);
begin
  Sam3PaintRaster(gl0.Engine, FVar[0], gl0.Engine.ScreenRect, FBackdrop);
end;

procedure T319MorphCompareForm.Var1Render(Sender: TObject);
begin
  Sam3PaintRaster(gl1.Engine, FVar[1], gl1.Engine.ScreenRect, FBackdrop);
end;

procedure T319MorphCompareForm.Var2Render(Sender: TObject);
begin
  Sam3PaintRaster(gl2.Engine, FVar[2], gl2.Engine.ScreenRect, FBackdrop);
end;

procedure T319MorphCompareForm.Var3Render(Sender: TObject);
begin
  Sam3PaintRaster(gl3.Engine, FVar[3], gl3.Engine.ScreenRect, FBackdrop);
end;

procedure T319MorphCompareForm.Var4Render(Sender: TObject);
begin
  Sam3PaintRaster(gl4.Engine, FVar[4], gl4.Engine.ScreenRect, FBackdrop);
end;

{ --------------------------------------------------------------------------
  timer + auto driver
  -------------------------------------------------------------------------- }
procedure T319MorphCompareForm.Timer1Timer(Sender: TObject);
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
      Set_Status('service error - see the log');
      if FAuto then
        FExit_At := GetTickCount64 + 800;
    end;
  end
  else if FBooted and (not FBusy) and (not FApplied) and (not FAuto_Queued) then
  begin
    Set_Status('service ready - prompt: ' + Trim(edPrompt.Text));
    if FAuto then
    begin
      FAuto_Queued := True;
      Log('auto: queueing the text prompt');
      Start_Run;
    end;
  end;

  if FWorker_Done and (not FApplied) then
  begin
    FJob := FWorker_Job;
    FApplied := True;
    FBusy := False;
    Build_Variants;
  end;

  if FAuto and FApplied and (not FFinished) then
  begin
    FFinished := True;
    FExit_At := GetTickCount64 + 1500;
    Log('auto: five stages built, closing soon');
  end;

  if FExit_At > 0 then
  begin
    if GetTickCount64 >= FExit_At then
      Close
    else
      Invalidate;
  end;
end;

{ --------------------------------------------------------------------------
  artifacts: five PNGs + one JSON table + the screenshot
  -------------------------------------------------------------------------- }
procedure T319MorphCompareForm.Save_Exit_Files;
var
  i: Integer;
  json, line: string;
  path: string;
  detail: string;
  prompt_json: string;

  procedure Add(const S: string);
  begin
    json := json + S + #13#10;
  end;

begin
  if FVariant_Ready then
  begin
    for i := 0 to 4 do
      if FVar[i] <> nil then
      begin
        path := Sam3SideFile(Format('_v%d.png', [i]));
        try
          FVar[i].SaveToPNGFile(path);
          Log('stage image saved: ' + ExtractFileName(path));
        except
          on e: Exception do
            Log('stage image save failed: ' + e.Message);
        end;
      end;

    { The prompt travels inside a JSON string; a quote in a concept name would
      break the file, so it is escaped once here. }
    prompt_json := StringReplace(FRequest_Prompt, '"', '\"', [rfReplaceAll]);
    json := '';
    Add('{');
    Add(Format('  "demo": "%s",', ['_319_Sam3_Morph_Compare']));
    Add(Format('  "prompt": "%s",', [prompt_json]));
    Add(Format('  "detections": %d,', [Length(FJob.Detections)]));
    Add(Format('  "infer_ms": %d,', [FWorker_Elapsed_Ms]));
    Add('  "stages": [');
    for i := 0 to 4 do
    begin
      line := '    { "index": ' + IntToStr(i) +
        ', "name": "' + C_Var_Long[i] + '"' +
        ', "mask_px": ' + IntToStr(FStat[i].Mask_Px) +
        ', "poly_area": ' + Format('%.1f', [FStat[i].Poly_Area]) +
        ', "holes": ' + IntToStr(FStat[i].Holes) +
        ', "vertices": ' + IntToStr(FStat[i].Vertices) +
        ', "ms": ' + IntToStr(FVar_Ms[i]) +
        ', "px_delta": ' + Format('%.4f', [FVar_Scale[i]]) + ' }';
      if i < 4 then
        line := line + ',';
      Add(line);
    end;
    Add('  ]');
    Add('}');
    if Sam3WriteFileText(FJson_Path, json) then
      Log('comparison table saved: ' + ExtractFileName(FJson_Path))
    else
      Log('comparison table save failed: ' + ExtractFileName(FJson_Path));
  end;

  Log(Format('gl surfaces: source=%d/%d  variants=%d,%d,%d,%d,%d (drawcalls)',
    [glSource.GLInterface.DrawCallCount, glSource.GLInterface.LastGLError,
    gl0.GLInterface.DrawCallCount, gl1.GLInterface.DrawCallCount,
    gl2.GLInterface.DrawCallCount, gl3.GLInterface.DrawCallCount,
    gl4.GLInterface.DrawCallCount]));
  if Sam3CaptureForm(Self, FShot_Path, detail) then
    Log('screenshot saved: ' + ExtractFileName(FShot_Path) + ' (' + detail + ')')
  else
    Log('screenshot failed: ' + detail);
  Log('=== demo _319 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
