unit _323_Sam3_Semantic_Map_Frm;

{ ******************************************************************************
  Demo _323 - semantic map next to the mask.

  What it shows
    1. One rich request asks for three things at once: presence (does the concept
       exist at all), the low resolution semantic map (roughly where) and the
       full resolution detection mask (exactly which pixels).
    2. The picture is split: the mask overlay on top, the semantic map below, so
       the resolution gap between the two is visible instead of being described.
    3. The table keeps the numbers that decide whether the semantic map is worth
       its cost: its size, the presence value, the threshold in force and the
       timings the service reports.

  Why it matters
    A semantic map is cheap and gives a coarse "where", a mask is expensive and
    gives an exact boundary. Production code usually needs the pair: gate with
    presence, aim with the semantic map, cut with the mask. This demo is the
    smallest program that produces all three in a single call.

  Command line
    _323_Sam3_Semantic_Map.exe               interactive
    _323_Sam3_Semantic_Map.exe --auto        prompt "person", save, exit
    _323_Sam3_Semantic_Map.exe --auto=shirt  any single prompt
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
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.FMX;

type
  T_323_Sam3_Semantic_Map_Form = class(TForm)
    PanelTop: TPanel;
    LblWords: TLabel;
    EdWords: TEdit;
    BtnRun: TButton;
    LblStatus: TLabel;
    MemoIntro: TMemo;
    PanelLog: TPanel;
    MemoLog: TMemo;
    PanelResult: TPanel;
    BoxSemantic: TPaintBox;
    BoxResult: TPaintBox;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure BtnRunClick(Sender: TObject);
    procedure BoxResultPaint(Sender: TObject);
    procedure BoxSemanticPaint(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAutoPrompt: string;
    FDraw: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FSemantic: TMRaster;
    FPrompt: string;
    FPresence: Single;
    FThreshold: Single;
    FInstances: Integer;
    FSem_W: Integer;
    FSem_H: Integer;
    FEncode_Ms: Integer;
    FInfer_Ms: Integer;
    FTotal_Ms: Int64;
    FMask_Px: Int64;
    FArtifact_Note: string;
    FRan: Boolean;
    FClient: TSam3_Client;
    FBoot_Started: Boolean;
    FBooted: Boolean;
    FBoot_Error: string;
    FBusy: Boolean;
    FAuto_Queued: Boolean;
    FRequest_Image: TBytes;
    FWorker_Preview: TMRaster;
    FWorker_Semantic: TMRaster;
    FWorker_Done: Boolean;
    FApplied: Boolean;
    FExit_At: UInt64;
    FFinished: Boolean;
    FLog_Lock: TCriticalSection;
    FLog_Buffer: TStringList;
    FLog_File: TStringList;
    FLog_Path: string;
    FShot_Path: string;
    FImage_Path: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Semantic_Worker;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _323_Sam3_Semantic_Map_Form: T_323_Sam3_Semantic_Map_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_323_Sam3_Semantic_Map';
  C_Data_File     = '_323_Sam3_Semantic_Map_data.jpg';
  C_Log_File      = '_323_Sam3_Semantic_Map_run.log';
  C_Shot_File     = '_323_Sam3_Semantic_Map_screen.png';
  C_Json_File     = '_323_Sam3_Semantic_Map_result.json';
  C_Sem_File      = '_323_Sam3_Semantic_Map_semantic.png';
  C_Over_File     = '_323_Sam3_Semantic_Map_overlay.png';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 5000;
  C_Max_Keep      = 3;

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

function Demo_Dir: string;
begin
  Result := IncludeTrailingPathDelimiter(Sam3_Exe_Dir);
end;

procedure T_323_Sam3_Semantic_Map_Form.Log(const S: string);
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

procedure T_323_Sam3_Semantic_Map_Form.Flush_Log_To_Memo;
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

procedure T_323_Sam3_Semantic_Map_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_323_Sam3_Semantic_Map_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：一次富提示同时要三样东西——presence（有没有）、语义图（大概在哪）、掩膜（精确到像素）。');
    MemoIntro.Lines.Add('为什么要看：语义图便宜、分辨率低；掩膜贵、边界精确。工程上通常是 presence 把门 → 语义图定位 → 掩膜切割。');
    MemoIntro.Lines.Add('怎么看：上面是掩膜叠加图（精确边界），下面是服务端回传的语义图（低分辨率灰度）。表格给出两者尺寸、实例数、耗时。');
    MemoIntro.Lines.Add('产物：语义图 PNG + 叠加图 PNG + 结果 JSON + 截图，四件都落在程序目录。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_323_Sam3_Semantic_Map_Form.Show_Table;
var
  total_px: Int64;
  ratio: Double;
begin
  if FSource = nil then
    Exit;
  total_px := Int64(FSource.Width) * Int64(FSource.Height);
  if total_px <= 0 then
    total_px := 1;

  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    if not FRan then
      begin
        MemoIntro.Lines.Add('本次没有跑出结果（服务未就绪或出错），详见下方日志。');
        Exit;
      end;
    MemoIntro.Lines.Add(Format('提示词 "%s"   画面 %dx%d', [FPrompt,
      FSource.Width, FSource.Height]));
    MemoIntro.Lines.Add('');
    if FThreshold < 0 then
      MemoIntro.Lines.Add(Format('presence      : %.4f   阈值: 自动（服务端按模态取默认）',
        [FPresence]))
    else
      MemoIntro.Lines.Add(Format('presence      : %.4f   阈值: %.2f',
        [FPresence, FThreshold]));
    MemoIntro.Lines.Add(Format('实例数        : %d（max_keep=%d）',
      [FInstances, C_Max_Keep]));
    MemoIntro.Lines.Add(Format('掩膜像素      : %d（占画面 %.2f%%）', [FMask_Px,
      FMask_Px * 100.0 / total_px]));
    if (FSem_W > 0) and (FSem_H > 0) then
      begin
        ratio := FSource.Width / FSem_W;
        MemoIntro.Lines.Add(Format('语义图        : %dx%d（相对原图 1/%.1f）',
          [FSem_W, FSem_H, ratio]));
      end
    else
      MemoIntro.Lines.Add('语义图        : 服务端未回传（检查 Want_Semantic）');
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add(Format('耗时          : 编码 %d ms / 推理 %d ms / 端到端 %d ms',
      [FEncode_Ms, FInfer_Ms, FTotal_Ms]));
    MemoIntro.Lines.Add('artifact      : ' + FArtifact_Note);
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('读法：语义图是粗定位，边界以掩膜为准；presence 很低时不要相信任何掩膜。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_323_Sam3_Semantic_Map_Form.FormCreate(Sender: TObject);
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
  FImage_Path := Demo_Dir + C_Data_File;

  FAuto := False;
  FAutoPrompt := 'person';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if (Length(arg) > 7) and SameText(Copy(arg, 1, 7), '--auto=') then
        begin
          FAuto := True;
          FAutoPrompt := Copy(arg, Length('--auto=') + 1, MaxInt);
        end;
    end;
  EdWords.Text := FAutoPrompt;
  FPrompt := Trim(EdWords.Text);
  if FPrompt = '' then
    FPrompt := 'person';

  FRan := False;
  FPresence := 0;
  FThreshold := 0;
  FInstances := 0;
  FSem_W := 0;
  FSem_H := 0;
  FEncode_Ms := 0;
  FInfer_Ms := 0;
  FTotal_Ms := 0;
  FMask_Px := 0;
  FArtifact_Note := '（无）';

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_323_semantic_client');

  Show_Intro;
  Log('=== 演示 _323  SAM3 语义图与掩膜 ===');
  Log('演示作用    : 一次调用同时看 presence、语义图、掩膜，理解三者的分辨率与用途差别');
  Log('操作        : 填一个英文提示词 → 点「开始」；--auto 无人值守跑完退出');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log('提示词      : ' + FPrompt);
  Log('自动模式    : ' + Str_Bool(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_323_Sam3_Semantic_Map_Form.FormClose(Sender: TObject;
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

  Log('关闭演示，忙=' + Str_Bool(FBusy));
  Save_Exit_Files;

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  Sam3_Shutdown;

  EnginePool.Clear;
  DisposeObject([FDraw, FBackdrop, FSource]);
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FSemantic <> nil then
    FreeAndNil(FSemantic);
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  if FWorker_Semantic <> nil then
    FreeAndNil(FWorker_Semantic);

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

procedure T_323_Sam3_Semantic_Map_Form.Load_Source_Image;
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
  Set_Status(Format('图片已载入 %dx%d', [FSource.Width, FSource.Height]));
  BoxResult.Repaint;
end;

procedure T_323_Sam3_Semantic_Map_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_323_Sam3_Semantic_Map_Form.Boot_Worker;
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

procedure T_323_Sam3_Semantic_Map_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_323_Sam3_Semantic_Map_Form.Start_Run;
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

  FPrompt := Trim(EdWords.Text);
  if FPrompt = '' then
    begin
      Set_Status('请先填一个提示词，例如 person');
      Exit;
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
  FRan := False;
  Set_Status('正在请求 presence + 语义图 + 掩膜...');
  Log(Format('请求: 提示词 "%s" 语义图开 / 掩膜开 / max_keep=%d',
    [FPrompt, C_Max_Keep]));
  TCompute.RunM_NP(Semantic_Worker);
end;

procedure T_323_Sam3_Semantic_Map_Form.Semantic_Worker;
var
  p: TSam3_Rich_Prompt;
  job: TSam3_Job;
  sw: TStopwatch;
  ok: Boolean;
  err: string;
  composed, sem: TMRaster;
  i, ai: Integer;
  px: Int64;
  note: string;
begin
  composed := nil;
  sem := nil;
  err := '';
  sw := TStopwatch.StartNew;

  p := Sam3_Default_Rich_Prompt;
  p.Text := FPrompt;
  p.Threshold := -1;
  p.Max_Keep := C_Max_Keep;
  p.Want_Semantic := True;
  p.Want_Detection_Masks := True;
  p.Want_Overlay := True;
  p.Want_Det_Png := False;
  p.Session_Mode := C_Sam3_Session_None;

  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  sw.Stop;
  FTotal_Ms := sw.ElapsedMilliseconds;

  if not ok then
    begin
      Log('传输失败: ' + FClient.Last_Error);
      FWorker_Preview := nil;
      FWorker_Semantic := nil;
      FWorker_Done := True;
      Exit;
    end;
  if not job.Ok then
    begin
      Log('服务错误: ' + job.Error_);
      FWorker_Preview := nil;
      FWorker_Semantic := nil;
      FWorker_Done := True;
      Exit;
    end;

  px := 0;
  for i := 0 to Length(job.Detections) - 1 do
    px := px + job.Detections[i].Mask_Area;

  note := '';
  for i := 0 to Length(job.Artifacts) - 1 do
    begin
      if i > 0 then
        note := note + ', ';
      note := note + Format('%s(%d KB)', [job.Artifacts[i].Name,
        Length(job.Artifacts[i].Data) div 1024]);
    end;
  if note = '' then
    note := '（服务端没有推任何 artifact）';

  ai := job.Find_Artifact('overlay.png');
  if ai >= 0 then
    composed := Sam3_Raster_From_Bytes(job.Artifacts[ai].Data, err);
  if composed = nil then
    composed := Sam3_Compose_Preview(FSource, job, C_Sam3_Default_Compose);

  ai := job.Find_Semantic;
  if ai >= 0 then
    sem := Sam3_Raster_From_Bytes(job.Artifacts[ai].Data, err);

  FPresence := job.Presence;
  FThreshold := job.Threshold;
  FInstances := Length(job.Detections);
  FSem_W := job.Semantic_W;
  FSem_H := job.Semantic_H;
  FEncode_Ms := job.Encode_MS;
  FInfer_Ms := job.Infer_MS;
  FMask_Px := px;
  FArtifact_Note := note;
  FRan := True;

  Log(Format('完成: presence=%.4f 阈值=%.2f(负数=自动) 实例=%d 掩膜像素=%d 语义图=%dx%d',
    [FPresence, FThreshold, FInstances, px, FSem_W, FSem_H]));
  Log('耗时: 编码=' + IntToStr(FEncode_Ms) + ' ms 推理=' + IntToStr(FInfer_Ms) +
    ' ms 端到端=' + IntToStr(FTotal_Ms) + ' ms');
  Log('artifact: ' + note);
  if sem = nil then
    Log('注意: 语义图没解出来，服务端可能没推 semantic.png');

  FWorker_Preview := composed;
  FWorker_Semantic := sem;
  FWorker_Done := True;
end;

procedure T_323_Sam3_Semantic_Map_Form.Draw_One(Box: TPaintBox;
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

procedure T_323_Sam3_Semantic_Map_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_323_Sam3_Semantic_Map_Form.BoxSemanticPaint(Sender: TObject);
begin
  Draw_One(BoxSemantic, FDraw, FSemantic);
end;

procedure T_323_Sam3_Semantic_Map_Form.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 提示词: ' + FPrompt);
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
      if FSemantic <> nil then
        FreeAndNil(FSemantic);
      if FWorker_Semantic <> nil then
        begin
          FSemantic := FWorker_Semantic;
          FWorker_Semantic := nil;
        end;
      if FPreview <> nil then
        begin
          try
            FPreview.SaveToPNGFile(Demo_Dir + C_Over_File);
            Log('叠加图已保存: ' + C_Over_File);
          except
            on e: Exception do
              Log('叠加图保存失败: ' + e.Message);
          end;
        end;
      if FSemantic <> nil then
        begin
          try
            FSemantic.SaveToPNGFile(Demo_Dir + C_Sem_File);
            Log('语义图已保存: ' + C_Sem_File);
          except
            on e: Exception do
              Log('语义图保存失败: ' + e.Message);
          end;
        end;
      Show_Table;
      Set_Status(Format('完成：presence %.3f，实例 %d，语义图 %dx%d',
        [FPresence, FInstances, FSem_W, FSem_H]));
      BoxResult.Repaint;
      BoxSemantic.Repaint;
    end;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1500;
      Log('自动模式: 演示完成，即将关闭');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T_323_Sam3_Semantic_Map_Form.Save_Exit_Files;
var
  json: TStringList;
begin
  if FRan then
    begin
      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "prompt": "%s",', [FPrompt]));
        json.Add(Format('  "presence": %.4f,', [FPresence]));
        json.Add(Format('  "threshold": %.4f,', [FThreshold]));
        json.Add(Format('  "instances": %d,', [FInstances]));
        json.Add(Format('  "mask_px": %d,', [FMask_Px]));
        json.Add(Format('  "semantic": { "w": %d, "h": %d },',
          [FSem_W, FSem_H]));
        json.Add(Format('  "encode_ms": %d,', [FEncode_Ms]));
        json.Add(Format('  "infer_ms": %d,', [FInfer_Ms]));
        json.Add(Format('  "total_ms": %d', [FTotal_Ms]));
        json.Add('}');
        try
          json.SaveToFile(Demo_Dir + C_Json_File);
          Log('结果表已保存: ' + C_Json_File);
        except
          on e: Exception do
            Log('结果表保存失败: ' + e.Message);
        end;
      finally
        json.Free;
      end;
    end;

  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _323 结束 ===');
end;

end.
