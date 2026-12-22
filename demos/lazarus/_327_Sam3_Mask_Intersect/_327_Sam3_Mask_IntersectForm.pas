unit _327_Sam3_Mask_IntersectForm;

{ Demo 327 - two concepts, two masks, one set diagram (Lazarus / LCL port).

  What the user sees
    Two prompts in the header, one picture in the result pane.  The picture is the
    photo dimmed to a third and painted over with three colours: red where only A
    claims pixels, blue where only B does, amber where both do.  The table above
    it carries the numbers that make the picture checkable: each area and its share
    of the frame, intersection and what share of each side it is, union, IoU, the
    two timings, whether the second call hit the cache, and the session id that was
    opened and closed.

  Why a relation, not two scores
    Two independent masks say nothing about how two concepts relate.  "Is the hair
    really inside the person" is a set question, and IoU plus the two containment
    ratios answer it exactly.  A part-versus-whole pair with a high containment on
    one side and a low IoU is correct, not a failure; both sides dropping means the
    two prompts are looking at different objects.

  What the port changed
    * TPaintBox -> one TDrawEngine_OpenGL surface, render bound in FormCreate,
      class registered in initialization
    * TStopwatch -> GetTickCount64; the FMX demo smuggled the first call's time out
      through a field the second call also writes (`FTime_A := FTime_B`), which
      works only because of the call order - here both calls return their own time
      through an out parameter
    * the dimmed background is built from PixelRed/Green/Blue instead of
      `c shr 16` bit math, because channel order in a packed TRColor is an
      assumption and the property is a promise
    * the "regions saved" line is only logged when all three saves succeeded
    * Sam3_Boot -> Sam3BootOrLaunch, so an exe copied to a bare folder can start
      the service itself

  Files, all beside the exe:
    _327_Sam3_Mask_Intersect_data.jpg        in
    _327_Sam3_Mask_Intersect_regions.png     three colour set diagram
    _327_Sam3_Mask_Intersect_mask_a.png      mask of prompt A, full sheet
    _327_Sam3_Mask_Intersect_mask_b.png      mask of prompt B, full sheet
    _327_Sam3_Mask_Intersect_result.json     the numbers in the table
    _327_Sam3_Mask_Intersect_run.log         log
    _327_Sam3_Mask_Intersect_service.log     service stdout, when launched here
    _327_Sam3_Mask_Intersect_screen.png      screenshot of this window }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Math, StdCtrls, ExtCtrls, Forms, Controls, Graphics,
  LCLType, LCLIntf,
  Z.Core, Z.UnicodeMixedLib, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime,
  Sam3Port.Kit, Sam3Port.Audit;

const
  C_Demo_Prefix   = '_327_Sam3_Mask_Intersect';
  C_Data_File     = '_327_Sam3_Mask_Intersect_data.jpg';
  C_Log_File      = '_327_Sam3_Mask_Intersect_run.log';
  C_Shot_File     = '_327_Sam3_Mask_Intersect_screen.png';
  C_Json_File     = '_327_Sam3_Mask_Intersect_result.json';
  C_Png_File      = '_327_Sam3_Mask_Intersect_regions.png';
  C_Mask_A_File   = '_327_Sam3_Mask_Intersect_mask_a.png';
  C_Mask_B_File   = '_327_Sam3_Mask_Intersect_mask_b.png';
  { A weak concept such as "hair" falls under the service default threshold, so a
    prompt is tried at 0.20 and then at 0.08 before it is declared empty. }
  C_Thr_Ladder    : array[0..1] of Single = (0.20, 0.08);
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;

type
  T327MaskIntersectForm = class(TForm)
    pnlTop: TPanel;
    lblWords: TLabel;
    edWords: TEdit;
    lblWords2: TLabel;
    edWords2: TEdit;
    btnRun: TButton;
    lblStatus: TLabel;
    memoIntro: TMemo;
    pnlLog: TPanel;
    memoLog: TMemo;
    pnlResult: TPanel;
    glResult: TDrawEngine_OpenGL;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure btnRunClick(Sender: TObject);
    procedure glResultRender(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAuto_A: string;
    FAuto_B: string;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FA_Text: string;
    FB_Text: string;
    FArea_A: Int64;
    FArea_B: Int64;
    FInter: Int64;
    FUnion: Int64;
    FIoU: Double;
    FTime_A: Int64;
    FTime_B: Int64;
    FCached_B: Boolean;
    FSid: Integer;
    FSession_Closed: Boolean;
    FTotal_Ms: Int64;
    FRan: Boolean;
    FClient: TSam3_Client;
    FBoot_Started: Boolean;
    FBooted: Boolean;
    FBoot_Error: string;
    FBusy: Boolean;
    FAuto_Queued: Boolean;
    FRequest_Image: TBytes;
    FWorker_Preview: TMRaster;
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
    procedure Diff_Worker;
    function Segment_One(const AText: string; out AElapsed: Int64;
      out ACached: Boolean): TMRaster;
    procedure Close_Session;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3MaskIntersectForm: T327MaskIntersectForm;

implementation

{$R *.lfm}

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

procedure T327MaskIntersectForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T327MaskIntersectForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T327MaskIntersectForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：一个会话里跑两个提示词（如 person / hair），把两张掩膜逐像素求交并集，算出 IoU 与互相包含比例。');
    memoIntro.Lines.Add('操作路径：在「提示词 A」「提示词 B」里各填一个概念 → 点【开始对比】→ 三色图分「只在 A / 只在 B / 重叠」，表格给 IoU 与互相包含比例。');
    memoIntro.Lines.Add('为什么要看：两个独立掩膜不等于两个概念的关系。把「hair 有没有落到 person 外面」量化出来，才叫验证。');
    memoIntro.Lines.Add('怎么看：红色只属于 A，蓝色只属于 B，琥珀色是两者重叠；背景压暗到 1/3，方便看边缘差。');
    memoIntro.Lines.Add('会话复用：第二次请求命中缓存，视觉编码不重算，所以 B 明显更快。');
    memoIntro.Lines.Add('产物：regions.png 三色图 + 两张原始掩膜 + 结果 JSON + 截图。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T327MaskIntersectForm.Show_Table;
var
  total_px: Int64;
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
        rows.Add(Format('A "%s"  %d px (%.2f%%)    B "%s"  %d px (%.2f%%)',
          [FA_Text, FArea_A, FArea_A * 100.0 / total_px, FB_Text, FArea_B,
           FArea_B * 100.0 / total_px]));
        rows.Add('');
        rows.Add(Format('交集 A∩B : %d px   占 A %.2f%%   占 B %.2f%%', [FInter,
          FInter * 100.0 / Max(1, FArea_A), FInter * 100.0 / Max(1, FArea_B)]));
        rows.Add(Format('并集 A∪B : %d px', [FUnion]));
        rows.Add(Format('IoU      : %.4f', [FIoU]));
        rows.Add('');
        rows.Add(Format('耗时     : A %d ms / B %d ms（B 缓存命中=%s）/ 总计 %d ms',
          [FTime_A, FTime_B, Str_Bool(FCached_B), FTotal_Ms]));
        if FSid <> 0 then
          rows.Add(Format('会话     : id=%d 已关闭=%s', [FSid,
            Str_Bool(FSession_Closed)]))
        else
          rows.Add('会话     : 服务端未分配会话号');
        rows.Add('');
        rows.Add('读法：零件对整体时，交集/整体（占 A）应接近 100%；交集/零件（占 B）表示零件有多少落在整体里。');
        rows.Add('IoU 低而占 A 高，说明 B 是 A 的真子集；两边都掉，说明两个提示词指向了不同对象。');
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

procedure T327MaskIntersectForm.FormCreate(Sender: TObject);
var
  pair: string;
  p: Integer;
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _327  SAM3 two masks, one set diagram ===');

  FAuto := HasCmd('auto');
  pair := CmdValue('auto', '');
  FAuto_A := 'person';
  FAuto_B := 'hair';
  if pair <> '' then
    begin
      p := Pos('|', pair);
      if p > 0 then
        begin
          FAuto_A := Trim(Copy(pair, 1, p - 1));
          FAuto_B := Trim(Copy(pair, p + 1, MaxInt));
        end
      else
        FAuto_A := Trim(pair);
    end;
  if FAuto_A = '' then
    FAuto_A := 'person';
  if FAuto_B = '' then
    FAuto_B := 'hair';
  edWords.Text := FAuto_A;
  edWords2.Text := FAuto_B;
  FA_Text := Trim(FAuto_A);
  FB_Text := Trim(FAuto_B);

  FRan := False;
  FArea_A := 0;
  FArea_B := 0;
  FInter := 0;
  FUnion := 0;
  FIoU := 0;
  FTime_A := 0;
  FTime_B := 0;
  FCached_B := False;
  FSid := 0;
  FSession_Closed := False;
  FTotal_Ms := 0;

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_327_intersect_client');
  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : two prompts in one session, pixel set arithmetic on the masks');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log(Format('prompts     : A="%s"  B="%s"', [FA_Text, FB_Text]));
  Log('thresholds  : ladder ' + FormatFloat('0.00', C_Thr_Ladder[0]) + ' -> ' +
    FormatFloat('0.00', C_Thr_Ladder[1]) + ' until a mask appears');
  Log('auto mode   : ' + Str_Bool(FAuto));

  if not FileExists(Sam3SideFile('_data.jpg')) then
    begin
      Log('source image missing: ' + Sam3SideFile('_data.jpg'));
      Set_Status('缺少素材图: ' + C_Data_File);
      Exit;
    end;
  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T327MaskIntersectForm.FormClose(Sender: TObject;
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
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);

  FLog.CloseFile;
  FreeAndNil(FLog);
end;

procedure T327MaskIntersectForm.Load_Source_Image;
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

procedure T327MaskIntersectForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T327MaskIntersectForm.Boot_Worker;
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

procedure T327MaskIntersectForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T327MaskIntersectForm.Start_Run;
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

  FA_Text := Trim(edWords.Text);
  FB_Text := Trim(edWords2.Text);
  if (FA_Text = '') or (FB_Text = '') then
    begin
      Set_Status('两个提示词都要填，例如 person 和 hair');
      Exit;
    end;

  FRequest_Image := Sam3ReadFileBytes(Sam3SideFile('_data.jpg'));
  if Length(FRequest_Image) = 0 then
    begin
      Log('reading the source image returned nothing');
      Set_Status('读取素材图失败');
      Exit;
    end;

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FRan := False;
  Set_Status('正在对比两个概念的掩膜...');
  Log(Format('request: A="%s" -> B="%s", one session', [FA_Text, FB_Text]));
  TCompute.RunM_NP(@Diff_Worker);
end;

{ Runs one text prompt inside the shared session and returns its first mask
  raster; the caller owns the result.  Session_ID is 0 on the first call and the
  server answers with the id it assigned, which the second call then reuses.

  The threshold ladder exists because a part concept ("hair", "sleeve") often
  scores under the service default and comes back with no mask at all; retrying at
  a lower threshold is cheaper than making the user guess a number. }
function T327MaskIntersectForm.Segment_One(const AText: string;
  out AElapsed: Int64; out ACached: Boolean): TMRaster;
var
  p: TSam3_Rich_Prompt;
  job: TSam3_Job;
  t0: UInt64;
  ok: Boolean;
  err: string;
  mi, i: Integer;
begin
  Result := nil;
  ACached := False;
  err := '';
  t0 := GetTickCount64;

  for i := 0 to High(C_Thr_Ladder) do
    begin
      p := Sam3_Default_Rich_Prompt;
      p.Text := AText;
      p.Threshold := C_Thr_Ladder[i];
      p.Max_Keep := 1;
      p.Want_Semantic := False;
      p.Want_Detection_Masks := True;
      p.Want_Det_Png := True;
      p.Want_Overlay := False;
      p.Session_Mode := C_Sam3_Session_Open;
      p.Session_ID := FSid;

      ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
        C_Artifact_Wait, job);
      AElapsed := Int64(GetTickCount64 - t0);

      if not ok then
        begin
          Log('transport failed (' + AText + '): ' + FClient.Last_Error);
          Exit;
        end;
      if not job.Ok then
        begin
          Log('service error (' + AText + '): ' + job.Error_);
          Exit;
        end;

      if job.Session_ID <> 0 then
        FSid := job.Session_ID;
      ACached := job.Cached;

      mi := job.Find_Detection_Mask(0);
      if mi >= 0 then
        begin
          Result := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
          if Result = nil then
            Log('mask decode failed (' + AText + '): ' + err)
          else
            Log(Format('%s: threshold %.2f, mask %dx%d, presence %.4f, ' +
              '%d ms, cached=%s',
              [AText, p.Threshold, Result.Width, Result.Height, job.Presence,
               AElapsed, Str_Bool(job.Cached)]));
          Break;
        end;

      Log(Format('%s: threshold %.2f produced no mask (presence %.4f), ' +
        'retrying lower', [AText, p.Threshold, job.Presence]));
    end;

  AElapsed := Int64(GetTickCount64 - t0);
end;

{ session_mode = 2 asks the server to drop the cached image.  The close request
  does not run inference, so it costs almost nothing; the FMX demo left this to the
  end of the run as well.  Every path logs, including "no session was assigned",
  so a missing line can never be mistaken for a working close. }
procedure T327MaskIntersectForm.Close_Session;
var
  p: TSam3_Rich_Prompt;
  job: TSam3_Job;
begin
  FSession_Closed := False;
  if FSid = 0 then
    begin
      Log('session close: skipped, the service never assigned an id');
      Exit;
    end;
  p := Sam3_Default_Rich_Prompt;
  p.Text := 'close';
  p.Threshold := -1;
  p.Max_Keep := 1;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := False;
  p.Want_Det_Png := False;
  p.Want_Overlay := False;
  p.Session_Mode := C_Sam3_Session_Close;
  p.Session_ID := FSid;
  Log('session close: requesting id=' + IntToStr(FSid));
  if FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout, C_Artifact_Wait,
    job) and job.Ok then
    begin
      FSession_Closed := True;
      Log(Format('session close: ok id=%d (no inference was run)', [FSid]));
    end
  else
    Log('session close: failed (the result is unaffected): ' + FClient.Last_Error);
end;

procedure T327MaskIntersectForm.Diff_Worker;
var
  mask_a, mask_b, sheet: TMRaster;
  t0: UInt64;
  x, y, w, h: Integer;
  ca, cb: Byte;
  both, only_a, only_b, inter, union_, area_a, area_b: Int64;
  err: string;
  cached_a: Boolean;
  save_ok: Boolean;
begin
  err := '';
  t0 := GetTickCount64;

  { A first, so the session is the one A opened; A pays for the encode, B rides
    on the cache.  Each call reports its own time and its own cache flag - the FMX
    demo shared one field between the two calls. }
  mask_a := Segment_One(FA_Text, FTime_A, cached_a);
  if mask_a = nil then
    begin
      FTotal_Ms := Int64(GetTickCount64 - t0);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  FArea_A := 0;
  FArea_B := 0;
  mask_b := Segment_One(FB_Text, FTime_B, FCached_B);
  if mask_b = nil then
    begin
      FTotal_Ms := Int64(GetTickCount64 - t0);
      DisposeObject([mask_a]);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  if (mask_a.Width <> FSource.Width) or (mask_a.Height <> FSource.Height) then
    Log(Format('note: the mask is %dx%d while the photo is %dx%d; measuring on ' +
      'the mask', [mask_a.Width, mask_a.Height, FSource.Width, FSource.Height]));

  w := mask_a.Width;
  h := mask_a.Height;
  if (mask_b.Width <> w) or (mask_b.Height <> h) then
    begin
      Log(Format('the two masks differ in size (%dx%d vs %dx%d), no pixel ' +
        'comparison possible', [w, h, mask_b.Width, mask_b.Height]));
      DisposeObject([mask_a, mask_b]);
      FTotal_Ms := Int64(GetTickCount64 - t0);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  sheet := NewRaster();
  sheet.SetSize(w, h, RColor(0, 0, 0));

  inter := 0;
  union_ := 0;
  area_a := 0;
  area_b := 0;
  both := 0;
  only_a := 0;
  only_b := 0;

  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      begin
        ca := mask_a.PixelRed[x, y];
        cb := mask_b.PixelRed[x, y];
        if ca >= 128 then
          Inc(area_a);
        if cb >= 128 then
          Inc(area_b);
        if (ca >= 128) or (cb >= 128) then
          Inc(union_);
        if (ca >= 128) and (cb >= 128) then
          Inc(inter);

        { Dimmed photo underneath, so the eye can tell where the three colour
          bands sit on the subject rather than on a flat black field. }
        if (ca >= 128) and (cb >= 128) then
          begin
            Inc(both);
            sheet.PixelDirect[x, y] := RColor(255, 205, 90, 255);
          end
        else if ca >= 128 then
          begin
            Inc(only_a);
            sheet.PixelDirect[x, y] := RColor(255, 92, 70, 255);
          end
        else if cb >= 128 then
          begin
            Inc(only_b);
            sheet.PixelDirect[x, y] := RColor(96, 158, 255, 255);
          end
        else
          sheet.PixelDirect[x, y] := RColor(FSource.PixelRed[x, y] div 3,
            FSource.PixelGreen[x, y] div 3, FSource.PixelBlue[x, y] div 3, 255);
      end;

  FArea_A := area_a;
  FArea_B := area_b;
  FInter := inter;
  FUnion := union_;
  if union_ > 0 then
    FIoU := inter / union_
  else
    FIoU := 0;

  Close_Session;

  { SaveToPNGFile is a procedure that raises on failure, not a function: the three
    saves go through one guarded block, and the "saved" line is only printed when
    all three files really landed. }
  save_ok := True;
  try
    mask_a.SaveToPNGFile(Sam3SideFile('_mask_a.png'));
    mask_b.SaveToPNGFile(Sam3SideFile('_mask_b.png'));
    sheet.SaveToPNGFile(Sam3SideFile('_regions.png'));
  except
    on e: Exception do
      begin
        save_ok := False;
        Log('saving the region pictures failed: ' + e.Message);
      end;
  end;
  if save_ok then
    Log('regions saved: ' + C_Png_File + ' (+ mask_a / mask_b)');

  DisposeObject([mask_a, mask_b]);
  FTotal_Ms := Int64(GetTickCount64 - t0);
  FRan := True;

  Log(Format('done: A=%d px B=%d px inter=%d union=%d IoU=%.4f only_a=%d ' +
    'only_b=%d both=%d', [FArea_A, FArea_B, FInter, FUnion, FIoU, only_a,
    only_b, both]));

  FWorker_Preview := sheet;
  FWorker_Done := True;
end;

procedure T327MaskIntersectForm.glResultRender(Sender: TObject);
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

procedure T327MaskIntersectForm.Timer1Timer(Sender: TObject);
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
      Set_Status(Format('服务就绪 - A="%s" B="%s"', [FA_Text, FB_Text]));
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
      Show_Table;
      Set_Status(Format('完成：IoU %.4f，交集 %d px', [FIoU, FInter]));
      glResult.InvalidateGL;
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

procedure T327MaskIntersectForm.Save_Exit_Files;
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
        json.Add(Format('  "prompt_a": "%s",', [FA_Text]));
        json.Add(Format('  "prompt_b": "%s",', [FB_Text]));
        json.Add(Format('  "area_a": %d,', [FArea_A]));
        json.Add(Format('  "area_b": %d,', [FArea_B]));
        json.Add(Format('  "intersection": %d,', [FInter]));
        json.Add(Format('  "union": %d,', [FUnion]));
        json.Add(Format('  "iou": %.4f,', [FIoU]));
        json.Add(Format('  "a_inside_b": %.4f,', [FInter / Max(1, FArea_A)]));
        json.Add(Format('  "b_inside_a": %.4f,', [FInter / Max(1, FArea_B)]));
        json.Add(Format('  "time_a_ms": %d,', [FTime_A]));
        json.Add(Format('  "time_b_ms": %d,', [FTime_B]));
        json.Add(Format('  "b_cached": %s,', [Str_Bool(FCached_B)]));
        json.Add(Format('  "session_id": %d,', [FSid]));
        json.Add(Format('  "session_closed": %s,', [Str_Bool(FSession_Closed)]));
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
  Log('=== demo _327 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
