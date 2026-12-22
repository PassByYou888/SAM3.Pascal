unit _337_Sam3_Multi_Labels_Frm;

{ ******************************************************************************
  Demo _337 - one prompt, several objects, one label file per object.

  What it shows
    A point prompt at a low threshold returns several candidate instances. Each
    candidate is decoded, measured (tight bbox, pixel area, traced polygon) and
    either kept or dropped (too small, or a near-duplicate of a better one).
    Every kept instance becomes one YOLO line and one COCO annotation, so the
    label file describes N objects instead of one union blob.

  Why it matters
    Multi-object labelling is where naive export breaks: you either ship one
    giant box (a detector can never learn two objects from it) or you ship
    duplicates that double-count the same pixels. The table shows, per
    candidate, why it was kept or dropped, and the checks prove the file counts
    match the objects you actually kept.

  Command line
    _337_Sam3_Multi_Labels.exe          interactive
    _337_Sam3_Multi_Labels.exe --auto   point (0.62,0.42) / threshold 0.25, export, exit
    _337_Sam3_Multi_Labels.exe --auto --threshold=0.20 --point=0.50,0.50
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
  TInst_Row = record
    Index: Integer;
    Score: Single;
    Area: Integer;
    Bx, By, Bw, Bh: Integer;
    Verts: Integer;
    Blobs: Integer;
    Poly_Ratio: Single;
    Kept: Boolean;
    Note: string;
  end;

  TCheck_Row = record
    Name: string;
    Value: string;
    Expect: string;
    Pass: Boolean;
  end;

  T_337_Sam3_Multi_Labels_Form = class(TForm)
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
    FPoint_X: Single;
    FPoint_Y: Single;
    FThreshold: Single;
    FDraw: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FRows: array of TInst_Row;
    FChecks: array of TCheck_Row;
    FMask_W: Integer;
    FMask_H: Integer;
    FInfer_Ms: Int64;
    FTotal_Ms: Int64;
    FKept: Integer;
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
    FCsv_Path: string;
    FReport_Path: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Multi_Worker;
    function Mask_Bounds(const Mask: TMRaster; out Bx, By, Bw, Bh: Integer): Boolean;
    function Mask_Normalize(const Src: TMRaster): TMRaster;
    function Blob_Count(const Src: TMRaster; W, H: Integer): Integer;
    function Box_IoU(a1, b1, w1, h1, a2, b2, w2, h2: Integer): Single;
    procedure Build_Sheet(Inst_Masks: array of TMRaster;
      const Rows: array of TInst_Row; Count: Integer; Dst: TMRaster);
    procedure Add_Check(const Name, Value, Expect: string; Pass: Boolean);
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _337_Sam3_Multi_Labels_Form: T_337_Sam3_Multi_Labels_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_337_Sam3_Multi_Labels';
  C_Data_File     = '_337_Sam3_Multi_Labels_data.jpg';
  C_Log_File      = '_337_Sam3_Multi_Labels_run.log';
  C_Shot_File     = '_337_Sam3_Multi_Labels_screen.png';
  C_Json_File     = '_337_Sam3_Multi_Labels_result.json';
  C_Yolo_File     = '_337_Sam3_Multi_Labels_yolo_multi.txt';
  C_Coco_File     = '_337_Sam3_Multi_Labels_coco_multi.json';
  C_Csv_File      = '_337_Sam3_Multi_Labels_instances.csv';
  C_Report_File   = '_337_Sam3_Multi_Labels_report.txt';
  C_Sheet_File    = '_337_Sam3_Multi_Labels_sheet.png';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  C_Mask_Gray     = 128;
  C_Noise_Px      = 32;
  C_Reduction     = 1.0;
  C_Min_Area      = 1200;
  C_Dup_IoU       = 0.90;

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

procedure T_337_Sam3_Multi_Labels_Form.Log(const S: string);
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

procedure T_337_Sam3_Multi_Labels_Form.Flush_Log_To_Memo;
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

procedure T_337_Sam3_Multi_Labels_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_337_Sam3_Multi_Labels_Form.Add_Check(const Name, Value,
  Expect: string; Pass: Boolean);
var
  n: Integer;
begin
  n := Length(FChecks);
  SetLength(FChecks, n + 1);
  FChecks[n].Name := Name;
  FChecks[n].Value := Value;
  FChecks[n].Expect := Expect;
  FChecks[n].Pass := Pass;
  if Pass then
    Inc(FPass_Count);
end;

procedure T_337_Sam3_Multi_Labels_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：点一下人，在低阈值下拿回多个候选实例，逐个裁出掩膜、量包围盒、数连通块、尽力追多边形，去重后每个保留实例各写一行 YOLO、各写一条 COCO 标注。');
    MemoIntro.Lines.Add('操作：点「导出多目标标签」；--auto 默认点 (0.62,0.42) / 阈值 0.25，也可 --point=x,y --threshold=0.20。');
    MemoIntro.Lines.Add('怎么看：表里每个候选一行，先看「保留/丢弃」的原因（太小、与 #N 重复）；「块」是连通块个数，人+影子+孤岛会大于 1，这时只写 bbox 标签、segmentation 留空，不是错误。');
    MemoIntro.Lines.Add('预期：低阈值下常回来 2~4 个高度重叠的候选，去重后剩 1~2 个；多边形只在掩膜是单个连通块时才追得出来。');
    MemoIntro.Lines.Add('产物：yolo_multi.txt / coco_multi.json / instances.csv / report.txt / sheet.png + result.json + 截图 + 日志。');
  finally
    MemoIntro.Lines.EndUpdate;
    MemoIntro.GoToTextBegin;
  end;
end;

procedure T_337_Sam3_Multi_Labels_Form.Show_Table;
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
    MemoIntro.Lines.Add(Format('点 (%.2f,%.2f) / 阈值 %.2f：候选 %d，保留 %d，掩膜 %d x %d，推理 %d ms，端到端 %d ms',
      [FPoint_X, FPoint_Y, FThreshold, Length(FRows), FKept, FMask_W, FMask_H,
       FInfer_Ms, FTotal_Ms]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('#   分数    掩膜px    bbox(w x h)    块  顶点  面积比   保留');
    for i := 0 to High(FRows) do
      MemoIntro.Lines.Add(Format('%-3d %.4f  %7d   %4d x %-4d  %3d %5d  %.4f   %s',
        [FRows[i].Index, FRows[i].Score, FRows[i].Area, FRows[i].Bw,
         FRows[i].Bh, FRows[i].Blobs, FRows[i].Verts, FRows[i].Poly_Ratio,
         IfThen(FRows[i].Kept, '保留', '丢弃: ' + FRows[i].Note)]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add(Format('自检：%d / %d 项 PASS', [FPass_Count, Length(FChecks)]));
    for i := 0 to High(FChecks) do
      MemoIntro.Lines.Add(Format('  %-22s %-14s %-16s %s',
        [FChecks[i].Name, FChecks[i].Value, FChecks[i].Expect,
         IfThen(FChecks[i].Pass, 'PASS', 'FAIL')]));
  finally
    MemoIntro.Lines.EndUpdate;
    MemoIntro.GoToTextBegin;
  end;
end;

procedure T_337_Sam3_Multi_Labels_Form.FormCreate(Sender: TObject);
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
  FCsv_Path := Demo_Dir + C_Csv_File;
  FReport_Path := Demo_Dir + C_Report_File;

  FAuto := False;
  FPoint_X := 0.62;
  FPoint_Y := 0.42;
  FThreshold := 0.25;
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if Copy(arg, 1, 8) = '--point=' then
        begin
          FPoint_X := StrToFloatDef(SplitString(Copy(arg, 9, Length(arg)), ',')[0], FPoint_X);
          if Length(SplitString(Copy(arg, 9, Length(arg)), ',')) > 1 then
            FPoint_Y := StrToFloatDef(SplitString(Copy(arg, 9, Length(arg)), ',')[1], FPoint_Y);
        end
      else if Copy(arg, 1, 12) = '--threshold=' then
        FThreshold := StrToFloatDef(Copy(arg, 13, Length(arg)), FThreshold);
    end;

  FRan := False;
  FTotal_Ms := 0;
  FInfer_Ms := 0;
  FKept := 0;
  FPass_Count := 0;
  FMask_W := 0;
  FMask_H := 0;
  SetLength(FRows, 0);
  SetLength(FChecks, 0);

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_337_multi_client');

  Show_Intro;
  Log('=== 演示 _337  多实例逐目标标签 ===');
  Log('演示作用    : 低阈值多候选 -> 去重 -> 每实例一行 YOLO / 一条 COCO，证明「一个提示词也能出多目标标签」');
  Log('操作        : 点「导出多目标标签」；--auto --point=x,y --threshold=0.20');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log(Format('点/阈值     : (%.2f,%.2f) / %.2f', [FPoint_X, FPoint_Y, FThreshold]));
  Log('自动模式    : ' + Str_Bool(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_337_Sam3_Multi_Labels_Form.FormClose(Sender: TObject;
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

procedure T_337_Sam3_Multi_Labels_Form.Load_Source_Image;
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

procedure T_337_Sam3_Multi_Labels_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_337_Sam3_Multi_Labels_Form.Boot_Worker;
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

procedure T_337_Sam3_Multi_Labels_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_337_Sam3_Multi_Labels_Form.Start_Run;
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
  FKept := 0;
  FPass_Count := 0;
  SetLength(FRows, 0);
  SetLength(FChecks, 0);
  Set_Status('正在导出多目标标签...');
  Log(Format('请求: 点 (%.2f,%.2f) 阈值 %.2f（多实例 -> 逐目标标签）',
    [FPoint_X, FPoint_Y, FThreshold]));
  TCompute.RunM_NP(Multi_Worker);
end;

function T_337_Sam3_Multi_Labels_Form.Mask_Bounds(const Mask: TMRaster;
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

function T_337_Sam3_Multi_Labels_Form.Mask_Normalize(const Src: TMRaster): TMRaster;
var
  x, y: Integer;
begin
  Result := nil;
  if (Src = nil) or (Src.Width <= 0) or (Src.Height <= 0) then
    Exit;
  Result := NewRaster;
  Result.SetSize(Src.Width, Src.Height, RColor(0, 0, 0));
  for y := 0 to Src.Height - 1 do
    for x := 0 to Src.Width - 1 do
      if Byte((Src.PixelDirect[x, y] shr 16) and $FF) >= C_Mask_Gray then
        Result.PixelDirect[x, y] := RColor(255, 255, 255);
end;

function T_337_Sam3_Multi_Labels_Form.Blob_Count(const Src: TMRaster;
  W, H: Integer): Integer;
var
  on_: array of Boolean;
  q: array of Integer;
  x, y, head, tail, idx, cnt, nx, ny: Integer;
begin
  Result := 0;
  if (Src = nil) or (W <= 0) or (H <= 0) then
    Exit;
  SetLength(on_, W * H);
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      on_[y * W + x] :=
        Byte((Src.PixelDirect[x, y] shr 16) and $FF) >= C_Mask_Gray;
  SetLength(q, W * H);
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      begin
        idx := y * W + x;
        if not on_[idx] then
          Continue;
        Inc(Result);
        head := 0;
        tail := 0;
        q[0] := idx;
        on_[idx] := False;
        while head <= tail do
          begin
            nx := q[head] mod W;
            ny := q[head] div W;
            Inc(head);
            if (nx > 0) and on_[ny * W + nx - 1] then
              begin
                on_[ny * W + nx - 1] := False;
                Inc(tail);
                q[tail] := ny * W + nx - 1;
              end;
            if (nx < W - 1) and on_[ny * W + nx + 1] then
              begin
                on_[ny * W + nx + 1] := False;
                Inc(tail);
                q[tail] := ny * W + nx + 1;
              end;
            if (ny > 0) and on_[(ny - 1) * W + nx] then
              begin
                on_[(ny - 1) * W + nx] := False;
                Inc(tail);
                q[tail] := (ny - 1) * W + nx;
              end;
            if (ny < H - 1) and on_[(ny + 1) * W + nx] then
              begin
                on_[(ny + 1) * W + nx] := False;
                Inc(tail);
                q[tail] := (ny + 1) * W + nx;
              end;
          end;
      end;
end;

function T_337_Sam3_Multi_Labels_Form.Box_IoU(a1, b1, w1, h1, a2, b2,
  w2, h2: Integer): Single;
var
  ix, iy, iw, ih, inter, uni_: Integer;
begin
  ix := Max(a1, a2);
  iy := Max(b1, b2);
  iw := Min(a1 + w1, a2 + w2) - ix;
  ih := Min(b1 + h1, b2 + h2) - iy;
  if (iw > 0) and (ih > 0) then
    inter := iw * ih
  else
    inter := 0;
  uni_ := w1 * h1 + w2 * h2 - inter;
  if uni_ <= 0 then
    Result := 0
  else
    Result := inter / uni_;
end;

procedure T_337_Sam3_Multi_Labels_Form.Build_Sheet(
  Inst_Masks: array of TMRaster; const Rows: array of TInst_Row;
  Count: Integer; Dst: TMRaster);
var
  i, x, y, cw, ch, ox, oy: Integer;
  m: TMRaster;
  pc: TRColor;
  r, g, b, a: Integer;
  cols: Integer;
begin
  cw := FSource.Width div 2;
  ch := FSource.Height div 2;
  cols := 2;
  Dst.SetSize(cw * cols + 4 * (cols + 1), ch * 2 + 12, RColor(18, 18, 22));
  for i := 0 to Min(Count, 4) - 1 do
    begin
      m := Inst_Masks[i];
      if m = nil then
        Continue;
      if i = 0 then
        pc := RColor(255, 90, 80)
      else if i = 1 then
        pc := RColor(90, 220, 140)
      else if i = 2 then
        pc := RColor(110, 190, 255)
      else
        pc := RColor(255, 200, 80);
      ox := 4 + (i mod cols) * (cw + 4);
      oy := 4 + (i div cols) * (ch + 4);
      for y := 0 to ch - 1 do
        for x := 0 to cw - 1 do
          begin
            r := Byte((FSource.PixelDirect[x * 2, y * 2] shr 16) and $FF) div 2;
            g := Byte((FSource.PixelDirect[x * 2, y * 2] shr 8) and $FF) div 2;
            b := Byte(FSource.PixelDirect[x * 2, y * 2] and $FF) div 2;
            a := 0;
            if (x * 2 < m.Width) and (y * 2 < m.Height) then
              if Byte((m.PixelDirect[x * 2, y * 2] shr 16) and $FF) >= C_Mask_Gray then
                a := 1;
            if a = 1 then
              begin
                r := (r + Byte((pc shr 16) and $FF)) div 2;
                g := (g + Byte((pc shr 8) and $FF)) div 2;
                b := (b + Byte(pc and $FF)) div 2;
              end;
            Dst.PixelDirect[ox + x, oy + y] := RColor(r, g, b);
          end;
    end;
end;

procedure T_337_Sam3_Multi_Labels_Form.Multi_Worker;
var
  total_sw: TStopwatch;
  ok: Boolean;
  err: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  mask, cur, nrm: TMRaster;
  masks: array of TMRaster;
  mi, i, j, k, n, w, h: Integer;
  graph: T2DPolygonGraph;
  stats: TSam3_Geo_Stats;
  loop: TV2L;
  buf: TArrayVec2;
  poly_ratio: Single;
  max_dup: Single;
  seg, csv_line: string;
  yolo, coco, csv, rep: TStringList;
  kept_idx: array of Integer;
  inst_px_sum: Integer;
  yolo_lines, coco_annos: Integer;
  all_in, all_big: Boolean;
  worst_ratio: Single;
  blobs: Integer;
begin
  err := '';
  total_sw := TStopwatch.StartNew;
  masks := nil;
  SetLength(masks, 0);

  p := Sam3_Default_Rich_Prompt;
  p.Text := '';
  SetLength(p.Points_XY, 2);
  p.Points_XY[0] := FPoint_X;
  p.Points_XY[1] := FPoint_Y;
  SetLength(p.Point_Labels, 1);
  p.Point_Labels[0] := 1;
  p.Threshold := FThreshold;
  p.Max_Keep := 12;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := False;
  p.Session_Mode := C_Sam3_Session_None;
  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  FInfer_Ms := total_sw.ElapsedMilliseconds;

  if not (ok and job.Ok) then
    begin
      if ok then
        Log('服务错误: ' + job.Error_)
      else
        Log('传输失败: ' + FClient.Last_Error);
      FTotal_Ms := total_sw.ElapsedMilliseconds;
      FWorker_Done := True;
      Exit;
    end;

  n := Length(job.Detections);
  w := job.Width;
  h := job.Height;
  if (w <= 0) or (h <= 0) then
    begin
      w := FSource.Width;
      h := FSource.Height;
    end;
  FMask_W := w;
  FMask_H := h;
  Log(Format('推理: presence %.4f，候选 %d，artifact %d 个，%d ms',
    [job.Presence, n, Length(job.Artifacts), FInfer_Ms]));

  SetLength(FRows, n);
  SetLength(masks, n);
  for i := 0 to n - 1 do
    begin
      FRows[i].Index := i;
      FRows[i].Score := job.Detections[i].Score;
      FRows[i].Area := job.Detections[i].Mask_Area;
      FRows[i].Bx := job.Detections[i].Mask_BBox[0];
      FRows[i].By := job.Detections[i].Mask_BBox[1];
      FRows[i].Bw := job.Detections[i].Mask_BBox[2];
      FRows[i].Bh := job.Detections[i].Mask_BBox[3];
      FRows[i].Verts := 0;
      FRows[i].Poly_Ratio := 0;
      FRows[i].Kept := False;
      FRows[i].Note := '';
      masks[i] := nil;

      mi := job.Find_Detection_Mask(i);
      if mi < 0 then
        begin
          FRows[i].Note := '没有掩膜 artifact';
          Continue;
        end;
      cur := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
      if cur = nil then
        begin
          FRows[i].Note := '掩膜解码失败';
          Continue;
        end;
      { point-prompt masks arrive as 8-bit art; PixelRed is not reliable on
        them, so normalise into a fresh 32-bit black/white raster first }
      nrm := Mask_Normalize(cur);
      masks[i] := nrm;
      DisposeObject([cur]);
      if nrm = nil then
        begin
          FRows[i].Note := '掩膜归一化失败';
          Continue;
        end;

      { measure from the mask itself, not from the reported bbox }
      if Mask_Bounds(nrm, FRows[i].Bx, FRows[i].By, FRows[i].Bw, FRows[i].Bh) then
        begin
          FRows[i].Area := 0;
          for k := 0 to Min(h, nrm.Height) - 1 do
            for j := 0 to Min(w, nrm.Width) - 1 do
              if Byte((nrm.PixelDirect[j, k] shr 16) and $FF) >= C_Mask_Gray then
                Inc(FRows[i].Area);
        end
      else
        begin
          FRows[i].Note := '掩膜为空';
          Continue;
        end;

      { how many connected blobs does this candidate actually have? A low
        threshold candidate is often person + cast shadow + a few islands, and
        that is exactly why a single "outer loop" is not guaranteed. }
      blobs := Blob_Count(nrm, w, h);
      FRows[i].Blobs := blobs;

      graph := nil;
      ok := Sam3_Geometry_From_Mask(nrm, C_Reduction, C_Noise_Px, graph, stats);
      if ok then
        begin
          FRows[i].Verts := stats.Vertices;
          if FRows[i].Area > 0 then
            FRows[i].Poly_Ratio := stats.Poly_Area / FRows[i].Area;
        end
      else
        FRows[i].Note := Format('%d 个连通块，无唯一外环', [blobs]);
      Log(Format('实例 %d: 连通块 %d，几何 ok=%s，顶点 %d，面积比 %.4f',
        [i, blobs, Str_Bool(ok), FRows[i].Verts, FRows[i].Poly_Ratio]));
      if graph <> nil then
        graph := nil;
    end;

  { drop too small, then drop near duplicates (keep the higher score) }
  for i := 0 to n - 1 do
    begin
      if masks[i] = nil then
        Continue;
      if FRows[i].Area < C_Min_Area then
        begin
          FRows[i].Note := Format('面积 %d < %d', [FRows[i].Area, C_Min_Area]);
          Continue;
        end;
      FRows[i].Kept := True;
    end;

  max_dup := 0;
  for i := 0 to n - 1 do
    begin
      if not FRows[i].Kept then
        Continue;
      for j := i + 1 to n - 1 do
        begin
          if not FRows[j].Kept then
            Continue;
          poly_ratio := Box_IoU(FRows[i].Bx, FRows[i].By, FRows[i].Bw,
            FRows[i].Bh, FRows[j].Bx, FRows[j].By, FRows[j].Bw, FRows[j].Bh);
          if poly_ratio > max_dup then
            max_dup := poly_ratio;
          if poly_ratio > C_Dup_IoU then
            begin
              if FRows[i].Score >= FRows[j].Score then
                begin
                  FRows[j].Kept := False;
                  FRows[j].Note := Format('与 #%d 的 bbox IoU %.3f 重复', [i, poly_ratio]);
                end
              else
                begin
                  FRows[i].Kept := False;
                  FRows[i].Note := Format('与 #%d 的 bbox IoU %.3f 重复', [j, poly_ratio]);
                  Break;
                end;
            end;
        end;
    end;

  SetLength(kept_idx, 0);
  inst_px_sum := 0;
  for i := 0 to n - 1 do
    if FRows[i].Kept then
      begin
        SetLength(kept_idx, Length(kept_idx) + 1);
        kept_idx[High(kept_idx)] := i;
        inst_px_sum := inst_px_sum + FRows[i].Area;
      end;
  FKept := Length(kept_idx);
  Log(Format('去重: 候选 %d -> 保留 %d（最小面积 %d px，bbox IoU 阈值 %.2f）',
    [n, FKept, C_Min_Area, C_Dup_IoU]));

  { ---- YOLO: one line per kept instance ---- }
  yolo := TStringList.Create;
  try
    for i := 0 to High(kept_idx) do
      begin
        k := kept_idx[i];
        yolo.Add(Format('0 %.6f %.6f %.6f %.6f',
          [(FRows[k].Bx + FRows[k].Bw / 2) / w,
           (FRows[k].By + FRows[k].Bh / 2) / h,
           FRows[k].Bw / w, FRows[k].Bh / h]));
      end;
    yolo.SaveToFile(FYolo_Path, TEncoding.UTF8);
    yolo_lines := yolo.Count;
  finally
    yolo.Free;
  end;
  Log(Format('YOLO: %d 行 -> %s', [yolo_lines, ExtractFileName(FYolo_Path)]));

  { ---- COCO: one annotation per kept instance ---- }
  coco := TStringList.Create;
  try
    coco.LineBreak := #13#10;
    coco.Add('{');
    coco.Add('  "info": {' + '"description": "' + C_Demo_Prefix + '",');
    coco.Add(Format('    "point": [%.2f, %.2f], "threshold": %.2f,', [FPoint_X, FPoint_Y, FThreshold]));
    coco.Add(Format('    "date_created": "%s"', [FormatDateTime('yyyy-mm-dd hh:nn:ss', Now)]));
    coco.Add('  },');
    coco.Add('  "images": [');
    coco.Add(Format('    {"id": 1, "file_name": "%s", "width": %d, "height": %d}',
      [C_Data_File, w, h]));
    coco.Add('  ],');
    coco.Add('  "annotations": [');
    coco_annos := 0;
    for i := 0 to High(kept_idx) do
      begin
        k := kept_idx[i];
        seg := '';
        graph := nil;
        if Sam3_Geometry_From_Mask(masks[k], C_Reduction, C_Noise_Px, graph, stats) then
          begin
            loop := graph.Surround;
            if loop <> nil then
              begin
                buf := loop.BuildArray();
                for j := 0 to Length(buf) - 1 do
                  if j = 0 then
                    seg := Format('%.1f,%.1f', [buf[j][0], buf[j][1]])
                  else
                    seg := seg + Format(',%.1f,%.1f', [buf[j][0], buf[j][1]]);
              end;
          end;
        if graph <> nil then
          graph := nil;

        coco.Add('    {');
        coco.Add(Format('      "id": %d,', [i + 1]));
        coco.Add('      "image_id": 1,');
        coco.Add('      "category_id": 1,');
        coco.Add(Format('      "bbox": [%d, %d, %d, %d],',
          [FRows[k].Bx, FRows[k].By, FRows[k].Bw, FRows[k].Bh]));
        coco.Add(Format('      "area": %d,', [FRows[k].Area]));
        coco.Add(Format('      "segmentation": [%s],',
          [IfThen(seg <> '', '[' + seg + ']', '[]')]));
        coco.Add(Format('      "score": %.4f,', [FRows[k].Score]));
        coco.Add('      "iscrowd": 0');
        if i < High(kept_idx) then
          coco.Add('    },')
        else
          coco.Add('    }');
        Inc(coco_annos);
      end;
    coco.Add('  ],');
    coco.Add('  "categories": [');
    coco.Add('    {"id": 1, "name": "person", "supercategory": "sam3"}');
    coco.Add('  ]');
    coco.Add('}');
    coco.SaveToFile(FCoco_Path, TEncoding.UTF8);
  finally
    coco.Free;
  end;
  Log(Format('COCO: %d 条标注 -> %s', [coco_annos, ExtractFileName(FCoco_Path)]));

  { ---- csv ---- }
  csv := TStringList.Create;
  try
    csv.Add('index,score,mask_area_px,bbox_x,bbox_y,bbox_w,bbox_h,blobs,vertices,poly_ratio,kept,note');
    for i := 0 to n - 1 do
      csv.Add(Format('%d,%.4f,%d,%d,%d,%d,%d,%d,%d,%.4f,%s,"%s"',
        [FRows[i].Index, FRows[i].Score, FRows[i].Area, FRows[i].Bx,
         FRows[i].By, FRows[i].Bw, FRows[i].Bh, FRows[i].Blobs, FRows[i].Verts,
         FRows[i].Poly_Ratio, Str_Bool(FRows[i].Kept), FRows[i].Note]));
    csv.SaveToFile(FCsv_Path, TEncoding.UTF8);
  finally
    csv.Free;
  end;

  { ---- checks ---- }
  SetLength(FChecks, 0);
  FPass_Count := 0;
  Add_Check('保留实例数', IntToStr(FKept), '>= 1', FKept >= 1);

  all_in := True;
  worst_ratio := 1;
  for i := 0 to High(kept_idx) do
    begin
      k := kept_idx[i];
      if (FRows[k].Bx < 0) or (FRows[k].By < 0) or
        (FRows[k].Bx + FRows[k].Bw > w) or (FRows[k].By + FRows[k].Bh > h) then
        all_in := False;
      if FRows[k].Poly_Ratio < worst_ratio then
        worst_ratio := FRows[k].Poly_Ratio;
    end;
  Add_Check('保留实例 bbox 在画面内', IfThen(all_in, '全部', '有越界'),
    Format('0..%d / 0..%d', [w, h]), all_in);
  all_big := True;
  for i := 0 to High(kept_idx) do
    if FRows[kept_idx[i]].Area < C_Min_Area then
      all_big := False;
  Add_Check('保留实例面积', Format('>= %d px', [C_Min_Area]), '全部达标', all_big);
  Add_Check('去重后最大 bbox IoU', Format('%.4f', [max_dup]),
    Format('< %.2f', [C_Dup_IoU]), max_dup < C_Dup_IoU + 0.0001);
  Add_Check('YOLO 行数 = 保留数', Format('%d / %d', [yolo_lines, FKept]), '相等',
    yolo_lines = FKept);
  Add_Check('COCO 标注数 = 保留数', Format('%d / %d', [coco_annos, FKept]), '相等',
    coco_annos = FKept);
  Log(Format('自检: %d / %d PASS', [FPass_Count, Length(FChecks)]));

  { ---- contact sheet: first 4 kept instances, tinted on a dim photo ---- }
  begin
    FWorker_Preview := NewRaster;
    Build_Sheet(masks, FRows, Min(Length(kept_idx), 4), FWorker_Preview);
    try
      FWorker_Preview.SaveToFile(Demo_Dir + C_Sheet_File);
    except
      on e: Exception do
        Log('拼图保存失败: ' + e.Message);
    end;
  end;

  { ---- report ---- }
  rep := TStringList.Create;
  try
    rep.LineBreak := #13#10;
    rep.Add(Format('%s  -  multi object label report', [C_Demo_Prefix]));
    rep.Add(Format('point     : (%.2f, %.2f)   threshold %.2f', [FPoint_X, FPoint_Y, FThreshold]));
    rep.Add(Format('image     : %s  %dx%d', [C_Data_File, w, h]));
    rep.Add(Format('candidates: %d   kept: %d   kept mask px sum: %d', [n, FKept, inst_px_sum]));
    rep.Add('');
    rep.Add('#   score    area_px   bbox                  kept  note');
    for i := 0 to n - 1 do
      rep.Add(Format('%-3d %.4f  %7d   [%d,%d,%d,%d]  %-4s  %s',
        [FRows[i].Index, FRows[i].Score, FRows[i].Area, FRows[i].Bx,
         FRows[i].By, FRows[i].Bw, FRows[i].Bh,
         IfThen(FRows[i].Kept, 'YES', 'no'), FRows[i].Note]));
    rep.Add('');
    for i := 0 to High(FChecks) do
      rep.Add(Format('%-24s %-14s %-16s %s',
        [FChecks[i].Name, FChecks[i].Value, FChecks[i].Expect,
         IfThen(FChecks[i].Pass, 'PASS', 'FAIL')]));
    rep.Add('');
    rep.Add(Format('summary   : %d / %d PASS', [FPass_Count, Length(FChecks)]));
    rep.SaveToFile(FReport_Path, TEncoding.UTF8);
  finally
    rep.Free;
  end;

  for i := 0 to n - 1 do
    if masks[i] <> nil then
      DisposeObject([masks[i]]);
  SetLength(masks, 0);

  FTotal_Ms := total_sw.ElapsedMilliseconds;
  Log(Format('导出结束: 总耗时 %d ms（含推理 %d ms）', [FTotal_Ms, FInfer_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T_337_Sam3_Multi_Labels_Form.Draw_One(Box: TPaintBox;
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

procedure T_337_Sam3_Multi_Labels_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_337_Sam3_Multi_Labels_Form.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 可导出多目标标签');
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
      Set_Status(Format('导出完成：保留 %d / %d，%d 项 PASS，总耗时 %d ms',
        [FKept, Length(FRows), FPass_Count, FTotal_Ms]));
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

procedure T_337_Sam3_Multi_Labels_Form.Save_Exit_Files;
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
        json.Add(Format('  "point": [%.2f, %.2f],', [FPoint_X, FPoint_Y]));
        json.Add(Format('  "threshold": %.2f,', [FThreshold]));
        json.Add(Format('  "size": [%d, %d],', [FMask_W, FMask_H]));
        json.Add(Format('  "infer_ms": %d,', [FInfer_Ms]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add(Format('  "candidates": %d,', [Length(FRows)]));
        json.Add(Format('  "kept": %d,', [FKept]));
        json.Add(Format('  "pass": "%d/%d",', [FPass_Count, Length(FChecks)]));
        json.Add('  "instances": [');
        for i := 0 to High(FRows) do
          begin
            json.Add('    {');
            json.Add(Format('      "index": %d,', [FRows[i].Index]));
            json.Add(Format('      "score": %.4f,', [FRows[i].Score]));
            json.Add(Format('      "area": %d,', [FRows[i].Area]));
            json.Add(Format('      "bbox": [%d, %d, %d, %d],', [FRows[i].Bx,
              FRows[i].By, FRows[i].Bw, FRows[i].Bh]));
            json.Add(Format('      "vertices": %d,', [FRows[i].Verts]));
            json.Add(Format('      "kept": %s', [Str_Bool(FRows[i].Kept)]));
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
  Log('=== 演示 _337 结束 ===');
end;

end.
