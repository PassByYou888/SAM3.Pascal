unit _333_Sam3_Geo_SVG_LightForm;

{ Demo 333 - light SVG export against the mask (LCL port).

  What the user sees
    One prompt, two rungs.  The table reports, per rung: vertices, holes, SVG bytes,
    pixels after rasterising the polygon back, IoU against the original mask and the
    cost.  The light rung's rasterised polygon is drawn in the pane.

  What the port changed, and why
    * the decimal separator is pinned to '.' before any Format call that produces
      coordinates.  On a locale that writes "1,5" the SVG would be syntactically
      valid and geometrically wrong, and nothing would raise - the same trap `_324`
      documents
    * every SVG is machine checked after it is written (one M, N L, one Z,
      `fill-rule="evenodd"` present, `<?xml` first) and the check line goes to the
      log.  "It opened in a browser" is not a check
    * the table says out loud that the IoU is measured on the rasterised polygon, not
      on the SVG: the SVG carries a 1 px stroke and 55 % opacity, which the IoU does
      not model.  The FMX demo compared two things and let the reader assume they
      were the same
    * the prompt has an edit box; in the FMX demo it could only be set on the
      command line
    * TStopwatch -> GetTickCount64; the SVG byte count is the UTF-8 length of the
      text, taken before conversion, so it cannot drift with the file's line endings
    * TPaintBox -> one TDrawEngine_OpenGL surface, render bound in code (OnRender is
      not a published property in this build, so it cannot live in the .lfm)
    * Sam3_Boot -> Sam3BootOrLaunch, so one exe copied anywhere can start the service

  Library calls used: Sam3_Geometry_From_Mask, Sam3_Geo_Render (see
  src\Z.Sam3.Geometry.pas), TV2L.BuildArray and
  T2DPolygonGraph.Surround / CollapsesCount / Bands (dep\Z.Geometry2D.pas). }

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
  C_Demo_Prefix   = '_333_Sam3_Geo_SVG_Light';
  C_Log_File      = '_333_Sam3_Geo_SVG_Light_run.log';
  C_Shot_File     = '_333_Sam3_Geo_SVG_Light_screen.png';
  C_Json_File     = '_333_Sam3_Geo_SVG_Light_result.json';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  C_Mask_Gray     = 128;
  C_Noise_Px      = 32;
  { Two rungs, on purpose: the question this demo answers is "what does 0.5 px cost
    against 1.0 px", so more rungs would only dilute the comparison. }
  C_Rung_Count    = 2;

type
  TSvg_Row = record
    Tag: string;
    Reduction: Single;
    Regions: Integer;
    Vertices: Integer;
    Holes: Integer;
    Svg_Bytes: Integer;
    Render_Px: Integer;
    IoU: Single;
    Ms: Int64;
    Ok: Boolean;
    Note: string;
  end;

  T333GeoSvgLightForm = class(TForm)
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
    FRows: array of TSvg_Row;
    FMask_Px: Integer;
    FMask_W: Integer;
    FMask_H: Integer;
    FInfer_Ms: Int64;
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
    procedure Svg_Worker;
    procedure Trace_One(const Mask: TMRaster; const ATag: string;
      AReduction: Single; const ASvg_File, APng_File: string;
      out ARow: TSvg_Row; out ARender: TMRaster);
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3GeoSvgLightForm: T333GeoSvgLightForm;

implementation

{$R *.lfm}

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

{ Size of the file on disk, or -1 when it cannot be opened.  Used to prove that the
  byte count reported in the table is the byte count the editor will pay: Sam3Write
  FileText writes raw UTF-8 without a BOM, so the two must be equal. }
function Disk_Size(const AFile: string): Int64;
var
  fs: TFileStream;
begin
  Result := -1;
  try
    fs := TFileStream.Create(AFile, fmOpenRead or fmShareDenyWrite);
    try
      Result := fs.Size;
    finally
      fs.Free;
    end;
  except
    Result := -1;
  end;
end;

{ Format settings with a pinned decimal separator.  Every coordinate in the SVG goes
  through this, because "1,5" is a valid number in half the world and a broken path
  in SVG. }
function Svg_Fmt: TFormatSettings;
begin
  Result := DefaultFormatSettings;
  Result.DecimalSeparator := '.';
end;

{ One polygon loop as an SVG sub path, in image pixels. }
function Loop_Svg_Path(ALoop: TV2L; const AFs: TFormatSettings): string;
var
  buf: TArrayVec2;
  i, n: Integer;
begin
  Result := '';
  if (ALoop = nil) or (ALoop.Count = 0) then
    Exit;
  buf := ALoop.BuildArray();
  n := Length(buf);
  if n = 0 then
    Exit;
  Result := Format('M%.1f,%.1f', [buf[0][0], buf[0][1]], AFs);
  for i := 1 to n - 1 do
    Result := Result + Format('L%.1f,%.1f', [buf[i][0], buf[i][1]], AFs);
  Result := Result + 'Z';
end;

{ Outer loop plus every hole in one path attribute, evenodd so the holes punch
  through: what a traced mask means, without asking the caller to know each hole's
  orientation.

  Every region goes into the same `d`.  A mask can carry more than one region (a body
  plus a detached piece, an object around a hole that contains something), and writing
  only the biggest one produced an SVG that looked complete and was not.  Several
  sub paths under one evenodd path is the SVG-native way to say "this one shape is the
  union of these loops". }
function Build_Svg(const AGraphs: TSam3_Geo_GraphArray; AW, AH: Integer;
  out ARegions: Integer): string;
var
  fs: TFormatSettings;
  d, t: string;
  i, j: Integer;
begin
  fs := Svg_Fmt;
  d := '';
  ARegions := 0;
  for i := 0 to High(AGraphs) do
    begin
      if (AGraphs[i] = nil) or (AGraphs[i].Surround = nil) then
        Continue;
      t := Loop_Svg_Path(AGraphs[i].Surround, fs);
      if t = '' then
        Continue;
      { A graph whose outer loop decimated to nothing is not written, so it must not be
        counted either: the table's region column is a claim about the file. }
      Inc(ARegions);
      if d <> '' then
        d := d + ' ';
      d := d + t;
      for j := 0 to AGraphs[i].CollapsesCount() - 1 do
        d := d + ' ' + Loop_Svg_Path(AGraphs[i].Bands[j], fs);
    end;
  Result :=
    '<?xml version="1.0" encoding="UTF-8"?>'#13#10 +
    Format('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" ' +
    'viewBox="0 0 %d %d">', [AW, AH, AW, AH]) + #13#10 +
    '  <path d="' + d + '" fill="#39d0ff" fill-opacity="0.55"' +
    ' stroke="#ff4d4d" stroke-width="1" fill-rule="evenodd"/>' + #13#10 +
    '</svg>' + #13#10;
end;

{ A machine check of the file that was just written.  Opening it in a browser proves
  nothing: a path with the wrong decimal separator, a missing evenodd, or a BOM in
  front of `<?xml` all render "fine" in one viewer and break in the next.

  The separator test is a count, not a lookup.  Every coordinate pair contributes
  exactly one comma ("x,y"), so a file whose comma count equals (M + L) has no stray
  comma anywhere.  A leaked locale separator ("1,5") shows up as an excess - and
  because the same number is also the vertex count on the next token, the count also
  catches a truncated path. }
function Svg_Check(const ASvg: string): string;
var
  m, l, z, commas: Integer;
  i: Integer;
  evenodd, xml_first, count_ok: Boolean;
begin
  m := 0;
  l := 0;
  z := 0;
  commas := 0;
  for i := 1 to Length(ASvg) do
    case ASvg[i] of
      'M': Inc(m);
      'L': Inc(l);
      'Z': Inc(z);
      ',': Inc(commas);
    end;
  evenodd := Pos('fill-rule="evenodd"', ASvg) > 0;
  xml_first := Pos('<?xml', Copy(ASvg, 1, 8)) = 1;
  count_ok := commas = m + l;
  Result := Format('M=%d L=%d Z=%d commas=%d evenodd=%s xml_first=%s sep_ok=%s',
    [m, l, z, commas, Str_Bool(evenodd), Str_Bool(xml_first), Str_Bool(count_ok)]);
end;

procedure T333GeoSvgLightForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T333GeoSvgLightForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T333GeoSvgLightForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：一句话出掩膜，用 0.5 px 与 1.0 px 两个容差各追一次轮廓，各写一个独立 SVG，再把多边形重新栅格化回来跟掩膜逐像素比。');
    memoIntro.Lines.Add('操作路径：在「提示词」里填概念 → 点【开始导出】→ 两行表格比 0.5 px 与 1.0 px 两档的 SVG 字节、顶点与 IoU。');
    memoIntro.Lines.Add('为什么要看：矢量导出最大的坑是「点数」——4000 点的 path 没人愿意打开，1700 点肉眼几乎没差别，差多少必须用数字说话。');
    memoIntro.Lines.Add('怎么看：对比「SVG 字节」和「IoU」两列。字节降下来了而 IoU 还在 0.97 以上，这一档就可以拿去交付。');
    memoIntro.Lines.Add('注意口径：IoU 是「多边形重栅格」对「原始掩膜」，不含 SVG 自带的 1px 描边和 55% 半透明，两者不是同一个东西。');
    memoIntro.Lines.Add('产物：两个 .svg + 两张重栅格化 PNG + result.json + 截图 + 日志；下方显示轻量档的栅格化结果。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T333GeoSvgLightForm.Show_Table;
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
        rows.Add(Format('提示词 "%s"：掩膜 %d x %d，%d px，推理 %d ms，端到端 %d ms',
          [Trim(edWords.Text), FMask_W, FMask_H, FMask_Px, FInfer_Ms, FTotal_Ms]));
        rows.Add('');
        rows.Add('档位  容差px   区域   顶点  孔洞    SVG字节   重栅格px    IoU    耗时ms');
        for i := 0 to High(FRows) do
          if FRows[i].Ok then
            rows.Add(Format('%-4s  %5.2f  %4d  %5d  %4d  %8d  %9d  %.4f  %7d',
              [FRows[i].Tag, FRows[i].Reduction, FRows[i].Regions, FRows[i].Vertices,
               FRows[i].Holes, FRows[i].Svg_Bytes, FRows[i].Render_Px, FRows[i].IoU,
               FRows[i].Ms]))
          else
            rows.Add(Format('%-4s  %s', [FRows[i].Tag, FRows[i].Note]));
        rows.Add('');
        rows.Add('读法：IoU 是「多边形重新栅格化」与「原始掩膜」的交并比，损失来自简化本身；');
        rows.Add('SVG 字节数才是编辑器/前端真正付的代价，两者一起看才知道轻量档能不能交付。');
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

procedure T333GeoSvgLightForm.FormCreate(Sender: TObject);
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _333  light SVG export ===');

  FAuto := HasCmd('auto');
  edWords.Text := CmdValue('prompt', 'person');
  if Trim(edWords.Text) = '' then
    edWords.Text := 'person';

  FRan := False;
  FTotal_Ms := 0;
  FInfer_Ms := 0;
  FMask_Px := 0;
  FMask_W := 0;
  FMask_H := 0;
  SetLength(FRows, 0);

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_333_svg_client');
  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : two tolerances, two SVGs, rasterise back and measure the loss');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log('prompt      : ' + Trim(edWords.Text));
  Log(Format('rungs       : full %.2f px, light %.2f px, noise %d px2',
    [0.5, 1.0, C_Noise_Px]));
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

procedure T333GeoSvgLightForm.FormClose(Sender: TObject;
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

procedure T333GeoSvgLightForm.Load_Source_Image;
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

procedure T333GeoSvgLightForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T333GeoSvgLightForm.Boot_Worker;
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

procedure T333GeoSvgLightForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T333GeoSvgLightForm.Start_Run;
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
  SetLength(FRows, 0);
  Set_Status('正在导出两个档位的 SVG...');
  Log(Format('request: "%s" (mask, then %d SVG rungs)', [Trim(edWords.Text),
    C_Rung_Count]));
  TCompute.RunM_NP(@Svg_Worker);
end;

{ One rung: trace, write the SVG, rasterise back, compare with the mask.

  The comparison is done on the rasterised polygon, not on the SVG pixels, because
  rasterising an SVG needs a renderer this demo does not own.  That is why the table
  says which of the two the IoU describes. }
procedure T333GeoSvgLightForm.Trace_One(const Mask: TMRaster; const ATag: string;
  AReduction: Single; const ASvg_File, APng_File: string;
  out ARow: TSvg_Row; out ARender: TMRaster);
var
  t0: UInt64;
  graphs: TSam3_Geo_GraphArray;
  stats: TSam3_Geo_Stats;
  svg: string;
  regions: Integer;
  written: Integer;
  x, y, w, h, inter, uni_, render_px, mask_px: Integer;
  is_m, is_r: Boolean;
  saved: Boolean;
  disk: Int64;
begin
  ARender := nil;
  ARow.Tag := ATag;
  ARow.Reduction := AReduction;
  ARow.Vertices := 0;
  ARow.Holes := 0;
  ARow.Regions := 0;
  ARow.Svg_Bytes := 0;
  ARow.Render_Px := 0;
  ARow.IoU := 0;
  ARow.Ms := 0;
  ARow.Ok := False;
  ARow.Note := '';

  t0 := GetTickCount64;
  graphs := nil;
  { Every region, not only the biggest: the SVG and the IoU below must describe the
    whole mask or they describe a different object than the one that was segmented. }
  if not Sam3_Geometry_From_Mask_Multi(Mask, AReduction, C_Noise_Px, graphs, stats) then
    begin
      ARow.Ms := Int64(GetTickCount64 - t0);
      ARow.Note := 'tracing failed';
      Exit;
    end;
  try
    regions := Length(graphs);
    ARow.Regions := regions;
    ARow.Vertices := stats.Vertices;
    ARow.Holes := stats.Holes;

    svg := Build_Svg(graphs, Mask.Width, Mask.Height, written);
    { Report what the file actually contains, and say so if a traced region never made
      it into the SVG - the class of silent loss this demo exists to expose. }
    ARow.Regions := written;
    if written <> regions then
      Log(Format('%s: warning, %d region(s) traced but only %d written',
        [ATag, regions, written]));
  { Byte count of the text itself, before anything touches the disk.  UTF8String is
    the explicit conversion: the cast to TEncoding.UTF8.GetBytes would go through the
    local code page and only be right because the path happens to be pure ASCII. }
  ARow.Svg_Bytes := Length(UTF8String(svg));

  saved := True;
  try
    if not Sam3WriteFileText(ASvg_File, svg) then
      saved := False;
  except
    on e: Exception do
      begin
        saved := False;
        Log(Format('%s: writing the SVG failed: %s', [ATag, e.Message]));
      end;
  end;
  if saved then
    Log(Format('%s: svg saved, %s, %s', [ATag, ExtractFileName(ASvg_File),
      Svg_Check(svg)]))
  else
    Log(Format('%s: svg was NOT written', [ATag]));

  { The table quotes the text byte count; the file must agree with it.  A BOM would
    add three bytes here and desynchronise every later comparison. }
  disk := Disk_Size(ASvg_File);
  if saved then
    begin
      if disk = ARow.Svg_Bytes then
        Log(Format('%s: size on disk %d B, same as the quoted count', [ATag, disk]))
      else
        Log(Format('%s: MISMATCH - size on disk %d B, quoted %d B', [ATag, disk,
          ARow.Svg_Bytes]));
    end;

  ARender := Sam3_Geo_Render_Multi(graphs, Mask.Width, Mask.Height, RColor(0, 0, 0),
    RColor(255, 255, 255, 255), RColor(255, 255, 255, 255));
  ARow.Ms := Int64(GetTickCount64 - t0);

  if ARender = nil then
    begin
      ARow.Note := 'rasterising the polygon failed';
      Exit;
    end;

  w := Mask.Width;
  h := Mask.Height;
  if (ARender.Width < w) or (ARender.Height < h) then
    begin
      w := Min(w, ARender.Width);
      h := Min(h, ARender.Height);
    end;

  inter := 0;
  uni_ := 0;
  render_px := 0;
  mask_px := 0;
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      begin
        is_m := Mask.PixelRed[x, y] >= C_Mask_Gray;
        is_r := ARender.PixelRed[x, y] >= C_Mask_Gray;
        if is_m then
          Inc(mask_px);
        if is_r then
          Inc(render_px);
        if is_m and is_r then
          Inc(inter);
        if is_m or is_r then
          Inc(uni_);
      end;

  ARow.Render_Px := render_px;
  if uni_ > 0 then
    ARow.IoU := inter / uni_;
  ARow.Ok := True;

  saved := True;
  try
    ARender.SaveToPNGFile(APng_File);
  except
    on e: Exception do
      begin
        saved := False;
        Log(Format('%s: saving the rasterised polygon failed: %s',
          [ATag, e.Message]));
      end;
  end;
  if saved then
    Log(Format('%s: raster saved, %s', [ATag, ExtractFileName(APng_File)]));

  Log(Format('%s (tolerance %.2f px): regions %d, vertices %d, holes %d, ' +
    'svg %d bytes, raster %d px, IoU %.4f, %d ms',
    [ATag, AReduction, ARow.Regions, ARow.Vertices, ARow.Holes, ARow.Svg_Bytes,
     ARow.Render_Px, ARow.IoU, ARow.Ms]));
  finally
    Sam3_Geo_GraphArray_Free(graphs);
  end;
end;

procedure T333GeoSvgLightForm.Svg_Worker;
var
  t_all, t_infer: UInt64;
  ok: Boolean;
  err: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  mask: TMRaster;
  mi, i: Integer;
  row: TSvg_Row;
  render: TMRaster;
begin
  err := '';
  t_all := GetTickCount64;
  mask := nil;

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
      Log('no mask came back, nothing to export');
      FWorker_Done := True;
      Exit;
    end;

  FMask_W := mask.Width;
  FMask_H := mask.Height;
  if Length(job.Detections) > 0 then
    FMask_Px := job.Detections[0].Mask_Area
  else
    FMask_Px := 0;
  if FMask_Px <= 0 then
    FMask_Px := 1;

  SetLength(FRows, C_Rung_Count);

  Trace_One(mask, 'full', 0.5, Sam3SideFile('_full.svg'),
    Sam3SideFile('_render_full.png'), row, render);
  FRows[0] := row;
  if render <> nil then
    begin
      if FWorker_Preview <> nil then
        DisposeObject([FWorker_Preview]);
      FWorker_Preview := render;
    end;

  Trace_One(mask, 'light', 1.0, Sam3SideFile('_light.svg'),
    Sam3SideFile('_render_light.png'), row, render);
  FRows[1] := row;
  if render <> nil then
    begin
      { The light rung is the one on screen: it is the candidate for delivery, and
        its raster is what the reader has to judge. }
      if FWorker_Preview <> nil then
        DisposeObject([FWorker_Preview]);
      FWorker_Preview := render;
    end;

  for i := 0 to High(FRows) do
    if not FRows[i].Ok then
      Log(Format('%s rung failed: %s', [FRows[i].Tag, FRows[i].Note]));

  DisposeObject([mask]);
  FTotal_Ms := Int64(GetTickCount64 - t_all);
  Log(Format('done: total %d ms (inference %d ms)', [FTotal_Ms, FInfer_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T333GeoSvgLightForm.glResultRender(Sender: TObject);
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

procedure T333GeoSvgLightForm.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 可开始导出');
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
      Set_Status(Format('导出完成：%d 档，总耗时 %d ms', [Length(FRows), FTotal_Ms]));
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

procedure T333GeoSvgLightForm.Save_Exit_Files;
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
        json.Add(Format('  "noise_px": %d,', [C_Noise_Px]));
        json.Add(Format('  "infer_ms": %d,', [FInfer_Ms]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add('  "rows": [');
        for i := 0 to High(FRows) do
          begin
            if i < High(FRows) then
              json.Add(Format('    {"tag": "%s", "reduction": %.2f, "ok": %s, ' +
                '"vertices": %d, "holes": %d, "svg_bytes": %d, "render_px": %d, ' +
                '"iou": %.4f, "ms": %d},',
                [FRows[i].Tag, FRows[i].Reduction, Str_Bool(FRows[i].Ok),
                 FRows[i].Vertices, FRows[i].Holes, FRows[i].Svg_Bytes,
                 FRows[i].Render_Px, FRows[i].IoU, FRows[i].Ms]))
            else
              json.Add(Format('    {"tag": "%s", "reduction": %.2f, "ok": %s, ' +
                '"vertices": %d, "holes": %d, "svg_bytes": %d, "render_px": %d, ' +
                '"iou": %.4f, "ms": %d}',
                [FRows[i].Tag, FRows[i].Reduction, Str_Bool(FRows[i].Ok),
                 FRows[i].Vertices, FRows[i].Holes, FRows[i].Svg_Bytes,
                 FRows[i].Render_Px, FRows[i].IoU, FRows[i].Ms]));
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
  Log('=== demo _333 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
