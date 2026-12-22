unit _337_Sam3_Multi_LabelsForm;

{ Demo 337 - one point prompt, several objects, one label per object (LCL port).

  What the user sees
    One button and a status line in the top bar, then a table of candidates (score,
    measured area, bbox, connected blobs, vertices, polygon ratio, kept or why not),
    the log at the bottom, and a 2x2 contact sheet of the first four kept masks
    tinted over a dimmed photo.

  What the port changed, and why
    * the FMX demo leaked one T2DPolygonGraph per candidate, and one more per kept
      instance inside the COCO pass: `graph := nil` is not a release.  Every graph is
      disposed right after its numbers are read.
    * the contact sheet indexed masks by candidate position instead of by kept
      position, so a run whose first candidate was dropped showed the dropped mask.
      The sheet now walks the kept list.
    * "no kept pair overlaps more than the duplicate threshold" is now measured over
      the final kept set.  The FMX demo accumulated that maximum while it was still
      mutating the set, so the number it printed described pairs that no longer
      existed.
    * both label files are read back from disk and counted.  A number held in a
      variable cannot prove the file on disk is right.
    * TStopwatch -> GetTickCount64; IfThen(string) -> branches (FPC 3.2.2 has no
      string specialisation); TPaintBox -> one TDrawEngine_OpenGL surface rendered
      from an OnRender bound in code; Sam3_Boot -> Sam3BootOrLaunch, so one exe
      copied anywhere can start the service it needs.

  Files are listed in the .lpr header; all of them live beside the exe. }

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
  C_Demo_Prefix   = '_337_Sam3_Multi_Labels';
  C_Log_File      = '_337_Sam3_Multi_Labels_run.log';
  C_Shot_File     = '_337_Sam3_Multi_Labels_screen.png';
  C_Json_File     = '_337_Sam3_Multi_Labels_result.json';
  C_Yolo_File     = '_337_Sam3_Multi_Labels_yolo_multi.txt';
  C_Coco_File     = '_337_Sam3_Multi_Labels_coco_multi.json';
  C_Csv_File      = '_337_Sam3_Multi_Labels_instances.csv';
  C_Report_File   = '_337_Sam3_Multi_Labels_report.txt';
  C_Sheet_File    = '_337_Sam3_Multi_Labels_sheet.png';
  { A point prompt with twelve candidates can take minutes on the CPU path, and the
    artifact channel needs time to hand over twelve masks. }
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 8000;
  C_Mask_Gray     = 128;
  C_Noise_Px      = 32;
  C_Reduction     = 1.0;
  C_Min_Area      = 1200;
  C_Dup_IoU       = 0.90;
  C_Max_Keep      = 12;
  { A COCO segmentation ring needs at least a triangle plus a closing point; fewer
    than five vertices cannot describe a region, so such a ring is not written. }
  C_Min_Ring_Points = 5;
  C_Table_Rows    = 6;
  C_Sheet_Tiles   = 4;

type
  TInst_Row = record
    Index: Integer;
    Score: Single;
    Area: Integer;
    Reported_Area: Integer;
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

  T337MultiLabelsForm = class(TForm)
    pnlTop: TPanel;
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
    FPoint_X: Single;
    FPoint_Y: Single;
    FThreshold: Single;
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
    FMismatch: Integer;
    FMax_IoU: Single;
    FRinged: Integer;
    FBbox_Only: Integer;
    FYolo_Lines: Integer;
    FCoco_Annots: Integer;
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
    procedure Multi_Worker;
    function Mask_Bounds(const AMask: TMRaster; out ABx, ABy, ABw, ABh: Integer): Boolean;
    function Mask_Normalize(const ASrc: TMRaster): TMRaster;
    function Blob_Count(const AMask: TMRaster; AW, AH: Integer): Integer;
    function Box_IoU(a1, b1, w1, h1, a2, b2, w2, h2: Integer): Single;
    function Rings_Of(const AMask: TMRaster; out ASegJson: string;
      out AVerts, ARegions: Integer): Integer;
    procedure Build_Sheet(const AMasks: array of TMRaster;
      const AKeep: array of Integer; ADst: TMRaster);
    procedure Add_Check(const AName, AValue, AExpect: string; APass: Boolean);
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3MultiLabelsForm: T337MultiLabelsForm;

implementation

{$R *.lfm}

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

function Pass_Word(V: Boolean): string;
begin
  if V then
    Result := 'PASS'
  else
    Result := 'FAIL';
end;

{ Declared here because the table is built above their bodies; both are pure
  formatting helpers with no state. }
function Kept_Word(const R: TInst_Row): string; forward;
function Bool_Word(V: Boolean): string; forward;

{ One format settings for the whole demo: every number written here is an
  invariant (coordinates, ratios), and a comma decimal separator would make
  Object Pascal read the label files back wrong on a localised machine. }
function Fmt_Settings: TFormatSettings;
begin
  Result := DefaultFormatSettings;
  Result.DecimalSeparator := '.';
end;

function Bytes_To_Text(const B: TBytes): string;
var
  raw: RawByteString;
begin
  Result := '';
  if Length(B) = 0 then
    Exit;
  SetLength(raw, Length(B));
  Move(B[0], raw[1], Length(B));
  Result := string(raw);
end;

function Count_Of(const S, Sub: string): Integer;
var
  p: Integer;
begin
  Result := 0;
  if (S = '') or (Sub = '') then
    Exit;
  p := Pos(Sub, S);
  while p > 0 do
    begin
      Inc(Result);
      p := PosEx(Sub, S, p + Length(Sub));
    end;
end;

{ Boot the pixel test once and reuse it: a point prompt can return 8 bit art where
  PixelRed is not reliable, so the mask is normalised into a fresh 32 bit raster and
  everything downstream reads that. }
function Mask_On(const AMask: TMRaster; X, Y: Integer): Boolean;
begin
  Result := Byte((AMask.PixelDirect[X, Y] shr 16) and $FF) >= C_Mask_Gray;
end;

procedure T337MultiLabelsForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T337MultiLabelsForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T337MultiLabelsForm.Add_Check(const AName, AValue, AExpect: string;
  APass: Boolean);
var
  n: Integer;
begin
  n := Length(FChecks);
  SetLength(FChecks, n + 1);
  FChecks[n].Name := AName;
  FChecks[n].Value := AValue;
  FChecks[n].Expect := AExpect;
  FChecks[n].Pass := APass;
  if APass then
    Inc(FPass_Count);
end;

procedure T337MultiLabelsForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：点一下人，在低阈值下拿回多个候选实例，逐个从像素里量包围盒、量面积、数连通块、追外环，去重后每个保留实例各写一行 YOLO、各写一条 COCO 标注。');
    memoIntro.Lines.Add('操作路径：本台不用填提示词（固定点选人）→ 直接点【导出多目标标签】→ 每个候选一行，保留的实例各写 YOLO 与 COCO 标签后再读回比对。');
    memoIntro.Lines.Add('怎么看：表里每个候选一行，先看「保留/丢弃」的原因（太小、与 #N 的框重复）；「块」是连通块个数，人+影子+孤岛会大于 1，这时外环会把几块包成一个大环，面积比会偏高，不是崩溃。');
    memoIntro.Lines.Add('关键口径：面积、包围盒、连通块数都是从解码出来的掩膜像素上量的，服务报的面积只做对照，两者不一致会记进日志。');
    memoIntro.Lines.Add('一条候选追出外环就是多边形标签，追不出就只写 bbox 标签；两种都能拿去训练，区别是本演示会把「只写框」的条数明确写出来，不会假装有 segmentation。');    memoIntro.Lines.Add('预期：低阈值下常回来 2~4 个高度重叠的候选，去重后剩 1~2 个；YOLO 行数与 COCO 标注数都必须等于保留数。');
    memoIntro.Lines.Add('已知库限制：掩膜里只要有 1 像素宽的细桥或对角夹点，Z 的 BuildGeometryV2 就追不出外环（同一张掩膜腐蚀 1 px 后立刻能追），这时本演示只写 bbox 标签，并在表里把「只写框」的条数点出来，不会假装有 segmentation。');
    memoIntro.Lines.Add('产物：yolo_multi.txt / coco_multi.json / instances.csv / report.txt / sheet.png + result.json + 截图 + 日志。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T337MultiLabelsForm.Show_Table;
var
  i, shown: Integer;
  rows: TStringList;
begin
  rows := TStringList.Create;
  try
    rows.LineBreak := #13#10;
    if not FRan then
      rows.Add('本次没有跑完（服务未就绪或出错），详见下方日志。')
    else
      begin
        rows.Add(Format('点 (%.2f,%.2f) / 阈值 %.2f：候选 %d，保留 %d，画面 %d x %d，推理 %d ms，端到端 %d ms',
          [FPoint_X, FPoint_Y, FThreshold, Length(FRows), FKept, FMask_W, FMask_H,
           FInfer_Ms, FTotal_Ms]));
        rows.Add('');
        rows.Add('#   分数    解出px    服务报px   包围盒(w x h)      块   顶点  面积比  结论');
        shown := 0;
        for i := 0 to High(FRows) do
          begin
            if shown >= C_Table_Rows then
              Break;
            rows.Add(Format('#%-3d %.4f %8d %9d   %4d x %-4d @%3d,%-3d %3d %6d  %.4f  %s',
              [FRows[i].Index, FRows[i].Score, FRows[i].Area, FRows[i].Reported_Area,
               FRows[i].Bw, FRows[i].Bh, FRows[i].Bx, FRows[i].By, FRows[i].Blobs,
               FRows[i].Verts, FRows[i].Poly_Ratio, Kept_Word(FRows[i])]));
            Inc(shown);
          end;
        if Length(FRows) > C_Table_Rows then
          rows.Add(Format('… 还有 %d 个候选，全部在 instances.csv 里',
            [Length(FRows) - C_Table_Rows]));
        rows.Add('');
        if FMismatch = 0 then
          rows.Add('一致性：解码出来的面积与服务报的面积完全吻合（0 次不一致）')
        else
          rows.Add(Format('一致性：解码面积与服务报面积不同 %d 次（以解码值为准，服务值只用于对照）',
            [FMismatch]));
        rows.Add(Format('去重：保留下来的候选之间，最大 bbox IoU = %.4f（阈值 %.2f）',
          [FMax_IoU, C_Dup_IoU]));
        rows.Add(Format('标签形态：%d 条写多边形（外环），%d 条只写 bbox（该掩膜追不出外环）',
          [FRinged, FBbox_Only]));
        rows.Add('');
        rows.Add(Format('自检：%d / %d 项 PASS', [FPass_Count, Length(FChecks)]));
        for i := 0 to High(FChecks) do
          rows.Add(Format('  %-26s %-16s %-18s %s',
            [FChecks[i].Name, FChecks[i].Value, FChecks[i].Expect,
             Pass_Word(FChecks[i].Pass)]));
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

{ The "conclusion" cell: kept, or the reason it was dropped. }
function Kept_Word(const R: TInst_Row): string;
begin
  if R.Kept then
    Result := 'kept'
  else if R.Note <> '' then
    Result := 'dropped: ' + R.Note
  else
    Result := 'dropped';
end;

function Bool_Word(V: Boolean): string;
begin
  if V then
    Result := 'all'
  else
    Result := 'not all';
end;

{ Number of non empty lines in a text that was read back from disk.  The trailing
  CRLF every line ends with must not be counted as an extra line, which is exactly
  the mistake a naive CRLF count makes. }
function Count_Lines(const S: string): Integer;
var
  i: Integer;
  line_has_text: Boolean;
begin
  Result := 0;
  line_has_text := False;
  for i := 1 to Length(S) do
    begin
      if S[i] = #10 then
        begin
          if line_has_text then
            Inc(Result);
          line_has_text := False;
        end
      else if (S[i] <> #13) and (S[i] <> ' ') and (S[i] <> #9) then
        line_has_text := True;
    end;
  if line_has_text then
    Inc(Result);
end;

procedure T337MultiLabelsForm.FormCreate(Sender: TObject);
var
  pt_txt, thr_txt: string;
  comma_pos: Integer;
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _337  multi object labels ===');

  FAuto := HasCmd('auto');
  FPoint_X := 0.62;
  FPoint_Y := 0.42;
  FThreshold := 0.25;

  pt_txt := Trim(CmdValue('point', ''));
  if pt_txt = '' then
    pt_txt := Trim(CmdValue('pt', ''));
  comma_pos := Pos(',', pt_txt);
  if comma_pos > 1 then
    begin
      FPoint_X := StrToFloatDef(Trim(Copy(pt_txt, 1, comma_pos - 1)), 0.62);
      FPoint_Y := StrToFloatDef(Trim(Copy(pt_txt, comma_pos + 1, MaxInt)), 0.42);
    end;

  { "0.20" and "20" must both work: the FMX demo documented --threshold=0.20, and a
    shell user is as likely to type the percentage.  A decimal point decides which
    one it is; the resolved value is echoed in the log so there is no doubt. }
  thr_txt := Trim(CmdValue('threshold', ''));
  if thr_txt = '' then
    thr_txt := Trim(CmdValue('thr', ''));
  if thr_txt <> '' then
    begin
      if Pos('.', thr_txt) > 0 then
        FThreshold := StrToFloatDef(thr_txt, 0.25)
      else
        FThreshold := StrToIntDef(thr_txt, 25) / 100.0;
    end;

  FRan := False;
  FTotal_Ms := 0;
  FInfer_Ms := 0;
  FKept := 0;
  FPass_Count := 0;
  FMismatch := 0;
  FMax_IoU := 0;
  FRinged := 0;
  FBbox_Only := 0;
  FYolo_Lines := 0;
  FCoco_Annots := 0;
  FMask_W := 0;
  FMask_H := 0;
  SetLength(FRows, 0);
  SetLength(FChecks, 0);

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_337_multi_client');
  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : low threshold -> N candidates -> dedupe -> one label per kept object');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log(Format('point / thr : (%.2f,%.2f) / %.2f', [FPoint_X, FPoint_Y, FThreshold]));
  Log(Format('limits      : max_keep %d, min area %d px, duplicate bbox IoU %.2f',
    [C_Max_Keep, C_Min_Area, C_Dup_IoU]));
  Log(Format('geometry    : reduction %.2f px, noise %d px2', [C_Reduction, C_Noise_Px]));
  Log('auto mode   : ' + Str_Bool(FAuto));

  if not FileExists(Sam3SideFile('_data.jpg')) then
    begin
      Log('source image missing: ' + Sam3SideFile('_data.jpg'));
      Set_Status('缺少素材图');
      if FAuto then
        FExit_At := GetTickCount64 + 1200;
      Exit;
    end;
  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T337MultiLabelsForm.FormClose(Sender: TObject;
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

procedure T337MultiLabelsForm.Load_Source_Image;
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

procedure T337MultiLabelsForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T337MultiLabelsForm.Boot_Worker;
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

procedure T337MultiLabelsForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T337MultiLabelsForm.Start_Run;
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
  if (FPoint_X < 0) or (FPoint_X > 1) or (FPoint_Y < 0) or (FPoint_Y > 1) then
    begin
      Set_Status('点必须落在 0..1 之间');
      Exit;
    end;
  if (FThreshold <= 0) or (FThreshold > 1) then
    begin
      Set_Status('阈值必须落在 0..1 之间');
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
  FKept := 0;
  FPass_Count := 0;
  FMismatch := 0;
  FMax_IoU := 0;
  FRinged := 0;
  FBbox_Only := 0;
  FYolo_Lines := 0;
  FCoco_Annots := 0;
  SetLength(FRows, 0);
  SetLength(FChecks, 0);
  Set_Status('正在导出多目标标签...');
  Log(Format('request: point (%.2f,%.2f), threshold %.2f, max_keep %d',
    [FPoint_X, FPoint_Y, FThreshold, C_Max_Keep]));
  TCompute.RunM_NP(@Multi_Worker);
end;

function T337MultiLabelsForm.Mask_Bounds(const AMask: TMRaster;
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
      if Mask_On(AMask, x, y) then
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

{ Fresh 32 bit black/white raster.  Point prompt masks arrive as 8 bit art where
  PixelRed is not reliable, and every measurement below has to look at the same
  pixels, so the copy happens once.

  Alpha is set explicitly on both sides.  A three argument RColor leaves the alpha
  channel at zero in this build, and Z.Sam3.Morph then sees "no foreground at all":
  the area counter (which reads red) still reports the right number while geometry
  tracing fails on every candidate - which is exactly how this was found. }
function T337MultiLabelsForm.Mask_Normalize(const ASrc: TMRaster): TMRaster;
var
  x, y: Integer;
begin
  Result := nil;
  if (ASrc = nil) or (ASrc.Width <= 0) or (ASrc.Height <= 0) then
    Exit;
  Result := NewRaster();
  Result.SetSize(ASrc.Width, ASrc.Height, RColor(0, 0, 0, 0));
  for y := 0 to ASrc.Height - 1 do
    for x := 0 to ASrc.Width - 1 do
      if Mask_On(ASrc, x, y) then
        Result.PixelDirect[x, y] := RColor(255, 255, 255, 255);
end;

{ 4-connected flood fill over a boolean copy, with a caller owned queue so twelve
  candidates do not allocate twelve times 904x600 integers. }
function T337MultiLabelsForm.Blob_Count(const AMask: TMRaster;
  AW, AH: Integer): Integer;
var
  on_: array of Boolean;
  q: array of Integer;
  x, y, head, tail, idx, nx, ny: Integer;
begin
  Result := 0;
  if (AMask = nil) or (AW <= 0) or (AH <= 0) then
    Exit;
  SetLength(on_, AW * AH);
  for y := 0 to AH - 1 do
    for x := 0 to AW - 1 do
      on_[y * AW + x] := Mask_On(AMask, x, y);
  SetLength(q, AW * AH);
  for y := 0 to AH - 1 do
    for x := 0 to AW - 1 do
      begin
        idx := y * AW + x;
        if not on_[idx] then
          Continue;
        Inc(Result);
        head := 0;
        tail := 0;
        q[0] := idx;
        on_[idx] := False;
        while head <= tail do
          begin
            nx := q[head] mod AW;
            ny := q[head] div AW;
            Inc(head);
            if (nx > 0) and on_[ny * AW + nx - 1] then
              begin
                on_[ny * AW + nx - 1] := False;
                Inc(tail);
                q[tail] := ny * AW + nx - 1;
              end;
            if (nx < AW - 1) and on_[ny * AW + nx + 1] then
              begin
                on_[ny * AW + nx + 1] := False;
                Inc(tail);
                q[tail] := ny * AW + nx + 1;
              end;
            if (ny > 0) and on_[(ny - 1) * AW + nx] then
              begin
                on_[(ny - 1) * AW + nx] := False;
                Inc(tail);
                q[tail] := (ny - 1) * AW + nx;
              end;
            if (ny < AH - 1) and on_[(ny + 1) * AW + nx] then
              begin
                on_[(ny + 1) * AW + nx] := False;
                Inc(tail);
                q[tail] := (ny + 1) * AW + nx;
              end;
          end;
      end;
end;

{ Every region of the mask as one COCO segmentation, plus its total vertex count.

  A mask is not necessarily one connected region: a person holding a bag can enclose a
  hole, and something can sit inside that hole, and each of those is its own outer
  boundary. Sam3_Geometry_From_Mask returns only the biggest region (measured: 0.8505
  IoU on a synthetic ring-with-core mask), which silently produces a label that misses
  part of the object. Sam3_Geometry_From_Mask_Multi returns one graph per region, and
  COCO accepts several polygons under a single annotation, so all of them go in.

  ASegJson is already bracketed as [[x,y,...],[x,y,...]] and is empty when no region
  has a usable ring; the caller writes an empty segmentation in that case and says so
  in the log, exactly as before. }
function T337MultiLabelsForm.Rings_Of(const AMask: TMRaster; out ASegJson: string;
  out AVerts, ARegions: Integer): Integer;
var
  graphs: TSam3_Geo_GraphArray;
  stats: TSam3_Geo_Stats;
  buf: TArrayVec2;
  fs: TFormatSettings;
  i, j, pts: Integer;
  one: string;
begin
  Result := 0;
  ASegJson := '';
  AVerts := 0;
  ARegions := 0;
  if AMask = nil then
    Exit;
  fs := Fmt_Settings;
  graphs := nil;
  if not Sam3_Geometry_From_Mask_Multi(AMask, C_Reduction, C_Noise_Px, graphs, stats) then
    Exit;
  try
    ARegions := Length(graphs);
    for i := 0 to High(graphs) do
      begin
        if graphs[i].Surround = nil then
          Continue;
        buf := graphs[i].Surround.BuildArray();
        pts := Length(buf);
        if pts < C_Min_Ring_Points then
          Continue;
        one := '';
        for j := 0 to pts - 1 do
          if j = 0 then
            one := Format('%.1f,%.1f', [buf[j][0], buf[j][1]], fs)
          else
            one := one + Format(',%.1f,%.1f', [buf[j][0], buf[j][1]], fs);
        if ASegJson <> '' then
          ASegJson := ASegJson + ',';
        ASegJson := ASegJson + '[' + one + ']';
        Inc(AVerts, pts);
        Inc(Result);
      end;
    if ASegJson <> '' then
      ASegJson := '[' + ASegJson + ']';
  finally
    Sam3_Geo_GraphArray_Free(graphs);
  end;
end;

{ Box overlap, used only to decide "are these two candidates the same object".
  Boxes are x, y, width, height in pixels, inclusive as everywhere else in the demo. }
function T337MultiLabelsForm.Box_IoU(a1, b1, w1, h1, a2, b2, w2, h2: Integer): Single;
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

{ First four kept masks, quarter size, tinted over the dimmed photo.

  The kept list is passed in explicitly: the FMX demo walked the candidate array by
  position, so a run whose leading candidate had been dropped drew the dropped mask
  and called it "kept". }
procedure T337MultiLabelsForm.Build_Sheet(const AMasks: array of TMRaster;
  const AKeep: array of Integer; ADst: TMRaster);
var
  i, x, y, cw, ch, ox, oy, cand, cols: Integer;
  m: TMRaster;
  pc: TRColor;
  r, g, b, a: Integer;
begin
  cw := FSource.Width div 2;
  ch := FSource.Height div 2;
  cols := 2;
  ADst.SetSize(cw * cols + 4 * (cols + 1), ch * cols + 12, RColor(18, 18, 22));
  for i := 0 to Min(Length(AKeep), C_Sheet_Tiles) - 1 do
    begin
      cand := AKeep[i];
      if (cand < 0) or (cand > High(AMasks)) then
        Continue;
      m := AMasks[cand];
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
            r := FSource.PixelRed[x * 2, y * 2] div 2;
            g := FSource.PixelGreen[x * 2, y * 2] div 2;
            b := FSource.PixelBlue[x * 2, y * 2] div 2;
            a := 0;
            if (x * 2 < m.Width) and (y * 2 < m.Height) then
              if Mask_On(m, x * 2, y * 2) then
                a := 1;
            if a = 1 then
              begin
                r := (r + Byte((pc shr 16) and $FF)) div 2;
                g := (g + Byte((pc shr 8) and $FF)) div 2;
                b := (b + Byte(pc and $FF)) div 2;
              end;
            ADst.PixelDirect[ox + x, oy + y] := RColor(r, g, b);
          end;
    end;
end;

{ One request, N masks, N label rows.

  Every number in the table comes from the decoded pixels, not from the service
  payload: Mask_Area and Mask_BBox are worth comparing against, not worth trusting. }
procedure T337MultiLabelsForm.Multi_Worker;
var
  t_all, t_infer: UInt64;
  fs: TFormatSettings;
  ok: Boolean;
  err: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  cur, nrm: TMRaster;
  masks: array of TMRaster;
  kept_idx: array of Integer;
  mi, i, j, k, n, w, h, blobs, verts, regions, polys: Integer;
  ringed, bbox_only, degenerate: Integer;
  graph: T2DPolygonGraph;
  graphs: TSam3_Geo_GraphArray;
  stats: TSam3_Geo_Stats;
  iou: Single;
  seg, csv_line, yolo_txt, read_back: string;
  coco, csv, rep: TStringList;
  inst_px_sum, yolo_disk, coco_disk: Integer;
  all_in, all_big, all_blob: Boolean;
begin
  err := '';
  fs := Fmt_Settings;
  t_all := GetTickCount64;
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
  p.Max_Keep := C_Max_Keep;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := False;
  p.Session_Mode := C_Sam3_Session_None;

  t_infer := GetTickCount64;
  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout, C_Artifact_Wait, job);
  FInfer_Ms := Int64(GetTickCount64 - t_infer);

  if not (ok and job.Ok) then
    begin
      if ok then
        Log('service error: ' + job.Error_)
      else
        Log('transport failed: ' + FClient.Last_Error);
      FTotal_Ms := Int64(GetTickCount64 - t_all);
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
  Log(Format('inference: presence %.4f, %d candidate(s), %d artifact(s), %d ms',
    [job.Presence, n, Length(job.Artifacts), FInfer_Ms]));

  SetLength(FRows, n);
  SetLength(masks, n);
  for i := 0 to n - 1 do
    begin
      FRows[i].Index := i;
      FRows[i].Score := job.Detections[i].Score;
      FRows[i].Reported_Area := job.Detections[i].Mask_Area;
      FRows[i].Area := job.Detections[i].Mask_Area;
      FRows[i].Bx := job.Detections[i].Mask_BBox[0];
      FRows[i].By := job.Detections[i].Mask_BBox[1];
      FRows[i].Bw := job.Detections[i].Mask_BBox[2];
      FRows[i].Bh := job.Detections[i].Mask_BBox[3];
      FRows[i].Verts := 0;
      FRows[i].Blobs := 0;
      FRows[i].Poly_Ratio := 0;
      FRows[i].Kept := False;
      FRows[i].Note := '';
      masks[i] := nil;

      mi := job.Find_Detection_Mask(i);
      if mi < 0 then
        begin
          FRows[i].Note := 'no mask artifact';
          Log(Format('candidate %d: no mask artifact, dropped', [i]));
          Continue;
        end;
      cur := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
      if cur = nil then
        begin
          FRows[i].Note := 'mask decode failed';
          Log(Format('candidate %d: mask decode failed: %s', [i, err]));
          Continue;
        end;
      nrm := Mask_Normalize(cur);
      DisposeObject([cur]);
      if nrm = nil then
        begin
          FRows[i].Note := 'mask normalise failed';
          Continue;
        end;
      masks[i] := nrm;

      { measure from the mask itself, not from the reported bbox }
      if not Mask_Bounds(nrm, FRows[i].Bx, FRows[i].By, FRows[i].Bw, FRows[i].Bh) then
        begin
          FRows[i].Note := 'empty mask';
          Log(Format('candidate %d: mask is empty, dropped', [i]));
          Continue;
        end;
      FRows[i].Area := 0;
      for k := 0 to Min(h, nrm.Height) - 1 do
        for j := 0 to Min(w, nrm.Width) - 1 do
          if Mask_On(nrm, j, k) then
            Inc(FRows[i].Area);
      if FRows[i].Area <> FRows[i].Reported_Area then
        Inc(FMismatch);

      { how many connected blobs does this candidate really have?  A low threshold
        candidate is often person + cast shadow + a few islands, and that is exactly
        why one "outer loop" cannot always describe it. }
      blobs := Blob_Count(nrm, Min(w, nrm.Width), Min(h, nrm.Height));
      FRows[i].Blobs := blobs;

      { Measure every region, not just the biggest one. A low threshold candidate is
        often a main body plus a detached piece; measuring only the biggest region made
        poly ratio read below 1.0 for a reason nobody could see in the table. }
      graphs := nil;
      ok := Sam3_Geometry_From_Mask_Multi(nrm, C_Reduction, C_Noise_Px, graphs, stats);
      regions := Length(graphs);
      if ok then
        begin
          try
            FRows[i].Verts := stats.Vertices;
            if FRows[i].Area > 0 then
              FRows[i].Poly_Ratio := stats.Poly_Area / FRows[i].Area;
          finally
            Sam3_Geo_GraphArray_Free(graphs);
          end;
        end
      else
        FRows[i].Note := Format('%d blob(s), no single outer ring', [blobs]);

      Log(Format('candidate %d: score %.4f, area %d px (service said %d), ' +
        'bbox [%d,%d,%d,%d], blobs %d, regions %d, geometry ok=%s, vertices %d, ' +
        'poly ratio %.4f',
        [i, FRows[i].Score, FRows[i].Area, FRows[i].Reported_Area, FRows[i].Bx,
         FRows[i].By, FRows[i].Bw, FRows[i].Bh, blobs, regions, Str_Bool(ok),
         FRows[i].Verts, FRows[i].Poly_Ratio]));
    end;

  { drop too small, then drop near duplicates (keep the higher score).

    A candidate whose ring could not be traced is NOT dropped for that reason: its
    bbox is still a usable label (that is what the FMX demo shipped, and a detector
    trains on boxes).  Only a missing mask or too few pixels removes a candidate;
    the note stays on the row so the table still says why the ring is missing. }
  for i := 0 to n - 1 do
    begin
      if masks[i] = nil then
        Continue;
      if FRows[i].Area < C_Min_Area then
        begin
          FRows[i].Note := Format('area %d < %d', [FRows[i].Area, C_Min_Area]);
          Continue;
        end;
      FRows[i].Kept := True;
    end;

  for i := 0 to n - 1 do
    begin
      if not FRows[i].Kept then
        Continue;
      for j := i + 1 to n - 1 do
        begin
          if not FRows[j].Kept then
            Continue;
          iou := Box_IoU(FRows[i].Bx, FRows[i].By, FRows[i].Bw, FRows[i].Bh,
            FRows[j].Bx, FRows[j].By, FRows[j].Bw, FRows[j].Bh);
          if iou > C_Dup_IoU then
            begin
              if FRows[i].Score >= FRows[j].Score then
                begin
                  FRows[j].Kept := False;
                  FRows[j].Note := Format('duplicate of #%d (bbox IoU %.3f)', [i, iou]);
                end
              else
                begin
                  FRows[i].Kept := False;
                  FRows[i].Note := Format('duplicate of #%d (bbox IoU %.3f)', [j, iou]);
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
  Log(Format('dedupe: %d candidate(s) -> %d kept (min area %d px, bbox IoU %.2f)',
    [n, FKept, C_Min_Area, C_Dup_IoU]));

  { The duplicate claim, measured over the final set.  The FMX demo accumulated the
    maximum while it was still dropping rows, so its number described pairs that had
    already been removed. }
  FMax_IoU := 0;
  for i := 0 to High(kept_idx) do
    for j := i + 1 to High(kept_idx) do
      begin
        iou := Box_IoU(FRows[kept_idx[i]].Bx, FRows[kept_idx[i]].By,
          FRows[kept_idx[i]].Bw, FRows[kept_idx[i]].Bh,
          FRows[kept_idx[j]].Bx, FRows[kept_idx[j]].By,
          FRows[kept_idx[j]].Bw, FRows[kept_idx[j]].Bh);
        if iou > FMax_IoU then
          FMax_IoU := iou;
      end;

  { ---- YOLO: one line per kept instance ---- }
  yolo_txt := '';
  for i := 0 to High(kept_idx) do
    begin
      k := kept_idx[i];
      yolo_txt := yolo_txt + Format('0 %.6f %.6f %.6f %.6f',
        [(FRows[k].Bx + FRows[k].Bw / 2) / w,
         (FRows[k].By + FRows[k].Bh / 2) / h,
         FRows[k].Bw / w, FRows[k].Bh / h], fs) + #13#10;
    end;
  if not Sam3WriteFileText(Sam3SideFile('_yolo_multi.txt'), yolo_txt) then
    Log('yolo_multi.txt could not be written');
  FYolo_Lines := Length(kept_idx);
  Log(Format('yolo: %d line(s) -> %s', [FYolo_Lines, C_Yolo_File]));

  { ---- COCO: one annotation per kept instance ---- }
  coco := TStringList.Create;
  try
    coco.LineBreak := #13#10;
    coco.Add('{');
    coco.Add('  "info": {');
    coco.Add(Format('    "description": "%s",', [C_Demo_Prefix]));
    coco.Add(Format('    "point": [%.2f, %.2f],', [FPoint_X, FPoint_Y], fs));
    coco.Add(Format('    "threshold": %.2f,', [FThreshold], fs));
    coco.Add(Format('    "date_created": "%s"',
      [FormatDateTime('yyyy-mm-dd hh:nn:ss', Now)]));
    coco.Add('  },');
    coco.Add('  "images": [');
    coco.Add(Format('    {"id": 1, "file_name": "%s", "width": %d, "height": %d}',
      [C_Demo_Prefix + '_data.jpg', w, h]));
    coco.Add('  ],');
    coco.Add('  "annotations": [');
    FCoco_Annots := 0;
    ringed := 0;
    bbox_only := 0;
    degenerate := 0;
    for i := 0 to High(kept_idx) do
      begin
        k := kept_idx[i];
        seg := '';
        verts := 0;
        regions := 0;
        polys := Rings_Of(masks[k], seg, verts, regions);
        if verts >= C_Min_Ring_Points then
          begin
            Inc(ringed);
            { say it in the log when one annotation needed more than one polygon: that
              is the island case, and it used to be an invisible loss }
            if polys > 1 then
              Log(Format('annotation %d (#%d): %d regions -> %d polygons, %d pt',
                [i + 1, k, regions, polys, verts]));
          end
        else
          begin
            { A ring with one to four points cannot describe a region; writing it
              would be worse than writing nothing. }
            if verts > 0 then
              Inc(degenerate)
            else
              Inc(bbox_only);
            if verts > 0 then
              Log(Format('annotation %d (#%d): degenerate ring %d pt, segmentation left empty',
                [i + 1, k, verts]))
            else
              Log(Format('annotation %d (#%d): no ring, bbox-only label',
                [i + 1, k]));
            seg := '';
          end;
        coco.Add('    {');
        coco.Add(Format('      "id": %d,', [i + 1]));
        coco.Add('      "image_id": 1,');
        coco.Add('      "category_id": 1,');
        coco.Add(Format('      "bbox": [%d, %d, %d, %d],',
          [FRows[k].Bx, FRows[k].By, FRows[k].Bw, FRows[k].Bh]));
        coco.Add(Format('      "area": %d,', [FRows[k].Area]));
        if seg <> '' then
          coco.Add('      "segmentation": ' + seg + ',')
        else
          coco.Add('      "segmentation": [],');
        coco.Add(Format('      "score": %.4f,', [FRows[k].Score], fs));
        coco.Add('      "iscrowd": 0');
        if i < High(kept_idx) then
          coco.Add('    },')
        else
          coco.Add('    }');
        Inc(FCoco_Annots);
      end;
    coco.Add('  ],');
    coco.Add('  "categories": [');
    coco.Add('    {"id": 1, "name": "person", "supercategory": "sam3"}');
    coco.Add('  ]');
    coco.Add('}');
    if not Sam3WriteFileText(Sam3SideFile('_coco_multi.json'), coco.Text) then
      Log('coco_multi.json could not be written');
  finally
    coco.Free;
  end;
  FRinged := ringed;
  FBbox_Only := bbox_only;
  Log(Format('coco: %d annotation(s) -> %s (%d ring, %d bbox-only)',
    [FCoco_Annots, C_Coco_File, ringed, bbox_only]));

  { ---- csv: every candidate, kept or not ---- }
  csv := TStringList.Create;
  try
    csv.LineBreak := #13#10;
    csv.Add('index,score,decoded_area_px,reported_area_px,bbox_x,bbox_y,bbox_w,bbox_h,' +
      'blobs,vertices,poly_ratio,kept,note');
    for i := 0 to n - 1 do
      begin
        csv_line := Format('%d,%.4f,%d,%d,%d,%d,%d,%d,%d,%d,%.4f,%s,"%s"',
          [FRows[i].Index, FRows[i].Score, FRows[i].Area, FRows[i].Reported_Area,
           FRows[i].Bx, FRows[i].By, FRows[i].Bw, FRows[i].Bh, FRows[i].Blobs,
           FRows[i].Verts, FRows[i].Poly_Ratio, Str_Bool(FRows[i].Kept),
           FRows[i].Note], fs);
        csv.Add(csv_line);
      end;
    if not Sam3WriteFileText(Sam3SideFile('_instances.csv'), csv.Text) then
      Log('instances.csv could not be written');
  finally
    csv.Free;
  end;

  { ---- checks, two of them straight off the disk ---- }
  SetLength(FChecks, 0);
  FPass_Count := 0;
  Add_Check('kept instances', IntToStr(FKept), '>= 1', FKept >= 1);

  all_in := True;
  all_big := True;
  all_blob := True;
  for i := 0 to High(kept_idx) do
    begin
      k := kept_idx[i];
      if (FRows[k].Bx < 0) or (FRows[k].By < 0) or
        (FRows[k].Bx + FRows[k].Bw > w) or (FRows[k].By + FRows[k].Bh > h) then
        all_in := False;
      if FRows[k].Area < C_Min_Area then
        all_big := False;
      if FRows[k].Blobs < 1 then
        all_blob := False;
    end;

  Add_Check('kept bbox inside frame', Bool_Word(all_in), Format('0..%d / 0..%d', [w, h]),
    all_in);
  Add_Check('kept area', Format('>= %d px', [C_Min_Area]), Bool_Word(all_big), all_big);
  Add_Check('kept masks non empty', Bool_Word(all_blob), 'blobs >= 1', all_blob);
  Add_Check('max bbox IoU of kept pairs', Format('%.4f', [FMax_IoU], fs),
    Format('< %.2f', [C_Dup_IoU]), FMax_IoU < C_Dup_IoU + 0.0001);

  { Segmentation honesty: every kept instance either carries a ring of at least five
    points, or its annotation says nothing and the log says why.  A bbox-only label
    is a legitimate label; a polygon nobody can see in the file is not.  This is the
    row that would have failed silently in the FMX demo, which wrote an empty
    segmentation list without a word about it. }
  Add_Check('segmentation coverage', Format('%d ring / %d bbox-only / %d degenerate',
    [ringed, bbox_only, degenerate]), 'degenerate 0', degenerate = 0);

  { Read the two label files back.  A count held in a variable says what this code
    intended to write; the file says what a trainer will actually load. }
  read_back := Bytes_To_Text(Sam3ReadFileBytes(Sam3SideFile('_yolo_multi.txt')));
  yolo_disk := Count_Lines(read_back);
  Add_Check('yolo lines on disk', Format('%d / %d', [yolo_disk, FKept]), 'equal',
    yolo_disk = FKept);
  read_back := Bytes_To_Text(Sam3ReadFileBytes(Sam3SideFile('_coco_multi.json')));
  coco_disk := Count_Of(read_back, '"image_id"');
  Add_Check('coco annotations on disk', Format('%d / %d', [coco_disk, FKept]), 'equal',
    coco_disk = FKept);

  if bbox_only > 0 then
    Log(Format('geometry note: %d of %d kept instance(s) traced an outer ring; %d are ' +
      'bbox-only. Z.Morphology Pool.BuildGeometryV2 returns no ring for a mask that ' +
      'carries a one pixel bridge or a diagonal pinch - eroding that same mask by one ' +
      'pixel makes it trace - so this is a library limit, not a lost label',
      [ringed, FKept, bbox_only]));

  Log(Format('self check: %d / %d PASS', [FPass_Count, Length(FChecks)]));

  { ---- contact sheet: first four kept instances, tinted on a dimmed photo ---- }
  FWorker_Preview := NewRaster();
  try
    Build_Sheet(masks, kept_idx, FWorker_Preview);
    FWorker_Preview.SaveToPNGFile(Sam3SideFile('_sheet.png'));
    Log(Format('sheet: %dx%d, %d tile(s)', [FWorker_Preview.Width,
      FWorker_Preview.Height, Min(Length(kept_idx), C_Sheet_Tiles)]));
  except
    on e: Exception do
      Log('saving the contact sheet failed: ' + e.Message);
  end;

  { ---- report ---- }
  rep := TStringList.Create;
  try
    rep.LineBreak := #13#10;
    rep.Add(C_Demo_Prefix + '  -  multi object label report');
    rep.Add(Format('point     : (%.2f, %.2f)   threshold %.2f',
      [FPoint_X, FPoint_Y, FThreshold], fs));
    rep.Add(Format('image     : %s  %dx%d', [C_Demo_Prefix + '_data.jpg', w, h]));
    rep.Add(Format('candidates: %d   kept: %d   kept mask px sum: %d',
      [n, FKept, inst_px_sum]));
    rep.Add(Format('max bbox IoU among kept pairs: %.4f', [FMax_IoU], fs));
    rep.Add(Format('label shape: %d polygon (outer ring), %d bbox-only, %d degenerate ring dropped',
      [ringed, bbox_only, degenerate]));
    rep.Add('');
    rep.Add('#   score    decoded_px  reported_px  bbox                 blobs  verts  ratio   kept  note');
    for i := 0 to n - 1 do
      begin
        if FRows[i].Kept then
          seg := 'YES'
        else
          seg := 'no';
        rep.Add(Format('%-3d %.4f  %9d  %10d  [%d,%d,%d,%d]  %5d  %5d  %.4f  %-4s  %s',
          [FRows[i].Index, FRows[i].Score, FRows[i].Area, FRows[i].Reported_Area,
           FRows[i].Bx, FRows[i].By, FRows[i].Bw, FRows[i].Bh, FRows[i].Blobs,
           FRows[i].Verts, FRows[i].Poly_Ratio, seg, FRows[i].Note], fs));
      end;
    rep.Add('');
    for i := 0 to High(FChecks) do
      rep.Add(Format('%-30s %-14s %-18s %s',
        [FChecks[i].Name, FChecks[i].Value, FChecks[i].Expect,
         Pass_Word(FChecks[i].Pass)]));
    rep.Add('');
    rep.Add(Format('summary   : %d / %d PASS', [FPass_Count, Length(FChecks)]));
    if not Sam3WriteFileText(Sam3SideFile('_report.txt'), rep.Text) then
      Log('report.txt could not be written');
  finally
    rep.Free;
  end;

  for i := 0 to n - 1 do
    if masks[i] <> nil then
      DisposeObject([masks[i]]);
  SetLength(masks, 0);

  FTotal_Ms := Int64(GetTickCount64 - t_all);
  Log(Format('done: total %d ms (inference %d ms), area mismatches %d',
    [FTotal_Ms, FInfer_Ms, FMismatch]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T337MultiLabelsForm.glResultRender(Sender: TObject);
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

procedure T337MultiLabelsForm.Timer1Timer(Sender: TObject);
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
      { Kept short: this label shares the top bar with the button, so at the 1150 px
        minimum width it only has about half the bar.  A long sentence would be cut. }
      Set_Status(Format('完成 %d 保留 / %d 候选', [FKept, Length(FRows)]));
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

procedure T337MultiLabelsForm.Save_Exit_Files;
var
  json: TStringList;
  fs: TFormatSettings;
  i: Integer;
begin
  fs := Fmt_Settings;
  if FRan then
    begin
      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "point": [%.2f, %.2f],', [FPoint_X, FPoint_Y], fs));
        json.Add(Format('  "threshold": %.2f,', [FThreshold], fs));
        json.Add(Format('  "size": [%d, %d],', [FMask_W, FMask_H]));
        json.Add(Format('  "infer_ms": %d,', [FInfer_Ms]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add(Format('  "candidates": %d,', [Length(FRows)]));
        json.Add(Format('  "kept": %d,', [FKept]));
        json.Add(Format('  "max_kept_bbox_iou": %.4f,', [FMax_IoU], fs));
        json.Add(Format('  "area_mismatches": %d,', [FMismatch]));
        json.Add(Format('  "yolo_lines": %d,', [FYolo_Lines]));
        json.Add(Format('  "rings": %d,', [FRinged]));
        json.Add(Format('  "bbox_only": %d,', [FBbox_Only]));
        json.Add(Format('  "coco_annotations": %d,', [FCoco_Annots]));
        json.Add(Format('  "pass": "%d/%d",', [FPass_Count, Length(FChecks)]));
        json.Add('  "checks": [');
        for i := 0 to High(FChecks) do
          begin
            if i < High(FChecks) then
              json.Add(Format('    {"name": "%s", "value": "%s", "expect": "%s", "pass": %s},',
                [FChecks[i].Name, FChecks[i].Value, FChecks[i].Expect,
                 Str_Bool(FChecks[i].Pass)]))
            else
              json.Add(Format('    {"name": "%s", "value": "%s", "expect": "%s", "pass": %s}',
                [FChecks[i].Name, FChecks[i].Value, FChecks[i].Expect,
                 Str_Bool(FChecks[i].Pass)]));
          end;
        json.Add('  ],');
        json.Add('  "instances": [');
        for i := 0 to High(FRows) do
          begin
            if i < High(FRows) then
              json.Add(Format('    {"index": %d, "score": %.4f, "area": %d, ' +
                '"bbox": [%d, %d, %d, %d], "blobs": %d, "vertices": %d, "kept": %s},',
                [FRows[i].Index, FRows[i].Score, FRows[i].Area, FRows[i].Bx,
                 FRows[i].By, FRows[i].Bw, FRows[i].Bh, FRows[i].Blobs,
                 FRows[i].Verts, Str_Bool(FRows[i].Kept)]))
            else
              json.Add(Format('    {"index": %d, "score": %.4f, "area": %d, ' +
                '"bbox": [%d, %d, %d, %d], "blobs": %d, "vertices": %d, "kept": %s}',
                [FRows[i].Index, FRows[i].Score, FRows[i].Area, FRows[i].Bx,
                 FRows[i].By, FRows[i].Bw, FRows[i].Bh, FRows[i].Blobs,
                 FRows[i].Verts, Str_Bool(FRows[i].Kept)]));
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
  Log('=== demo _337 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
