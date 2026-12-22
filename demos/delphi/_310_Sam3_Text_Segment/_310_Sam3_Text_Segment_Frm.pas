unit _310_Sam3_Text_Segment_Frm;

{ ******************************************************************************
  Demo _310 - SAM3 text prompt segmentation.

  What it shows
    1. sam3_service.exe is started (or re-used) from the folder that holds the
       demo exe, then driven over LingoFuse IPC by the pure Pascal client.
    2. The source photo is decoded by Z.MemoryRaster, the returned masks are
       blended by Z.Sam3.Raster and both pictures are presented by the Z draw
       engine (TDrawEngineInterface_FMX) - no FMX bitmap juggling at all.
    3. Everything the demo reads or writes lives next to the exe and carries the
       exe prefix, so the folder can be copied anywhere and just runs.

  Command line
    _310_Sam3_Text_Segment.exe            interactive
    _310_Sam3_Text_Segment.exe --auto     boot, segment once, save, exit
    _310_Sam3_Text_Segment.exe --auto=car use another prompt in auto mode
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
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Morph, Z.Sam3.FMX;

type
  T_310_Sam3_Text_Segment_Form = class(TForm)
    PanelTop: TPanel;
    LblPrompt: TLabel;
    EdPrompt: TEdit;
    BtnSegment: TButton;
    BtnReload: TButton;
    LblStatus: TLabel;
    LblMorph: TLabel;
    ChkMorphOpen: TCheckBox;
    ChkMorphClose: TCheckBox;
    ChkMorphErode: TCheckBox;
    ChkMorphDilate: TCheckBox;
    LblMorphInfo: TLabel;
    MemoLog: TMemo;
    BoxOriginal: TPaintBox;
    BoxResult: TPaintBox;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure BtnSegmentClick(Sender: TObject);
    procedure BtnReloadClick(Sender: TObject);
    procedure BoxOriginalPaint(Sender: TObject);
    procedure BoxResultPaint(Sender: TObject);
    procedure ChkMorphChange(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAutoPrompt: string;
    FAutoMorph: string;
    FAutoNoBoot: Boolean;
    FDraw_Left: TDrawEngineInterface_FMX;
    FDraw_Right: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FMorph: TSam3_Morph_Options;
    FRequest_Morph: TSam3_Morph_Options;
    FIn_Morph_Sync: Boolean;
    FClient: TSam3_Client;
    FBoot_Started: Boolean;
    FBooted: Boolean;
    FBoot_Error: string;
    FBusy: Boolean;
    FAuto_Queued: Boolean;
    FRequest_Prompt: string;
    FRequest_Image: TBytes;
    FWorker_Job: TSam3_Job;
    FWorker_Preview: TMRaster;
    FWorker_Elapsed_Ms: Int64;
    FWorker_Done: Boolean;
    FApplied: Boolean;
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
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Segment;
    procedure Segment_Worker;
    procedure Apply_Result;
    procedure Read_Morph_From_UI;
    procedure Update_Morph_Info;
    procedure Apply_Morph_Spec(const Spec: string);
    procedure Recompose_Now;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster; const Caption: string);
    procedure Save_Exit_Files;
    procedure Set_Status(const S: string);
  public
  end;

var
  _310_Sam3_Text_Segment_Form: T_310_Sam3_Text_Segment_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_310_Sam3_Text_Segment';
  C_Data_File     = '_310_Sam3_Text_Segment_data.jpg';
  C_Out_File      = '_310_Sam3_Text_Segment_out.png';
  C_Log_File      = '_310_Sam3_Text_Segment_run.log';
  C_Shot_File     = '_310_Sam3_Text_Segment_screen.png';
  C_Infer_Timeout = 300000; { 5 minutes: CPU inference on a 904x600 photo }

function Demo_Dir: string;
begin
  Result := IncludeTrailingPathDelimiter(Sam3_Exe_Dir);
end;


{ --------------------------------------------------------------------------
  logging: worker threads must never touch the memo directly, so every line
  goes through a lock into a buffer that the UI timer drains. The same lines
  are appended to the run log file immediately.
  -------------------------------------------------------------------------- }
procedure T_310_Sam3_Text_Segment_Form.Log(const S: string);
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
      { A read only folder must not kill the demo; the memo still shows the log. }
    end;
  finally
    FLog_Lock.Leave;
  end;
end;

procedure T_310_Sam3_Text_Segment_Form.Flush_Log_To_Memo;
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
  { Keep the newest line visible without stealing the caret. }
  MemoLog.GoToTextEnd;
end;

procedure T_310_Sam3_Text_Segment_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T_310_Sam3_Text_Segment_Form.FormCreate(Sender: TObject);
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

  { --auto / --auto=<prompt> keeps the demo testable without a human. }
  FAuto := False;
  FAutoPrompt := 'person';
  FAutoMorph := '';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if (Length(arg) > 7) and SameText(Copy(arg, 1, 7), '--auto=') then
        begin
          FAuto := True;
          FAutoPrompt := Copy(arg, Length('--auto=') + 1, MaxInt);
        end
      else if (Length(arg) > 8) and SameText(Copy(arg, 1, 8), '--morph=') then
        FAutoMorph := Copy(arg, Length('--morph=') + 1, MaxInt)
      else if SameText(arg, '--noboot') then
        FAutoNoBoot := True;
    end;
  if FAuto then
    EdPrompt.Text := FAutoPrompt;

  FDraw_Left := TDrawEngineInterface_FMX.Create;
  FDraw_Right := TDrawEngineInterface_FMX.Create;

  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_310_text_client');

  { Morphology switches start off: mask clean-up is opt in, so a screenshot of
    the untouched run still matches what the service produced. }
  FIn_Morph_Sync := True;
  ChkMorphOpen.IsChecked := False;
  ChkMorphClose.IsChecked := False;
  ChkMorphErode.IsChecked := False;
  ChkMorphDilate.IsChecked := False;
  FIn_Morph_Sync := False;
  Apply_Morph_Spec(FAutoMorph);
  Read_Morph_From_UI;

  Log('=== 演示 _310  SAM3 文本提示分割 ===');

  Log('演示作用：用一句话提示词拿到掩膜，把「发图 → 推理 → 收掩膜 → 叠加显示」整条链路跑一遍，用来确认服务和库真的接通了。');

  Log('操作：输入英文词（如 person）→ 点「开始分段」；左下可切掩膜修正档位，看同一掩膜的清洗效果。');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('服务程序    : ' + Sam3_Service_Exe_Path);
  Log('自动模式    : ' + BoolToStr(FAuto, True));

  Load_Source_Image;
  if FAutoNoBoot then
    begin
      { Test path: do not boot here at all. The library is expected to bring
        the service up on its own inside the first call. }
      Log('已跳过启动探测线程（--noboot）：等待库自动探测');
      FBooted := True;
    end
  else
    Start_Boot_Worker;
end;

procedure T_310_Sam3_Text_Segment_Form.FormClose(Sender: TObject;
  var Action: TCloseAction);
var
  guard: UInt64;
begin
  { Give a running inference a short grace period: freeing the client under a
    live LF_Call would crash the process on exit. }
  guard := GetTickCount64 + 5000;
  while FBusy and (GetTickCount64 < guard) do
    begin
      Application.ProcessMessages;
      Sleep(20);
    end;

  Log('关闭演示，忙=' + BoolToStr(FBusy, True));
  Save_Exit_Files;

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  { Ordered LingoFuse teardown; without it the DLL threads keep the process
    image alive after Close and the demo shows up as a zombie. }
  Sam3_Shutdown;

  EnginePool.Clear;
  DisposeObject([FDraw_Left, FDraw_Right, FBackdrop, FSource, FPreview]);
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

{ --------------------------------------------------------------------------
  input photo: always "<exe folder>\<exe prefix>_data.jpg"
  -------------------------------------------------------------------------- }
procedure T_310_Sam3_Text_Segment_Form.Load_Source_Image;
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
  Set_Status(Format('图片已载入 %dx%d - 点“开始分段”', [FSource.Width, FSource.Height]));
  BoxOriginal.Repaint;
end;

{ --------------------------------------------------------------------------
  boot: connect to a live service or spawn one from the exe folder. Runs on a
  Z.Core compute thread so the window stays responsive while the model loads.
  -------------------------------------------------------------------------- }
procedure T_310_Sam3_Text_Segment_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_310_Sam3_Text_Segment_Form.Boot_Worker;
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

{ --------------------------------------------------------------------------
  inference
  -------------------------------------------------------------------------- }
procedure T_310_Sam3_Text_Segment_Form.BtnSegmentClick(Sender: TObject);
begin
  Start_Segment;
end;

procedure T_310_Sam3_Text_Segment_Form.BtnReloadClick(Sender: TObject);
begin
  Load_Source_Image;
  if FPreview <> nil then
    FreeAndNil(FPreview);
  BoxResult.Repaint;
end;

procedure T_310_Sam3_Text_Segment_Form.Start_Segment;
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
    begin
      Load_Source_Image;
      if FSource = nil then
        Exit;
    end;

  FRequest_Prompt := Trim(EdPrompt.Text);
  if FRequest_Prompt = '' then
    begin
      Set_Status('提示词不能为空');
      Exit;
    end;
  FRequest_Morph := FMorph;

  { Read the file fresh on every request: the demo must work even if the jpg
    was replaced while the window was open. }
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
  FWorker_Job.Ok := False;
  FWorker_Job.Error_ := '';
  FWorker_Job.Detections := nil;
  FWorker_Job.Artifacts := nil;
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);

  Set_Status(Format('正在分段 "%s" ...', [FRequest_Prompt]));
  Log(Format('分段: 提示词="%s" 图像=%d 字节', [FRequest_Prompt, Length(FRequest_Image)]));
  TCompute.RunM_NP(Segment_Worker);
end;

procedure T_310_Sam3_Text_Segment_Form.Segment_Worker;
var
  job: TSam3_Job;
  sw: TStopwatch;
  ok: Boolean;
  i: Integer;
  composed: TMRaster;
  morph_opt: TSam3_Compose_Options;
begin
  composed := nil;
  { Snapshot the switch state so a click while inference runs cannot change the
    meaning of the request half way through. }
  morph_opt := C_Sam3_Default_Compose;
  morph_opt.Morph := FRequest_Morph;
  sw := TStopwatch.StartNew;
  ok := FClient.Segment_Text(FRequest_Prompt, FRequest_Image, C_Infer_Timeout, 3000, job);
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
        Log(Format('  实例[%d] 置信度=%.4f 面积=%d 框=%d,%d,%d,%d',
          [i, job.Detections[i].Score, job.Detections[i].Mask_Area,
           job.Detections[i].Mask_BBox[0], job.Detections[i].Mask_BBox[1],
           job.Detections[i].Mask_BBox[2], job.Detections[i].Mask_BBox[3]]));
      Log(Format('  产物: %d 个（叠加图 + 掩膜）', [Length(job.Artifacts)]));

      composed := nil;
      if FSource <> nil then
        composed := Sam3_Compose_Preview(FSource, job, morph_opt);
    end;

  FWorker_Job := job;
  FWorker_Preview := composed;
  FWorker_Done := True;
end;

procedure T_310_Sam3_Text_Segment_Form.Apply_Result;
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
  Set_Status(Format('%d 个实例，%d ms', [Length(FWorker_Job.Detections),
    FWorker_Elapsed_Ms]));
  BoxResult.Repaint;
end;

{ --------------------------------------------------------------------------
  mask clean-up switches

  The four check boxes are stages of the CV chain in Z.Sam3.Morph (denoise ->
  morph -> prune -> smooth), not single operators. Read_Morph_From_UI builds the
  record, Update_Morph_Info shows what is actually applied so the UI cannot claim
  a clean-up that is not running. Toggling does not need another inference: the
  masks arrive as artifacts, so the preview is simply recomposed from the job we
  already hold.
  -------------------------------------------------------------------------- }
procedure T_310_Sam3_Text_Segment_Form.Read_Morph_From_UI;
begin
  FMorph := C_Sam3_Morph_Off;
  FMorph.Threshold := 128;

  if ChkMorphOpen.IsChecked then          { box 1: denoise }
    FMorph.Median_Passes := 1;
  if ChkMorphClose.IsChecked then         { box 2: open + close }
    begin
      FMorph.Open_Iter := 1;
      FMorph.Close_Iter := 1;
    end;
  if ChkMorphErode.IsChecked then         { box 3: fill holes + prune islands }
    begin
      FMorph.Fill_Holes := True;
      FMorph.Max_Hole_Area := 0;
      FMorph.Min_Island_Area := 96;
    end;
  { box 4 drives both halves of "smooth": the gaussian rounds the raster edge,
    the spline flag is for the geometry demos that build a contour }
  if ChkMorphDilate.IsChecked then
    begin
      FMorph.Gaussian_Sigma := 1.2;
      FMorph.Smooth_Contour := True;
    end;

  FMorph.Enabled := ChkMorphOpen.IsChecked or ChkMorphClose.IsChecked or
    ChkMorphErode.IsChecked or ChkMorphDilate.IsChecked;
  Update_Morph_Info;
end;

procedure T_310_Sam3_Text_Segment_Form.Update_Morph_Info;
begin
  LblMorphInfo.Text := '已应用: ' + Sam3_Morph_Summary(FMorph);
end;

procedure T_310_Sam3_Text_Segment_Form.Apply_Morph_Spec(const Spec: string);
var
  s, item: string;
  p: Integer;
begin
  if Trim(Spec) = '' then
    Exit;
  { "--morph=denoise,morph,prune,smooth" so the auto driver can exercise the very
    same switches a human would click. The old operator names (open/close/erode/
    dilate) still parse and land on the stage that now owns them, so previously
    recorded command lines keep working. }
  s := LowerCase(Trim(Spec));
  repeat
    p := Pos(',', s);
    if p > 0 then
      begin
        item := Trim(Copy(s, 1, p - 1));
        Delete(s, 1, p);
      end
    else
      begin
        item := Trim(s);
        s := '';
      end;
    if (item = 'denoise') or (item = 'median') then
      ChkMorphOpen.IsChecked := True
    else if (item = 'morph') or (item = 'open') or (item = 'close') or
      (item = 'openclose') then
      ChkMorphClose.IsChecked := True
    else if (item = 'prune') or (item = 'fill') or (item = 'erode') or
      (item = 'dilate') then
      ChkMorphErode.IsChecked := True
    else if (item = 'smooth') or (item = 'blur') then
      ChkMorphDilate.IsChecked := True
    else if (item = 'all') or (item = 'on') then
      begin
        ChkMorphOpen.IsChecked := True;
        ChkMorphClose.IsChecked := True;
        ChkMorphErode.IsChecked := True;
        ChkMorphDilate.IsChecked := True;
      end;
  until s = '';
end;

procedure T_310_Sam3_Text_Segment_Form.ChkMorphChange(Sender: TObject);
begin
  if FIn_Morph_Sync then
    Exit;
  Read_Morph_From_UI;
  Log('掩膜开关: ' + Sam3_Morph_Summary(FMorph));
  if FApplied and FWorker_Job.Ok and (FSource <> nil) then
    Recompose_Now;
end;

procedure T_310_Sam3_Text_Segment_Form.Recompose_Now;
var
  opt: TSam3_Compose_Options;
  r: TMRaster;
begin
  opt := C_Sam3_Default_Compose;
  opt.Morph := FMorph;
  r := Sam3_Compose_Preview(FSource, FWorker_Job, opt);
  if r = nil then
    begin
      Log('重组失败');
      Exit;
    end;
  if FPreview <> nil then
    FreeAndNil(FPreview);
  FPreview := r;
  try
    FPreview.SaveToPNGFile(FOut_Path);
  except
    on e: Exception do
      Log('预览保存失败: ' + e.Message);
  end;
  Log('已按掩膜设置重组: ' + Sam3_Morph_Summary(FMorph));
  BoxResult.Repaint;
end;

{ --------------------------------------------------------------------------
  painting: shared helper, the two boxes only differ by which raster they show
  -------------------------------------------------------------------------- }
procedure T_310_Sam3_Text_Segment_Form.Draw_One(Box: TPaintBox;
  Intf: TDrawEngineInterface_FMX; Raster: TMRaster; const Caption: string);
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

procedure T_310_Sam3_Text_Segment_Form.BoxOriginalPaint(Sender: TObject);
begin
  Draw_One(BoxOriginal, FDraw_Left, FSource, 'source');
end;

procedure T_310_Sam3_Text_Segment_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw_Right, FPreview, 'result');
end;

{ --------------------------------------------------------------------------
  timers + auto test driver
  -------------------------------------------------------------------------- }
procedure T_310_Sam3_Text_Segment_Form.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 提示词: ' + Trim(EdPrompt.Text));
      if FAuto then
        begin
          FAuto_Queued := True;
          Start_Segment;
        end;
    end;

  if FWorker_Done and (not FApplied) then
    Apply_Result;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1200;
      Log('自动模式: 结果已应用，即将关闭');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T_310_Sam3_Text_Segment_Form.Save_Exit_Files;
begin
  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _310 结束 ===');
end;

end.
