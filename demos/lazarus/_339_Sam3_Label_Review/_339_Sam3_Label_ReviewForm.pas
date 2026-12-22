unit _339_Sam3_Label_ReviewForm;

{ Demo 339 - YOLO / COCO label files read back and audited (LCL port).

  What the user sees
    One button and a status line, the review image in the middle (the photo with
    every label box painted back on it), the audit table above it and the log below.

  What the port changed, and why
    * the FMX demo paired the i-th YOLO line with the i-th "bbox" it happened to find
      and never looked at the annotation's own category or area.  The port scans each
      annotation's bbox, category_id and area as a unit, and then checks the mapping
      nobody checks: COCO category_id is 1-based, YOLO class ids are 0-based, so
      category_id - 1 must equal the class id on every single row.
    * it also never checked that the normalised numbers are actually normalised.  A
      file written with pixels instead of 0..1 looks like a plausible label file; the
      port rejects any value outside 0..1 outright.
    * "matches COCO" was decided by IoU >= 0.99.  Both files are integers, so the
      honest test is exact: the decoded YOLO pixels must equal the COCO bbox pixels,
      and IoU is kept only as the readable number in the table.
    * a decode/encode round trip was added: re-encode each row to YOLO text, decode
      that text again, and require the same pixel box.  That is what proves the
      writer and the reader agree on the convention rather than merely being close.
    * boxes are painted twice on purpose: the YOLO box in a 3 pixel colour frame and
      the COCO box as a 1 pixel white frame.  Agreement looks like a white line inside
      a coloured line; any drift shows as two separate frames.
    * TStopwatch -> GetTickCount64; IfThen(string) -> branches; TFile.* -> FileExists
      and FileSize; TPaintBox -> one TDrawEngine_OpenGL surface rendered from an
      OnRender bound in code.  No service is started: this demo reads files only.

  Files are listed in the .lpr header; all of them live beside the exe. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Math, StrUtils, StdCtrls, ExtCtrls, Forms, Controls,
  Graphics, LCLType, LCLIntf,
  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime,
  Sam3Port.Kit, Sam3Port.Audit;

const
  C_Demo_Prefix   = '_339_Sam3_Label_Review';
  C_Log_File      = '_339_Sam3_Label_Review_run.log';
  C_Shot_File     = '_339_Sam3_Label_Review_screen.png';
  C_Json_File     = '_339_Sam3_Label_Review_result.json';
  C_Report_File   = '_339_Sam3_Label_Review_report.txt';
  C_Review_File   = '_339_Sam3_Label_Review_review.png';
  { The primary sources are what demo _337 writes; the _339-named pair is the
    copy-anywhere fallback so the exe stays self-contained. }
  C_Yolo_Source   = '_337_Sam3_Multi_Labels_yolo_multi.txt';
  C_Coco_Source   = '_337_Sam3_Multi_Labels_coco_multi.json';
  C_Yolo_Local    = '_339_Sam3_Label_Review_yolo.txt';
  C_Coco_Local    = '_339_Sam3_Label_Review_coco.json';
  C_IoU_Min       = 0.99;
  { A bbox mismatch of one pixel is still a mismatch; this only guards the table. }
  C_Max_Rows      = 64;
  C_Box_Thick     = 1;

type
  TBox_Row = record
    Index: Integer;
    Cls: Integer;
    Yx, Yy, Yw, Yh: Single;   { normalised, straight from the YOLO line }
    Px, Py, Pw, Ph: Integer;  { that line decoded to pixels }
    Cx, Cy, Cw, Ch: Integer;  { COCO bbox of the same object }
    Cat: Integer;             { COCO category_id, 1-based }
    Area: Integer;            { COCO area, in mask pixels }
    IoU: Single;
    In_Frame: Boolean;
    Note: string;
  end;

  TCheck_Row = record
    Name: string;
    Value: string;
    Expect: string;
    Pass: Boolean;
  end;

  TBox_Array = array of TBox_Row;

  T339LabelReviewForm = class(TForm)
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
    FYolo_Path: string;
    FCoco_Path: string;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FWorker_Preview: TMRaster;
    FRows: TBox_Array;
    FChecks: array of TCheck_Row;
    FPass_Count: Integer;
    FTotal_Ms: Int64;
    FRan: Boolean;
    FBusy: Boolean;
    FWorker_Done: Boolean;
    FApplied: Boolean;
    FExit_At: UInt64;
    FFinished: Boolean;
    FAudit_Done: Boolean;
    FAuto_Queued: Boolean;
    FLog: TSam3PortLog;
    FDetail: string;
    W: Integer;
    H: Integer;
    FYolo_Lines: Integer;
    FCoco_Boxes: Integer;
    FCoco_Bad_Blocks: Integer;
    FBad_IoU: Integer;
    FBad_Frame: Integer;
    FBad_Pix: Integer;
    FBad_Cls: Integer;
    FBad_Norm: Integer;
    FBad_Area: Integer;
    FUnstable: Integer;
    FYolo_Used: string;
    FCoco_Used: string;
    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Start_Run;
    procedure Review_Worker;
    procedure Add_Check(const AName, AValue, AExpect: string; APass: Boolean);
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3LabelReviewForm: T339LabelReviewForm;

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

function In_Frame_Word(V: Boolean): string;
begin
  if V then
    Result := 'yes'
  else
    Result := 'no';
end;

function Fmt_Settings: TFormatSettings;
begin
  Result := DefaultFormatSettings;
  Result.DecimalSeparator := '.';
end;

{ FPC's Round resolves an exact .5 tie to the even neighbour.  A label decoder
  should be predictable instead of tie-dependent, so every conversion in this demo
  goes through this one function, and the decode/encode check then proves that the
  choice is at least self-consistent. }
function Round_Half_Up(V: Single): Integer;
begin
  Result := Trunc(V + 0.5);
end;

function Box_IoU(a1, b1, w1, h1, a2, b2, w2, h2: Integer): Single;
var
  ix, iy, iw, ih, inter, uni: Integer;
begin
  ix := Max(a1, a2);
  iy := Max(b1, b2);
  iw := Min(a1 + w1, a2 + w2) - ix;
  ih := Min(b1 + h1, b2 + h2) - iy;
  if (iw > 0) and (ih > 0) then
    inter := iw * ih
  else
    inter := 0;
  uni := w1 * h1 + w2 * h2 - inter;
  if uni <= 0 then
    Result := 0
  else
    Result := inter / uni;
end;

{ Split on one delimiter, dropping empty tokens.  The RTL helper
  (TStringHelper.Split) is not available in this build, and SplitString from
  Z.UnicodeMixedLib does not behave the same on doubled delimiters. }
procedure Split_On(const S: string; ADelim: Char; var AOut: TStringArray);
var
  i, n, st: Integer;
begin
  SetLength(AOut, 0);
  n := 0;
  st := 1;
  for i := 1 to Length(S) + 1 do
    begin
      if (i > Length(S)) or (S[i] = ADelim) then
        begin
          if i > st then
            begin
              SetLength(AOut, n + 1);
              AOut[n] := Copy(S, st, i - st);
              Inc(n);
            end;
          st := i + 1;
        end;
    end;
end;

function Last_Pos_Of(const Sub, S: string): Integer;
var
  i: Integer;
begin
  Result := 0;
  if (Sub = '') or (S = '') then
    Exit;
  i := Length(S) - Length(Sub) + 1;
  while i >= 1 do
    begin
      if Copy(S, i, Length(Sub)) = Sub then
        begin
          Result := i;
          Exit;
        end;
      Dec(i);
    end;
end;

{ Pos, but starting the search at AFrom.  Written out instead of using PosEx so the
  scan position is obvious at every call site. }
function Pos_From(const Sub, S: string; AFrom: Integer): Integer;
var
  p: Integer;
begin
  Result := 0;
  if (AFrom < 1) or (AFrom > Length(S)) or (Sub = '') then
    Exit;
  p := Pos(Sub, Copy(S, AFrom, MaxInt));
  if p > 0 then
    Result := p + AFrom - 1;
end;

{ Rows with a zero or negative width/height: a label file can contain them, and a
  training pipeline will silently skip or crash on them. }
function Count_Zero_WH(const ARows: TBox_Array): Integer;
var
  i: Integer;
begin
  Result := 0;
  for i := 0 to High(ARows) do
    if (ARows[i].Pw <= 0) or (ARows[i].Ph <= 0) then
      Inc(Result);
end;

{ Read ACount integers starting at AStart, skipping any punctuation in between.
  This survives both pretty-printed and minified JSON, which is why the demo does
  not depend on one space or one newline being present. }
function Read_Int_List(const S: string; AStart, ACount: Integer;
  var V: array of Integer): Boolean;
var
  i, p, sign, acc: Integer;
begin
  Result := False;
  p := AStart;
  for i := 0 to ACount - 1 do
    begin
      while (p <= Length(S)) and not (S[p] in ['0'..'9', '-']) do
        Inc(p);
      if p > Length(S) then
        Exit;
      sign := 1;
      if S[p] = '-' then
        begin
          sign := -1;
          Inc(p);
        end;
      if (p > Length(S)) or not (S[p] in ['0'..'9']) then
        Exit;
      acc := 0;
      while (p <= Length(S)) and (S[p] in ['0'..'9']) do
        begin
          acc := acc * 10 + (Ord(S[p]) - 48);
          Inc(p);
        end;
      V[i] := sign * acc;
    end;
  Result := True;
end;

{ The value of "key": N, searched backwards from APos.  Backwards, because the key
  comes before "bbox" inside the same annotation object. }
function Find_Back_Int(const S: string; const AKey: string; APos: Integer;
  out AValue: Integer): Boolean;
var
  win_start, p, q: Integer;
  win: string;
  vals: array[0..0] of Integer;
begin
  Result := False;
  AValue := 0;
  if APos <= 1 then
    Exit;
  win_start := APos - 700;
  if win_start < 1 then
    win_start := 1;
  win := Copy(S, win_start, APos - win_start);
  p := Last_Pos_Of(AKey, win);
  if p <= 0 then
    Exit;
  q := p + Length(AKey);
  if not Read_Int_List(win, q, 1, vals) then
    Exit;
  { A negative or absurd category would mean the scan ran into another field; the
    category must also be the nearest key of the two, which the caller verifies by
    checking that the value is plausible. }
  AValue := vals[0];
  Result := True;
end;

{ The value of "key": N, searched forwards from AFrom but never past the closing brace
  of the object it lives in.  "area" comes after "bbox" in this file shape, so the
  backward search that finds "category_id" cannot find it. }
function Find_Fwd_Int(const S: string; const AKey: string; AFrom: Integer;
  out AValue: Integer): Boolean;
var
  q, e: Integer;
  win: string;
  vals: array[0..0] of Integer;
begin
  Result := False;
  AValue := 0;
  q := Pos_From(AKey, S, AFrom);
  if q <= 0 then
    Exit;
  e := Pos_From('}', S, q);
  if e <= 0 then
    e := Length(S);
  win := Copy(S, q, e - q);
  if not Read_Int_List(win, Length(AKey) + 1, 1, vals) then
    Exit;
  AValue := vals[0];
  Result := True;
end;
function File_Bytes(const Path: string): Int64;
begin
  Result := 0;
  try
    if FileExists(Path) then
      Result := Length(Sam3ReadFileBytes(Path));
  except
  end;
end;

function Bytes_To_Text(const B: TBytes): string;
begin
  SetLength(Result, Length(B));
  if Length(B) > 0 then
    Move(B[0], Result[1], Length(B));
end;

procedure T339LabelReviewForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T339LabelReviewForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T339LabelReviewForm.Add_Check(const AName, AValue, AExpect: string;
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

procedure T339LabelReviewForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：不跑推理，只把 _337 刚写出的标签文件读回来 —— YOLO 行反解成像素框，和 COCO 里同一目标的 bbox 比对，再把两种框画回照片上做人工复核。');
    memoIntro.Lines.Add('操作：点「开始复核」；--auto 直接复核。默认读同目录 _337 的 yolo_multi.txt 与 coco_multi.json，找不到就退回同名的 _339_..._yolo.txt / _339_..._coco.json（把 exe 和这两个文件拷到任何目录都能跑）。');
    memoIntro.Lines.Add('怎么看：表里每个目标一行，左边是 YOLO 反解的像素框，右边是 COCO 的框；两种框必须逐位相同（不是「接近」），IoU 只是给人看的读数。下方 review.png 里 YOLO 框画 3 像素彩边、COCO 框画 1 像素白边，对齐时白线落在彩线内，错位就会分成两个框。');
    memoIntro.Lines.Add('预期：行数 = COCO 标注数；类别一律 category_id - 1（COCO 从 1 数、YOLO 从 0 数，这条最容易错一位）；归一化值必须落在 0..1；每行再编码回去必须还原出同一个像素框。');
    memoIntro.Lines.Add('产物：review.png / report.txt + result.json + 截图 + 日志。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T339LabelReviewForm.Show_Table;
var
  i: Integer;
  rows: TStringList;
  fs: TFormatSettings;
  ratio: Single;
begin
  fs := Fmt_Settings;
  rows := TStringList.Create;
  try
    rows.LineBreak := #13#10;
    if not FRan then
      rows.Add('本次没有跑完（标签文件缺失或格式不对），详见下方日志。')
    else
      begin
        rows.Add(Format('图片 %d x %d：YOLO %d 行 / COCO %d 个框，端到端 %d ms',
          [W, H, FYolo_Lines, FCoco_Boxes, FTotal_Ms]));
        rows.Add(Format('来源：YOLO %s ，COCO %s', [FYolo_Used, FCoco_Used]));
        rows.Add('');
        rows.Add('#   cls cat  YOLO 反解框(px)          COCO 框(px)                  IoU     在框内');
        for i := 0 to Min(High(FRows), C_Max_Rows - 1) do
          begin
            rows.Add(Format('%-2d  %-3d %-3d  [%4d,%4d,%4d,%4d]   [%4d,%4d,%4d,%4d]   %.4f  %s %s',
              [FRows[i].Index, FRows[i].Cls, FRows[i].Cat, FRows[i].Px, FRows[i].Py,
               FRows[i].Pw, FRows[i].Ph, FRows[i].Cx, FRows[i].Cy, FRows[i].Cw,
               FRows[i].Ch, FRows[i].IoU, In_Frame_Word(FRows[i].In_Frame),
               FRows[i].Note]));
          end;
        if Length(FRows) > C_Max_Rows then
          rows.Add(Format('（还有 %d 行未在表里显示，全部在 report.txt 与 result.json 中）',
            [Length(FRows) - C_Max_Rows]));
        rows.Add('');
        rows.Add(Format('不一致：像素 %d 行 / IoU %d 行 / 类别 %d 行 / 归一化 %d 行 / 面积 %d 行 / 再编码 %d 行',
          [FBad_Pix, FBad_IoU, FBad_Cls, FBad_Norm, FBad_Area, FUnstable]));
        if FCoco_Boxes > 0 then
          begin
            ratio := FBad_Pix / FCoco_Boxes * 100;
            rows.Add(Format('像素不一致占比 %.2f%%（分母 = COCO 标注数）', [ratio]));
          end;
        rows.Add('');
        rows.Add(Format('自检：%d / %d 项 PASS', [FPass_Count, Length(FChecks)]));
        for i := 0 to High(FChecks) do
          rows.Add(Format('  %-26s %-20s %-20s %s',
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

procedure T339LabelReviewForm.FormCreate(Sender: TObject);
var
  yr, cr, arg_txt: string;
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _339  label review (YOLO vs COCO round trip) ===');

  FAuto := HasCmd('auto');

  { primary: what demo _337 wrote; fallback: the copy-anywhere pair }
  yr := Sam3ExeDir + C_Yolo_Source;
  cr := Sam3ExeDir + C_Coco_Source;
  if not FileExists(yr) then
    yr := Sam3ExeDir + C_Yolo_Local;
  if not FileExists(cr) then
    cr := Sam3ExeDir + C_Coco_Local;

  arg_txt := Trim(CmdValue('yolo', ''));
  if arg_txt <> '' then
    yr := ExpandFileName(arg_txt);
  arg_txt := Trim(CmdValue('coco', ''));
  if arg_txt <> '' then
    cr := ExpandFileName(arg_txt);
  FYolo_Path := yr;
  FCoco_Path := cr;

  FRan := False;
  FTotal_Ms := 0;
  FPass_Count := 0;
  W := 0;
  H := 0;
  FYolo_Lines := 0;
  FCoco_Boxes := 0;
  FCoco_Bad_Blocks := 0;
  FBad_IoU := 0;
  FBad_Frame := 0;
  FBad_Pix := 0;
  FBad_Cls := 0;
  FBad_Norm := 0;
  FBad_Area := 0;
  FUnstable := 0;
  SetLength(FRows, 0);
  SetLength(FChecks, 0);

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28, 255));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);
  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : read label files back and audit them, no inference');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('yolo        : ' + ExtractFileName(FYolo_Path));
  Log('coco        : ' + ExtractFileName(FCoco_Path));
  Log('auto mode   : ' + Str_Bool(FAuto));
  if not FileExists(FYolo_Path) then
    Log('warning: no YOLO file at that name; the audit will stop early');
  if not FileExists(FCoco_Path) then
    Log('warning: no COCO file at that name; the audit will stop early');
end;

procedure T339LabelReviewForm.FormClose(Sender: TObject;
  var CloseAction: TCloseAction);
begin
  Log('closing demo, busy=' + Str_Bool(FBusy));
  Save_Exit_Files;

  EnginePool.Clear;
  DisposeObject([FBackdrop]);
  if FSource <> nil then
    FreeAndNil(FSource);
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);

  FLog.CloseFile;
  FreeAndNil(FLog);
end;

procedure T339LabelReviewForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T339LabelReviewForm.Start_Run;
begin
  if FBusy then
    Exit;
  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FRan := False;
  FPass_Count := 0;
  FBad_Pix := 0;
  FBad_Cls := 0;
  FBad_Norm := 0;
  FBad_Area := 0;
  FUnstable := 0;
  SetLength(FChecks, 0);
  Set_Status('正在复核标签...');
  Log('audit start');
  TCompute.RunM_NP(@Review_Worker);
end;

{ Decode one YOLO line into a pixel box, filling everything except the COCO fields. }
function Decode_Yolo(const ALine: string; AW, AH: Integer; out ARow: TBox_Row;
  out ANote: string): Boolean;
var
  parts: TStringArray;
  ok: Boolean;
begin
  Result := False;
  ANote := '';
  FillChar(ARow, SizeOf(ARow), 0);
  Split_On(Trim(ALine), ' ', parts);
  if Length(parts) < 5 then
    begin
      ANote := Format('line has %d field(s), want 5', [Length(parts)]);
      Exit;
    end;
  ARow.Cls := StrToIntDef(parts[0], -1);
  ok := True;
  try
    ARow.Yx := StrToFloat(parts[1]);
    ARow.Yy := StrToFloat(parts[2]);
    ARow.Yw := StrToFloat(parts[3]);
    ARow.Yh := StrToFloat(parts[4]);
  except
    on e: Exception do
      begin
        ok := False;
        ANote := 'field is not a number: ' + e.Message;
      end;
  end;
  if not ok then
    Exit;
  { normalised centre + size -> pixel top-left + size }
  ARow.Pw := Round_Half_Up(ARow.Yw * AW);
  ARow.Ph := Round_Half_Up(ARow.Yh * AH);
  ARow.Px := Round_Half_Up(ARow.Yx * AW - ARow.Pw / 2);
  ARow.Py := Round_Half_Up(ARow.Yy * AH - ARow.Ph / 2);
  Result := True;
end;

function Encode_Yolo(const ARow: TBox_Row; AW, AH: Integer): string;
var
  fs: TFormatSettings;
begin
  fs := Fmt_Settings;
  Result := Format('0 %.6f %.6f %.6f %.6f',
    [(ARow.Px + ARow.Pw / 2) / AW, (ARow.Py + ARow.Ph / 2) / AH,
     ARow.Pw / AW, ARow.Ph / AH], fs);
end;

procedure T339LabelReviewForm.Review_Worker;
var
  t_all: UInt64;
  fs: TFormatSettings;
  err, yolo_text, coco_text, s, note, reenc: string;
  lines_y: TStringList;
  i, p, n, cnt: Integer;
  vals: array[0..3] of Integer;
  cat, area: Integer;
  decoded: TBox_Row;
  in_frame_bad, cls_bad, norm_bad, pix_bad, iou_bad, area_bad, unstable: Integer;
  want_cls: Integer;
  review: TMRaster;
  colors: array[0..3] of Cardinal;
  col: Cardinal;
  x1, y1, x2, y2, t, k: Integer;
  rep: TStringList;
begin
  err := '';
  fs := Fmt_Settings;
  t_all := GetTickCount64;
  SetLength(FRows, 0);
  FYolo_Lines := 0;
  FCoco_Boxes := 0;
  FCoco_Bad_Blocks := 0;
  FYolo_Used := ExtractFileName(FYolo_Path);
  FCoco_Used := ExtractFileName(FCoco_Path);

  FSource := Sam3_Raster_From_File(Sam3SideFile('_data.jpg'), err);
  if FSource = nil then
    begin
      Log('the photo could not be read: ' + err);
      FTotal_Ms := Int64(GetTickCount64 - t_all);
      FWorker_Done := True;
      Exit;
    end;
  W := FSource.Width;
  H := FSource.Height;
  Log(Format('photo: %s (%dx%d)', [ExtractFileName(Sam3SideFile('_data.jpg')), W, H]));

  if not FileExists(FYolo_Path) then
    begin
      Log('no YOLO file: ' + FYolo_Path);
      Log('hint: run _337_Sam3_Multi_Labels --auto first, or pass --yolo=');
      FTotal_Ms := Int64(GetTickCount64 - t_all);
      FWorker_Done := True;
      Exit;
    end;

  { ---- YOLO: cls cx cy w h, all normalised ---- }
  yolo_text := Bytes_To_Text(Sam3ReadFileBytes(FYolo_Path));
  lines_y := TStringList.Create;
  try
    lines_y.LineBreak := #13#10;
    lines_y.Text := yolo_text;
    for i := 0 to lines_y.Count - 1 do
      begin
        s := Trim(lines_y[i]);
        if s = '' then
          Continue;
        if not Decode_Yolo(s, W, H, decoded, note) then
          begin
            Log(Format('YOLO line %d rejected: %s', [i + 1, note]));
            Continue;
          end;
        decoded.Index := Length(FRows);
        decoded.Note := '';
        decoded.In_Frame := (decoded.Px >= 0) and (decoded.Py >= 0) and
          (decoded.Px + decoded.Pw <= W) and (decoded.Py + decoded.Ph <= H);
        n := Length(FRows);
        SetLength(FRows, n + 1);
        FRows[n] := decoded;
      end;
  finally
    lines_y.Free;
  end;
  FYolo_Lines := Length(FRows);
  Log(Format('yolo: %d object row(s) decoded', [FYolo_Lines]));

  { ---- COCO: every "bbox" with its own category_id and area ---- }
  if not FileExists(FCoco_Path) then
    Log('no COCO file: ' + FCoco_Path)
  else
    begin
      coco_text := Bytes_To_Text(Sam3ReadFileBytes(FCoco_Path));
      cnt := 0;
      p := Pos('"bbox"', coco_text);
      while p > 0 do
        begin
          if not Read_Int_List(coco_text, p + 6, 4, vals) then
            begin
              Inc(FCoco_Bad_Blocks);
              Log(Format('annotation at offset %d: bbox is not four integers', [p]));
            end
          else
            begin
              if not Find_Back_Int(coco_text, '"category_id"', p, cat) then
                begin
                  cat := -1;
                  Inc(FCoco_Bad_Blocks);
                  Log(Format('annotation at offset %d: no category_id before bbox', [p]));
                end;
              if not Find_Fwd_Int(coco_text, '"area"', p, area) then
                area := -1;
              if cnt < Length(FRows) then
                begin
                  FRows[cnt].Cx := vals[0];
                  FRows[cnt].Cy := vals[1];
                  FRows[cnt].Cw := vals[2];
                  FRows[cnt].Ch := vals[3];
                  FRows[cnt].Cat := cat;
                  FRows[cnt].Area := area;
                end;
              Inc(cnt);
            end;
          p := Pos_From('"bbox"', coco_text, p + 1);
        end;
      FCoco_Boxes := cnt;
      Log(Format('coco: %d annotation bbox(es) parsed, %d malformed block(s)',
        [FCoco_Boxes, FCoco_Bad_Blocks]));
    end;

  { ---- compare row by row ---- }
  in_frame_bad := 0;
  cls_bad := 0;
  norm_bad := 0;
  pix_bad := 0;
  iou_bad := 0;
  area_bad := 0;
  unstable := 0;
  for i := 0 to High(FRows) do
    begin
      FRows[i].Note := '';
      { a normalised file must be normalised }
      if (FRows[i].Yx < 0) or (FRows[i].Yx > 1) or (FRows[i].Yy < 0) or
        (FRows[i].Yy > 1) or (FRows[i].Yw <= 0) or (FRows[i].Yw > 1) or
        (FRows[i].Yh <= 0) or (FRows[i].Yh > 1) then
        begin
          Inc(norm_bad);
          FRows[i].Note := FRows[i].Note + ' normalised out of 0..1';
        end;
      if not FRows[i].In_Frame then
        begin
          Inc(in_frame_bad);
          FRows[i].Note := FRows[i].Note + ' box outside the frame';
        end;

      if i < FCoco_Boxes then
        begin
          FRows[i].IoU := Box_IoU(FRows[i].Px, FRows[i].Py, FRows[i].Pw,
            FRows[i].Ph, FRows[i].Cx, FRows[i].Cy, FRows[i].Cw, FRows[i].Ch);
          if FRows[i].IoU < C_IoU_Min then
            begin
              Inc(iou_bad);
              FRows[i].Note := FRows[i].Note + ' IoU below 0.99';
            end;
          { exact pixels, not "close": both files hold integers }
          if (FRows[i].Px <> FRows[i].Cx) or (FRows[i].Py <> FRows[i].Cy) or
            (FRows[i].Pw <> FRows[i].Cw) or (FRows[i].Ph <> FRows[i].Ch) then
            begin
              Inc(pix_bad);
              FRows[i].Note := FRows[i].Note + ' pixels differ from COCO';
            end;
          { COCO counts categories from 1, YOLO from 0 }
          want_cls := FRows[i].Cat - 1;
          if (FRows[i].Cat <= 0) or (FRows[i].Cls <> want_cls) then
            begin
              Inc(cls_bad);
              FRows[i].Note := FRows[i].Note +
                Format(' class %d vs category %d', [FRows[i].Cls, FRows[i].Cat]);
            end;
          { area is mask pixels, so it can be below the bbox area but never above }
          if (FRows[i].Area <= 0) or
            (FRows[i].Area > FRows[i].Cw * FRows[i].Ch) then
            begin
              Inc(area_bad);
              FRows[i].Note := FRows[i].Note + ' area implausible';
            end;
        end
      else
        begin
          FRows[i].Note := FRows[i].Note + ' no COCO annotation at this index';
          Inc(pix_bad);
        end;

      { decode -> encode -> decode must land on the same pixels }
      reenc := Encode_Yolo(FRows[i], W, H);
      if Decode_Yolo(reenc, W, H, decoded, note) then
        begin
          if (decoded.Px <> FRows[i].Px) or (decoded.Py <> FRows[i].Py) or
            (decoded.Pw <> FRows[i].Pw) or (decoded.Ph <> FRows[i].Ph) then
            begin
              Inc(unstable);
              FRows[i].Note := FRows[i].Note + ' re-encode drifts';
            end;
        end
      else
        begin
          Inc(unstable);
          FRows[i].Note := FRows[i].Note + ' re-encode unreadable';
        end;
      { the text drift between the source line and the re-encoded line is reported by
        the check above as a pixel comparison; a pixel box cannot always be spelled
        back to the same six digits, so the text itself is not asserted }
      Log(Format('object %d: yolo [%d,%d,%d,%d] coco [%d,%d,%d,%d] cls %d cat %d IoU %.4f%s',
        [i, FRows[i].Px, FRows[i].Py, FRows[i].Pw, FRows[i].Ph, FRows[i].Cx,
         FRows[i].Cy, FRows[i].Cw, FRows[i].Ch, FRows[i].Cls, FRows[i].Cat,
         FRows[i].IoU, FRows[i].Note]));
      if FRows[i].Note = '' then
        FRows[i].Note := 'ok';
    end;
  FBad_IoU := iou_bad;
  FBad_Frame := in_frame_bad;
  FBad_Pix := pix_bad;
  FBad_Cls := cls_bad;
  FBad_Norm := norm_bad;
  FBad_Area := area_bad;
  FUnstable := unstable;

  { ---- review image: YOLO box in colour, COCO box in white on top ---- }
  colors[0] := RColor(255, 64, 64, 255);
  colors[1] := RColor(64, 220, 120, 255);
  colors[2] := RColor(80, 170, 255, 255);
  colors[3] := RColor(255, 205, 80, 255);
  review := NewRaster();
  review.SetSize(W, H, RColor(0, 0, 0, 255));
  for i := 0 to H - 1 do
    for k := 0 to W - 1 do
      review.PixelDirect[k, i] := FSource.PixelDirect[k, i];
  for i := 0 to High(FRows) do
    begin
      col := colors[i mod 4];
      x1 := FRows[i].Px;
      y1 := FRows[i].Py;
      x2 := FRows[i].Px + FRows[i].Pw - 1;
      y2 := FRows[i].Py + FRows[i].Ph - 1;
      for t := -C_Box_Thick to C_Box_Thick do
        begin
          if (y1 + t >= 0) and (y1 + t < H) then
            for k := Max(0, x1) to Min(W - 1, x2) do
              review.PixelDirect[k, y1 + t] := col;
          if (y2 + t >= 0) and (y2 + t < H) then
            for k := Max(0, x1) to Min(W - 1, x2) do
              review.PixelDirect[k, y2 + t] := col;
          if (x1 + t >= 0) and (x1 + t < W) then
            for k := Max(0, y1) to Min(H - 1, y2) do
              review.PixelDirect[x1 + t, k] := col;
          if (x2 + t >= 0) and (x2 + t < W) then
            for k := Max(0, y1) to Min(H - 1, y2) do
              review.PixelDirect[x2 + t, k] := col;
        end;
      { the COCO rectangle, one pixel, white: it must sit inside the coloured frame }
      if i < FCoco_Boxes then
        begin
          x1 := FRows[i].Cx;
          y1 := FRows[i].Cy;
          x2 := FRows[i].Cx + FRows[i].Cw - 1;
          y2 := FRows[i].Cy + FRows[i].Ch - 1;
          if (y1 >= 0) and (y1 < H) then
            for k := Max(0, x1) to Min(W - 1, x2) do
              review.PixelDirect[k, y1] := RColor(255, 255, 255, 255);
          if (y2 >= 0) and (y2 < H) then
            for k := Max(0, x1) to Min(W - 1, x2) do
              review.PixelDirect[k, y2] := RColor(255, 255, 255, 255);
          if (x1 >= 0) and (x1 < W) then
            for k := Max(0, y1) to Min(H - 1, y2) do
              review.PixelDirect[x1, k] := RColor(255, 255, 255, 255);
          if (x2 >= 0) and (x2 < W) then
            for k := Max(0, y1) to Min(H - 1, y2) do
              review.PixelDirect[x2, k] := RColor(255, 255, 255, 255);
        end;
    end;
  FWorker_Preview := review;
  try
    review.SaveToPNGFile(Sam3SideFile('_review.png'));
    Log(Format('review image: %s (%dx%d), %d box(es) painted twice',
      [C_Review_File, review.Width, review.Height, Length(FRows)]));
  except
    on e: Exception do
      Log('saving the review image failed: ' + e.Message);
  end;

  { ---- checks ---- }
  SetLength(FChecks, 0);
  FPass_Count := 0;
  Add_Check('yolo rows = coco boxes', Format('%d / %d', [FYolo_Lines, FCoco_Boxes]),
    'equal', (FYolo_Lines > 0) and (FYolo_Lines = FCoco_Boxes));
  Add_Check('pixels differ from coco', IntToStr(FBad_Pix), '= 0', FBad_Pix = 0);
  Add_Check('IoU below 0.99', IntToStr(FBad_IoU), '= 0', FBad_IoU = 0);
  Add_Check('boxes outside frame', IntToStr(FBad_Frame), '= 0', FBad_Frame = 0);
  Add_Check('class id = category - 1', IntToStr(FBad_Cls), '= 0', FBad_Cls = 0);
  Add_Check('normalised within 0..1', IntToStr(FBad_Norm), '= 0', FBad_Norm = 0);
  Add_Check('width and height > 0', Format('%d zero row(s)', [Count_Zero_WH(FRows)]),
    '= 0', Count_Zero_WH(FRows) = 0);
  Add_Check('coco area plausible', IntToStr(FBad_Area), '= 0', FBad_Area = 0);
  Add_Check('re-encode keeps pixels', IntToStr(FUnstable), '= 0', FUnstable = 0);
  Add_Check('review.png written', Format('%.1f KB', [File_Bytes(Sam3SideFile(
    '_review.png')) / 1024]), '> 0', File_Bytes(Sam3SideFile('_review.png')) > 0);
  Log(Format('self check: %d / %d PASS', [FPass_Count, Length(FChecks)]));

  { ---- report ---- }
  rep := TStringList.Create;
  try
    rep.LineBreak := #13#10;
    rep.Add(C_Demo_Prefix + '  -  label round-trip audit');
    rep.Add(Format('image : %s  %dx%d', [C_Demo_Prefix + '_data.jpg', W, H]));
    rep.Add(Format('yolo  : %s  (%d objects)', [FYolo_Used, FYolo_Lines]));
    rep.Add(Format('coco  : %s  (%d boxes, %d malformed)', [FCoco_Used, FCoco_Boxes,
      FCoco_Bad_Blocks]));
    rep.Add('');
    rep.Add('#  cls cat  yolo_px                  coco_px                  iou     in_frame');
    for i := 0 to High(FRows) do
      rep.Add(Format('%-2d %-3d %-3d  [%4d,%4d,%4d,%4d]   [%4d,%4d,%4d,%4d]   %.4f  %s',
        [FRows[i].Index, FRows[i].Cls, FRows[i].Cat, FRows[i].Px, FRows[i].Py,
         FRows[i].Pw, FRows[i].Ph, FRows[i].Cx, FRows[i].Cy, FRows[i].Cw,
         FRows[i].Ch, FRows[i].IoU, In_Frame_Word(FRows[i].In_Frame)]));
    rep.Add('');
    for i := 0 to High(FChecks) do
      rep.Add(Format('%-28s %-20s %-18s %s',
        [FChecks[i].Name, FChecks[i].Value, FChecks[i].Expect,
         Pass_Word(FChecks[i].Pass)]));
    rep.Add('');
    rep.Add(Format('summary : %d / %d PASS', [FPass_Count, Length(FChecks)]));
    if not Sam3WriteFileText(Sam3SideFile('_report.txt'), rep.Text) then
      Log('report.txt could not be written');
  finally
    rep.Free;
  end;

  FTotal_Ms := Int64(GetTickCount64 - t_all);
  Log(Format('audit done: total %d ms', [FTotal_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T339LabelReviewForm.glResultRender(Sender: TObject);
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

procedure T339LabelReviewForm.Timer1Timer(Sender: TObject);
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

  if (not FBusy) and (not FApplied) and (not FWorker_Done) and (not FAuto_Queued) then
    begin
      FAuto_Queued := True;
      if FAuto then
        Start_Run
      else
        Set_Status('就绪 - 可开始复核');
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
        minimum width a long sentence would be clipped. }
      Set_Status(Format('完成 %d 行 / %d 项', [FYolo_Lines, FPass_Count]));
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

procedure T339LabelReviewForm.Save_Exit_Files;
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
        json.Add(Format('  "size": [%d, %d],', [W, H]));
        json.Add(Format('  "yolo_file": "%s",', [FYolo_Used]));
        json.Add(Format('  "coco_file": "%s",', [FCoco_Used]));
        json.Add(Format('  "yolo_lines": %d,', [FYolo_Lines]));
        json.Add(Format('  "coco_boxes": %d,', [FCoco_Boxes]));
        json.Add(Format('  "bad_pixels": %d,', [FBad_Pix]));
        json.Add(Format('  "bad_iou": %d,', [FBad_IoU]));
        json.Add(Format('  "bad_frame": %d,', [FBad_Frame]));
        json.Add(Format('  "bad_class": %d,', [FBad_Cls]));
        json.Add(Format('  "bad_normalised": %d,', [FBad_Norm]));
        json.Add(Format('  "bad_area": %d,', [FBad_Area]));
        json.Add(Format('  "unstable_rows": %d,', [FUnstable]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add(Format('  "pass": "%d/%d",', [FPass_Count, Length(FChecks)]));
        json.Add('  "objects": [');
        for i := 0 to High(FRows) do
          begin
            json.Add('    {');
            json.Add(Format('      "index": %d,', [FRows[i].Index]));
            json.Add(Format('      "cls": %d,', [FRows[i].Cls]));
            json.Add(Format('      "category_id": %d,', [FRows[i].Cat]));
            json.Add(Format('      "yolo_px": [%d, %d, %d, %d],', [FRows[i].Px,
              FRows[i].Py, FRows[i].Pw, FRows[i].Ph]));
            json.Add(Format('      "coco_px": [%d, %d, %d, %d],', [FRows[i].Cx,
              FRows[i].Cy, FRows[i].Cw, FRows[i].Ch]));
            json.Add(Format('      "area": %d,', [FRows[i].Area]));
            json.Add(Format('      "iou": %.4f,', [FRows[i].IoU], fs));
            json.Add(Format('      "note": "%s"', [FRows[i].Note]));
            if i < High(FRows) then
              json.Add('    },')
            else
              json.Add('    }');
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
  Log('=== demo _339 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
