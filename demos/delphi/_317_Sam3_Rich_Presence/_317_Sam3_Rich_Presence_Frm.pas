unit _317_Sam3_Rich_Presence_Frm;

{ ******************************************************************************
  Demo _317 - SAM3 rich prompt: presence / semantic map / multi instance.

  This is the first demo built on the "sam3_rich" line protocol. It exposes
  three capabilities the text-only API could never show:

    * presence   - the model answers "is this concept in the picture at all",
                   independently of how many masks survive thresholding.
    * semantic   - a 288x288 probability map of the whole image, i.e. a soft
                   "where does this concept live" answer instead of hard masks.
    * max_keep   - explicit top-k over the detections, so a crowd of people can
                   be limited to N instances without touching the threshold.

  All labels are Chinese because this demo is a user facing showcase; source
  comments stay English as required by the project rules.

  Command line:
    _317_Sam3_Rich_Presence.exe            interactive
    _317_Sam3_Rich_Presence.exe --auto     one fixed text run, then close
    _317_Sam3_Rich_Presence.exe --auto=dog another concept
    _317_Sam3_Rich_Presence.exe --auto=person --keep=3
  ****************************************************************************** }

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.SyncObjs, System.IOUtils, System.Diagnostics, System.Math, System.StrUtils,
  {$IFDEF MSWINDOWS}Windows,{$ENDIF}
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.StdCtrls,
  FMX.Memo, FMX.Memo.Types, FMX.Objects, FMX.Controls.Presentation, FMX.Edit,
  FMX.ScrollBox,

  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.DrawEngine, Z.MemoryRaster,
  Z.DrawEngine.SlowFMX,
  Z.Sam3.FMX, Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime;

type
  T_317_Sam3_Rich_Presence_Form = class(TForm)
    PanelTop: TPanel;
    LblHint: TLabel;
    EditPrompt: TEdit;
    LblThr: TLabel;
    EditThreshold: TEdit;
    LblTopK: TLabel;
    EditTopK: TEdit;
    ChkSemantic: TCheckBox;
    ChkMasks: TCheckBox;
    BtnRun: TButton;
    BtnClear: TButton;
    LblPresence: TLabel;
    LblStatus: TLabel;
    LblTip: TLabel;
    PanelLog: TPanel;
    MemoLog: TMemo;
    PanelSource: TPanel;
    BoxOriginal: TPaintBox;
    PanelResult: TPanel;
    PanelSemantic: TPanel;
    BoxSemantic: TPaintBox;
    BoxResult: TPaintBox;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure BtnRunClick(Sender: TObject);
    procedure BtnClearClick(Sender: TObject);
    procedure BoxOriginalPaint(Sender: TObject);
    procedure BoxResultPaint(Sender: TObject);
    procedure BoxSemanticPaint(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FLog_Lock: TCriticalSection;
    FLog_Buffer: TStringList;
    FLog_File: TStringList;
    FLog_Path: string;
    FOut_Path: string;
    FSem_Path: string;
    FImage_Path: string;

    FClient: TSam3_Client;
    FDraw_Left: TDrawEngineInterface_FMX;
    FDraw_Right: TDrawEngineInterface_FMX;
    FDraw_Sem: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FSemantic: TMRaster;

    FBusy: Boolean;
    FBooted: Boolean;
    FBoot_Started: Boolean;
    FBoot_Error: string;
    FAuto: Boolean;
    FAuto_Prompt: string;
    FAuto_Keep: Integer;
    FAuto_Queued: Boolean;
    FReady_Shown: Boolean;
    FExit_At: UInt64;
    FHold: Boolean;
    FFinished: Boolean;

    FRequest_Image: TBytes;
    FRequest_Prompt: TSam3_Rich_Prompt;
    FWorker_Job: TSam3_Job;
    FWorker_Preview: TMRaster;
    FWorker_Semantic: TMRaster;
    FWorker_Elapsed_Ms: Int64;
    FWorker_Done: Boolean;
    FApplied: Boolean;

    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Run_Worker;
    procedure Apply_Result;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
    function Presence_Text(P: Single): string;
  public
  end;

var
  _317_Sam3_Rich_Presence_Form: T_317_Sam3_Rich_Presence_Form;

implementation

{$R *.fmx}

const
  C_Data_File = '_317_Sam3_Rich_Presence_data.jpg';
  C_Out_File = '_317_Sam3_Rich_Presence_out.png';
  C_Sem_File = '_317_Sam3_Rich_Presence_semantic.png';
  C_Log_File = '_317_Sam3_Rich_Presence_run.log';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 15000;

function Demo_Dir: string;
begin
  Result := IncludeTrailingPathDelimiter(Sam3_Exe_Dir);
end;

{ --------------------------------------------------------------------------
  logging
  -------------------------------------------------------------------------- }
procedure T_317_Sam3_Rich_Presence_Form.Log(const S: string);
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
      FLog_File.SaveToFile(FLog_Path, TEncoding.UTF8);
    except
      { read only folder: the memo still shows everything }
    end;
  finally
    FLog_Lock.Leave;
  end;
end;

procedure T_317_Sam3_Rich_Presence_Form.Flush_Log_To_Memo;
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

procedure T_317_Sam3_Rich_Presence_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

{ Chinese one liner for the presence value; 0.5 is the point where the model
  itself starts to claim the concept exists, so it is also the wording switch. }
function T_317_Sam3_Rich_Presence_Form.Presence_Text(P: Single): string;
begin
  if P >= 0.5 then
    Result := Format('Presence = %.4f  ->  画面中存在该目标', [P])
  else
    Result := Format('Presence = %.4f  ->  画面中没有该目标', [P]);
end;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T_317_Sam3_Rich_Presence_Form.FormCreate(Sender: TObject);
var
  arg: string;
  i: Integer;
begin
  FLog_Lock := TCriticalSection.Create;
  FLog_Buffer := TStringList.Create;
  FLog_File := TStringList.Create;
  FLog_File.LineBreak := #13#10;

  FLog_Path := Demo_Dir + C_Log_File;
  FOut_Path := Demo_Dir + C_Out_File;
  FSem_Path := Demo_Dir + C_Sem_File;
  FImage_Path := Demo_Dir + C_Data_File;

  FAuto := False;
  FAuto_Prompt := '';
  FAuto_Keep := 0;
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if SameText(arg, '--hold') then
        FHold := True
      else if (Length(arg) > 7) and SameText(Copy(arg, 1, 7), '--auto=') then
        begin
          FAuto := True;
          FAuto_Prompt := Copy(arg, 8, MaxInt);
        end
      else if (Length(arg) > 7) and SameText(Copy(arg, 1, 7), '--keep=') then
        FAuto_Keep := StrToIntDef(Copy(arg, 8, MaxInt), 0);
    end;
  if FAuto_Prompt <> '' then
    EditPrompt.Text := FAuto_Prompt;
  if FAuto_Keep > 0 then
    EditTopK.Text := IntToStr(FAuto_Keep);

  FDraw_Left := TDrawEngineInterface_FMX.Create;
  FDraw_Right := TDrawEngineInterface_FMX.Create;
  FDraw_Sem := TDrawEngineInterface_FMX.Create;

  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_317_rich_client');

  Log('=== 演示 _317  SAM3 富提示（存在判定 / 语义图 / 多实例）===');

  Log('演示作用：富提示入门——presence 判断「图里到底有没有这个东西」，语义图看「大概在哪」，max_keep 控制实例数。');

  Log('操作：输入词 → 点「开始」；可改 max_keep 观察实例数变化。');
  Log('程序目录   : ' + Sam3_Exe_Dir);
  Log('自动模式   : ' + BoolToStr(FAuto, True));
  { Runtime caption check: proves the .fmx text reached the controls as UTF-16,
    so a mojibake in the form resource would show up right here in the log. }
  Log('界面: ' + Caption + ' | ' + BtnRun.Text + ' | ' + ChkSemantic.Text + ' | ' + LblTip.Text);

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_317_Sam3_Rich_Presence_Form.FormClose(Sender: TObject;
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

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  Sam3_Shutdown;

  EnginePool.Clear;
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  if FWorker_Semantic <> nil then
    FreeAndNil(FWorker_Semantic);
  DisposeObject([FDraw_Left, FDraw_Right, FDraw_Sem, FBackdrop, FSource,
    FPreview, FSemantic]);

  FLog_Lock.Enter;
  try
    try
      FLog_File.SaveToFile(FLog_Path, TEncoding.UTF8);
    except
    end;
  finally
    FLog_Lock.Leave;
  end;
  FreeAndNil(FLog_File);
  FreeAndNil(FLog_Buffer);
  FreeAndNil(FLog_Lock);
end;

procedure T_317_Sam3_Rich_Presence_Form.Load_Source_Image;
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
  BoxOriginal.Repaint;
  Set_Status('图片已载入 - 修改提示词后点“开始分段”');
end;

procedure T_317_Sam3_Rich_Presence_Form.BtnClearClick(Sender: TObject);
begin
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FSemantic <> nil then
    FreeAndNil(FSemantic);
  LblPresence.Text := 'Presence: 等待推理';
  BoxResult.Repaint;
  BoxSemantic.Repaint;
  Set_Status('已清空结果');
  Log('结果已清空');
end;

{ --------------------------------------------------------------------------
  boot + inference
  -------------------------------------------------------------------------- }
procedure T_317_Sam3_Rich_Presence_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_317_Sam3_Rich_Presence_Form.Boot_Worker;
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

procedure T_317_Sam3_Rich_Presence_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_317_Sam3_Rich_Presence_Form.Start_Run;
var
  p: TSam3_Rich_Prompt;
  fs: TFormatSettings;
begin
  if FBusy then
    Exit;
  if not FBooted then
    begin
      if FBoot_Error <> '' then
        Set_Status('服务不可用: ' + FBoot_Error)
      else
        Set_Status('服务还在启动，请稍候...');
      Exit;
    end;
  if FSource = nil then
    Exit;

  fs := TFormatSettings.Invariant;
  p := Sam3_Default_Rich_Prompt;
  p.Text := Trim(EditPrompt.Text);
  if p.Text = '' then
    begin
      Set_Status('提示词不能为空');
      Exit;
    end;
  p.Threshold := StrToFloatDef(Trim(EditThreshold.Text), -1, fs);
  p.Max_Keep := StrToIntDef(Trim(EditTopK.Text), 0);
  p.Want_Semantic := ChkSemantic.IsChecked;
  p.Want_Detection_Masks := ChkMasks.IsChecked;
  p.Want_Det_Png := ChkMasks.IsChecked;
  p.Want_Overlay := True;
  p.Session_Mode := C_Sam3_Session_None;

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

  FRequest_Prompt := p;
  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FWorker_Job.Ok := False;
  FWorker_Job.Error_ := '';
  FWorker_Job.Detections := nil;
  FWorker_Job.Artifacts := nil;
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  if FWorker_Semantic <> nil then
    FreeAndNil(FWorker_Semantic);

  Set_Status(Format('正在分段 提示词=%s ...', [p.Text]));
  Log(Format('富提示: 文本="%s" 阈值=%.3f 保留=%d 语义图=%s 掩膜=%s',
    [p.Text, p.Threshold, p.Max_Keep, BoolToStr(p.Want_Semantic, True),
     BoolToStr(p.Want_Detection_Masks, True)]));
  TCompute.RunM_NP(Run_Worker);
end;

procedure T_317_Sam3_Rich_Presence_Form.Run_Worker;
var
  job: TSam3_Job;
  sw: TStopwatch;
  ok: Boolean;
  i, ai: Integer;
  err: string;
  composed, sem: TMRaster;
begin
  composed := nil;
  sem := nil;
  sw := TStopwatch.StartNew;
  ok := FClient.Segment_Rich(FRequest_Prompt, FRequest_Image,
    C_Infer_Timeout, C_Artifact_Wait, job);
  sw.Stop;
  FWorker_Elapsed_Ms := sw.ElapsedMilliseconds;

  if not ok then
    begin
      Log('富提示传输错误: ' + FClient.Last_Error);
      job.Ok := False;
      job.Error_ := FClient.Last_Error;
    end
  else if not job.Ok then
    Log('富提示服务错误: ' + job.Error_)
  else
    begin
      Log(Format('富提示完成: presence=%.4f 实例=%d 用时 %d ms（推理=%d 编码=%d）',
        [job.Presence, Length(job.Detections), FWorker_Elapsed_Ms,
         job.Infer_MS, job.Encode_MS]));
      Log(Format('  阈值=%.3f 保留=%d', [job.Threshold, job.Max_Keep]));
      for i := 0 to Length(job.Detections) - 1 do
        Log(Format('  实例[%d] 置信度=%.4f 面积=%d', [i, job.Detections[i].Score,
          job.Detections[i].Mask_Area]));

      { The service already painted an overlay for us; use it when present so
        the demo shows exactly what the protocol claims, and only fall back to
        the local composer if the artifact is missing. }
      ai := job.Find_Artifact('overlay.png');
      if ai >= 0 then
        composed := Sam3_Raster_From_Bytes(job.Artifacts[ai].Data, err);
      if composed = nil then
        composed := Sam3_Compose_Preview(FSource, job, C_Sam3_Default_Compose);

      ai := job.Find_Semantic;
      if ai >= 0 then
        begin
          sem := Sam3_Raster_From_Bytes(job.Artifacts[ai].Data, err);
          Log(Format('  语义图产物: %dx%d（%d 字节）', [job.Semantic_W,
            job.Semantic_H, Length(job.Artifacts[ai].Data)]));
        end;
    end;

  FWorker_Job := job;
  FWorker_Preview := composed;
  FWorker_Semantic := sem;
  FWorker_Done := True;
end;

procedure T_317_Sam3_Rich_Presence_Form.Apply_Result;
var
  i: Integer;
begin
  FBusy := False;
  FApplied := True;

  if FWorker_Preview <> nil then
    begin
      if FPreview <> nil then
        FreeAndNil(FPreview);
      FPreview := FWorker_Preview;
      FWorker_Preview := nil;
    end;
  if FWorker_Semantic <> nil then
    begin
      if FSemantic <> nil then
        FreeAndNil(FSemantic);
      FSemantic := FWorker_Semantic;
      FWorker_Semantic := nil;
    end;

  if not FWorker_Job.Ok then
    begin
      LblPresence.Text := 'Presence: 推理失败';
      Set_Status('分段失败: ' + FWorker_Job.Error_);
      Exit;
    end;

  LblPresence.Text := Presence_Text(FWorker_Job.Presence);
  i := Length(FWorker_Job.Detections);
  Set_Status(Format('%d 个实例，%d ms', [i, FWorker_Elapsed_Ms]));

  try
    if FPreview <> nil then
      FPreview.SaveToPNGFile(FOut_Path);
    if FSemantic <> nil then
      FSemantic.SaveToPNGFile(FSem_Path);
    Log('预览已保存: ' + ExtractFileName(FOut_Path));
  except
    on e: Exception do
      Log('保存失败: ' + e.Message);
  end;

  BoxResult.Repaint;
  BoxSemantic.Repaint;
end;

{ --------------------------------------------------------------------------
  painting
  -------------------------------------------------------------------------- }
procedure T_317_Sam3_Rich_Presence_Form.Draw_One(Box: TPaintBox;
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

procedure T_317_Sam3_Rich_Presence_Form.BoxOriginalPaint(Sender: TObject);
begin
  Draw_One(BoxOriginal, FDraw_Left, FSource);
end;

procedure T_317_Sam3_Rich_Presence_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw_Right, FPreview);
end;

procedure T_317_Sam3_Rich_Presence_Form.BoxSemanticPaint(Sender: TObject);
begin
  Draw_One(BoxSemantic, FDraw_Sem, FSemantic);
end;

{ --------------------------------------------------------------------------
  timer + auto driver
  -------------------------------------------------------------------------- }
procedure T_317_Sam3_Rich_Presence_Form.Timer1Timer(Sender: TObject);
begin
  CheckThread;
  EnginePool.Progress();
  Flush_Log_To_Memo;

  if FWorker_Done and (not FApplied) then
    Apply_Result;

  if (not FBooted) and (FBoot_Error <> '') then
    begin
      if not FAuto_Queued then
        begin
          FAuto_Queued := True;
          Set_Status('服务连接失败: ' + FBoot_Error);
          if FAuto then
            FExit_At := GetTickCount64 + 800;
        end;
    end
  else if FBooted and (not FBusy) and (not FApplied) and (not FAuto_Queued) then
    begin
      if not FReady_Shown then
        begin
          FReady_Shown := True;
          Set_Status('服务就绪 - 点“开始分段”');
        end;
      if FAuto then
        begin
          FAuto_Queued := True;
          Log('自动: 排队文本推理');
          Start_Run;
        end;
    end;

  if FAuto and FApplied and (not FFinished) and (not FHold) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1500;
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

end.
