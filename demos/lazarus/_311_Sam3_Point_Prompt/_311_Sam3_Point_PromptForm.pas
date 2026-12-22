unit _311_Sam3_Point_PromptForm;

{ ******************************************************************************
  Demo _311 (Lazarus / FPC port) - SAM3 point / box prompt segmentation.

  Difference to _310, kept as it is: the prompt is geometric instead of textual.
    * point mode: one click on the photo marks a positive prompt point;
    * box mode: press, drag, release to describe a rectangle around the object.

  Ported from the Delphi demo tree\_311_Sam3_Point_Prompt (Delphi 13 / FMX).

  What changed for the port, and why
    * The two TPaintBox panes became TDrawEngine_OpenGL surfaces declared in the
      .lfm. The mouse handlers moved from the paint boxes to the surfaces, so the
      coordinate maths now uses the surface's client size; Pane_To_Image applies
      the very contain-fit rule FitDrawPicture uses, so the pixel the user clicks
      is the pixel the model receives.
    * The FMX check box wiring (Z.Sam3.MorphUI) could not be re-used as is: it
      binds FMX.StdCtrls types. Sam3Port.MorphUI is the LCL twin with the same
      stage mapping, so all demos of this suite share one interpretation of the
      four switches.
    * The run log and the exit screenshot come from Sam3Port.Kit, and the service
      is started from the exe folder when it is not already running (upstream
      only connected, see Porting_KB/06_known_library_defects.md).
    * TStopwatch does not exist on FPC: elapsed time is GetTickCount64.

  Command line (same as upstream, plus the port's extras)
    _311_Sam3_Point_Prompt.exe                  interactive
    _311_Sam3_Point_Prompt.exe --auto           point prompt at the photo centre
    _311_Sam3_Point_Prompt.exe --auto=box       box prompt at the default box
    ... --point=486,392                        scripted point (implies --auto)
    ... --box=320,90,660,540                    scripted rectangle (implies --auto)
    ... --morph=denoise,morph,prune,smooth      mask clean-up switches
  ****************************************************************************** }

{$mode objfpc}{$H+}
{$CODEPAGE UTF8}

interface

uses
  SysUtils, Classes, StrUtils, Controls, Forms, StdCtrls, ExtCtrls, Graphics, Math,
  Z.Core, Z.PascalStrings, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster,
  Z.DrawEngine, Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Morph,
  Sam3Port.Kit, Sam3Port.MorphUI, Sam3Port.Audit;

type
  TSam3PromptMode = (pmPoint, pmBox);

  T311PointPromptForm = class(TForm)
    pnlTop: TPanel;
    btnMode: TButton;
    btnSegment: TButton;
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
    glResult: TDrawEngine_OpenGL;
    timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure FormDestroy(Sender: TObject);
    procedure BtnModeClick(Sender: TObject);
    procedure BtnSegmentClick(Sender: TObject);
    procedure BtnClearClick(Sender: TObject);
    procedure SourceMouseDown(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure SourceMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Integer);
    procedure SourceMouseUp(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure SourceRender(Sender: TObject);
    procedure ResultRender(Sender: TObject);
    procedure ChkMorphChange(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAuto_Mode: string;
    FAuto_Morph: string;
    FMorph_Switch: TSam3MorphSwitch;
    FRequest_Morph: TSam3_Morph_Options;
    FBox_Override: Boolean;
    FBox_Override_Coords: array [0 .. 3] of Integer;
    FPoint_Override: Boolean;
    FPoint_Override_Coords: array [0 .. 1] of Integer;
    FMode: TSam3PromptMode;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FSource_View: TMRaster;
    FPreview: TMRaster;
    FClient: TSam3_Client;
    FBoot_Started: Boolean;
    FBooted: Boolean;
    FBoot_Error: string;
    FBusy: Boolean;
    FApplied: Boolean;
    FAuto_Queued: Boolean;
    FHas_Point: Boolean;
    FPoint_X: Integer;
    FPoint_Y: Integer;
    FHas_Box: Boolean;
    FBox_X1: Integer;
    FBox_Y1: Integer;
    FBox_X2: Integer;
    FBox_Y2: Integer;
    FDragging: Boolean;
    FDrag_X: Integer;
    FDrag_Y: Integer;
    FCoords: string;
    FRequest_Image: TBytes;
    FWorker_Job: TSam3_Job;
    FWorker_Preview: TMRaster;
    FWorker_Elapsed_Ms: Int64;
    FWorker_Done: Boolean;
    FExit_At: UInt64;
    FFinished: Boolean;
    FLog: TSam3PortLog;
    FAudit_Done: Boolean;
    FOut_Path: string;
    FImage_Path: string;
    FShot_Path: string;
    FService_Log_Path: string;
    FSource_Paint_Logged: Boolean;
    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Update_Mode_Text;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Rebuild_Source_View;
    procedure Pane_To_Image(X, Y: Integer; out IX, IY: Integer);
    procedure Start_Segment;
    procedure Segment_Worker;
    procedure Apply_Result;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3PointPromptForm: T311PointPromptForm;

implementation

{$R *.lfm}

const
  { CPU inference measured 77 s for this photo size; five minutes leaves room
    for a cold model and a busy machine. }
  C_Infer_Timeout = 300000;

{ "x1,y1,x2,y2" from the command line. Malformed input simply leaves the
  override off and the demo falls back to its built-in box. }
function TryStrToBox(const S: string; var C: array of Integer): Boolean;
var
  parts: TStringList;
  i, v: Integer;
begin
  Result := False;
  if Length(C) <> 4 then
    Exit;
  parts := TStringList.Create;
  try
    parts.Delimiter := ',';
    parts.StrictDelimiter := True;
    parts.DelimitedText := S;
    if parts.Count <> 4 then
      Exit;
    for i := 0 to 3 do
    begin
      if not TryStrToInt(Trim(parts[i]), v) then
        Exit;
      C[i] := v;
    end;
  finally
    parts.Free;
  end;
  Result := (C[0] < C[2]) and (C[1] < C[3]);
end;

{ "x,y" from the command line, the point twin of TryStrToBox. }
function TryStrToPoint(const S: string; var C: array of Integer): Boolean;
var
  parts: TStringList;
  i, v: Integer;
begin
  Result := False;
  if Length(C) <> 2 then
    Exit;
  parts := TStringList.Create;
  try
    parts.Delimiter := ',';
    parts.StrictDelimiter := True;
    parts.DelimitedText := S;
    if parts.Count <> 2 then
      Exit;
    for i := 0 to 1 do
    begin
      if not TryStrToInt(Trim(parts[i]), v) then
        Exit;
      C[i] := v;
    end;
  finally
    parts.Free;
  end;
  Result := (C[0] >= 0) and (C[1] >= 0);
end;

procedure T311PointPromptForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T311PointPromptForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T311PointPromptForm.FormCreate(Sender: TObject);
var
  arg: string;
  i: Integer;
begin
  FShot_Path := Sam3SideFile('_screen.png');
  FOut_Path := Sam3SideFile('_out.png');
  FImage_Path := Sam3SideFile('_data.jpg');
  FService_Log_Path := Sam3SideFile('_service.log');
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));

  FAuto := False;
  FAuto_Mode := 'point';
  FAuto_Morph := '';
  FBox_Override := False;
  FPoint_Override := False;
  for i := 1 to ParamCount do
  begin
    arg := ParamStr(i);
    if SameText(arg, '--auto') then
      FAuto := True
    else if (Length(arg) > 7) and SameText(Copy(arg, 1, 7), '--auto=') then
    begin
      FAuto := True;
      FAuto_Mode := LowerCase(Copy(arg, 8, MaxInt));
    end
    else if (Length(arg) > 8) and SameText(Copy(arg, 1, 8), '--morph=') then
      FAuto_Morph := Copy(arg, 9, MaxInt)
    else if (Length(arg) > 8) and SameText(Copy(arg, 1, 8), '--point=') then
    begin
      { Scripted point prompt, the point twin of --box:
          _311_Sam3_Point_Prompt.exe --point=486,392 }
      FAuto := True;
      FAuto_Mode := 'point';
      FPoint_Override := TryStrToPoint(Copy(arg, 9, MaxInt), FPoint_Override_Coords);
    end
    else if (Length(arg) > 6) and SameText(Copy(arg, 1, 6), '--box=') then
    begin
      { Scripted box prompt, mostly for regression runs:
          _311_Sam3_Point_Prompt.exe --box=320,90,660,540 }
      FAuto := True;
      FAuto_Mode := 'box';
      FBox_Override := TryStrToBox(Copy(arg, 7, MaxInt), FBox_Override_Coords);
    end;
  end;
  if SameText(FAuto_Mode, 'box') then
    FMode := pmBox
  else
    FMode := pmPoint;

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  glSource.OnRender := @SourceRender;
  glResult.OnRender := @ResultRender;
  glSource.OnMouseDown := @SourceMouseDown;
  glSource.OnMouseMove := @SourceMouseMove;
  glSource.OnMouseUp := @SourceMouseUp;

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_311_prompt_client');

  FMorph_Switch := TSam3MorphSwitch.Create(chkDenoise, chkMorph, chkPrune,
    chkSmooth, lblMorphInfo);
  FMorph_Switch.Reset(FAuto_Morph);
  FRequest_Morph := FMorph_Switch.Options;

  Log('=== demo _311  SAM3 point / box prompt ===');
  Log('Purpose: show that a position alone segments too. A click is a point ' +
    'prompt, a drag is a box prompt, and --box=x1,y1,x2,y2 scripts the same ' +
    'request so the demo can be checked without a hand on the mouse.');
  Log('How to use: [mode] switches between point and box -> click or drag on ' +
    'the left photo -> press [Segment]. The four switch boxes re-clean the mask.');
  Log('program dir : ' + Sam3ExeDir);
  Log('service exe : ' + Sam3_Service_Exe_Path);
  Log('auto mode   : ' + BoolWord(FAuto) + ' (' + FAuto_Mode + ')');

  Update_Mode_Text;
  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T311PointPromptForm.FormClose(Sender: TObject;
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

  { The switch only holds pointers to controls, so it must go before the form
    releases them. }
  FreeAndNil(FMorph_Switch);

  if FClient <> nil then
  begin
    FClient.Stop;
    FreeAndNil(FClient);
  end;
  Sam3_Shutdown;
  FLog.CloseFile;
end;

procedure T311PointPromptForm.FormDestroy(Sender: TObject);
begin
  EnginePool.Clear;
  if FSource_View <> nil then
    FreeAndNil(FSource_View);
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  if FPreview <> nil then
    DisposeObject(FPreview);
  if FSource <> nil then
    DisposeObject(FSource);
  if FBackdrop <> nil then
    DisposeObject(FBackdrop);
  FreeAndNil(FLog);
end;

procedure T311PointPromptForm.Load_Source_Image;
var
  err: string;
begin
  if FSource <> nil then
    DisposeObject(FSource);
  FSource := nil;
  FSource := Sam3_Raster_From_File(FImage_Path, err);
  if FSource = nil then
  begin
    Log('source photo failed: ' + err);
    Set_Status('missing photo: ' + ExtractFileName(FImage_Path));
    Exit;
  end;
  Log(Format('source photo: %s (%dx%d)', [ExtractFileName(FImage_Path),
    FSource.Width, FSource.Height]));

  { A fresh start needs a prompt that lands on something worth segmenting.
    The upstream demo used the photo centre, which on this photo is the pool
    water and produced three water regions; the default is now the centroid of
    the subject, measured from the text-prompt mask of demo _310 (486, 392 of
    904x600). --point=x,y overrides it, --box=... overrides the rectangle. }
  FHas_Point := True;
  FPoint_X := (FSource.Width * 486) div 904;
  FPoint_Y := (FSource.Height * 392) div 600;
  if FPoint_Override then
  begin
    FPoint_X := FPoint_Override_Coords[0];
    FPoint_Y := FPoint_Override_Coords[1];
    Log(Format('point override: %d,%d', [FPoint_X, FPoint_Y]));
  end;
  FHas_Box := True;
  FBox_X1 := (FSource.Width * 30) div 100;
  FBox_Y1 := (FSource.Height * 20) div 100;
  FBox_X2 := (FSource.Width * 78) div 100;
  FBox_Y2 := (FSource.Height * 95) div 100;

  if FBox_Override then
  begin
    FBox_X1 := FBox_Override_Coords[0];
    FBox_Y1 := FBox_Override_Coords[1];
    FBox_X2 := FBox_Override_Coords[2];
    FBox_Y2 := FBox_Override_Coords[3];
    Log(Format('box override: %d,%d,%d,%d',
      [FBox_X1, FBox_Y1, FBox_X2, FBox_Y2]));
  end;

  Rebuild_Source_View;
  Set_Status('photo loaded - place a prompt, then press [Segment]');
end;

procedure T311PointPromptForm.Update_Mode_Text;
begin
  if FMode = pmPoint then
  begin
    btnMode.Caption := '模式: 点选';
    lblHint.Caption := '在照片上点击放置提示点';
  end
  else
  begin
    btnMode.Caption := '模式: 框选';
    lblHint.Caption := '按住拖动松开即可画框';
  end;
end;

procedure T311PointPromptForm.BtnModeClick(Sender: TObject);
begin
  if FMode = pmPoint then
    FMode := pmBox
  else
    FMode := pmPoint;
  Update_Mode_Text;
  Rebuild_Source_View;
  Log('mode switched to ' + IfThen(FMode = pmPoint, 'point', 'box'));
end;

procedure T311PointPromptForm.BtnClearClick(Sender: TObject);
begin
  FHas_Point := False;
  FHas_Box := False;
  if FPreview <> nil then
    DisposeObject(FPreview);
  FPreview := nil;
  Rebuild_Source_View;
  glResult.InvalidateGL;
  Set_Status('prompt cleared');
  Log('prompt cleared');
end;

{ --------------------------------------------------------------------------
  prompt picking
  -------------------------------------------------------------------------- }
procedure T311PointPromptForm.Pane_To_Image(X, Y: Integer; out IX, IY: Integer);
var
  pw, ph, scale, dw, dh, ox, oy: Double;
begin
  IX := 0;
  IY := 0;
  if FSource = nil then
    Exit;
  pw := glSource.ClientWidth;
  ph := glSource.ClientHeight;
  if (pw <= 1) or (ph <= 1) then
    Exit;
  { contain fit: the same rule the draw engine applies to FitDrawPicture }
  scale := Min(pw / FSource.Width, ph / FSource.Height);
  dw := FSource.Width * scale;
  dh := FSource.Height * scale;
  ox := (pw - dw) / 2;
  oy := (ph - dh) / 2;
  IX := Round((X - ox) / scale);
  IY := Round((Y - oy) / scale);
  if IX < 0 then
    IX := 0;
  if IY < 0 then
    IY := 0;
  if IX > FSource.Width - 1 then
    IX := FSource.Width - 1;
  if IY > FSource.Height - 1 then
    IY := FSource.Height - 1;
end;

procedure T311PointPromptForm.SourceMouseDown(Sender: TObject;
  Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
var
  ix, iy: Integer;
begin
  if FBusy then
    Exit;
  Pane_To_Image(X, Y, ix, iy);
  if FMode = pmPoint then
  begin
    FHas_Point := True;
    FPoint_X := ix;
    FPoint_Y := iy;
    Rebuild_Source_View;
    Set_Status(Format('positive point %d,%d', [ix, iy]));
  end
  else
  begin
    FDragging := True;
    FDrag_X := ix;
    FDrag_Y := iy;
    FBox_X1 := ix;
    FBox_Y1 := iy;
    FBox_X2 := ix;
    FBox_Y2 := iy;
    FHas_Box := True;
    Rebuild_Source_View;
  end;
end;

procedure T311PointPromptForm.SourceMouseMove(Sender: TObject;
  Shift: TShiftState; X, Y: Integer);
var
  ix, iy: Integer;
begin
  if (not FDragging) or FBusy then
    Exit;
  Pane_To_Image(X, Y, ix, iy);
  FBox_X1 := FDrag_X;
  FBox_Y1 := FDrag_Y;
  FBox_X2 := ix;
  FBox_Y2 := iy;
  Rebuild_Source_View;
end;

procedure T311PointPromptForm.SourceMouseUp(Sender: TObject;
  Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
var
  ix, iy, t: Integer;
begin
  if not FDragging then
    Exit;
  FDragging := False;
  Pane_To_Image(X, Y, ix, iy);
  FBox_X2 := ix;
  FBox_Y2 := iy;
  { A click without drag is not a useful box: grow it to a small square so the
    service still receives a legal rectangle. }
  if (Abs(FBox_X2 - FBox_X1) < 6) or (Abs(FBox_Y2 - FBox_Y1) < 6) then
  begin
    FBox_X2 := FBox_X1 + 6;
    FBox_Y2 := FBox_Y1 + 6;
  end;
  if FBox_X1 > FBox_X2 then
  begin
    t := FBox_X1;
    FBox_X1 := FBox_X2;
    FBox_X2 := t;
  end;
  if FBox_Y1 > FBox_Y2 then
  begin
    t := FBox_Y1;
    FBox_Y1 := FBox_Y2;
    FBox_Y2 := t;
  end;
  Rebuild_Source_View;
  Set_Status(Format('prompt box %d,%d - %d,%d',
    [FBox_X1, FBox_Y1, FBox_X2, FBox_Y2]));
end;

procedure T311PointPromptForm.Rebuild_Source_View;
begin
  if FSource = nil then
    Exit;
  if FSource_View <> nil then
    FreeAndNil(FSource_View);
  FSource_View := FSource.Clone;
  if FSource_View = nil then
    Exit;

  if FMode = pmPoint then
  begin
    if FHas_Point then
      Sam3_Draw_Box(FSource_View, FPoint_X - 9, FPoint_Y - 9, FPoint_X + 9,
        FPoint_Y + 9, Sam3_RGBA(255, 235, 59, 255), 2);
  end
  else if FHas_Box then
    Sam3_Draw_Box(FSource_View, FBox_X1, FBox_Y1, FBox_X2, FBox_Y2,
      Sam3_RGBA(255, 235, 59, 255), 2);
  glSource.InvalidateGL;
end;

{ --------------------------------------------------------------------------
  boot + inference
  -------------------------------------------------------------------------- }
procedure T311PointPromptForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('connecting to the SAM3 service...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T311PointPromptForm.Boot_Worker;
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

procedure T311PointPromptForm.BtnSegmentClick(Sender: TObject);
begin
  Start_Segment;
end;

procedure T311PointPromptForm.Start_Segment;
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
    Exit;

  if FMode = pmPoint then
  begin
    if not FHas_Point then
    begin
      Set_Status('click the photo first to place a prompt point');
      Exit;
    end;
    FCoords := Format('%d,%d', [FPoint_X, FPoint_Y]);
  end
  else
  begin
    if not FHas_Box then
    begin
      Set_Status('drag a box on the photo first');
      Exit;
    end;
    FCoords := Format('%d,%d,%d,%d', [FBox_X1, FBox_Y1, FBox_X2, FBox_Y2]);
  end;

  try
    with TFileStream.Create(FImage_Path, fmOpenRead or fmShareDenyNone) do
      try
        SetLength(FRequest_Image, Size);
        if Size > 0 then
          ReadBuffer(FRequest_Image[0], Size);
      finally
        Free;
      end;
  except
    on e: Exception do
    begin
      Log('reading the photo failed: ' + e.Message);
      Set_Status('reading the photo failed');
      Exit;
    end;
  end;

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FRequest_Morph := FMorph_Switch.Options;
  FWorker_Job.Ok := False;
  FWorker_Job.Error_ := '';
  FWorker_Job.Detections := nil;
  FWorker_Job.Artifacts := nil;
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);

  Set_Status(Format('segmenting %s prompt %s ...',
    [IfThen(FMode = pmPoint, 'point', 'box'), FCoords]));
  Log(Format('segment: mode=%s coords=%s',
    [IfThen(FMode = pmPoint, 'point', 'box'), FCoords]));
  TCompute.RunM_NP(@Segment_Worker);
end;

procedure T311PointPromptForm.Segment_Worker;
var
  job: TSam3_Job;
  t0: UInt64;
  ok: Boolean;
  i: Integer;
  composed: TMRaster;
  morph_opt: TSam3_Compose_Options;
begin
  composed := nil;
  morph_opt := C_Sam3_Default_Compose;
  morph_opt.Morph := FRequest_Morph;
  t0 := GetTickCount64;
  if FMode = pmPoint then
    ok := FClient.Segment_Point(FCoords, FRequest_Image, C_Infer_Timeout, 3000, job)
  else
    ok := FClient.Segment_Box(FCoords, FRequest_Image, C_Infer_Timeout, 3000, job);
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
    Log(Format('segment done: %d instances, %d ms',
      [Length(job.Detections), FWorker_Elapsed_Ms]));
    for i := 0 to Length(job.Detections) - 1 do
      Log(Format('  instance[%d] score=%.4f area=%d',
        [i, job.Detections[i].Score, job.Detections[i].Mask_Area]));
    if FSource <> nil then
      composed := Sam3_Compose_Preview(FSource, job, morph_opt);
  end;

  FWorker_Job := job;
  FWorker_Preview := composed;
  FWorker_Done := True;
end;

procedure T311PointPromptForm.Apply_Result;
var
  i: Integer;
begin
  if FPreview <> nil then
    DisposeObject(FPreview);
  FPreview := nil;
  if FWorker_Preview <> nil then
  begin
    FPreview := FWorker_Preview;
    FWorker_Preview := nil;
  end;
  FBusy := False;
  FApplied := True;

  if FPreview = nil then
  begin
    Set_Status('no preview was produced');
    Exit;
  end;
  try
    FPreview.SaveToPNGFile(FOut_Path);
    Log('preview saved: ' + ExtractFileName(FOut_Path));
  except
    on e: Exception do
      Log('saving the preview failed: ' + e.Message);
  end;

  i := Length(FWorker_Job.Detections);
  Set_Status(Format('%d instances, %d ms', [i, FWorker_Elapsed_Ms]));
  glResult.InvalidateGL;
end;

{ --------------------------------------------------------------------------
  painting
  -------------------------------------------------------------------------- }
procedure T311PointPromptForm.SourceRender(Sender: TObject);
begin
  if not FSource_Paint_Logged then
  begin
    FSource_Paint_Logged := True;
    Log(Format('paint source: client=%dx%d view=%s',
      [glSource.ClientWidth, glSource.ClientHeight,
       BoolWord(FSource_View <> nil)]));
  end;
  Sam3PaintRaster(glSource.Engine, FSource_View, glSource.Engine.ScreenRect,
    FBackdrop);
end;

procedure T311PointPromptForm.ResultRender(Sender: TObject);
begin
  Sam3PaintRaster(glResult.Engine, FPreview, glResult.Engine.ScreenRect, FBackdrop);
end;

{ The masks come back as artifacts, but this demo also paints the prompt marker
  over the preview, so a switch change is logged and used by the next Segment
  instead of recomposing the current one - same choice as the original. }
procedure T311PointPromptForm.ChkMorphChange(Sender: TObject);
begin
  if (FMorph_Switch = nil) or (not FMorph_Switch.Sync) then
    Exit;
  Log('mask switches: ' + Sam3_Morph_Summary(FMorph_Switch.Options) +
    ' (applies to the next segment)');
end;

procedure T311PointPromptForm.Timer1Timer(Sender: TObject);
begin
  CheckThread;  { First tick: log the layout and prove the anchors move the children. }
  if not FAudit_Done then
  begin
    FAudit_Done := True;
    Sam3AuditLayout(Self, 'window', FLog);
    Sam3AuditResize(Self, 'window', FLog);
  end;
  EnginePool.Progress();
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
      Log('auto: queueing the ' + FAuto_Mode + ' prompt');
      Start_Segment;
    end;
  end;

  if FWorker_Done and (not FApplied) then
    Apply_Result;

  if FAuto and FApplied and (not FFinished) then
  begin
    FFinished := True;
    FExit_At := GetTickCount64 + 1200;
    Log('auto: result applied, closing soon');
  end;

  if FExit_At > 0 then
  begin
    if GetTickCount64 >= FExit_At then
      Close
    else
      Invalidate;
  end;
end;

procedure T311PointPromptForm.Save_Exit_Files;
var
  detail: string;
begin
  Log(Format('gl surfaces: source drawcalls=%d err=%d | result drawcalls=%d err=%d',
    [glSource.GLInterface.DrawCallCount, glSource.GLInterface.LastGLError,
     glResult.GLInterface.DrawCallCount, glResult.GLInterface.LastGLError]));
  if Sam3CaptureForm(Self, FShot_Path, detail) then
    Log('screenshot saved: ' + ExtractFileName(FShot_Path) + ' (' + detail + ')')
  else
    Log('screenshot failed: ' + detail);
  Log('=== demo _311 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
