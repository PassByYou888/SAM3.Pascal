unit _311_Sam3_Point_Prompt_Frm;

{ ******************************************************************************
  Demo _311 - SAM3 point / box prompt segmentation.

  Difference to _310: the prompt is geometric instead of textual.

    * Point mode: a single left click on the photo marks a point (positive
      prompt) and the service segments the object under it.
    * Box mode: press, drag, release to describe a rectangle around the object.

  Click coordinates are converted from paint box pixels to source image pixels
  with the same contain-fit maths the Z draw engine uses, so what the user sees
  is what the model gets. The marker is drawn into the raster itself (through
  Z.Sam3.Raster) instead of an overlay control, which keeps the display code
  identical to the preview path.

  Command line:
    _311_Sam3_Point_Prompt.exe            interactive
    _311_Sam3_Point_Prompt.exe --auto     point prompt at a fixed photo spot
    _311_Sam3_Point_Prompt.exe --auto=box box prompt at a fixed rectangle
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
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Morph, Z.Sam3.MorphUI,
  Z.Sam3.FMX;

type
  TSam3_Prompt_Mode = (pmPoint, pmBox);

  T_311_Sam3_Point_Prompt_Form = class(TForm)
    PanelTop: TPanel;
    BtnMode: TButton;
    BtnSegment: TButton;
    BtnClear: TButton;
    LblHint: TLabel;
    LblStatus: TLabel;
    LblMorph: TLabel;
    ChkMorphOpen: TCheckBox;
    ChkMorphClose: TCheckBox;
    ChkMorphErode: TCheckBox;
    ChkMorphDilate: TCheckBox;
    LblMorphInfo: TLabel;
    PanelLog: TPanel;
    MemoLog: TMemo;
    PanelSource: TPanel;
    BoxOriginal: TPaintBox;
    PanelResult: TPanel;
    BoxResult: TPaintBox;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure BtnModeClick(Sender: TObject);
    procedure BtnSegmentClick(Sender: TObject);
    procedure BtnClearClick(Sender: TObject);
    procedure BoxOriginalMouseDown(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Single);
    procedure BoxOriginalMouseMove(Sender: TObject; Shift: TShiftState;
      X, Y: Single);
    procedure BoxOriginalMouseUp(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Single);
    procedure BoxOriginalPaint(Sender: TObject);
    procedure BoxResultPaint(Sender: TObject);
    procedure ChkMorphChange(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAuto_Mode: string;
    FAuto_Morph: string;
    FMorph_Switch: TSam3_Morph_Switch;
    FRequest_Morph: TSam3_Morph_Options;
    FBox_Override: Boolean;
    FBox_Override_Coords: array [0 .. 3] of Integer;
    FMode: TSam3_Prompt_Mode;
    FDraw_Left: TDrawEngineInterface_FMX;
    FDraw_Right: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FSource_View: TMRaster; { source + prompt marker }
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
    FLog_Lock: TCriticalSection;
    FLog_Buffer: TStringList;
    FLog_File: TStringList;
    FLog_Path: string;
    FShot_Path: string;
    FOut_Path: string;
    FImage_Path: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Update_Mode_Text;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Rebuild_Source_View;
    procedure Pane_To_Image(X, Y: Single; out IX, IY: Integer);
    procedure Start_Segment;
    procedure Segment_Worker;
    procedure Apply_Result;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
    procedure Save_Exit_Files;
  public
  end;

var
  _311_Sam3_Point_Prompt_Form: T_311_Sam3_Point_Prompt_Form;

implementation

{$R *.fmx}

const
  C_Data_File = '_311_Sam3_Point_Prompt_data.jpg';
  C_Out_File = '_311_Sam3_Point_Prompt_out.png';
  C_Log_File = '_311_Sam3_Point_Prompt_run.log';
  C_Shot_File = '_311_Sam3_Point_Prompt_screen.png';
  C_Infer_Timeout = 300000;

function Demo_Dir: string;
begin
  Result := IncludeTrailingPathDelimiter(Sam3_Exe_Dir);
end;

{ Parses "x1,y1,x2,y2" from the command line. Any malformed input simply leaves
  the override off, the demo then falls back to its default box. }
function Try_Str_To_Box(const S: string; var C: array of Integer): Boolean;
var
  parts: TArray<string>;
  i, v: Integer;
begin
  Result := False;
  if Length(C) <> 4 then
    Exit;
  parts := S.Split([',']);
  if Length(parts) <> 4 then
    Exit;
  for i := 0 to 3 do
    begin
      if not TryStrToInt(Trim(parts[i]), v) then
        Exit;
      C[i] := v;
    end;
  Result := (C[0] < C[2]) and (C[1] < C[3]);
end;

{ --------------------------------------------------------------------------
  logging
  -------------------------------------------------------------------------- }
procedure T_311_Sam3_Point_Prompt_Form.Log(const S: string);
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
      { read only folder: keep going, the memo still shows everything }
    end;
  finally
    FLog_Lock.Leave;
  end;
end;

procedure T_311_Sam3_Point_Prompt_Form.Flush_Log_To_Memo;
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

procedure T_311_Sam3_Point_Prompt_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T_311_Sam3_Point_Prompt_Form.FormCreate(Sender: TObject);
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
  FOut_Path := Demo_Dir + C_Out_File;
  FImage_Path := Demo_Dir + C_Data_File;

  FAuto := False;
  FAuto_Mode := 'point';
  FAuto_Morph := '';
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
      else if (Length(arg) > 6) and SameText(Copy(arg, 1, 6), '--box=') then
        begin
          { Scripted box prompt, mostly for regression runs:
              _311_Sam3_Point_Prompt.exe --box=320,90,660,540 }
          FAuto := True;
          FAuto_Mode := 'box';
          FMode := pmBox;
          FBox_Override := Try_Str_To_Box(Copy(arg, 7, MaxInt), FBox_Override_Coords);
        end;
    end;
  if SameText(FAuto_Mode, 'box') then
    FMode := pmBox
  else
    FMode := pmPoint;

  FDraw_Left := TDrawEngineInterface_FMX.Create;
  FDraw_Right := TDrawEngineInterface_FMX.Create;

  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_311_prompt_client');

  { Mask clean-up switches: bound once, then read through FRequest_Morph at the
    moment a request starts so a click cannot change a running inference. }
  FMorph_Switch := TSam3_Morph_Switch.Create(ChkMorphOpen, ChkMorphClose,
    ChkMorphErode, ChkMorphDilate, LblMorphInfo);
  FMorph_Switch.Reset(FAuto_Morph);
  FRequest_Morph := FMorph_Switch.Options;

  Log('=== 演示 _311  SAM3 点/框提示 ===');

  Log('演示作用：不给文字、只给位置也能分割——点提示与框提示的坐标换算和手感，可脚本化成 --box=x1,y1,x2,y2。');

  Log('操作：在图上点一下出点提示掩膜；填写框坐标后点「框提示」看框内目标。');
  Log('程序目录   : ' + Sam3_Exe_Dir);
  Log('自动模式 : ' + BoolToStr(FAuto, True) + ' (' + FAuto_Mode + ')');

  Update_Mode_Text;
  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_311_Sam3_Point_Prompt_Form.FormClose(Sender: TObject;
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

  { The switch only holds pointers to controls, so it must go before the form
    releases them. }
  if FMorph_Switch <> nil then
    FreeAndNil(FMorph_Switch);

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  { The point-prompt demo keeps one LF tunnel for its whole life; shut the
    framework down in the documented order so no DLL thread survives Close. }
  Sam3_Shutdown;

  EnginePool.Clear;
  if FSource_View <> nil then
    FreeAndNil(FSource_View);
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  DisposeObject([FDraw_Left, FDraw_Right, FBackdrop, FSource, FPreview]);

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

procedure T_311_Sam3_Point_Prompt_Form.Load_Source_Image;
var
  err: string;
begin
  if FSource <> nil then
    FreeAndNil(FSource);
  if FSource_View <> nil then
    FreeAndNil(FSource_View);
  FSource := Sam3_Raster_From_File(FImage_Path, err);
  if FSource = nil then
    begin
      Log('素材图读取失败: ' + err);
      Set_Status('缺少素材图: ' + ExtractFileName(FImage_Path));
      Exit;
    end;
  Log(Format('素材图: %s (%dx%d)', [ExtractFileName(FImage_Path),
    FSource.Width, FSource.Height]));

  { Default prompts cover the object that sits in the middle of this photo, so
    a fresh start always has something sensible to segment. }
  FHas_Point := True;
  FPoint_X := FSource.Width div 2;
  FPoint_Y := FSource.Height div 2;
  FHas_Box := True;
  FBox_X1 := (FSource.Width * 30) div 100;
  FBox_Y1 := (FSource.Height * 20) div 100;
  FBox_X2 := (FSource.Width * 78) div 100;
  FBox_Y2 := (FSource.Height * 95) div 100;

  { A scripted box wins over the built-in default. }
  if FBox_Override then
    begin
      FBox_X1 := FBox_Override_Coords[0];
      FBox_Y1 := FBox_Override_Coords[1];
      FBox_X2 := FBox_Override_Coords[2];
      FBox_Y2 := FBox_Override_Coords[3];
      Log(Format('框覆盖: %d,%d,%d,%d',
        [FBox_X1, FBox_Y1, FBox_X2, FBox_Y2]));
    end;

  Rebuild_Source_View;
  Set_Status('图片已载入 - 选好提示后点“开始分段”');
end;

procedure T_311_Sam3_Point_Prompt_Form.Update_Mode_Text;
begin
  if FMode = pmPoint then
    begin
      BtnMode.Text := '模式: 点选';
      LblHint.Text := '在照片上点击放置提示点';
    end
  else
    begin
      BtnMode.Text := '模式: 框选';
      LblHint.Text := '按住拖动松开即可画框';
    end;
end;

procedure T_311_Sam3_Point_Prompt_Form.BtnModeClick(Sender: TObject);
begin
  if FMode = pmPoint then
    FMode := pmBox
  else
    FMode := pmPoint;
  Update_Mode_Text;
  Rebuild_Source_View;
  Log('模式切换为 ' + IfThen(FMode = pmPoint, 'point', 'box'));
end;

procedure T_311_Sam3_Point_Prompt_Form.BtnClearClick(Sender: TObject);
begin
  FHas_Point := False;
  FHas_Box := False;
  if FPreview <> nil then
    FreeAndNil(FPreview);
  Rebuild_Source_View;
  BoxResult.Repaint;
  Set_Status('提示已清空');
  Log('提示已清空');
end;

{ --------------------------------------------------------------------------
  prompt picking
  -------------------------------------------------------------------------- }
procedure T_311_Sam3_Point_Prompt_Form.Pane_To_Image(X, Y: Single;
  out IX, IY: Integer);
var
  pw, ph, scale, dw, dh, ox, oy: Single;
begin
  IX := 0;
  IY := 0;
  if FSource = nil then
    Exit;
  pw := BoxOriginal.Width;
  ph := BoxOriginal.Height;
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

procedure T_311_Sam3_Point_Prompt_Form.BoxOriginalMouseDown(Sender: TObject;
  Button: TMouseButton; Shift: TShiftState; X, Y: Single);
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
      Set_Status(Format('正提示点 %d,%d', [ix, iy]));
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

procedure T_311_Sam3_Point_Prompt_Form.BoxOriginalMouseMove(Sender: TObject;
  Shift: TShiftState; X, Y: Single);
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

procedure T_311_Sam3_Point_Prompt_Form.BoxOriginalMouseUp(Sender: TObject;
  Button: TMouseButton; Shift: TShiftState; X, Y: Single);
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
      t := FBox_X1; FBox_X1 := FBox_X2; FBox_X2 := t;
    end;
  if FBox_Y1 > FBox_Y2 then
    begin
      t := FBox_Y1; FBox_Y1 := FBox_Y2; FBox_Y2 := t;
    end;
  Rebuild_Source_View;
  Set_Status(Format('提示框 %d,%d - %d,%d', [FBox_X1, FBox_Y1, FBox_X2, FBox_Y2]));
end;

procedure T_311_Sam3_Point_Prompt_Form.Rebuild_Source_View;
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
        Sam3_Draw_Box(FSource_View, FPoint_X - 9, FPoint_Y - 9,
          FPoint_X + 9, FPoint_Y + 9, Sam3_RGBA(255, 235, 59, 255), 2);
    end
  else
    begin
      if FHas_Box then
        Sam3_Draw_Box(FSource_View, FBox_X1, FBox_Y1, FBox_X2, FBox_Y2,
          Sam3_RGBA(255, 235, 59, 255), 2);
    end;
  BoxOriginal.Repaint;
end;

{ --------------------------------------------------------------------------
  boot + inference
  -------------------------------------------------------------------------- }
procedure T_311_Sam3_Point_Prompt_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_311_Sam3_Point_Prompt_Form.Boot_Worker;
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

procedure T_311_Sam3_Point_Prompt_Form.BtnSegmentClick(Sender: TObject);
begin
  Start_Segment;
end;

procedure T_311_Sam3_Point_Prompt_Form.Start_Segment;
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

  if FMode = pmPoint then
    begin
      if not FHas_Point then
        begin
          Set_Status('请先在照片上点一个提示点');
          Exit;
        end;
      FCoords := Format('%d,%d', [FPoint_X, FPoint_Y]);
    end
  else
    begin
      if not FHas_Box then
        begin
          Set_Status('请先在照片上拖出一个框');
          Exit;
        end;
      FCoords := Format('%d,%d,%d,%d', [FBox_X1, FBox_Y1, FBox_X2, FBox_Y2]);
    end;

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
  FRequest_Morph := FMorph_Switch.Options;
  FWorker_Job.Ok := False;
  FWorker_Job.Error_ := '';
  FWorker_Job.Detections := nil;
  FWorker_Job.Artifacts := nil;
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);

  Set_Status(Format('正在分段 %s ...',
    [IfThen(FMode = pmPoint, 'point', 'box') + ' ' + FCoords]));
  Log(Format('分段: 模式=%s 坐标=%s',
    [IfThen(FMode = pmPoint, 'point', 'box'), FCoords]));
  TCompute.RunM_NP(Segment_Worker);
end;

procedure T_311_Sam3_Point_Prompt_Form.Segment_Worker;
var
  job: TSam3_Job;
  sw: TStopwatch;
  ok: Boolean;
  i: Integer;
  composed: TMRaster;
  morph_opt: TSam3_Compose_Options;
begin
  composed := nil;
  morph_opt := C_Sam3_Default_Compose;
  morph_opt.Morph := FRequest_Morph;
  sw := TStopwatch.StartNew;
  if FMode = pmPoint then
    ok := FClient.Segment_Point(FCoords, FRequest_Image,
      C_Infer_Timeout, 3000, job)
  else
    ok := FClient.Segment_Box(FCoords, FRequest_Image,
      C_Infer_Timeout, 3000, job);
  sw.Stop;
  FWorker_Elapsed_Ms := sw.ElapsedMilliseconds;

  if not ok then
    begin
      Log('分段传输错误: ' + FClient.Last_Error);
      job.Ok := False;
      job.Error_ := FClient.Last_Error;
    end
  else if not job.Ok then
    Log('分段服务错误: ' + job.Error_)
  else
    begin
      Log(Format('分段完成: %d 个实例，%d ms',
        [Length(job.Detections), FWorker_Elapsed_Ms]));
      for i := 0 to Length(job.Detections) - 1 do
        Log(Format('  实例[%d] 置信度=%.4f 面积=%d', [i, job.Detections[i].Score,
          job.Detections[i].Mask_Area]));
      if FSource <> nil then
        composed := Sam3_Compose_Preview(FSource, job, morph_opt);
    end;

  FWorker_Job := job;
  FWorker_Preview := composed;
  FWorker_Done := True;
end;

procedure T_311_Sam3_Point_Prompt_Form.Apply_Result;
var
  i: Integer;
begin
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FWorker_Preview <> nil then
    begin
      FPreview := FWorker_Preview;
      FWorker_Preview := nil;
    end;
  FBusy := False;
  FApplied := True;

  if FPreview = nil then
    begin
      Set_Status('没有生成预览');
      Exit;
    end;
  try
    FPreview.SaveToPNGFile(FOut_Path);
    Log('预览已保存: ' + ExtractFileName(FOut_Path));
  except
    on e: Exception do
      Log('预览保存失败: ' + e.Message);
  end;

  i := Length(FWorker_Job.Detections);
  Set_Status(Format('%d 个实例，%d ms', [i, FWorker_Elapsed_Ms]));
  BoxResult.Repaint;
end;

{ --------------------------------------------------------------------------
  painting
  -------------------------------------------------------------------------- }
procedure T_311_Sam3_Point_Prompt_Form.Draw_One(Box: TPaintBox;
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

procedure T_311_Sam3_Point_Prompt_Form.BoxOriginalPaint(Sender: TObject);
begin
  Draw_One(BoxOriginal, FDraw_Left, FSource_View);
end;

procedure T_311_Sam3_Point_Prompt_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw_Right, FPreview);
end;

{ --------------------------------------------------------------------------
  timer + auto driver
  -------------------------------------------------------------------------- }
{ Mask clean-up switch handler. The masks come back as artifacts, but this demo
  also paints the prompt markers over the preview, so instead of recomposing in
  place the new setting is logged and applied to the next Segment. }
procedure T_311_Sam3_Point_Prompt_Form.ChkMorphChange(Sender: TObject);
begin
  if (FMorph_Switch = nil) or (not FMorph_Switch.Sync) then
    Exit;
  Log('掩膜开关: ' + Sam3_Morph_Summary(FMorph_Switch.Options) +
    ' (applies to the next segment)');
end;

procedure T_311_Sam3_Point_Prompt_Form.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 点“开始分段”');
      if FAuto then
        begin
          FAuto_Queued := True;
          Log('自动: 正在排队 ' + FAuto_Mode + ' prompt');
          Start_Segment;
        end;
    end;

  if FWorker_Done and (not FApplied) then
    Apply_Result;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1200;
      Log('自动: 结果已应用，即将关闭');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T_311_Sam3_Point_Prompt_Form.Save_Exit_Files;
begin
  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _311 结束 ===');
end;

end.
