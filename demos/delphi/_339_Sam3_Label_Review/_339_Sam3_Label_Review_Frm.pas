unit _339_Sam3_Label_Review_Frm;

{ ******************************************************************************
  Demo _339 - read the label files back and audit them against the image.

  What it shows
    No inference at all. This demo takes the files that demo _337 wrote
    (yolo_multi.txt + coco_multi.json + the photo), decodes every line, converts
    the normalised YOLO box back to pixels, compares it with the COCO bbox of
    the same object, and paints both back onto the photo.

  Why it matters
    Label files are easy to write and easy to get silently wrong: swapped
    width/height, x/y left as pixels instead of 0..1, a class id that shifted by
    one. A round-trip audit catches all of those in a second, and the painted
    review image shows at a glance whether the labels sit where the object is.

  Command line
    _339_Sam3_Label_Review.exe           interactive
    _339_Sam3_Label_Review.exe --auto    audit, paint, exit
    _339_Sam3_Label_Review.exe --auto --yolo=xxx.txt --coco=xxx.json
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
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.FMX;

type
  TBox_Row = record
    Index: Integer;
    Cls: Integer;
    Yx, Yy, Yw, Yh: Single;   { normalised, from YOLO }
    Px, Py, Pw, Ph: Integer;  { decoded YOLO box in pixels }
    Cx, Cy, Cw, Ch: Integer;  { COCO bbox of the same object }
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

  T_339_Sam3_Label_Review_Form = class(TForm)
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
    FYolo_Path: string;
    FCoco_Path: string;
    FDraw: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FWorker_Preview: TMRaster;
    FRows: array of TBox_Row;
    FChecks: array of TCheck_Row;
    FPass_Count: Integer;
    FTotal_Ms: Int64;
    FRan: Boolean;
    FBusy: Boolean;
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
    FReport_Path: string;
    FReview_Path: string;
    W, H: Integer;
    FYolo_Lines: Integer;
    FCoco_Boxes: Integer;
    FBad_IoU: Integer;
    FBad_Frame: Integer;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Start_Run;
    procedure Review_Worker;
    procedure Add_Check(const Name, Value, Expect: string; Pass: Boolean);
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _339_Sam3_Label_Review_Form: T_339_Sam3_Label_Review_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix = '_339_Sam3_Label_Review';
  C_Data_File   = '_339_Sam3_Label_Review_data.jpg';
  C_Log_File    = '_339_Sam3_Label_Review_run.log';
  C_Shot_File   = '_339_Sam3_Label_Review_screen.png';
  C_Json_File   = '_339_Sam3_Label_Review_result.json';
  C_Report_File = '_339_Sam3_Label_Review_report.txt';
  C_Review_File = '_339_Sam3_Label_Review_review.png';
  C_Yolo_Source = '_337_Sam3_Multi_Labels_yolo_multi.txt';
  C_Coco_Source = '_337_Sam3_Multi_Labels_coco_multi.json';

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

function Strip_Quotes(const S: string): string;
begin
  Result := Trim(S);
  if (Length(Result) >= 2) and (Result[1] = '"') and
    (Result[Length(Result)] = '"') then
    Result := Copy(Result, 2, Length(Result) - 2);
end;

function Box_IoU(a1, b1, w1, h1, a2, b2, w2, h2: Integer): Single;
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

procedure T_339_Sam3_Label_Review_Form.Log(const S: string);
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

procedure T_339_Sam3_Label_Review_Form.Flush_Log_To_Memo;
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

procedure T_339_Sam3_Label_Review_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_339_Sam3_Label_Review_Form.Add_Check(const Name, Value,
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

procedure T_339_Sam3_Label_Review_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：不跑推理，只把 _337 刚写出的标签文件读回来 —— YOLO 行反解成像素框，和 COCO 里同一目标的 bbox 比对，再把框画回照片上做人工复核。');
    MemoIntro.Lines.Add('操作：点「开始复核」；--auto 直接复核（默认读同目录 _337 生成的 yolo_multi.txt 与 coco_multi.json），也可 --yolo=xx.txt --coco=xx.json。');
    MemoIntro.Lines.Add('怎么看：表里每个目标一行，左是 YOLO 反解的框，右是 COCO 的框，IoU 应接近 1.0000；下方 review.png 把框按序画回原图（红/绿/蓝/黄）。');
    MemoIntro.Lines.Add('预期：两份文件目标数相同，每个框都落在画面内；只要 IoU 明显小于 1，就说明宽高写反了或坐标没归一化。');
    MemoIntro.Lines.Add('产物：review.png / report.txt + result.json + 截图 + 日志。');
  finally
    MemoIntro.Lines.EndUpdate;
    MemoIntro.GoToTextBegin;
  end;
end;

procedure T_339_Sam3_Label_Review_Form.Show_Table;
var
  i: Integer;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    if not FRan then
      begin
        MemoIntro.Lines.Add('本次没有跑完（标签文件缺失或格式不对），详见下方日志。');
        Exit;
      end;
    MemoIntro.Lines.Add(Format('图片 %d x %d：YOLO %d 行，COCO %d 个框，端到端 %d ms',
      [W, H, FYolo_Lines, FCoco_Boxes, FTotal_Ms]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('#  类别  YOLO 反解框(px)        COCO 框(px)             IoU      在画面内');
    for i := 0 to High(FRows) do
      MemoIntro.Lines.Add(Format('%-2d %-4d [%4d,%4d,%4d,%4d]  [%4d,%4d,%4d,%4d]  %.4f   %s %s',
        [FRows[i].Index, FRows[i].Cls, FRows[i].Px, FRows[i].Py, FRows[i].Pw,
         FRows[i].Ph, FRows[i].Cx, FRows[i].Cy, FRows[i].Cw, FRows[i].Ch,
         FRows[i].IoU, IfThen(FRows[i].In_Frame, '是', '否'), FRows[i].Note]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add(Format('自检：%d / %d 项 PASS', [FPass_Count, Length(FChecks)]));
    for i := 0 to High(FChecks) do
      MemoIntro.Lines.Add(Format('  %-24s %-20s %-20s %s',
        [FChecks[i].Name, FChecks[i].Value, FChecks[i].Expect,
         IfThen(FChecks[i].Pass, 'PASS', 'FAIL')]));
  finally
    MemoIntro.Lines.EndUpdate;
    MemoIntro.GoToTextBegin;
  end;
end;

procedure T_339_Sam3_Label_Review_Form.FormCreate(Sender: TObject);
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
  FReport_Path := Demo_Dir + C_Report_File;
  FReview_Path := Demo_Dir + C_Review_File;
  FYolo_Path := ExpandFileName(Demo_Dir + C_Yolo_Source);
  FCoco_Path := ExpandFileName(Demo_Dir + C_Coco_Source);

  FAuto := False;
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if Copy(arg, 1, 7) = '--yolo=' then
        FYolo_Path := ExpandFileName(Copy(arg, 8, Length(arg)))
      else if Copy(arg, 1, 7) = '--coco=' then
        FCoco_Path := ExpandFileName(Copy(arg, 8, Length(arg)));
    end;

  FRan := False;
  FTotal_Ms := 0;
  FPass_Count := 0;
  FYolo_Lines := 0;
  FCoco_Boxes := 0;
  FBad_IoU := 0;
  FBad_Frame := 0;
  W := 0;
  H := 0;
  SetLength(FRows, 0);
  SetLength(FChecks, 0);

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  Show_Intro;
  Log('=== 演示 _339  标签回读复核 ===');
  Log('演示作用    : 不跑推理，把 YOLO / COCO 标签读回来反解成像素框，和 COCO 对账并画回原图');
  Log('操作        : 点「开始复核」；--auto --yolo=xx.txt --coco=xx.json');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('YOLO        : ' + FYolo_Path);
  Log('COCO        : ' + FCoco_Path);
  Log('自动模式    : ' + Str_Bool(FAuto));

  if FAuto then
    FExit_At := 0;
end;

procedure T_339_Sam3_Label_Review_Form.FormClose(Sender: TObject;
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

  EnginePool.Clear;
  DisposeObject([FDraw, FBackdrop, FSource]);
  if FPreview <> nil then
    FreeAndNil(FPreview);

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

procedure T_339_Sam3_Label_Review_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_339_Sam3_Label_Review_Form.Start_Run;
begin
  if FBusy then
    Exit;
  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FRan := False;
  FPass_Count := 0;
  SetLength(FChecks, 0);
  Set_Status('正在复核标签...');
  Log('复核开始');
  TCompute.RunM_NP(Review_Worker);
end;

procedure T_339_Sam3_Label_Review_Form.Review_Worker;
var
  sw: TStopwatch;
  err: string;
  yolo, coco, rep: TStringList;
  json_text, s: string;
  lines: TStringList;
  i, n, p, q, boxes, x1, y1, x2, y2, k: Integer;
  parts: TArray<string>;
  bw, bh, cnt_in, cnt_cls: Integer;
  all_ok: Boolean;
  review: TMRaster;
  colors: array[0..3] of Cardinal;
  col: Cardinal;
  t: Integer;
begin
  sw := TStopwatch.StartNew;
  boxes := 0;
  SetLength(FRows, 0);

  FSource := Sam3_Raster_From_File(FImage_Path, err);
  if FSource = nil then
    begin
      Log('素材图读取失败: ' + err);
      FTotal_Ms := sw.ElapsedMilliseconds;
      FWorker_Done := True;
      Exit;
    end;
  W := FSource.Width;
  H := FSource.Height;
  Log(Format('图片: %s (%dx%d)', [ExtractFileName(FImage_Path), W, H]));

  if not TFile.Exists(FYolo_Path) then
    begin
      Log('YOLO 文件不存在: ' + FYolo_Path);
      Log('提示: 先跑 _337_Sam3_Multi_Labels --auto 生成标签');
      FTotal_Ms := sw.ElapsedMilliseconds;
      FWorker_Done := True;
      Exit;
    end;

  { ---- read YOLO: cls cx cy w h, all normalised ---- }
  yolo := TStringList.Create;
  try
    yolo.LoadFromFile(FYolo_Path, TEncoding.UTF8);
    for i := 0 to yolo.Count - 1 do
      begin
        s := Trim(yolo[i]);
        if s = '' then
          Continue;
        parts := SplitString(s, ' ');
        { SplitString drops empty tokens; keep a simple guard for 5 fields }
        k := 0;
        while k < Length(parts) do
          if parts[k] = '' then
            begin
              Delete(parts, k, 1);
            end
          else
            Inc(k);
        if Length(parts) < 5 then
          begin
            Log(Format('YOLO 第 %d 行字段不足: %s', [i + 1, s]));
            Continue;
          end;
        n := Length(FRows);
        SetLength(FRows, n + 1);
        FRows[n].Index := n;
        FRows[n].Cls := StrToIntDef(parts[0], -1);
        FRows[n].Yx := StrToFloatDef(parts[1], 0);
        FRows[n].Yy := StrToFloatDef(parts[2], 0);
        FRows[n].Yw := StrToFloatDef(parts[3], 0);
        FRows[n].Yh := StrToFloatDef(parts[4], 0);
        { decode: normalised centre + size -> pixel top-left + size }
        FRows[n].Pw := Round(FRows[n].Yw * W);
        FRows[n].Ph := Round(FRows[n].Yh * H);
        FRows[n].Px := Round(FRows[n].Yx * W - FRows[n].Pw / 2);
        FRows[n].Py := Round(FRows[n].Yy * H - FRows[n].Ph / 2);
        FRows[n].IoU := 0;
        FRows[n].In_Frame := (FRows[n].Px >= 0) and (FRows[n].Py >= 0) and
          (FRows[n].Px + FRows[n].Pw <= W) and (FRows[n].Py + FRows[n].Ph <= H);
        FRows[n].Note := '';
      end;
  finally
    yolo.Free;
  end;
  FYolo_Lines := Length(FRows);
  Log(Format('YOLO: %d 行 -> %d 行可用', [FYolo_Lines, FYolo_Lines]));

  { ---- read COCO bboxes: no JSON parser here, the files are ours ---- }
  if not TFile.Exists(FCoco_Path) then
    Log('COCO 文件不存在: ' + FCoco_Path)
  else
    begin
      coco := TStringList.Create;
      try
        coco.LoadFromFile(FCoco_Path, TEncoding.UTF8);
        json_text := coco.Text;
      finally
        coco.Free;
      end;
      boxes := 0;
      p := Pos('"bbox":', json_text);
      while p > 0 do
        begin
          q := PosEx(']', json_text, p);
          if q <= 0 then
            Break;
          s := Copy(json_text, p + 7, q - p - 7);
          s := StringReplace(s, '[', '', [rfReplaceAll]);
          parts := SplitString(s, ',');
          if Length(parts) >= 4 then
            begin
              if boxes < Length(FRows) then
                begin
                  FRows[boxes].Cx := StrToIntDef(Trim(parts[0]), -1);
                  FRows[boxes].Cy := StrToIntDef(Trim(parts[1]), -1);
                  FRows[boxes].Cw := StrToIntDef(Trim(parts[2]), -1);
                  FRows[boxes].Ch := StrToIntDef(Trim(parts[3]), -1);
                end;
              Inc(boxes);
            end;
          p := PosEx('"bbox":', json_text, q);
        end;
      FCoco_Boxes := boxes;
      Log(Format('COCO: 解析到 %d 个 bbox', [boxes]));
    end;

  { ---- match and compare ---- }
  FBad_IoU := 0;
  FBad_Frame := 0;
  cnt_cls := 0;
  cnt_in := 0;
  for i := 0 to High(FRows) do
    begin
      if i < FCoco_Boxes then
        FRows[i].IoU := Box_IoU(FRows[i].Px, FRows[i].Py, FRows[i].Pw, FRows[i].Ph,
          FRows[i].Cx, FRows[i].Cy, FRows[i].Cw, FRows[i].Ch);
      if FRows[i].IoU < 0.99 then
        begin
          Inc(FBad_IoU);
          FRows[i].Note := '与 COCO 不一致';
        end;
      if not FRows[i].In_Frame then
        Inc(FBad_Frame);
      if FRows[i].Cls = 0 then
        Inc(cnt_cls);
      if FRows[i].In_Frame then
        Inc(cnt_in);
      Log(Format('目标 %d: YOLO [%d,%d,%d,%d] / COCO [%d,%d,%d,%d] IoU %.4f',
        [i, FRows[i].Px, FRows[i].Py, FRows[i].Pw, FRows[i].Ph,
         FRows[i].Cx, FRows[i].Cy, FRows[i].Cw, FRows[i].Ch, FRows[i].IoU]));
    end;

  { ---- paint the review image: boxes over the photo ---- }
  colors[0] := RColor(255, 64, 64);
  colors[1] := RColor(64, 220, 120);
  colors[2] := RColor(80, 170, 255);
  colors[3] := RColor(255, 205, 80);
  review := NewRaster;
  review.SetSize(W, H, RColor(0, 0, 0));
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
      for t := -1 to 1 do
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
    end;
  FWorker_Preview := review;
  try
    review.SaveToFile(FReview_Path);
  except
    on e: Exception do
      Log('review.png 保存失败: ' + e.Message);
  end;

  { ---- checks ---- }
  all_ok := (FYolo_Lines > 0) and (FYolo_Lines = FCoco_Boxes);
  Add_Check('YOLO 行数 = COCO 框数', Format('%d / %d', [FYolo_Lines, FCoco_Boxes]),
    '相等', all_ok);
  Add_Check('与 COCO 不一致的目标', IntToStr(FBad_IoU), '= 0（IoU >= 0.99）',
    FBad_IoU = 0);
  Add_Check('框越界数', IntToStr(FBad_Frame), '= 0', FBad_Frame = 0);
  Add_Check('类别 id 为 0 的行', Format('%d / %d', [cnt_cls, FYolo_Lines]),
    '全部', cnt_cls = FYolo_Lines);
  all_ok := True;
  for i := 0 to High(FRows) do
    if (FRows[i].Pw <= 0) or (FRows[i].Ph <= 0) then
      all_ok := False;
  Add_Check('框宽高 > 0', IfThen(all_ok, '全部', '有零宽高'), '全部', all_ok);
  Add_Check('review.png 已写出', Format('%.1f KB', [TFile.GetSize(FReview_Path) / 1024]),
    '> 0', TFile.Exists(FReview_Path) and (TFile.GetSize(FReview_Path) > 0));
  Log(Format('自检: %d / %d PASS', [FPass_Count, Length(FChecks)]));

  { ---- report ---- }
  rep := TStringList.Create;
  try
    rep.LineBreak := #13#10;
    rep.Add(Format('%s  -  label round-trip audit', [C_Demo_Prefix]));
    rep.Add(Format('image : %s  %dx%d', [C_Data_File, W, H]));
    rep.Add(Format('yolo  : %s  (%d objects)', [ExtractFileName(FYolo_Path), FYolo_Lines]));
    rep.Add(Format('coco  : %s  (%d boxes)', [ExtractFileName(FCoco_Path), FCoco_Boxes]));
    rep.Add('');
    rep.Add('#  cls  yolo_px                  coco_px                  iou     in_frame');
    for i := 0 to High(FRows) do
      rep.Add(Format('%-2d %-4d [%4d,%4d,%4d,%4d]  [%4d,%4d,%4d,%4d]  %.4f  %s',
        [FRows[i].Index, FRows[i].Cls, FRows[i].Px, FRows[i].Py, FRows[i].Pw,
         FRows[i].Ph, FRows[i].Cx, FRows[i].Cy, FRows[i].Cw, FRows[i].Ch,
         FRows[i].IoU, IfThen(FRows[i].In_Frame, 'yes', 'no')]));
    rep.Add('');
    for i := 0 to High(FChecks) do
      rep.Add(Format('%-24s %-20s %-20s %s',
        [FChecks[i].Name, FChecks[i].Value, FChecks[i].Expect,
         IfThen(FChecks[i].Pass, 'PASS', 'FAIL')]));
    rep.Add('');
    rep.Add(Format('summary : %d / %d PASS', [FPass_Count, Length(FChecks)]));
    rep.SaveToFile(FReport_Path, TEncoding.UTF8);
  finally
    rep.Free;
  end;

  FTotal_Ms := sw.ElapsedMilliseconds;
  Log(Format('复核结束: 总耗时 %d ms', [FTotal_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T_339_Sam3_Label_Review_Form.Draw_One(Box: TPaintBox;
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

procedure T_339_Sam3_Label_Review_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_339_Sam3_Label_Review_Form.Timer1Timer(Sender: TObject);
begin
  CheckThread;
  EnginePool.Progress();
  Flush_Log_To_Memo;

  if (not FBusy) and (not FApplied) and (not FWorker_Done) then
    begin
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
      Set_Status(Format('复核完成：目标 %d，%d / %d 项 PASS，总耗时 %d ms',
        [FYolo_Lines, FPass_Count, Length(FChecks), FTotal_Ms]));
      BoxResult.Repaint;
    end;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1200;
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

procedure T_339_Sam3_Label_Review_Form.Save_Exit_Files;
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
        json.Add(Format('  "size": [%d, %d],', [W, H]));
        json.Add(Format('  "yolo_lines": %d,', [FYolo_Lines]));
        json.Add(Format('  "coco_boxes": %d,', [FCoco_Boxes]));
        json.Add(Format('  "bad_iou": %d,', [FBad_IoU]));
        json.Add(Format('  "bad_frame": %d,', [FBad_Frame]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add(Format('  "pass": "%d/%d",', [FPass_Count, Length(FChecks)]));
        json.Add('  "objects": [');
        for i := 0 to High(FRows) do
          begin
            json.Add('    {');
            json.Add(Format('      "index": %d,', [FRows[i].Index]));
            json.Add(Format('      "cls": %d,', [FRows[i].Cls]));
            json.Add(Format('      "yolo_px": [%d, %d, %d, %d],', [FRows[i].Px,
              FRows[i].Py, FRows[i].Pw, FRows[i].Ph]));
            json.Add(Format('      "coco_px": [%d, %d, %d, %d],', [FRows[i].Cx,
              FRows[i].Cy, FRows[i].Cw, FRows[i].Ch]));
            json.Add(Format('      "iou": %.4f', [FRows[i].IoU]));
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
  Log('=== 演示 _339 结束 ===');
end;

end.
