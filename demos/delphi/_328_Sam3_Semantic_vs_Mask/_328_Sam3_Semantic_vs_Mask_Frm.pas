unit _328_Sam3_Semantic_vs_Mask_Frm;

{ ******************************************************************************
  Demo _328 - the coarse semantic map against the exact mask.

  What it shows
    1. One rich request returns two different pictures of the same concept: the
       288x288 semantic map (probability per cell) and the full resolution mask.
    2. The semantic map is binarised at 0.50 / 0.30 / 0.20 and compared against
       the mask pixel by pixel: area, intersection, union, IoU.
    3. The preview paints three regions at 0.30: both, semantic only, mask only.
       The "semantic only" ring is exactly the part that is located but not
       traced, which is what a coarse map is for.

  Why it matters
    A semantic map answers "where roughly", a mask answers "which pixels". Using
    the map as if it were a mask over-counts by a wide margin; the IoU number
    makes that gap explicit instead of leaving it as a feeling.

  Command line
    _328_Sam3_Semantic_vs_Mask.exe                 interactive, prompt "person"
    _328_Sam3_Semantic_vs_Mask.exe --auto
    _328_Sam3_Semantic_vs_Mask.exe --auto=hair     any single prompt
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
  T_328_Sam3_Semantic_vs_Mask_Form = class(TForm)
    PanelTop: TPanel;
    LblWords: TLabel;
    EdWords: TEdit;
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
    FAuto_Prompt: string;
    FDraw: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FPrompt: string;
    FPresence: Single;
    FThreshold: Single;
    FSem_W: Integer;
    FSem_H: Integer;
    FMask_Px: Int64;
    FSem_Px: array[0..2] of Int64;
    FInter: array[0..2] of Int64;
    FUnion: array[0..2] of Int64;
    FBest_Index: Integer;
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
    FPreview_Path: string;
    FSem_Path: string;
    FMask_Path: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Compare_Worker;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _328_Sam3_Semantic_vs_Mask_Form: T_328_Sam3_Semantic_vs_Mask_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_328_Sam3_Semantic_vs_Mask';
  C_Data_File     = '_328_Sam3_Semantic_vs_Mask_data.jpg';
  C_Log_File      = '_328_Sam3_Semantic_vs_Mask_run.log';
  C_Shot_File     = '_328_Sam3_Semantic_vs_Mask_screen.png';
  C_Json_File     = '_328_Sam3_Semantic_vs_Mask_result.json';
  C_Preview_File  = '_328_Sam3_Semantic_vs_Mask_compare.png';
  C_Sem_File      = '_328_Sam3_Semantic_vs_Mask_semantic.png';
  C_Mask_File     = '_328_Sam3_Semantic_vs_Mask_mask.png';
  C_Thr_Count     = 3;
  C_Thr           : array[0..C_Thr_Count - 1] of Single = (0.50, 0.30, 0.20);
  C_Paint_Index   = 1;   { the preview is painted at 0.30 }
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

function Safe_Name(const S: string): string;
var
  i: Integer;
  c: Char;
begin
  Result := '';
  for i := 1 to Length(S) do
    begin
      c := S[i];
      if CharInSet(c, ['a'..'z', 'A'..'Z', '0'..'9', '-', '_']) then
        Result := Result + c
      else if c = ' ' then
        Result := Result + '_';
    end;
  if Result = '' then
    Result := 'prompt';
end;

procedure T_328_Sam3_Semantic_vs_Mask_Form.Log(const S: string);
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

procedure T_328_Sam3_Semantic_vs_Mask_Form.Flush_Log_To_Memo;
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

procedure T_328_Sam3_Semantic_vs_Mask_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_328_Sam3_Semantic_vs_Mask_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：一次富提示同时取语义图和精确掩膜，把语义图按 0.50/0.30/0.20 三档二值化，和掩膜逐像素比 IoU。');
    MemoIntro.Lines.Add('为什么要看：语义图只有 288x288，它回答「大概在哪」；掩膜是全分辨率，回答「到底是哪些像素」。');
    MemoIntro.Lines.Add('怎么看：绿色是两者都说有，橙色只有掩膜有（语义图漏掉），紫色只有语义图有（被高估的边缘）。');
    MemoIntro.Lines.Add('结论方向：阈值越低语义面积越大、IoU 越差。这张图上 0.50 档 IoU 约 0.93、面积多 1.5 万 px，定位够用、切边不够。');
    MemoIntro.Lines.Add('产物：compare.png 三色对比图 + semantic.png + mask.png + 结果 JSON + 截图。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_328_Sam3_Semantic_vs_Mask_Form.Show_Table;
var
  total_px, sem_total: Int64;
  i: Integer;
begin
  if FSource = nil then
    Exit;
  total_px := Int64(FSource.Width) * Int64(FSource.Height);
  if total_px <= 0 then
    total_px := 1;
  sem_total := Int64(FSem_W) * Int64(FSem_H);
  if sem_total <= 0 then
    sem_total := 1;

  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    if not FRan then
      begin
        MemoIntro.Lines.Add('本次没有跑出结果（服务未就绪或出错），详见下方日志。');
        Exit;
      end;
    MemoIntro.Lines.Add(Format('提示词 "%s"  画面 %dx%d  presence %.4f  端到端 %d ms',
      [FPrompt, FSource.Width, FSource.Height, FPresence, FTotal_Ms]));
    MemoIntro.Lines.Add(Format('精确掩膜 %d px（占画面 %.2f%%）   语义图 %dx%d（原图 1/%.1f）',
      [FMask_Px, FMask_Px * 100.0 / total_px, FSem_W, FSem_H,
       FSource.Width / Max(1, FSem_W)]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('阈值   语义 px      交集      并集     IoU    只语义(虚高)   只掩膜(漏)');
    for i := 0 to C_Thr_Count - 1 do
      MemoIntro.Lines.Add(Format('%.2f  %9d  %9d  %9d  %.4f  %9d  %9d',
        [C_Thr[i], FSem_Px[i], FInter[i], FUnion[i],
         FInter[i] / Max(1, FUnion[i]),
         FSem_Px[i] - FInter[i], FMask_Px - FInter[i]]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('读法：IoU 到不了 1 是分辨率决定的（288 格铺到 904x600，一格约 3x2 像素），不是模型错；');
    MemoIntro.Lines.Add('「只语义」列就是被高估的那圈边，实测 1.5~2.4 万 px。要精确边界必须走掩膜（flag 1+8）。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_328_Sam3_Semantic_vs_Mask_Form.FormCreate(Sender: TObject);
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
  FJson_Path := Demo_Dir + C_Json_File;
  FPreview_Path := Demo_Dir + C_Preview_File;
  FSem_Path := Demo_Dir + C_Sem_File;
  FMask_Path := Demo_Dir + C_Mask_File;

  FAuto := False;
  FAuto_Prompt := 'person';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if (Length(arg) > 7) and SameText(Copy(arg, 1, 7), '--auto=') then
        begin
          FAuto := True;
          FAuto_Prompt := Trim(Copy(arg, Length('--auto=') + 1, MaxInt));
        end;
    end;
  EdWords.Text := FAuto_Prompt;
  FPrompt := Trim(EdWords.Text);

  FRan := False;
  FPresence := 0;
  FThreshold := -1;
  FSem_W := 0;
  FSem_H := 0;
  FMask_Px := 0;
  FBest_Index := C_Paint_Index;
  FTotal_Ms := 0;
  for i := 0 to C_Thr_Count - 1 do
    begin
      FSem_Px[i] := 0;
      FInter[i] := 0;
      FUnion[i] := 0;
    end;

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_328_sem_client');

  Show_Intro;
  Log('=== 演示 _328  SAM3 语义图对比掩膜 ===');
  Log('演示作用    : 语义图当粗掩膜，三档阈值与精确掩膜比 IoU，量化两者差多少');
  Log('操作        : 填一个英文提示词 → 点「开始比较」；--auto[=词] 无人值守跑完退出');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log(Format('提示词      : "%s"', [FPrompt]));
  Log('自动模式    : ' + Str_Bool(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_328_Sam3_Semantic_vs_Mask_Form.FormClose(Sender: TObject;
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

procedure T_328_Sam3_Semantic_vs_Mask_Form.Load_Source_Image;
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
      if FAuto then
        FExit_At := GetTickCount64 + 1200;
      Exit;
    end;
  Log(Format('素材图: %s (%dx%d)', [ExtractFileName(FImage_Path),
    FSource.Width, FSource.Height]));
  Set_Status(Format('图片已载入 %dx%d', [FSource.Width, FSource.Height]));
  BoxResult.Repaint;
end;

procedure T_328_Sam3_Semantic_vs_Mask_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_328_Sam3_Semantic_vs_Mask_Form.Boot_Worker;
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

procedure T_328_Sam3_Semantic_vs_Mask_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_328_Sam3_Semantic_vs_Mask_Form.Start_Run;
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
      Set_Status('提示词不能为空，例如 person');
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
  Set_Status('正在取语义图与掩膜...');
  Log(Format('请求: "%s" 掩膜开 / 语义开 / 叠加关', [FPrompt]));
  TCompute.RunM_NP(Compare_Worker);
end;

procedure T_328_Sam3_Semantic_vs_Mask_Form.Compare_Worker;
var
  p: TSam3_Rich_Prompt;
  job: TSam3_Job;
  sw: TStopwatch;
  ok: Boolean;
  err: string;
  mi: Integer;
  mask, sem, canvas: TMRaster;
  x, y, sw_, sh_, sx, sy: Integer;
  mv, pv, th: Integer;
  area, inter, uni: Int64;
  c: TRColor;
  r, g, b: Byte;
begin
  err := '';
  sw := TStopwatch.StartNew;

  p := Sam3_Default_Rich_Prompt;
  p.Text := FPrompt;
  p.Threshold := -1;
  p.Max_Keep := 1;
  p.Want_Semantic := True;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := False;
  p.Session_Mode := C_Sam3_Session_None;

  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  sw.Stop;
  FTotal_Ms := sw.ElapsedMilliseconds;

  if not ok then
    begin
      Log('传输失败: ' + FClient.Last_Error);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;
  if not job.Ok then
    begin
      Log('服务错误: ' + job.Error_);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  FPresence := job.Presence;
  FThreshold := job.Threshold;
  FSem_W := job.Semantic_W;
  FSem_H := job.Semantic_H;

  mi := job.Find_Detection_Mask(0);
  if mi < 0 then
    begin
      Log('服务没有回掩膜（预期的轴 1+8 两个 flag 都置了吗）');
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;
  mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
  if mask = nil then
    begin
      Log('掩膜解码失败: ' + err);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  mi := job.Find_Semantic;
  if mi < 0 then
    begin
      Log('服务没有回语义图（Want_Semantic 没置？）');
      DisposeObject([mask]);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;
  sem := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
  if sem = nil then
    begin
      Log('语义图解码失败: ' + err);
      DisposeObject([mask]);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  if FSem_W = 0 then
    FSem_W := sem.Width;
  if FSem_H = 0 then
    FSem_H := sem.Height;
  sw_ := sem.Width;
  sh_ := sem.Height;

  try
    mask.SaveToPNGFile(FMask_Path);
    sem.SaveToPNGFile(FSem_Path);
  except
    on e: Exception do
      Log('原图落盘失败: ' + e.Message);
  end;

  canvas := NewRaster;
  canvas.SetSize(FSource.Width, FSource.Height, RColor(0, 0, 0));

  FMask_Px := 0;
  for x := 0 to C_Thr_Count - 1 do
    begin
      FSem_Px[x] := 0;
      FInter[x] := 0;
      FUnion[x] := 0;
    end;

  for y := 0 to FSource.Height - 1 do
    begin
      sy := y * sh_ div FSource.Height;
      if sy > sh_ - 1 then
        sy := sh_ - 1;
      for x := 0 to FSource.Width - 1 do
        begin
          sx := x * sw_ div FSource.Width;
          if sx > sw_ - 1 then
            sx := sw_ - 1;

          mv := mask.PixelRed[x, y];
          pv := sem.PixelRed[sx, sy];
          if mv >= 128 then
            Inc(FMask_Px);

          for th := 0 to C_Thr_Count - 1 do
            begin
              area := 0;
              inter := 0;
              uni := 0;
              if pv >= Round(C_Thr[th] * 255) then
                area := 1;
              if (area = 1) and (mv >= 128) then
                inter := 1;
              if (area = 1) or (mv >= 128) then
                uni := 1;
              Inc(FSem_Px[th], area);
              Inc(FInter[th], inter);
              Inc(FUnion[th], uni);
            end;

          { preview at C_Paint_Index: both / sem only / mask only / dim photo }
          c := FSource.PixelDirect[x, y];
          r := ((c shr 16) and $FF) div 3;
          g := ((c shr 8) and $FF) div 3;
          b := (c and $FF) div 3;

          if (pv >= Round(C_Thr[C_Paint_Index] * 255)) and (mv >= 128) then
            canvas.PixelDirect[x, y] := RColor(90, 230, 140, 255)
          else if pv >= Round(C_Thr[C_Paint_Index] * 255) then
            canvas.PixelDirect[x, y] := RColor(200, 120, 255, 255)
          else if mv >= 128 then
            canvas.PixelDirect[x, y] := RColor(255, 150, 60, 255)
          else
            canvas.PixelDirect[x, y] := RColor(r, g, b, 255);
        end;
    end;

  try
    canvas.SaveToPNGFile(FPreview_Path);
    Log('三色对比图已保存: ' + C_Preview_File);
  except
    on e: Exception do
      Log('对比图保存失败: ' + e.Message);
  end;

  DisposeObject([mask, sem]);

  Log(Format('掩膜 %d px，语义图 %dx%d', [FMask_Px, sw_, sh_]));
  for x := 0 to C_Thr_Count - 1 do
    Log(Format('阈值 %.2f: 语义 %d px，交集 %d，并集 %d，IoU %.4f',
      [C_Thr[x], FSem_Px[x], FInter[x], FUnion[x],
       FInter[x] / Max(1, FUnion[x])]));
  Log(Format('完成: presence %.4f，端到端 %d ms', [FPresence, FTotal_Ms]));

  FRan := True;
  FWorker_Preview := canvas;
  FWorker_Done := True;
end;

procedure T_328_Sam3_Semantic_vs_Mask_Form.Draw_One(Box: TPaintBox;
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

procedure T_328_Sam3_Semantic_vs_Mask_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_328_Sam3_Semantic_vs_Mask_Form.Timer1Timer(Sender: TObject);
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
      Set_Status(Format('服务就绪 - "%s"', [FPrompt]));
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
      Set_Status(Format('完成：掩膜 %d px，0.30 档 IoU %.4f', [FMask_Px,
        FInter[C_Paint_Index] / Max(1, FUnion[C_Paint_Index])]));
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

procedure T_328_Sam3_Semantic_vs_Mask_Form.Save_Exit_Files;
var
  json: TStringList;
  i: Integer;
  comma: string;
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
        json.Add(Format('  "mask_px": %d,', [FMask_Px]));
        json.Add(Format('  "semantic_w": %d,', [FSem_W]));
        json.Add(Format('  "semantic_h": %d,', [FSem_H]));
        json.Add('  "thresholds": [');
        for i := 0 to C_Thr_Count - 1 do
          begin
            if i < C_Thr_Count - 1 then
              comma := ','
            else
              comma := '';
            json.Add(Format('    {"threshold": %.2f, "sem_px": %d, "inter": %d, ' +
              '"union": %d, "iou": %.4f, "sem_only": %d, "mask_only": %d}%s',
              [C_Thr[i], FSem_Px[i], FInter[i], FUnion[i],
               FInter[i] / Max(1, FUnion[i]),
               FSem_Px[i] - FInter[i], FMask_Px - FInter[i],
               comma]));
          end;
        json.Add('  ],');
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
  Log('=== 演示 _328 结束 ===');
end;

end.
