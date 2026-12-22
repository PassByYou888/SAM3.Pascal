unit _327_Sam3_Mask_Intersect_Frm;

{ ******************************************************************************
  Demo _327 - two concepts, two masks, one set diagram.

  What it shows
    1. One session, two prompts (for example "person" and "hair"). The second
       call reuses the encoded image, so only the text branch runs again.
    2. Both masks are compared pixel by pixel: intersection, union, IoU, and the
       share of each concept that sits inside the other. That answers questions
       like "is the hair really inside the person", which a single score cannot.
    3. The picture colours the three regions: only A, only B, both. Overlaps that
       are supposed to exist show up as one colour band, and overlaps that are
       not show up as noise.

  Why it matters
    Multi concept extraction needs a relationship check, not two independent
    masks. IoU between a part and its whole is a cheap invariant: if "hair"
    claims area outside "person", one of the two prompts is drifting.

  Command line
    _327_Sam3_Mask_Intersect.exe                        interactive
    _327_Sam3_Mask_Intersect.exe --auto                 person / hair
    _327_Sam3_Mask_Intersect.exe --auto=person|hair    any pair, separated by |
  ****************************************************************************** }

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.SyncObjs, System.IOUtils, System.Diagnostics, System.Math,
  {$IFDEF MSWINDOWS}Windows,{$ENDIF}
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.StdCtrls,
  FMX.Edit, FMX.Memo, FMX.Memo.Types, FMX.Objects, FMX.Controls.Presentation,
  FMX.ScrollBox, FMX.Platform, FMX.Platform.Win,

  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.DrawEngine, Z.MemoryRaster,
  Z.DrawEngine.SlowFMX,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.FMX;

type
  T_327_Sam3_Mask_Intersect_Form = class(TForm)
    PanelTop: TPanel;
    LblWords: TLabel;
    EdWords: TEdit;
    LblWords2: TLabel;
    EdWords2: TEdit;
    BtnRun: TButton;
    LblStatus: TLabel;
    MemoIntro: TMemo;
    PanelLog: TPanel;
    MemoLog: TMemo;
    PanelResult: TPanel;
    BoxResult: TPaintBox;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure BtnRunClick(Sender: TObject);
    procedure BoxResultPaint(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAuto_A: string;
    FAuto_B: string;
    FDraw: TDrawEngineInterface_FMX;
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
    FClosed: Boolean;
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
    FLog_Lock: TCriticalSection;
    FLog_Buffer: TStringList;
    FLog_File: TStringList;
    FLog_Path: string;
    FShot_Path: string;
    FImage_Path: string;
    FJson_Path: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Diff_Worker;
    function Segment_One(const Text_: string): TMRaster;
    procedure Close_Session;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _327_Sam3_Mask_Intersect_Form: T_327_Sam3_Mask_Intersect_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_327_Sam3_Mask_Intersect';
  C_Data_File     = '_327_Sam3_Mask_Intersect_data.jpg';
  C_Log_File      = '_327_Sam3_Mask_Intersect_run.log';
  C_Shot_File     = '_327_Sam3_Mask_Intersect_screen.png';
  C_Json_File     = '_327_Sam3_Mask_Intersect_result.json';
  C_Png_File      = '_327_Sam3_Mask_Intersect_regions.png';
  C_Mask_A_File   = '_327_Sam3_Mask_Intersect_mask_a.png';
  C_Mask_B_File   = '_327_Sam3_Mask_Intersect_mask_b.png';
  C_Thr_Ladder    : array[0..1] of Single = (0.20, 0.08);
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;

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

procedure T_327_Sam3_Mask_Intersect_Form.Log(const S: string);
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
    end;
  finally
    FLog_Lock.Leave;
  end;
end;

procedure T_327_Sam3_Mask_Intersect_Form.Flush_Log_To_Memo;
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

procedure T_327_Sam3_Mask_Intersect_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_327_Sam3_Mask_Intersect_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：一个会话里跑两个提示词（如 person / hair），把两张掩膜逐像素求交并集，算出 IoU 与互相包含比例。');
    MemoIntro.Lines.Add('为什么要看：两个独立掩膜不等于两个概念的关系。把「hair 有没有落到 person 外面」量化出来，才叫验证。');
    MemoIntro.Lines.Add('怎么看：红色只属于 A，蓝色只属于 B，琥珀色是两者重叠；背景压暗，方便看边缘差。');
    MemoIntro.Lines.Add('会话复用：第二次请求命中缓存，视觉编码不重算，所以 B 明显更快。');
    MemoIntro.Lines.Add('产物：regions.png 三色图 + 两张原始掩膜 + 结果 JSON + 截图。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_327_Sam3_Mask_Intersect_Form.Show_Table;
var
  total_px: Int64;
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
    MemoIntro.Lines.Add(Format('A "%s"  %d px (%.2f%%)    B "%s"  %d px (%.2f%%)',
      [FA_Text, FArea_A, FArea_A * 100.0 / total_px, FB_Text, FArea_B,
       FArea_B * 100.0 / total_px]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add(Format('交集 A∩B : %d px   占 A %.2f%%   占 B %.2f%%', [FInter,
      FInter * 100.0 / Max(1, FArea_A), FInter * 100.0 / Max(1, FArea_B)]));
    MemoIntro.Lines.Add(Format('并集 A∪B : %d px', [FUnion]));
    MemoIntro.Lines.Add(Format('IoU      : %.4f', [FIoU]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add(Format('耗时     : A %d ms / B %d ms（B 缓存命中=%s）/ 总计 %d ms',
      [FTime_A, FTime_B, Str_Bool(FCached_B), FTotal_Ms]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('读法：零件对整体时，交集/整体（占 A）应接近 100%，交集/零件（占 B）表示零件有多少落在整体里；');
    MemoIntro.Lines.Add('IoU 很低而占 A 很高，说明 B 是 A 的真子集；两边都掉，说明两个提示词指向了不同对象。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_327_Sam3_Mask_Intersect_Form.FormCreate(Sender: TObject);
var
  arg, pair: string;
  i, p: Integer;
begin
  FLog_Lock := TCriticalSection.Create;
  FLog_Buffer := TStringList.Create;
  FLog_File := TStringList.Create;
  FLog_File.LineBreak := #13#10;

  FLog_Path := Demo_Dir + C_Log_File;
  FShot_Path := Demo_Dir + C_Shot_File;
  FImage_Path := Demo_Dir + C_Data_File;
  FJson_Path := Demo_Dir + C_Json_File;

  FAuto := False;
  FAuto_A := 'person';
  FAuto_B := 'hair';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if (Length(arg) > 7) and SameText(Copy(arg, 1, 7), '--auto=') then
        begin
          FAuto := True;
          pair := Copy(arg, Length('--auto=') + 1, MaxInt);
          p := Pos('|', pair);
          if p > 0 then
            begin
              FAuto_A := Trim(Copy(pair, 1, p - 1));
              FAuto_B := Trim(Copy(pair, p + 1, MaxInt));
            end
          else
            FAuto_A := pair;
        end;
    end;
  if FAuto_A = '' then
    FAuto_A := 'person';
  if FAuto_B = '' then
    FAuto_B := 'hair';
  EdWords.Text := FAuto_A;
  EdWords2.Text := FAuto_B;
  FA_Text := Trim(EdWords.Text);
  FB_Text := Trim(EdWords2.Text);

  FRan := False;
  FArea_A := 0;
  FArea_B := 0;
  FInter := 0;
  FUnion := 0;
  FIoU := 0;
  FTime_A := 0;
  FTime_B := 0;
  FCached_B := False;
  FTotal_Ms := 0;

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_327_intersect_client');

  Show_Intro;
  Log('=== 演示 _327  SAM3 双概念掩膜求交 ===');
  Log('演示作用    : 同会话跑两个提示词，逐像素比较两张掩膜，给 IoU 与互相包含比例');
  Log('操作        : 填两个英文提示词 → 点「开始对比」；--auto=A|B 无人值守跑完退出');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log(Format('提示词      : A="%s"  B="%s"', [FA_Text, FB_Text]));
  Log('自动模式    : ' + Str_Bool(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_327_Sam3_Mask_Intersect_Form.FormClose(Sender: TObject;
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
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);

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

procedure T_327_Sam3_Mask_Intersect_Form.Load_Source_Image;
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

procedure T_327_Sam3_Mask_Intersect_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_327_Sam3_Mask_Intersect_Form.Boot_Worker;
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

procedure T_327_Sam3_Mask_Intersect_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_327_Sam3_Mask_Intersect_Form.Start_Run;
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

  FA_Text := Trim(EdWords.Text);
  FB_Text := Trim(EdWords2.Text);
  if (FA_Text = '') or (FB_Text = '') then
    begin
      Set_Status('两个提示词都要填，例如 person 和 hair');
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
  Set_Status('正在对比两个概念的掩膜...');
  Log(Format('请求: A="%s" → B="%s"，同一会话', [FA_Text, FB_Text]));
  TCompute.RunM_NP(Diff_Worker);
end;

{ Runs one text prompt inside the shared session and returns its first mask
  raster. The caller owns the result. }
function T_327_Sam3_Mask_Intersect_Form.Segment_One(
  const Text_: string): TMRaster;
var
  p: TSam3_Rich_Prompt;
  job: TSam3_Job;
  sw: TStopwatch;
  ok: Boolean;
  err: string;
  mi, i: Integer;
begin
  Result := nil;
  err := '';
  sw := TStopwatch.StartNew;

  { A weak concept such as "hair" often falls under the default text
    threshold 0.5, so try a ladder and keep the first one that yields a mask. }
  for i := 0 to High(C_Thr_Ladder) do
    begin
      p := Sam3_Default_Rich_Prompt;
      p.Text := Text_;
      p.Threshold := C_Thr_Ladder[i];
      p.Max_Keep := 1;
      p.Want_Semantic := False;
      p.Want_Detection_Masks := True;
      p.Want_Det_Png := True;
      p.Want_Overlay := False;
      p.Session_Mode := C_Sam3_Session_Open;
      p.Session_ID := FSid;   { 0 on the first call, the server assigns one }

      ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
        C_Artifact_Wait, job);

      if not ok then
        begin
          Log('传输失败 (' + Text_ + '): ' + FClient.Last_Error);
          FTime_B := sw.ElapsedMilliseconds;
          Exit;
        end;
      if not job.Ok then
        begin
          Log('服务错误 (' + Text_ + '): ' + job.Error_);
          FTime_B := sw.ElapsedMilliseconds;
          Exit;
        end;

      if job.Session_ID <> 0 then
        FSid := job.Session_ID;
      FCached_B := job.Cached;

      mi := job.Find_Detection_Mask(0);
      if mi >= 0 then
        begin
          Result := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
          if Result = nil then
            Log('掩膜解码失败 (' + Text_ + '): ' + err)
          else
            Log(Format('%s: 阈值 %.2f，掩膜 %dx%d，presence %.4f，耗时 %d ms，cached=%s',
              [Text_, p.Threshold, Result.Width, Result.Height, job.Presence,
               sw.ElapsedMilliseconds, Str_Bool(job.Cached)]));
          Break;
        end;

      Log(Format('%s: 阈值 %.2f 没有掩膜（presence %.4f），降阈值重试',
        [Text_, p.Threshold, job.Presence]));
    end;

  FTime_B := sw.ElapsedMilliseconds;
end;

procedure T_327_Sam3_Mask_Intersect_Form.Close_Session;
var
  p: TSam3_Rich_Prompt;
  job: TSam3_Job;
begin
  FClosed := True;
  if FSid = 0 then
    begin
      Log('没有分配会话号，无需关闭');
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
  if FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job) and job.Ok then
    Log(Format('会话 %d 已显式关闭（关闭请求不跑推理，开销接近 0）', [FSid]))
  else
    Log('关闭会话失败（不影响结果）: ' + FClient.Last_Error);
end;

procedure T_327_Sam3_Mask_Intersect_Form.Diff_Worker;
var
  mask_a, mask_b, canvas: TMRaster;
  sw: TStopwatch;
  x, y, w, h: Integer;
  ca, cb: Byte;
  both, only_a, only_b, inter, union_, area_a, area_b: Int64;
  c: TRColor;
  r, g, b: Byte;
  err: string;
begin
  err := '';
  sw := TStopwatch.StartNew;

  mask_a := Segment_One(FA_Text);
  FTime_A := FTime_B;
  if mask_a = nil then
    begin
      FTotal_Ms := sw.ElapsedMilliseconds;
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;
  FArea_A := 0;
  FArea_B := 0;
  mask_b := Segment_One(FB_Text);
  if mask_b = nil then
    begin
      FTotal_Ms := sw.ElapsedMilliseconds;
      DisposeObject([mask_a]);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  if (mask_a.Width <> FSource.Width) or (mask_a.Height <> FSource.Height) then
    Log('注意: 掩膜尺寸与原图不一致，按掩膜尺寸统计');

  w := mask_a.Width;
  h := mask_a.Height;
  if (mask_b.Width <> w) or (mask_b.Height <> h) then
    begin
      Log('两张掩膜尺寸不一致，无法逐像素比较');
      DisposeObject([mask_a, mask_b]);
      FTotal_Ms := sw.ElapsedMilliseconds;
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  canvas := NewRaster;
  canvas.SetSize(w, h, RColor(0, 0, 0));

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

        c := FSource.PixelDirect[x, y];
        r := ((c shr 16) and $FF) div 3;
        g := ((c shr 8) and $FF) div 3;
        b := (c and $FF) div 3;

        if (ca >= 128) and (cb >= 128) then
          begin
            Inc(both);
            canvas.PixelDirect[x, y] := RColor(255, 205, 90, 255);
          end
        else if ca >= 128 then
          begin
            Inc(only_a);
            canvas.PixelDirect[x, y] := RColor(255, 92, 70, 255);
          end
        else if cb >= 128 then
          begin
            Inc(only_b);
            canvas.PixelDirect[x, y] := RColor(96, 158, 255, 255);
          end
        else
          canvas.PixelDirect[x, y] := RColor(r, g, b, 255);
      end;

  FArea_A := area_a;
  FArea_B := area_b;
  FInter := inter;
  FUnion := union_;
  if union_ > 0 then
    FIoU := inter / union_
  else
    FIoU := 0;

  { The session is closed with an explicit close request (session_mode = 2).
    The server drops the cached image and answers without running inference. }
  Close_Session;

  try
    mask_a.SaveToPNGFile(Demo_Dir + C_Mask_A_File);
    mask_b.SaveToPNGFile(Demo_Dir + C_Mask_B_File);
    canvas.SaveToPNGFile(Demo_Dir + C_Png_File);
    Log('三色区域图已保存: ' + C_Png_File);
  except
    on e: Exception do
      Log('区域图保存失败: ' + e.Message);
  end;

  DisposeObject([mask_a, mask_b]);
  FTotal_Ms := sw.ElapsedMilliseconds;
  FRan := True;

  Log(Format('完成: A=%d px B=%d px 交=%d 并=%d IoU=%.4f 仅A=%d 仅B=%d 共有=%d',
    [FArea_A, FArea_B, FInter, FUnion, FIoU, only_a, only_b, both]));

  FWorker_Preview := canvas;
  FWorker_Done := True;
end;

procedure T_327_Sam3_Mask_Intersect_Form.Draw_One(Box: TPaintBox;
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

procedure T_327_Sam3_Mask_Intersect_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_327_Sam3_Mask_Intersect_Form.Timer1Timer(Sender: TObject);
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
      BoxResult.Repaint;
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

procedure T_327_Sam3_Mask_Intersect_Form.Save_Exit_Files;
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
        json.Add(Format('  "total_ms": %d', [FTotal_Ms]));
        json.Add('}');
        try
          json.SaveToFile(FJson_Path, TEncoding.UTF8);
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
  Log('=== 演示 _327 结束 ===');
end;

end.
