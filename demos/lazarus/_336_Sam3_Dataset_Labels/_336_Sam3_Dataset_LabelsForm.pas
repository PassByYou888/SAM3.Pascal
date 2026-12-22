unit _336_Sam3_Dataset_LabelsForm;

{ Demo 336 - mask to training labels, with the files read back and checked (LCL port).

  What the user sees
    On the left the mask with its tight bbox (red) and traced polygon (yellow), on the
    right the dimmed photo with the same bbox (teal), side by side in the pane.  The
    table above lists every check with value, expectation and PASS/FAIL.

  What the port changed, and why
    * the round-trip is done by **re-reading the files on disk**, not by recomputing
      from the variables that were used to write them.  The FMX demo reverse-mapped
      `cx/cy/bw/bh` straight from memory, so a wrong decimal separator, a truncated
      line or a normalisation slip would have passed.  Here the YOLO half of that check
      is parsed out of `_yolo.txt` itself
    * the COCO file is inspected for the keys a trainer needs (`bbox`, `segmentation`,
      `area`) and for the exact bbox text the mask produced, so "the json exists" is
      not the same as "the json says the right thing"
    * the polygon file's point count is counted from the file and compared with the
      traced vertex count
    * the polygon graph is freed.  `Sam3_Geometry_From_Mask` documents "returns a
      graph owned by the caller", and the Delphi demo dropped it on the floor
      (`graph := nil`) - one leaked graph per run.  The port disposes it after the last
      read of `Surround`
    * the prompt has an edit box; in the FMX demo it could only be set on the command
      line
    * TStopwatch -> GetTickCount64, TFile.ReadAllBytes -> Sam3ReadFileBytes,
      Sam3_Capture_Window_Png -> Sam3CaptureForm, TPaintBox + FMX surface -> one
      TDrawEngine_OpenGL with the render bound in code (OnRender is not a published
      property in this build, so it cannot live in the .lfm)
    * `IfThen` string and integer overloads are gone: in FPC the string one trips
      "Generics without specialization", so every conditional text is an explicit
      branch
    * Sam3_Boot -> Sam3BootOrLaunch, so one exe copied anywhere can start the service }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Math, StrUtils, StdCtrls, ExtCtrls, Forms, Controls,
  Graphics, LCLType, LCLIntf,
  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Geometry,
  Sam3Port.Kit, Sam3Port.Audit;

const
  C_Demo_Prefix   = '_336_Sam3_Dataset_Labels';
  C_Log_File      = '_336_Sam3_Dataset_Labels_run.log';
  C_Shot_File     = '_336_Sam3_Dataset_Labels_screen.png';
  C_Json_File     = '_336_Sam3_Dataset_Labels_result.json';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  C_Mask_Gray     = 128;
  { 0.75 px keeps the polygon close to the mask without producing a 4000 vertex path;
    the area ratio check below is what says whether it was close enough. }
  C_Noise_Px      = 32;
  C_Reduction     = 0.75;

type
  TCheck_Row = record
    Name: string;
    Value: string;
    Expect: string;
    Pass: Boolean;
  end;

  T336DatasetLabelsForm = class(TForm)
    pnlTop: TPanel;
    lblWords: TLabel;
    edWords: TEdit;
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
    FAudit_Done: Boolean;
    FLog: TSam3PortLog;
    FDetail: string;
    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Label_Worker;
    function Mask_Bounds(const AMask: TMRaster; out ABx, ABy, ABw, ABh: Integer): Boolean;
    procedure Draw_Line(const R: TMRaster; X0, Y0, X1, Y1: Integer; C: TRColor);
    procedure Draw_Mask_View(const AMask: TMRaster; ABx, ABy, ABw, ABh: Integer;
      ALoop: TV2L; Dst: TMRaster);
    procedure Draw_Photo_View(const APhoto: TMRaster; ABx, ABy, ABw, ABh: Integer;
      Dst: TMRaster);
    procedure Build_Side_By_Side(A, B: TMRaster; Dst: TMRaster);
    procedure Add_Row(const AName, AValue, AExpect: string; APass: Boolean);
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3DatasetLabelsForm: T336DatasetLabelsForm;

implementation

{$R *.lfm}

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

{ "PASS" / "FAIL" as a branch, because FPC's IfThen has no string overload that
  survives specialization here. }
function Pass_Word(V: Boolean): string;
begin
  if V then
    Result := 'PASS'
  else
    Result := 'FAIL';
end;

function Fmt_Settings: TFormatSettings;
begin
  Result := DefaultFormatSettings;
  Result.DecimalSeparator := '.';
end;

{ File bytes as a byte string.  The label files are ASCII where it matters (numbers),
  so this keeps the checks independent of the local code page; a CJK prompt in the
  header is only counted, never parsed. }
function Bytes_To_Raw(const B: TBytes): RawByteString;
begin
  Result := '';
  if Length(B) = 0 then
    Exit;
  SetLength(Result, Length(B));
  Move(B[0], Result[1], Length(B));
end;

{ Whitespace split, written out because the RTL string helper that would do this in
  one line is a Delphi habit that FPC 3.2.2 does not carry across modes. }
function Words_Of(const S: RawByteString): TStringArray;
var
  i, n: Integer;
  cur: string;
begin
  Result := nil;
  cur := '';
  n := 0;
  for i := 1 to Length(S) do
    if (S[i] = ' ') or (S[i] = #9) or (S[i] = #13) or (S[i] = #10) then
      begin
        if cur <> '' then
          begin
            SetLength(Result, n + 1);
            Result[n] := cur;
            Inc(n);
            cur := '';
          end;
      end
    else
      cur := cur + S[i];
  if cur <> '' then
    begin
      SetLength(Result, n + 1);
      Result[n] := cur;
    end;
end;

{ Even-odd scanline rasterisation of a closed ring, sampled at pixel centres.

  Why this exists: the .poly.txt and the COCO segmentation can only carry the outer
  ring (Sam3_Geometry_From_Mask returns the outer loop in Graph.Surround and keeps
  the holes in Graph.Bands), so a hole between an arm and the torso becomes solid
  foreground in the exported file.  Stats.Poly_Area hides that by subtracting the
  holes, which is fine for a report but wrong for whoever loads the label file.
  Measuring the ring we actually wrote, against the mask, is the only number that
  describes the file on disk. }
function Ring_Mask_IoU(const XS, YS: array of Double; AW, AH, AMask_Px: Integer;
  const AMask: TMRaster; out AFill, AInter: Integer): Double;
var
  cuts: array of Double;
  n, i, j, k, cnt, y, x, x0, x1: Integer;
  yc, t, tmp: Double;
begin
  AFill := 0;
  AInter := 0;
  Result := 0;
  n := Length(XS);
  if (n < 3) or (AMask = nil) then
    Exit;
  cuts := nil;
  SetLength(cuts, n);
  for y := 0 to AH - 1 do
    begin
      yc := y + 0.5;
      cnt := 0;
      j := n - 1;
      for i := 0 to n - 1 do
        begin
          { half-open crossing rule, so a vertex exactly on the scanline is
            counted once instead of twice or zero times }
          if (YS[i] > yc) <> (YS[j] > yc) then
            begin
              t := (yc - YS[j]) / (YS[i] - YS[j]);
              cuts[cnt] := XS[j] + t * (XS[i] - XS[j]);
              Inc(cnt);
            end;
          j := i;
        end;
      { insertion sort: almost every row has two to eight crossings }
      for i := 1 to cnt - 1 do
        begin
          tmp := cuts[i];
          k := i - 1;
          while (k >= 0) and (cuts[k] > tmp) do
            begin
              cuts[k + 1] := cuts[k];
              Dec(k);
            end;
          cuts[k + 1] := tmp;
        end;
      k := 0;
      while k + 1 < cnt do
        begin
          { pixel x is inside when its centre x+0.5 lies between the two crossings }
          x0 := Integer(Ceil(cuts[k] - 0.5));
          x1 := Integer(Ceil(cuts[k + 1] - 0.5)) - 1;
          if x0 < 0 then
            x0 := 0;
          if x1 > AW - 1 then
            x1 := AW - 1;
          for x := x0 to x1 do
            begin
              Inc(AFill);
              if AMask.PixelRed[x, y] > 127 then
                Inc(AInter);
            end;
          Inc(k, 2);
        end;
    end;
  i := AFill + AMask_Px - AInter;
  if i > 0 then
    Result := AInter / i;
end;

procedure T336DatasetLabelsForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T336DatasetLabelsForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T336DatasetLabelsForm.Add_Row(const AName, AValue, AExpect: string;
  APass: Boolean);
var
  n: Integer;
begin
  n := Length(FRows);
  SetLength(FRows, n + 1);
  FRows[n].Name := AName;
  FRows[n].Value := AValue;
  FRows[n].Expect := AExpect;
  FRows[n].Pass := APass;
  if APass then
    Inc(FPass_Count);
  Log(Format('check: %-24s %-18s %-16s %s', [AName, AValue, AExpect,
    Pass_Word(APass)]));
end;

procedure T336DatasetLabelsForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：一句话出掩膜，把掩膜转成三份真正能喂给训练器的标签——YOLO txt（归一化中心框）、COCO json（bbox + segmentation + area）、多边形 txt，再逐项自检。');
    memoIntro.Lines.Add('操作路径：在「提示词」里填概念 → 点【导出标签】→ 9 项自检逐条 PASS/FAIL，标签落到 exe 同目录后立刻被读回复核。');
    memoIntro.Lines.Add('怎么看：左边是掩膜 + 红框 + 黄多边形，右边是原照片 + 同一红框（青色）。表里每行都是「值 / 期望 / PASS」，全 PASS 才算这份标签可交付。');
    memoIntro.Lines.Add('关键口径：YOLO 框的往返检查是「把磁盘上的 txt 读回来再反解回像素」，不是拿内存变量自己比自己。');
    memoIntro.Lines.Add('预期：bbox 贴住掩膜外沿，多边形面积比 0.95~1.05，YOLO 反解 IoU >= 0.9990。');
    memoIntro.Lines.Add('要诚实的一行：poly.txt 和 COCO segmentation 只能写「外环」，掩膜里的孔洞不会被写出去，所以最后一行「ring vs mask IoU」量的是磁盘上那个文件的真实覆盖率（会低于 1，日志里给出孔洞个数与面积）。');
    memoIntro.Lines.Add('产物：yolo.txt / coco.json / poly.txt / report.txt / mask.png / check.png + result.json + 截图 + 日志。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T336DatasetLabelsForm.Show_Table;
var
  i: Integer;
  rows: TStringList;
begin
  rows := TStringList.Create;
  try
    rows.LineBreak := #13#10;
    if not FRan then
      rows.Add('本次没有跑完（服务未就绪或出错），详见下方日志。')
    else
      begin
        rows.Add(Format('提示词 "%s"：掩膜 %dx%d，%d px，推理 %d ms，端到端 %d ms，%d/%d PASS',
          [Trim(edWords.Text), FMask_W, FMask_H, FMask_Px, FInfer_Ms, FTotal_Ms,
           FPass_Count, Length(FRows)]));
        rows.Add('');
        rows.Add('检查项                    实测值               期望             结果');
        for i := 0 to High(FRows) do
          rows.Add(Format('%-24s  %-18s  %-16s  %s',
            [FRows[i].Name, FRows[i].Value, FRows[i].Expect, Pass_Word(FRows[i].Pass)]));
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

procedure T336DatasetLabelsForm.FormCreate(Sender: TObject);
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _336  mask to dataset labels ===');

  FAuto := HasCmd('auto');
  edWords.Text := CmdValue('prompt', 'person');
  if Trim(edWords.Text) = '' then
    edWords.Text := 'person';

  FRan := False;
  FTotal_Ms := 0;
  FInfer_Ms := 0;
  FPass_Count := 0;
  FMask_Px := 0;
  FMask_W := 0;
  FMask_H := 0;
  SetLength(FRows, 0);

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_336_label_client');
  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : mask -> YOLO txt + COCO json + polygon txt, then read back and check');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log('prompt      : ' + Trim(edWords.Text));
  Log(Format('geometry    : reduction %.2f px, noise %d px2', [C_Reduction, C_Noise_Px]));
  Log('auto mode   : ' + Str_Bool(FAuto));

  if not FileExists(Sam3SideFile('_data.jpg')) then
    begin
      Log('source image missing: ' + Sam3SideFile('_data.jpg'));
      Set_Status('缺少素材图: ' + C_Demo_Prefix + '_data.jpg');
      if FAuto then
        FExit_At := GetTickCount64 + 1200;
      Exit;
    end;
  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T336DatasetLabelsForm.FormClose(Sender: TObject;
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

procedure T336DatasetLabelsForm.Load_Source_Image;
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
      if FAuto then
        FExit_At := GetTickCount64 + 1200;
      Exit;
    end;
  Log(Format('source image: %s (%dx%d)', [ExtractFileName(img_path),
    FSource.Width, FSource.Height]));
  Set_Status(Format('图片已载入 %dx%d', [FSource.Width, FSource.Height]));
end;

procedure T336DatasetLabelsForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T336DatasetLabelsForm.Boot_Worker;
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

procedure T336DatasetLabelsForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T336DatasetLabelsForm.Start_Run;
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
  if Trim(edWords.Text) = '' then
    begin
      Set_Status('提示词不能为空，例如 person');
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
  FPass_Count := 0;
  SetLength(FRows, 0);
  Set_Status('正在导出标签...');
  Log(Format('request: "%s" (mask, then three label files)', [Trim(edWords.Text)]));
  TCompute.RunM_NP(@Label_Worker);
end;

function T336DatasetLabelsForm.Mask_Bounds(const AMask: TMRaster;
  out ABx, ABy, ABw, ABh: Integer): Boolean;
var
  x, y, x1, y1, x2, y2: Integer;
begin
  x1 := AMask.Width;
  y1 := AMask.Height;
  x2 := -1;
  y2 := -1;
  for y := 0 to AMask.Height - 1 do
    for x := 0 to AMask.Width - 1 do
      if AMask.PixelRed[x, y] >= C_Mask_Gray then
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
      ABx := x1;
      ABy := y1;
      ABw := x2 - x1 + 1;
      ABh := y2 - y1 + 1;
    end
  else
    begin
      ABx := 0;
      ABy := 0;
      ABw := 0;
      ABh := 0;
    end;
end;

{ Bresenham, clipped to the raster.  The guard is not paranoia: the polygon is traced
  in float and rounded here, so a degenerate pair of points can otherwise spin. }
procedure T336DatasetLabelsForm.Draw_Line(const R: TMRaster; X0, Y0, X1, Y1: Integer;
  C: TRColor);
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

procedure T336DatasetLabelsForm.Draw_Mask_View(const AMask: TMRaster;
  ABx, ABy, ABw, ABh: Integer; ALoop: TV2L; Dst: TMRaster);
var
  x, y, i, x0, y0, x1, y1, n: Integer;
  buf: TArrayVec2;
begin
  for y := 0 to AMask.Height - 1 do
    for x := 0 to AMask.Width - 1 do
      if AMask.PixelRed[x, y] >= C_Mask_Gray then
        Dst.PixelDirect[x, y] := RColor(46, 92, 130)
      else
        Dst.PixelDirect[x, y] := RColor(16, 16, 18);

  Draw_Line(Dst, ABx, ABy, ABx + ABw - 1, ABy, RColor(255, 64, 64));
  Draw_Line(Dst, ABx + ABw - 1, ABy, ABx + ABw - 1, ABy + ABh - 1, RColor(255, 64, 64));
  Draw_Line(Dst, ABx + ABw - 1, ABy + ABh - 1, ABx, ABy + ABh - 1, RColor(255, 64, 64));
  Draw_Line(Dst, ABx, ABy + ABh - 1, ABx, ABy, RColor(255, 64, 64));

  if ALoop = nil then
    Exit;
  buf := ALoop.BuildArray();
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

procedure T336DatasetLabelsForm.Draw_Photo_View(const APhoto: TMRaster;
  ABx, ABy, ABw, ABh: Integer; Dst: TMRaster);
var
  x, y: Integer;
  c: TRColor;
begin
  for y := 0 to APhoto.Height - 1 do
    for x := 0 to APhoto.Width - 1 do
      begin
        c := APhoto.PixelDirect[x, y];
        Dst.PixelDirect[x, y] := RColor(((c shr 16) and $FF) div 2,
          ((c shr 8) and $FF) div 2, (c and $FF) div 2);
      end;
  Draw_Line(Dst, ABx, ABy, ABx + ABw - 1, ABy, RColor(0, 255, 170));
  Draw_Line(Dst, ABx + ABw - 1, ABy, ABx + ABw - 1, ABy + ABh - 1, RColor(0, 255, 170));
  Draw_Line(Dst, ABx + ABw - 1, ABy + ABh - 1, ABx, ABy + ABh - 1, RColor(0, 255, 170));
  Draw_Line(Dst, ABx, ABy + ABh - 1, ABx, ABy, RColor(0, 255, 170));
end;

procedure T336DatasetLabelsForm.Build_Side_By_Side(A, B: TMRaster; Dst: TMRaster);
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
  Log(Format('sheet: %dx%d, two %dx%d views side by side', [Dst.Width, Dst.Height, w, h]));
end;

procedure T336DatasetLabelsForm.Label_Worker;
var
  t_all, t_infer: UInt64;
  fs: TFormatSettings;
  ok: Boolean;
  err, seg, raw: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  mask: TMRaster;
  mi, i, w, h, bx, by, bw, bh: Integer;
  graph: T2DPolygonGraph;
  stats: TSam3_Geo_Stats;
  loop: TV2L;
  buf: TArrayVec2;
  cx, cy, rw, rh, rx, ry, ix, iy, iw, ih, inter, uni_, poly_lines: Integer;
  iou_box, poly_ratio, fill, fx, fy, fw, fh: Single;
  yolo, coco, poly, rep: TStringList;
  view_m, view_p, sheet: TMRaster;
  sl: TStringList;
  fields_ok, bbox_in_frame: Boolean;
  tok: TStringArray;
  ring_x, ring_y: array of Double;
  ring_area, hole_area, ring_iou: Double;
  ring_fill, ring_inter: Integer;
begin
  err := '';
  fs := Fmt_Settings;
  t_all := GetTickCount64;
  mask := nil;
  graph := nil;
  loop := nil;
  view_m := nil;
  view_p := nil;
  sheet := nil;

  p := Sam3_Default_Rich_Prompt;
  p.Text := Trim(edWords.Text);
  p.Threshold := -1;
  p.Max_Keep := 1;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := False;
  p.Session_Mode := C_Sam3_Session_None;

  t_infer := GetTickCount64;
  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout, C_Artifact_Wait, job);
  FInfer_Ms := Int64(GetTickCount64 - t_infer);

  if ok and job.Ok then
    begin
      Log(Format('inference: presence %.4f, %d instance(s), %d ms', [job.Presence,
        Length(job.Detections), FInfer_Ms]));
      mi := job.Find_Detection_Mask(0);
      if mi >= 0 then
        mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
    end
  else if ok then
    Log('service error: ' + job.Error_)
  else
    Log('transport failed: ' + FClient.Last_Error);

  if mask = nil then
    begin
      FTotal_Ms := Int64(GetTickCount64 - t_all);
      Log('no mask came back, nothing to label');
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
      Log('the mask is empty, there is no label to make');
      DisposeObject([mask]);
      FTotal_Ms := Int64(GetTickCount64 - t_all);
      FWorker_Done := True;
      Exit;
    end;

  try
    mask.SaveToPNGFile(Sam3SideFile('_mask.png'));
    Log('mask saved: _336_Sam3_Dataset_Labels_mask.png');
  except
    on e: Exception do
      Log('saving the mask failed: ' + e.Message);
  end;

  if Sam3_Geometry_From_Mask(mask, C_Reduction, C_Noise_Px, graph, stats) then
    loop := graph.Surround
  else
    Log('tracing failed: the polygon checks will report FAIL');

  { ---- YOLO txt: class cx cy w h, all normalised ---- }
  cx := bx + bw div 2;
  cy := by + bh div 2;
  yolo := TStringList.Create;
  try
    yolo.LineBreak := #13#10;
    yolo.Add(Format('0 %.6f %.6f %.6f %.6f',
      [cx / w, cy / h, bw / w, bh / h], fs));
    if not Sam3WriteFileText(Sam3SideFile('_yolo.txt'), yolo.Text) then
      Log('yolo.txt could not be written');
  finally
    yolo.Free;
  end;
  Log(Format('yolo written: 0 %.6f %.6f %.6f %.6f',
    [cx / w, cy / h, bw / w, bh / h], fs));

  { ---- polygon txt ---- }
  poly_lines := 0;
  poly := TStringList.Create;
  try
    poly.LineBreak := #13#10;
    poly.Add(Format('# %s  %dx%d  class=1 name=%s',
      [C_Demo_Prefix + '_data.jpg', w, h, Trim(edWords.Text)]));
    poly.Add('# x,y per line, image pixels, close the loop yourself');
    if loop <> nil then
      begin
        buf := loop.BuildArray();
        SetLength(ring_x, Length(buf));
        SetLength(ring_y, Length(buf));
        for i := 0 to Length(buf) - 1 do
          begin
            ring_x[i] := buf[i][0];
            ring_y[i] := buf[i][1];
            poly.Add(Format('%.1f,%.1f', [buf[i][0], buf[i][1]], fs));
            Inc(poly_lines);
          end;
      end;
    if not Sam3WriteFileText(Sam3SideFile('_poly.txt'), poly.Text) then
      Log('poly.txt could not be written');
  finally
    poly.Free;
  end;
  Log(Format('polygon written: %d point(s)', [poly_lines]));

  { ---- COCO json with segmentation ---- }
  seg := '';
  if loop <> nil then
    begin
      buf := loop.BuildArray();
      for i := 0 to Length(buf) - 1 do
        if i = 0 then
          seg := Format('%.1f,%.1f', [buf[i][0], buf[i][1]], fs)
        else
          seg := seg + Format(',%.1f,%.1f', [buf[i][0], buf[i][1]], fs);
    end;

  coco := TStringList.Create;
  try
    coco.LineBreak := #13#10;
    coco.Add('{');
    coco.Add('  "info": {');
    coco.Add(Format('    "description": "%s",', [C_Demo_Prefix]));
    coco.Add(Format('    "prompt": "%s",', [Trim(edWords.Text)]));
    coco.Add(Format('    "date_created": "%s"',
      [FormatDateTime('yyyy-mm-dd hh:nn:ss', Now)]));
    coco.Add('  },');
    coco.Add('  "images": [');
    coco.Add(Format('    {"id": 1, "file_name": "%s", "width": %d, "height": %d}',
      [C_Demo_Prefix + '_data.jpg', w, h]));
    coco.Add('  ],');
    coco.Add('  "annotations": [');
    coco.Add('    {');
    coco.Add('      "id": 1,');
    coco.Add('      "image_id": 1,');
    coco.Add('      "category_id": 1,');
    coco.Add(Format('      "bbox": [%d, %d, %d, %d],', [bx, by, bw, bh]));
    coco.Add(Format('      "area": %d,', [FMask_Px]));
    if seg <> '' then
      coco.Add('      "segmentation": [[' + seg + ']],')
    else
      coco.Add('      "segmentation": [],');
    coco.Add('      "iscrowd": 0');
    coco.Add('    }');
    coco.Add('  ],');
    coco.Add('  "categories": [');
    coco.Add(Format('    {"id": 1, "name": "%s", "supercategory": "sam3"}',
      [Trim(edWords.Text)]));
    coco.Add('  ]');
    coco.Add('}');
    if not Sam3WriteFileText(Sam3SideFile('_coco.json'), coco.Text) then
      Log('coco.json could not be written');
  finally
    coco.Free;
  end;
  Log(Format('coco written: bbox [%d,%d,%d,%d], %d segmentation point(s)',
    [bx, by, bw, bh, poly_lines]));

  { ---- checks, half of them straight off the disk ---- }
  SetLength(FRows, 0);
  FPass_Count := 0;

  bbox_in_frame := (bx >= 0) and (by >= 0) and (bx + bw <= w) and (by + bh <= h);
  Add_Row('bbox in frame', Format('[%d,%d,%d,%d]', [bx, by, bw, bh]),
    Format('inside %dx%d', [w, h]), bbox_in_frame);

  fill := FMask_Px / (bw * bh);
  Add_Row('bbox fill ratio', Format('%.4f', [fill], fs), '0.30 ~ 1.00',
    (fill >= 0.30) and (fill <= 1.0001));

  if loop <> nil then
    begin
      poly_ratio := stats.Poly_Area / FMask_Px;
      Add_Row('polygon area ratio', Format('%.4f (%d pts)', [poly_ratio, loop.Count],
        fs), '0.95 ~ 1.05', (poly_ratio >= 0.95) and (poly_ratio <= 1.05));
    end
  else
    Add_Row('polygon area ratio', 'trace failed', '0.95 ~ 1.05', False);

  { The honest row: rasterise the ring that was actually written, holes and all,
    and score it against the mask.  A trainer loads the file, not the stats. }
  if Length(ring_x) >= 3 then
    begin
      ring_area := 0;
      for i := 0 to Length(ring_x) - 1 do
        begin
          mi := (i + 1) mod Length(ring_x);
          ring_area := ring_area + ring_x[i] * ring_y[mi] - ring_x[mi] * ring_y[i];
        end;
      ring_area := Abs(ring_area) / 2;
      { holes are what stats subtracts and the file does not }
      hole_area := ring_area - stats.Poly_Area;
      ring_iou := Ring_Mask_IoU(ring_x, ring_y, w, h, FMask_Px, mask,
        ring_fill, ring_inter);
      Add_Row('ring vs mask IoU', Format('%.4f (holes filled)', [ring_iou], fs),
        '>= 0.9500', ring_iou >= 0.95);
      Log(Format('polygon note: outer ring %d pt = %.0f px; %d hole(s) hold %.0f px ' +
        'and are not written to poly.txt or the coco segmentation, so the file ' +
        'scores IoU %.4f against the mask (fill %d px, overlap %d px)',
        [Length(ring_x), ring_area, stats.Holes, hole_area, ring_iou, ring_fill,
         ring_inter]));
    end
  else
    Add_Row('ring vs mask IoU', 'no ring', '>= 0.9500', False);

  { Round trip from the file: parse the five fields a trainer would parse, turn them
    back into pixels, and intersect with the bbox the mask produced. }
  raw := Bytes_To_Raw(Sam3ReadFileBytes(Sam3SideFile('_yolo.txt')));
  tok := Words_Of(raw);
  fields_ok := (Length(tok) = 5) and (tok[0] = '0');
  fx := 0;
  fy := 0;
  fw := 0;
  fh := 0;
  if fields_ok then
    begin
      fx := StrToFloatDef(tok[1], -1, fs);
      fy := StrToFloatDef(tok[2], -1, fs);
      fw := StrToFloatDef(tok[3], -1, fs);
      fh := StrToFloatDef(tok[4], -1, fs);
      fields_ok := (fx >= 0) and (fy >= 0) and (fw > 0) and (fh > 0);
    end;
  Add_Row('yolo file fields', Format('%d field(s)', [Length(tok)]), '5, class 0',
    fields_ok);

  rw := Round(fw * w);
  rh := Round(fh * h);
  rx := Round((fx - fw / 2) * w);
  ry := Round((fy - fh / 2) * h);
  ix := Max(bx, rx);
  iy := Max(by, ry);
  iw := Min(bx + bw, rx + rw) - ix;
  ih := Min(by + bh, ry + rh) - iy;
  if (iw > 0) and (ih > 0) then
    inter := iw * ih
  else
    inter := 0;
  uni_ := bw * bh + rw * rh - inter;
  if uni_ > 0 then
    iou_box := inter / uni_
  else
    iou_box := 0;
  Add_Row('yolo round-trip IoU', Format('%.4f', [iou_box], fs), '>= 0.9990',
    (iou_box >= 0.999) and fields_ok);

  { The json has to contain the keys a loader reads, and the exact bbox text. }
  raw := Bytes_To_Raw(Sam3ReadFileBytes(Sam3SideFile('_coco.json')));
  Add_Row('coco keys', Format('bbox=%s seg=%s area=%s',
    [Str_Bool(Pos('"bbox":', raw) > 0), Str_Bool(Pos('"segmentation":', raw) > 0),
     Str_Bool(Pos('"area":', raw) > 0)]),
    'bbox / segmentation / area',
    (Pos('"bbox":', raw) > 0) and (Pos('"segmentation":', raw) > 0) and
    (Pos('"area":', raw) > 0) and
    (Pos(Format('"bbox": [%d, %d, %d, %d]', [bx, by, bw, bh]), raw) > 0));

  { And the polygon file must hold one "x,y" line per traced vertex. }
  raw := Bytes_To_Raw(Sam3ReadFileBytes(Sam3SideFile('_poly.txt')));
  sl := TStringList.Create;
  try
    sl.Text := raw;
    i := 0;
    for mi := 0 to sl.Count - 1 do
      if (Trim(sl[mi]) <> '') and (Copy(Trim(sl[mi]), 1, 1) <> '#') and
        (Pos(',', sl[mi]) > 0) then
        Inc(i);
    Add_Row('poly file points', Format('%d line(s)', [i]),
      Format('%d vertices', [poly_lines]), i = poly_lines);
  finally
    sl.Free;
  end;

  Add_Row('category == prompt', Trim(edWords.Text), 'same as --prompt',
    Pos(Format('"name": "%s"', [Trim(edWords.Text)]), 
      Bytes_To_Raw(Sam3ReadFileBytes(Sam3SideFile('_coco.json')))) > 0);

  { ---- views ---- }
  view_m := NewRaster();
  view_m.SetSize(w, h, RColor(16, 16, 18));
  Draw_Mask_View(mask, bx, by, bw, bh, loop, view_m);

  view_p := NewRaster();
  view_p.SetSize(w, h, RColor(16, 16, 18));
  Draw_Photo_View(FSource, bx, by, bw, bh, view_p);

  sheet := NewRaster();
  Build_Side_By_Side(view_m, view_p, sheet);

  try
    sheet.SaveToPNGFile(Sam3SideFile('_check.png'));
    Log('check sheet saved: _336_Sam3_Dataset_Labels_check.png');
  except
    on e: Exception do
      Log('saving the check sheet failed: ' + e.Message);
  end;
  if FWorker_Preview <> nil then
    DisposeObject([FWorker_Preview]);
  FWorker_Preview := sheet;
  sheet := nil;

  { ---- report file ---- }
  rep := TStringList.Create;
  try
    rep.LineBreak := #13#10;
    rep.Add(C_Demo_Prefix + '  -  label report');
    rep.Add('prompt   : ' + Trim(edWords.Text));
    rep.Add(Format('image    : %s  %dx%d', [C_Demo_Prefix + '_data.jpg', w, h]));
    rep.Add(Format('mask     : %d px  (%.2f%% of frame)',
      [FMask_Px, FMask_Px / (w * h) * 100], fs));
    rep.Add(Format('bbox     : [%d, %d, %d, %d]', [bx, by, bw, bh]));
    rep.Add(Format('yolo     : 0 %.6f %.6f %.6f %.6f', [cx / w, cy / h, bw / w, bh / h], fs));
    rep.Add(Format('polygon  : %d vertices', [poly_lines]));
    rep.Add('');
    for i := 0 to High(FRows) do
      rep.Add(Format('%-24s  %-18s  %-16s  %s',
        [FRows[i].Name, FRows[i].Value, FRows[i].Expect, Pass_Word(FRows[i].Pass)]));
    rep.Add('');
    rep.Add(Format('summary  : %d / %d PASS', [FPass_Count, Length(FRows)]));
    if not Sam3WriteFileText(Sam3SideFile('_report.txt'), rep.Text) then
      Log('report.txt could not be written');
  finally
    rep.Free;
  end;
  Log(Format('self check: %d / %d PASS', [FPass_Count, Length(FRows)]));

  DisposeObject([view_m, view_p]);
  DisposeObject([mask]);
  { Sam3_Geometry_From_Mask returns a graph owned by the caller; the last read of
    Surround happens above, so this is where it goes. }
  if graph <> nil then
    DisposeObject([graph]);

  FTotal_Ms := Int64(GetTickCount64 - t_all);
  Log(Format('done: total %d ms (inference %d ms)', [FTotal_Ms, FInfer_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T336DatasetLabelsForm.glResultRender(Sender: TObject);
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

procedure T336DatasetLabelsForm.Timer1Timer(Sender: TObject);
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

procedure T336DatasetLabelsForm.Save_Exit_Files;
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
        json.Add(Format('  "prompt": "%s",', [Trim(edWords.Text)]));
        json.Add(Format('  "mask": [%d, %d, %d],', [FMask_W, FMask_H, FMask_Px]));
        json.Add(Format('  "infer_ms": %d,', [FInfer_Ms]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add(Format('  "pass": "%d/%d",', [FPass_Count, Length(FRows)]));
        json.Add('  "checks": [');
        for i := 0 to High(FRows) do
          begin
            if i < High(FRows) then
              json.Add(Format('    {"name": "%s", "value": "%s", "expect": "%s", ' +
                '"pass": %s},',
                [FRows[i].Name, FRows[i].Value, FRows[i].Expect,
                 Str_Bool(FRows[i].Pass)]))
            else
              json.Add(Format('    {"name": "%s", "value": "%s", "expect": "%s", ' +
                '"pass": %s}',
                [FRows[i].Name, FRows[i].Value, FRows[i].Expect,
                 Str_Bool(FRows[i].Pass)]));
          end;
        json.Add('  ]');
        json.Add('}');
        if Sam3WriteFileText(Sam3SideFile('_result.json'), json.Text) then
          Log('result saved: ' + C_Json_File)
        else
          Log('the result could not be written');
      finally
        json.Free;
      end;
    end;

  if Sam3CaptureForm(Self, Sam3SideFile('_screen.png'), FDetail) then
    Log('screenshot saved: ' + C_Shot_File)
  else
    Log('screenshot failed: ' + FDetail);
  Log('=== demo _336 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
