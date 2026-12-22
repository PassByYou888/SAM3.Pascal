unit _323_Sam3_Semantic_MapForm;

{ Demo 323 - semantic map next to the mask (Lazarus / LCL port).

  What the user sees
    Two pictures, stacked: the full resolution mask overlay on top, the low
    resolution semantic map below, exactly as the service returned them.  The
    numbers that decide whether the semantic map is worth its cost sit above them:
    presence, the threshold in force (negative means the service picked its own
    default), instance count, mask pixels and share of the frame, semantic size as
    a fraction of the photo, and the three timings (encode / infer / end to end).

  Why the pair matters
    A semantic map is cheap and coarse, a mask is expensive and exact.  Production
    code usually needs all three: gate on presence, aim with the semantic map, cut
    with the mask.  This is the smallest program that produces the set in one call.

  What the port changed
    * two TPaintBoxes -> two TDrawEngine_OpenGL surfaces, render events bound in
      FormCreate, class registered in initialization
    * TStopwatch -> GetTickCount64
    * the intro memo is 230 px: the table is eleven lines at 12 pt (231 px) and a
      table that scrolls hides the timings it exists to show
    * the semantic pane keeps the upstream 190 px floor, so the 288x288 map is
      drawn at 190x190 centred with letterbox bars - not stretched

  Files, all beside the exe:
    _323_Sam3_Semantic_Map_data.jpg       in
    _323_Sam3_Semantic_Map_overlay.png    mask blended on the photo
    _323_Sam3_Semantic_Map_semantic.png   the service's semantic map
    _323_Sam3_Semantic_Map_result.json    the numbers in the table
    _323_Sam3_Semantic_Map_run.log        log
    _323_Sam3_Semantic_Map_service.log    service stdout, when launched here
    _323_Sam3_Semantic_Map_screen.png     screenshot taken by the program }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Math, StdCtrls, ExtCtrls, Forms, Controls, Graphics,
  LCLType, LCLIntf,
  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime,
  Sam3Port.Kit, Sam3Port.Audit;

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

type
  T323SemanticMapForm = class(TForm)
    pnlTop: TPanel;
    lblWords: TLabel;
    edWords: TEdit;
    btnRun: TButton;
    lblStatus: TLabel;
    memoIntro: TMemo;
    pnlLog: TPanel;
    memoLog: TMemo;
    pnlResult: TPanel;
    glSemantic: TDrawEngine_OpenGL;
    glResult: TDrawEngine_OpenGL;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure btnRunClick(Sender: TObject);
    procedure glResultRender(Sender: TObject);
    procedure glSemanticRender(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAutoPrompt: string;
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
    FAudit_Done: Boolean;
    FLog: TSam3PortLog;
    FDetail: string;
    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Semantic_Worker;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3SemanticMapForm: T323SemanticMapForm;

implementation

{$R *.lfm}

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

procedure T323SemanticMapForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T323SemanticMapForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T323SemanticMapForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：一次富提示同时要三样东西——presence（有没有）、语义图（大概在哪）、掩膜（精确到像素）。');
    memoIntro.Lines.Add('操作路径：在「提示词」里填概念 → 点【开始】→ 上方掩膜叠加图、下方语义图，表格给出两者尺寸、实例数与耗时。');
    memoIntro.Lines.Add('为什么要看：语义图便宜、分辨率低；掩膜贵、边界精确。工程上通常是 presence 把门 → 语义图定位 → 掩膜切割。');
    memoIntro.Lines.Add('怎么看：上面是掩膜叠加图（精确边界），下面是服务端回传的语义图（低分辨率灰度）。表格给出两者尺寸、实例数、耗时。');
    memoIntro.Lines.Add('产物：语义图 PNG + 叠加图 PNG + 结果 JSON + 截图，四件都落在程序目录。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T323SemanticMapForm.Show_Table;
var
  total_px: Int64;
  ratio: Double;
  rows: TStringList;
  i: Integer;
begin
  if FSource = nil then
    Exit;
  total_px := Int64(FSource.Width) * Int64(FSource.Height);
  if total_px <= 0 then
    total_px := 1;

  rows := TStringList.Create;
  try
    rows.LineBreak := #13#10;
    if not FRan then
      rows.Add('本次没有跑出结果（服务未就绪或出错），详见下方日志。')
    else
      begin
        rows.Add(Format('提示词 "%s"   画面 %dx%d', [FPrompt,
          FSource.Width, FSource.Height]));
        rows.Add('');
        if FThreshold < 0 then
          rows.Add(Format('presence      : %.4f   阈值: 自动（服务端按模态取默认）',
            [FPresence]))
        else
          rows.Add(Format('presence      : %.4f   阈值: %.2f',
            [FPresence, FThreshold]));
        rows.Add(Format('实例数        : %d（max_keep=%d）',
          [FInstances, C_Max_Keep]));
        rows.Add(Format('掩膜像素      : %d（占画面 %.2f%%）', [FMask_Px,
          FMask_Px * 100.0 / total_px]));
        if (FSem_W > 0) and (FSem_H > 0) then
          begin
            ratio := FSource.Width / FSem_W;
            rows.Add(Format('语义图        : %dx%d（相对原图 1/%.1f）',
              [FSem_W, FSem_H, ratio]));
          end
        else
          rows.Add('语义图        : 服务端未回传（检查 Want_Semantic）');
        rows.Add('');
        rows.Add(Format('耗时          : 编码 %d ms / 推理 %d ms / 端到端 %d ms',
          [FEncode_Ms, FInfer_Ms, FTotal_Ms]));
        rows.Add('artifact      : ' + FArtifact_Note);
        rows.Add('');
        rows.Add('读法：语义图是粗定位，边界以掩膜为准；presence 很低时不要相信任何掩膜。');
      end;

    memoIntro.Lines.BeginUpdate;
    try
      memoIntro.Lines.Clear;
      memoIntro.Lines.AddStrings(rows);
    finally
      memoIntro.Lines.EndUpdate;
    end;
    for i := 0 to rows.Count - 1 do
      if rows[i] <> '' then
        Log('table: ' + rows[i]);
  finally
    rows.Free;
  end;
end;

procedure T323SemanticMapForm.FormCreate(Sender: TObject);
var
  img_path: string;
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _323  SAM3 semantic map and mask ===');

  FAuto := HasCmd('auto');
  FAutoPrompt := CmdValue('auto', 'person');
  edWords.Text := FAutoPrompt;
  FPrompt := Trim(edWords.Text);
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

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_323_semantic_client');
  glResult.OnRender := @glResultRender;
  glSemantic.OnRender := @glSemanticRender;

  Show_Intro;
  Log('role        : presence + semantic map + mask, one call, three resolutions');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log('prompt      : ' + FPrompt);
  Log('auto mode   : ' + Str_Bool(FAuto));

  img_path := Sam3SideFile('_data.jpg');
  if not FileExists(img_path) then
    begin
      Log('source image missing: ' + img_path);
      Set_Status('缺少素材图: ' + ExtractFileName(img_path));
      Exit;
    end;
  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T323SemanticMapForm.FormClose(Sender: TObject;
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

  Log('closing demo, busy=' + Str_Bool(FBusy));
  Save_Exit_Files;

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  Sam3_Shutdown;

  EnginePool.Clear;
  DisposeObject([FBackdrop, FSource]);
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FSemantic <> nil then
    FreeAndNil(FSemantic);
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  if FWorker_Semantic <> nil then
    FreeAndNil(FWorker_Semantic);

  FLog.CloseFile;
  FreeAndNil(FLog);
end;

procedure T323SemanticMapForm.Load_Source_Image;
var
  err, img_path: string;
begin
  if FSource <> nil then
    FreeAndNil(FSource);
  img_path := Sam3SideFile('_data.jpg');
  FSource := Sam3_Raster_From_File(img_path, err);
  if FSource = nil then
    begin
      Log('source image failed: ' + err);
      Set_Status('缺少素材图: ' + ExtractFileName(img_path));
      Exit;
    end;
  Log(Format('source image: %s (%dx%d)', [ExtractFileName(img_path),
    FSource.Width, FSource.Height]));
  Set_Status(Format('图片已载入 %dx%d', [FSource.Width, FSource.Height]));
end;

procedure T323SemanticMapForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T323SemanticMapForm.Boot_Worker;
begin
  if Sam3BootOrLaunch(FClient, Sam3_Endpoint, Sam3SideFile('_service.log'),
    60000, FDetail) then
    begin
      FBooted := True;
      Log('probe: ' + FDetail);
    end
  else
    begin
      FBoot_Error := FDetail;
      Log('probe failed: ' + FDetail);
    end;
end;

procedure T323SemanticMapForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T323SemanticMapForm.Start_Run;
var
  img_path: string;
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

  FPrompt := Trim(edWords.Text);
  if FPrompt = '' then
    begin
      Set_Status('请先填一个提示词，例如 person');
      Exit;
    end;

  img_path := Sam3SideFile('_data.jpg');
  FRequest_Image := Sam3ReadFileBytes(img_path);
  if Length(FRequest_Image) = 0 then
    begin
      Log('reading the source image returned nothing: ' + img_path);
      Set_Status('读取素材图失败');
      Exit;
    end;

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FRan := False;
  Set_Status('正在请求 presence + 语义图 + 掩膜...');
  Log(Format('request: prompt "%s" semantic=on masks=on max_keep=%d',
    [FPrompt, C_Max_Keep]));
  TCompute.RunM_NP(@Semantic_Worker);
end;

{ One call, three answers.  Threshold -1 means "let the service pick by modality";
  the number it actually used comes back in job.Threshold and is shown as is, so
  a default can never be mistaken for a choice this demo made. }
procedure T323SemanticMapForm.Semantic_Worker;
var
  p: TSam3_Rich_Prompt;
  job: TSam3_Job;
  t0: UInt64;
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
  t0 := GetTickCount64;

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
  FTotal_Ms := Int64(GetTickCount64 - t0);

  if not ok then
    begin
      Log('transport failed: ' + FClient.Last_Error);
      FWorker_Preview := nil;
      FWorker_Semantic := nil;
      FWorker_Done := True;
      Exit;
    end;
  if not job.Ok then
    begin
      Log('service error: ' + job.Error_);
      FWorker_Preview := nil;
      FWorker_Semantic := nil;
      FWorker_Done := True;
      Exit;
    end;

  px := 0;
  for i := 0 to Length(job.Detections) - 1 do
    px := px + job.Detections[i].Mask_Area;

  { list every artifact with its size: this is how a missing semantic.png is
    noticed without guessing }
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

  Log(Format('done: presence=%.4f threshold=%.2f(negative=auto) instances=%d ' +
    'mask_px=%d semantic=%dx%d',
    [FPresence, FThreshold, FInstances, px, FSem_W, FSem_H]));
  Log(Format('timing: encode=%d ms infer=%d ms end_to_end=%d ms',
    [FEncode_Ms, FInfer_Ms, FTotal_Ms]));
  Log('artifacts: ' + note);
  if sem = nil then
    Log('note: the semantic map did not decode, the service may not push semantic.png');

  FWorker_Preview := composed;
  FWorker_Semantic := sem;
  FWorker_Done := True;
end;

procedure T323SemanticMapForm.glResultRender(Sender: TObject);
var
  d: TDrawEngine;
begin
  d := glResult.Engine;
  if d = nil then
    Exit;
  d.ViewOptions := [];
  Sam3PaintRaster(d, FPreview, d.ScreenRect, FBackdrop);
  d.Flush;
end;

procedure T323SemanticMapForm.glSemanticRender(Sender: TObject);
var
  d: TDrawEngine;
begin
  d := glSemantic.Engine;
  if d = nil then
    Exit;
  d.ViewOptions := [];
  Sam3PaintRaster(d, FSemantic, d.ScreenRect, FBackdrop);
  d.Flush;
end;

procedure T323SemanticMapForm.Timer1Timer(Sender: TObject);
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
            FPreview.SaveToPNGFile(Sam3SideFile('_overlay.png'));
            Log('overlay saved: ' + C_Over_File);
          except
            on e: Exception do
              Log('saving the overlay failed: ' + e.Message);
          end;
        end;
      if FSemantic <> nil then
        begin
          try
            FSemantic.SaveToPNGFile(Sam3SideFile('_semantic.png'));
            Log('semantic map saved: ' + C_Sem_File);
          except
            on e: Exception do
              Log('saving the semantic map failed: ' + e.Message);
          end;
        end;
      Show_Table;
      Set_Status(Format('完成：presence %.3f，实例 %d，语义图 %dx%d',
        [FPresence, FInstances, FSem_W, FSem_H]));
      glResult.InvalidateGL;
      glSemantic.InvalidateGL;
    end;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1500;
      Log('auto mode: demo done, closing');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T323SemanticMapForm.Save_Exit_Files;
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
        if Sam3WriteFileText(Sam3SideFile('_result.json'), json.Text) then
          Log('result saved: ' + C_Json_File)
        else
          Log('result could not be written');
      finally
        json.Free;
      end;
    end;

  if Sam3CaptureForm(Self, Sam3SideFile('_screen.png'), FDetail) then
    Log('screenshot saved: ' + C_Shot_File)
  else
    Log('screenshot failed: ' + FDetail);
  Log('=== demo _323 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
