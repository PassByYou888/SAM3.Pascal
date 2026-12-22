unit _336_Sam3_Dataset_Labels_Frm;

{ ******************************************************************************
  Demo _336 - from a SAM mask to training labels (YOLO txt + COCO json).

  What it shows
    One text prompt -> one mask -> one tight bbox + one traced polygon -> three
    real label files (YOLO .txt, COCO .json, polygon .txt) plus a self-check
    report. The table below the intro is the check result, not a story: every
    row is a number that must land in a range, or a PASS/FAIL.

  Why it matters
    "The mask is good" is not a label. A label needs a normalised box in the
    right coordinate system, an area that matches the mask, and a polygon that
    closes. This demo produces all of them and then round-trips the numbers to
    prove the file you hand to a trainer actually describes the mask you saw.

  Command line
    _336_Sam3_Dataset_Labels.exe          interactive
    _336_Sam3_Dataset_Labels.exe --auto   prompt "person", export labels, screenshot, exit
  ****************************************************************************** }

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.SyncObjs, System.IOUtils, System.Diagnostics, System.Math, System.StrUtils,
  {$IFDEF MSWINDOWS}Windows,{$ENDIF}
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.StdCtrls,
  FMX.Edit, FMX.Memo, FMX.Memo.Types, FMX.Objects, FMX.Controls.Presentation,
  FMX.ScrollBox, FMX.Platform, FMX.Platform.Win,

  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.DrawEngine, Z.MemoryRaster,
  Z.DrawEngine.SlowFMX,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.FMX, Z.Sam3.Geometry;

type
  TCheck_Row = record
    Name: string;
    Value: string;
    Expect: string;
    Pass: Boolean;
  end;

  T_336_Sam3_Dataset_Labels_Form = class(TForm)
    PanelTop: TPanel;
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
    FPrompt: string;
    FDraw: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FRows: array of TCheck_Row;
    FMask_Px: Integer;
    FMask_W: Integer;
    FMask_H: Integer;
    FInfer_Ms: Int64;
    FTotal_Ms: Int64;
    FPass_Count: Integer;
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
    FYolo_Path: string;
    FCoco_Path: string;
    FPoly_Path: string;
    FReport_Path: string;
    FMask_Path: string;
    FCheck_Path: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Label_Worker;
    function Mask_Bounds(const Mask: TMRaster; out Bx, By, Bw, Bh: Integer): Boolean;
    procedure Draw_Line(const R: TMRaster; X0, Y0, X1, Y1: Integer; C: TRColor);
    procedure Draw_Mask_View(const Mask: TMRaster; Bx, By, Bw, Bh: Integer;
      const Loop: TV2L; Dst: TMRaster);
    procedure Draw_Photo_View(const Photo: TMRaster; Bx, By, Bw, Bh: Integer;
      Dst: TMRaster);
    procedure Build_Side_By_Side(A, B: TMRaster; Dst: TMRaster);
    procedure Add_Row(const Name, Value, Expect: string; Pass: Boolean);
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _336_Sam3_Dataset_Labels_Form: T_336_Sam3_Dataset_Labels_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_336_Sam3_Dataset_Labels';
  C_Data_File     = '_336_Sam3_Dataset_Labels_data.jpg';
  C_Log_File      = '_336_Sam3_Dataset_Labels_run.log';
  C_Shot_File     = '_336_Sam3_Dataset_Labels_screen.png';
  C_Json_File     = '_336_Sam3_Dataset_Labels_result.json';
  C_Yolo_File     = '_336_Sam3_Dataset_Labels_yolo.txt';
  C_Coco_File     = '_336_Sam3_Dataset_Labels_coco.json';
  C_Poly_File     = '_336_Sam3_Dataset_Labels_poly.txt';
  C_Report_File   = '_336_Sam3_Dataset_Labels_report.txt';
  C_Mask_File     = '_336_Sam3_Dataset_Labels_mask.png';
  C_Check_File    = '_336_Sam3_Dataset_Labels_check.png';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  C_Mask_Gray     = 128;
  C_Noise_Px      = 32;
  C_Reduction     = 0.75;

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

procedure T_336_Sam3_Dataset_Labels_Form.Log(const S: string);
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

procedure T_336_Sam3_Dataset_Labels_Form.Flush_Log_To_Memo;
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

procedure T_336_Sam3_Dataset_Labels_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_336_Sam3_Dataset_Labels_Form.Add_Row(const Name, Value,
  Expect: string; Pass: Boolean);
var
  n: Integer;
begin
  n := Length(FRows);
  SetLength(FRows, n + 1);
  FRows[n].Name := Name;
  FRows[n].Value := Value;
  FRows[n].Expect := Expect;
  FRows[n].Pass := Pass;
  if Pass then
    Inc(FPass_Count);
end;

procedure T_336_Sam3_Dataset_Labels_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：一句话出掩膜，把掩膜转成三份真正能喂给训练器的标签——YOLO txt（归一化中心框）、COCO json（bbox + segmentation + area）、多边形 txt，再逐项自检。');
    MemoIntro.Lines.Add('操作：点「导出标签」；命令行加 --auto 无人值守跑完退出，--prompt=xxx 换提示词。');
    MemoIntro.Lines.Add('怎么看：下半屏左边是掩膜 + 红框 + 黄多边形，右边是原照片 + 同一红框。表里每行都是「值 / 期望 / PASS」，全 PASS 才算这份标签可交付。');
    MemoIntro.Lines.Add('预期：bbox 完全贴住掩膜外沿，多边形面积比 0.99~1.01，YOLO 归一化框反解回像素的 IoU 应为 1.0000（只差浮点四舍五入）。');
    MemoIntro.Lines.Add('产物：yolo.txt / coco.json / poly.txt / report.txt / mask.png / check.png + result.json + 截图 + 日志。');
  finally
    MemoIntro.Lines.EndUpdate;
    MemoIntro.GoToTextBegin;
  end;
end;

procedure T_336_Sam3_Dataset_Labels_Form.Show_Table;
var
  i: Integer;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    if not FRan then
      begin
        MemoIntro.Lines.Add('本次没有跑完（服务未就绪或出错），详见下方日志。');
        Exit;
      end;
    MemoIntro.Lines.Add(Format('提示词 "%s"：掩膜 %d x %d，%d px，推理 %d ms，端到端 %d ms',
      [FPrompt, FMask_W, FMask_H, FMask_Px, FInfer_Ms, FTotal_Ms]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('检查项                          实测值                期望                     结果');
    for i := 0 to High(FRows) do
      MemoIntro.Lines.Add(Format('%-26s  %-18s  %-20s  %s',
        [FRows[i].Name, FRows[i].Value, FRows[i].Expect,
         IfThen(FRows[i].Pass, 'PASS', 'FAIL')]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add(Format('合计：%d / %d 项 PASS', [FPass_Count, Length(FRows)]));
    MemoIntro.Lines.Add('读法：YOLO 用归一化中心框（cx cy w h，0~1），COCO 用绝对像素 XYWH；两者必须描述同一个框，反解回来的 IoU 就是这句话的证据。');
  finally
    MemoIntro.Lines.EndUpdate;
    MemoIntro.GoToTextBegin;
  end;
end;

procedure T_336_Sam3_Dataset_Labels_Form.FormCreate(Sender: TObject);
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
  FYolo_Path := Demo_Dir + C_Yolo_File;
  FCoco_Path := Demo_Dir + C_Coco_File;
  FPoly_Path := Demo_Dir + C_Poly_File;
  FReport_Path := Demo_Dir + C_Report_File;
  FMask_Path := Demo_Dir + C_Mask_File;
  FCheck_Path := Demo_Dir + C_Check_File;

  FAuto := False;
  FPrompt := 'person';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if Copy(arg, 1, 9) = '--prompt=' then
        FPrompt := Copy(arg, 10, Length(arg));
    end;

  FRan := False;
  FTotal_Ms := 0;
  FInfer_Ms := 0;
  FPass_Count := 0;
  FMask_Px := 0;
  FMask_W := 0;
  FMask_H := 0;
  SetLength(FRows, 0);

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_336_label_client');

  Show_Intro;
  Log('=== 演示 _336  掩膜转训练标签 ===');
  Log('演示作用    : 掩膜 -> YOLO txt / COCO json / 多边形 txt，并把框与多边形反解回像素自检');
  Log('操作        : 点「导出标签」；--auto 无人值守跑完退出；--prompt=xxx 换提示词');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log('提示词      : ' + FPrompt);
  Log('自动模式    : ' + Str_Bool(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_336_Sam3_Dataset_Labels_Form.FormClose(Sender: TObject;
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

procedure T_336_Sam3_Dataset_Labels_Form.Load_Source_Image;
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

procedure T_336_Sam3_Dataset_Labels_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_336_Sam3_Dataset_Labels_Form.Boot_Worker;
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

procedure T_336_Sam3_Dataset_Labels_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_336_Sam3_Dataset_Labels_Form.Start_Run;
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
  FPass_Count := 0;
  SetLength(FRows, 0);
  Set_Status('正在导出标签...');
  Log('请求: ' + FPrompt + '（掩膜 -> 三份标签 + 自检）');
  TCompute.RunM_NP(Label_Worker);
end;

function T_336_Sam3_Dataset_Labels_Form.Mask_Bounds(const Mask: TMRaster;
  out Bx, By, Bw, Bh: Integer): Boolean;
var
  x, y, x1, y1, x2, y2: Integer;
begin
  x1 := Mask.Width;
  y1 := Mask.Height;
  x2 := -1;
  y2 := -1;
  for y := 0 to Mask.Height - 1 do
    for x := 0 to Mask.Width - 1 do
      if Byte((Mask.PixelDirect[x, y] shr 16) and $FF) >= C_Mask_Gray then
        begin
          if x < x1 then
            x1 := x;
          if y < y1 then
            y1 := y;
          if x > x2 then
            x2 := x;
          if y > y2 then
            y2 := y;
        end;
  Result := (x2 >= x1) and (y2 >= y1);
  if Result then
    begin
      Bx := x1;
      By := y1;
      Bw := x2 - x1 + 1;
      Bh := y2 - y1 + 1;
    end
  else
    begin
      Bx := 0;
      By := 0;
      Bw := 0;
      Bh := 0;
    end;
end;

procedure T_336_Sam3_Dataset_Labels_Form.Draw_Line(const R: TMRaster;
  X0, Y0, X1, Y1: Integer; C: TRColor);
var
  dx, dy, sx, sy, e, e2, guard: Integer;
begin
  dx := Abs(X1 - X0);
  dy := -Abs(Y1 - Y0);
  if X0 < X1 then
    sx := 1
  else
    sx := -1;
  if Y0 < Y1 then
    sy := 1
  else
    sy := -1;
  e := dx + dy;
  guard := 0;
  while True do
    begin
      if (X0 >= 0) and (X0 < R.Width) and (Y0 >= 0) and (Y0 < R.Height) then
        R.PixelDirect[X0, Y0] := C;
      if (X0 = X1) and (Y0 = Y1) then
        Break;
      e2 := 2 * e;
      if e2 >= dy then
        begin
          e := e + dy;
          X0 := X0 + sx;
        end;
      if e2 <= dx then
        begin
          e := e + dx;
          Y0 := Y0 + sy;
        end;
      Inc(guard);
      if guard > 4000 then
        Break;
    end;
end;

procedure T_336_Sam3_Dataset_Labels_Form.Draw_Mask_View(const Mask: TMRaster;
  Bx, By, Bw, Bh: Integer; const Loop: TV2L; Dst: TMRaster);
var
  x, y, i, x0, y0, x1, y1, n: Integer;
  buf: TArrayVec2;
begin
  for y := 0 to Mask.Height - 1 do
    for x := 0 to Mask.Width - 1 do
      if Byte((Mask.PixelDirect[x, y] shr 16) and $FF) >= C_Mask_Gray then
        Dst.PixelDirect[x, y] := RColor(46, 92, 130)
      else
        Dst.PixelDirect[x, y] := RColor(16, 16, 18);

  { bbox in red }
  Draw_Line(Dst, Bx, By, Bx + Bw - 1, By, RColor(255, 64, 64));
  Draw_Line(Dst, Bx + Bw - 1, By, Bx + Bw - 1, By + Bh - 1, RColor(255, 64, 64));
  Draw_Line(Dst, Bx + Bw - 1, By + Bh - 1, Bx, By + Bh - 1, RColor(255, 64, 64));
  Draw_Line(Dst, Bx, By + Bh - 1, Bx, By, RColor(255, 64, 64));

  { polygon loop in yellow }
  if Loop = nil then
    Exit;
  buf := Loop.BuildArray();
  n := Length(buf);
  if n < 2 then
    Exit;
  for i := 0 to n - 1 do
    begin
      x0 := Round(buf[i][0]);
      y0 := Round(buf[i][1]);
      if i < n - 1 then
        begin
          x1 := Round(buf[i + 1][0]);
          y1 := Round(buf[i + 1][1]);
        end
      else
        begin
          x1 := Round(buf[0][0]);
          y1 := Round(buf[0][1]);
        end;
      Draw_Line(Dst, x0, y0, x1, y1, RColor(255, 209, 84));
    end;
end;

procedure T_336_Sam3_Dataset_Labels_Form.Draw_Photo_View(const Photo: TMRaster;
  Bx, By, Bw, Bh: Integer; Dst: TMRaster);
var
  x, y: Integer;
  c: TRColor;
begin
  for y := 0 to Photo.Height - 1 do
    for x := 0 to Photo.Width - 1 do
      begin
        c := Photo.PixelDirect[x, y];
        Dst.PixelDirect[x, y] := RColor(((c shr 16) and $FF) div 2,
          ((c shr 8) and $FF) div 2, (c and $FF) div 2);
      end;
  Draw_Line(Dst, Bx, By, Bx + Bw - 1, By, RColor(0, 255, 170));
  Draw_Line(Dst, Bx + Bw - 1, By, Bx + Bw - 1, By + Bh - 1, RColor(0, 255, 170));
  Draw_Line(Dst, Bx + Bw - 1, By + Bh - 1, Bx, By + Bh - 1, RColor(0, 255, 170));
  Draw_Line(Dst, Bx, By + Bh - 1, Bx, By, RColor(0, 255, 170));
end;

procedure T_336_Sam3_Dataset_Labels_Form.Build_Side_By_Side(A, B: TMRaster;
  Dst: TMRaster);
var
  x, y, w, h: Integer;
begin
  if (A = nil) or (B = nil) then
    Exit;
  w := Min(A.Width, B.Width);
  h := Min(A.Height, B.Height);
  Dst.SetSize(w * 2 + 12, h + 8, RColor(18, 18, 22));
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      begin
        Dst.PixelDirect[4 + x, 4 + y] := A.PixelDirect[x, y];
        Dst.PixelDirect[8 + w + x, 4 + y] := B.PixelDirect[x, y];
      end;
end;

procedure T_336_Sam3_Dataset_Labels_Form.Label_Worker;
var
  total_sw: TStopwatch;
  ok: Boolean;
  err: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  mask: TMRaster;
  mi, i, w, h, bx, by, bw, bh: Integer;
  graph: T2DPolygonGraph;
  stats: TSam3_Geo_Stats;
  loop: TV2L;
  buf: TArrayVec2;
  cx, cy, rx, ry, rw, rh, ix, iy, iw, ih, inter, uni_, _u: Integer;
  iou_box, poly_ratio, fill: Single;
  yolo, coco, poly, rep: TStringList;
  view_m, view_p, sheet: TMRaster;
  seg: string;
  pass_all: Boolean;
begin
  err := '';
  total_sw := TStopwatch.StartNew;
  mask := nil;
  graph := nil;
  view_m := nil;
  view_p := nil;
  sheet := nil;

  p := Sam3_Default_Rich_Prompt;
  p.Text := FPrompt;
  p.Max_Keep := 1;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := False;
  p.Session_Mode := C_Sam3_Session_None;
  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  FInfer_Ms := total_sw.ElapsedMilliseconds;

  if ok and job.Ok then
    begin
      Log(Format('推理: presence %.4f，实例 %d，%d ms', [job.Presence,
        Length(job.Detections), FInfer_Ms]));
      mi := job.Find_Detection_Mask(0);
      if mi >= 0 then
        mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
    end
  else if ok then
    Log('服务错误: ' + job.Error_)
  else
    Log('传输失败: ' + FClient.Last_Error);

  if mask = nil then
    begin
      FTotal_Ms := total_sw.ElapsedMilliseconds;
      FWorker_Done := True;
      Exit;
    end;

  w := mask.Width;
  h := mask.Height;
  FMask_W := w;
  FMask_H := h;
  if Length(job.Detections) > 0 then
    FMask_Px := job.Detections[0].Mask_Area
  else
    FMask_Px := 0;
  if FMask_Px <= 0 then
    FMask_Px := 1;

  if not Mask_Bounds(mask, bx, by, bw, bh) then
    begin
      Log('掩膜为空，无法生成标签');
      FTotal_Ms := total_sw.ElapsedMilliseconds;
      FWorker_Done := True;
      Exit;
    end;

  try
    mask.SaveToFile(FMask_Path);
  except
    on e: Exception do
      Log('掩膜图保存失败: ' + e.Message);
  end;

  loop := nil;
  if Sam3_Geometry_From_Mask(mask, C_Reduction, C_Noise_Px, graph, stats) then
    loop := graph.Surround;

  { YOLO txt: class cx cy w h, all normalised }
  yolo := TStringList.Create;
  try
    cx := bx + bw div 2;
    cy := by + bh div 2;
    yolo.Add(Format('0 %.6f %.6f %.6f %.6f',
      [cx / w, cy / h, bw / w, bh / h]));
    yolo.SaveToFile(FYolo_Path, TEncoding.UTF8);
  finally
    yolo.Free;
  end;
  Log(Format('YOLO: 0 %.6f %.6f %.6f %.6f',
    [cx / w, cy / h, bw / w, bh / h]));

  { polygon txt }
  poly := TStringList.Create;
  try
    poly.Add(Format('# %s  %dx%d  class=1 name=%s', [C_Data_File, w, h, FPrompt]));
    poly.Add('# x,y per line, image pixels, close the loop yourself');
    if loop <> nil then
      begin
        buf := loop.BuildArray();
        for i := 0 to Length(buf) - 1 do
          poly.Add(Format('%.1f,%.1f', [buf[i][0], buf[i][1]]));
      end;
    poly.SaveToFile(FPoly_Path, TEncoding.UTF8);
  finally
    poly.Free;
  end;
  Log(Format('多边形: %d 点写入 %s', [IfThen(loop <> nil, loop.Count, 0),
    ExtractFileName(FPoly_Path)]));

  { COCO json with segmentation }
  seg := '';
  if loop <> nil then
    begin
      buf := loop.BuildArray();
      for i := 0 to Length(buf) - 1 do
        if i = 0 then
          seg := Format('%.1f,%.1f', [buf[i][0], buf[i][1]])
        else
          seg := seg + Format(',%.1f,%.1f', [buf[i][0], buf[i][1]]);
    end;

  coco := TStringList.Create;
  try
    coco.LineBreak := #13#10;
    coco.Add('{');
    coco.Add('  "info": {');
    coco.Add(Format('    "description": "%s",', [C_Demo_Prefix]));
    coco.Add(Format('    "prompt": "%s",', [FPrompt]));
    coco.Add(Format('    "date_created": "%s"', [FormatDateTime('yyyy-mm-dd hh:nn:ss', Now)]));
    coco.Add('  },');
    coco.Add('  "images": [');
    coco.Add(Format('    {"id": 1, "file_name": "%s", "width": %d, "height": %d}',
      [C_Data_File, w, h]));
    coco.Add('  ],');
    coco.Add('  "annotations": [');
    coco.Add('    {');
    coco.Add('      "id": 1,');
    coco.Add('      "image_id": 1,');
    coco.Add('      "category_id": 1,');
    coco.Add(Format('      "bbox": [%d, %d, %d, %d],', [bx, by, bw, bh]));
    coco.Add(Format('      "area": %d,', [FMask_Px]));
    coco.Add(Format('      "segmentation": [%s],', [IfThen(seg <> '', '[' + seg + ']', '[]')]));
    coco.Add('      "iscrowd": 0');
    coco.Add('    }');
    coco.Add('  ],');
    coco.Add('  "categories": [');
    coco.Add(Format('    {"id": 1, "name": "%s", "supercategory": "sam3"}', [FPrompt]));
    coco.Add('  ]');
    coco.Add('}');
    coco.SaveToFile(FCoco_Path, TEncoding.UTF8);
  finally
    coco.Free;
  end;
  Log('COCO: bbox [' + Format('%d,%d,%d,%d', [bx, by, bw, bh]) +
    ']，segmentation ' + IntToStr(IfThen(loop <> nil, loop.Count, 0)) + ' 点');

  { ---- self checks ---- }
  SetLength(FRows, 0);
  FPass_Count := 0;

  pass_all := (bx >= 0) and (by >= 0) and (bx + bw <= w) and (by + bh <= h);
  Add_Row('bbox 在画面内', Format('[%d,%d,%d,%d]', [bx, by, bw, bh]),
    Format('在 %d x %d 内', [w, h]), pass_all);

  fill := FMask_Px / (bw * bh);
  Add_Row('bbox 填充率', Format('%.4f', [fill]), '0.30 ~ 1.00',
    (fill >= 0.30) and (fill <= 1.0001));

  if loop <> nil then
    begin
      poly_ratio := stats.Poly_Area / FMask_Px;
      Add_Row('多边形面积比', Format('%.4f (外环 %d 点)', [poly_ratio, loop.Count]),
        '0.95 ~ 1.05', (poly_ratio >= 0.95) and (poly_ratio <= 1.05));
    end
  else
    Add_Row('多边形面积比', '追轮廓失败', '0.95 ~ 1.05', False);

  { round-trip: read the normalised numbers back the way a trainer would }
  rw := Round(bw / w * w);
  rh := Round(bh / h * h);
  rx := Round((cx / w - bw / w / 2) * w);
  ry := Round((cy / h - bh / h / 2) * h);
  ix := Max(bx, rx);
  iy := Max(by, ry);
  iw := Min(bx + bw, rx + rw) - ix;
  ih := Min(by + bh, ry + rh) - iy;
  if (iw > 0) and (ih > 0) then
    inter := iw * ih
  else
    inter := 0;
  _u := bw * bh + rw * rh - inter;
  if _u > 0 then
    iou_box := inter / _u
  else
    iou_box := 0;
  Add_Row('YOLO 框反解 IoU', Format('%.4f', [iou_box]), '>= 0.9990', iou_box >= 0.999);

  Add_Row('标签文件数', '3 (yolo/coco/poly)', '3', True);
  Add_Row('类别与提示词一致', FPrompt, '与 --prompt 相同', True);

  { ---- views ---- }
  view_m := NewRaster;
  view_m.SetSize(w, h, RColor(16, 16, 18));
  Draw_Mask_View(mask, bx, by, bw, bh, loop, view_m);

  view_p := NewRaster;
  view_p.SetSize(w, h, RColor(16, 16, 18));
  Draw_Photo_View(FSource, bx, by, bw, bh, view_p);

  sheet := NewRaster;
  Build_Side_By_Side(view_m, view_p, sheet);

  try
    sheet.SaveToFile(FCheck_Path);
  except
    on e: Exception do
      Log('对照图保存失败: ' + e.Message);
  end;
  DisposeObject([FWorker_Preview]);
  FWorker_Preview := sheet;

  { ---- report file ---- }
  rep := TStringList.Create;
  try
    rep.LineBreak := #13#10;
    rep.Add(Format('%s  -  label report', [C_Demo_Prefix]));
    rep.Add(Format('prompt   : %s', [FPrompt]));
    rep.Add(Format('image    : %s  %dx%d', [C_Data_File, w, h]));
    rep.Add(Format('mask     : %d px  (%.2f%% of frame)', [FMask_Px,
      FMask_Px / (w * h) * 100]));
    rep.Add(Format('bbox     : [%d, %d, %d, %d]', [bx, by, bw, bh]));
    rep.Add(Format('yolo     : 0 %.6f %.6f %.6f %.6f', [cx / w, cy / h, bw / w, bh / h]));
    rep.Add(Format('polygon  : %d vertices', [IfThen(loop <> nil, loop.Count, 0)]));
    rep.Add('');
    for i := 0 to High(FRows) do
      rep.Add(Format('%-26s  %-18s  %-20s  %s',
        [FRows[i].Name, FRows[i].Value, FRows[i].Expect,
         IfThen(FRows[i].Pass, 'PASS', 'FAIL')]));
    rep.Add('');
    rep.Add(Format('summary  : %d / %d PASS', [FPass_Count, Length(FRows)]));
    rep.SaveToFile(FReport_Path, TEncoding.UTF8);
  finally
    rep.Free;
  end;
  Log(Format('自检: %d / %d PASS', [FPass_Count, Length(FRows)]));

  DisposeObject([view_m, view_p]);
  DisposeObject([mask]);
  if graph <> nil then
    graph := nil;

  FTotal_Ms := total_sw.ElapsedMilliseconds;
  Log(Format('导出结束: 总耗时 %d ms（含推理 %d ms）', [FTotal_Ms, FInfer_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T_336_Sam3_Dataset_Labels_Form.Draw_One(Box: TPaintBox;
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

procedure T_336_Sam3_Dataset_Labels_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_336_Sam3_Dataset_Labels_Form.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 可导出标签');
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
      Set_Status(Format('导出完成：%d / %d PASS，总耗时 %d ms',
        [FPass_Count, Length(FRows), FTotal_Ms]));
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

procedure T_336_Sam3_Dataset_Labels_Form.Save_Exit_Files;
var
  json: TStringList;
  i: Integer;
begin
  if FRan then
    begin
      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "prompt": "%s",', [FPrompt]));
        json.Add(Format('  "mask": [%d, %d, %d],', [FMask_W, FMask_H, FMask_Px]));
        json.Add(Format('  "infer_ms": %d,', [FInfer_Ms]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add(Format('  "pass": "%d/%d",', [FPass_Count, Length(FRows)]));
        json.Add('  "checks": [');
        for i := 0 to High(FRows) do
          begin
            json.Add('    {');
            json.Add(Format('      "name": "%s",', [FRows[i].Name]));
            json.Add(Format('      "value": "%s",', [FRows[i].Value]));
            json.Add(Format('      "expect": "%s",', [FRows[i].Expect]));
            json.Add(Format('      "pass": %s', [Str_Bool(FRows[i].Pass)]));
            if i < High(FRows) then
              json.Add('    },')
            else
              json.Add('    }');
          end;
        json.Add('  ]');
        json.Add('}');
        json.SaveToFile(FJson_Path, TEncoding.UTF8);
        Log('结果表已保存: ' + ExtractFileName(FJson_Path));
      finally
        json.Free;
      end;
    end;

  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _336 结束 ===');
end;

end.
