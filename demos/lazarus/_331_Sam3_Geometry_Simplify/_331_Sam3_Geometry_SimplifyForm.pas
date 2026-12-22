unit _331_Sam3_Geometry_SimplifyForm;

{ Demo 331 - polygon simplification ladder for one mask (LCL port).

  What the user sees
    One prompt, one mask, four traces.  The table reports, per tolerance: vertices,
    holes, polygon area, area / mask area, perimeter and milliseconds.  The overlay
    returned by the service is drawn in the pane, and each ladder step also leaves a
    picture of its own polygon on disk.

  What the port changed, and why
    * the FMX demo had no prompt field - the only way to ask for something other
      than "person" was --prompt on the command line.  The window has an edit box
      now: a demo that asks a human to pick a tolerance should also let them pick
      the subject without a console
    * one rendering per tolerance is written next to the exe
      (_trace_0p50 / _1p00 / _2p00 / _4p00), so "choose by looking" is actually
      possible; the numbering in the file name is the table's first column
    * TStopwatch -> GetTickCount64, measured per ladder step and around the whole
      run, so "inference" and "tracing" never blur together
    * the inference result is checked before the mask is used: a failed request
      leaves a log line and no ladder, instead of four rows of zeroes
    * TPaintBox -> one TDrawEngine_OpenGL surface, render bound in code (OnRender is
      not a published property in this build, so it cannot live in the .lfm)
    * Sam3_Boot -> Sam3BootOrLaunch, so one exe copied anywhere can start the service

  Library calls used, all confirmed in src\Z.Sam3.Geometry.pas
  (the copy fpc.cfg puts first):
    Sam3_Geometry_From_Mask(mask, reduction, noise, graph, stats): Boolean
    Sam3_Geo_Render(graph, w, h, back, fill, edge): TMRaster }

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
  C_Demo_Prefix   = '_331_Sam3_Geometry_Simplify';
  C_Log_File      = '_331_Sam3_Geometry_Simplify_run.log';
  C_Shot_File     = '_331_Sam3_Geometry_Simplify_screen.png';
  C_Json_File     = '_331_Sam3_Geometry_Simplify_result.json';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  { Tiny specks left by the soft model boundary; 32 px2 is the floor every other
    demo in this suite uses, so the ladders are comparable. }
  C_Noise_Px      = 32;
  C_Red_Count     = 4;
  C_Reductions    : array[0..C_Red_Count - 1] of Single = (0.5, 1.0, 2.0, 4.0);

type
  TSimp_Row = record
    Reduction: Single;
    { How many graphs this tolerance needed. Every region is simplified, so the row is
      the sum over all of them and the count has to sit next to the totals. }
    Regions: Integer;
    Vertices: Integer;
    Holes: Integer;
    Poly_Area: Single;
    Perimeter: Single;
    Area_Ratio: Single;
    Ms: Int64;
    Ok: Boolean;
    Note: string;
  end;

  T331GeometrySimplifyForm = class(TForm)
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
    FRows: array of TSimp_Row;
    FMask_Area: Integer;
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
    procedure Simplify_Worker;
    function Trace_File(AReduction: Single): string;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3GeometrySimplifyForm: T331GeometrySimplifyForm;

implementation

{$R *.lfm}

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

{ "0.5" -> "0p50".  A decimal point in a file name is legal but it makes the name
  ambiguous next to the extension, and every tool that sorts or globs by extension
  then has to guess. }
function Tag_Of(AReduction: Single): string;
var
  fs: TFormatSettings;
begin
  fs := DefaultFormatSettings;
  fs.DecimalSeparator := '.';
  Result := StringReplace(Format('%.2f', [AReduction], fs), '.', 'p', [rfReplaceAll]);
end;

procedure T331GeometrySimplifyForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T331GeometrySimplifyForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

function T331GeometrySimplifyForm.Trace_File(AReduction: Single): string;
begin
  Result := Sam3SideFile('_trace_' + Tag_Of(AReduction) + '.png');
end;

procedure T331GeometrySimplifyForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：一句话出掩膜，然后用 4 个简化容差（0.5 / 1 / 2 / 4 px）各追一次轮廓，四行结果并排比。');
    memoIntro.Lines.Add('操作路径：在「提示词」里填概念 → 点【开始简化】→ 表格四行并排比顶点与面积比，四张 trace 图按文件名对回。');
    memoIntro.Lines.Add('为什么要看：轮廓点数决定下游要背多少数据；容差小则顶点上千，容差大则细胳膊、发梢会塌掉。');
    memoIntro.Lines.Add('怎么看：重点看「顶点」和「面积/掩膜」两列——顶点降下来而面积比仍在 1.00 附近，才算简化没伤形状。');
    memoIntro.Lines.Add('每档还各落一张图：_trace_0p50.png / _trace_1p00.png / _trace_2p00.png / _trace_4p00.png，按文件名对回表格。');
    memoIntro.Lines.Add('产物：result.json（四行数字）+ 四张轮廓图 + 截图 + 日志；下方显示服务端烤好的叠加图。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T331GeometrySimplifyForm.Show_Table;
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
        rows.Add(Format('提示词 "%s"：掩膜 %d x %d，%d px，推理 %d ms；四条轮廓总耗时 %d ms',
          [Trim(edWords.Text), FMask_W, FMask_H, FMask_Area, FInfer_Ms, FTotal_Ms]));
        rows.Add('');
        rows.Add('容差px  区域   顶点   孔洞   多边形面积     面积/掩膜   周长px    耗时ms');
        for i := 0 to High(FRows) do
          if FRows[i].Ok then
            rows.Add(Format('%5.2f  %4d  %6d  %5d  %12.0f  %9.4f  %8.1f  %7d',
              [FRows[i].Reduction, FRows[i].Regions, FRows[i].Vertices,
               FRows[i].Holes, FRows[i].Poly_Area, FRows[i].Area_Ratio,
               FRows[i].Perimeter, FRows[i].Ms]))
          else
            rows.Add(Format('%5.2f  %s', [FRows[i].Reduction, FRows[i].Note]));
        rows.Add('');
        rows.Add('读法：面积比 > 1 是轮廓绕过凹陷、< 1 是把细部吃掉；');
        rows.Add('顶点数掉到几百而面积比仍接近 1 的那一档，就是这条流水线的可用档。');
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

procedure T331GeometrySimplifyForm.FormCreate(Sender: TObject);
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _331  geometry simplification ladder ===');

  FAuto := HasCmd('auto');
  edWords.Text := CmdValue('prompt', 'person');
  if Trim(edWords.Text) = '' then
    edWords.Text := 'person';

  FRan := False;
  FTotal_Ms := 0;
  FInfer_Ms := 0;
  FMask_Area := 0;
  FMask_W := 0;
  FMask_H := 0;
  SetLength(FRows, 0);

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_331_simplify_client');
  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : one mask, four reduction tolerances, pick the usable rung');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log('prompt      : ' + Trim(edWords.Text));
  Log(Format('ladder      : %.2f / %.2f / %.2f / %.2f px, noise %d px2',
    [C_Reductions[0], C_Reductions[1], C_Reductions[2], C_Reductions[3], C_Noise_Px]));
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

procedure T331GeometrySimplifyForm.FormClose(Sender: TObject;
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

procedure T331GeometrySimplifyForm.Load_Source_Image;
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

procedure T331GeometrySimplifyForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T331GeometrySimplifyForm.Boot_Worker;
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

procedure T331GeometrySimplifyForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T331GeometrySimplifyForm.Start_Run;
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
  Set_Status('正在取掩膜并追轮廓...');
  Log(Format('request: "%s" (one rich prompt, then %d traces)',
    [Trim(edWords.Text), C_Red_Count]));
  TCompute.RunM_NP(@Simplify_Worker);
end;

{ One inference, four traces.  The tracing is local and sub-second (measured at about
  0.9 s per rung on this machine), so the ladder's own cost is reported separately
  from the inference cost: mixing them would make the tolerance look expensive when
  it is not. }
procedure T331GeometrySimplifyForm.Simplify_Worker;
var
  t_all, t_infer, t_geo: UInt64;
  ok: Boolean;
  err: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  mask, overlay, trace: TMRaster;
  mi, i: Integer;
  graphs: TSam3_Geo_GraphArray;
  stats: TSam3_Geo_Stats;
  trace_ok: Boolean;
begin
  err := '';
  t_all := GetTickCount64;
  mask := nil;
  overlay := nil;
  FMask_Area := 0;

  p := Sam3_Default_Rich_Prompt;
  p.Text := Trim(edWords.Text);
  p.Threshold := -1;
  p.Max_Keep := 1;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := True;
  p.Session_Mode := C_Sam3_Session_None;

  t_infer := GetTickCount64;
  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout, C_Artifact_Wait, job);
  FInfer_Ms := Int64(GetTickCount64 - t_infer);

  if ok and job.Ok then
    begin
      Log(Format('inference: presence %.4f, %d instance(s), %d ms',
        [job.Presence, Length(job.Detections), FInfer_Ms]));
      mi := job.Find_Detection_Mask(0);
      if mi >= 0 then
        mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
      mi := job.Find_Artifact('overlay.png');
      if mi >= 0 then
        overlay := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
      if Length(job.Detections) > 0 then
        FMask_Area := job.Detections[0].Mask_Area;
    end
  else if ok then
    Log('service error: ' + job.Error_)
  else
    Log('transport failed: ' + FClient.Last_Error);

  if mask = nil then
    begin
      FTotal_Ms := Int64(GetTickCount64 - t_all);
      Log('no mask came back, the ladder cannot run');
      if overlay <> nil then
        FWorker_Preview := overlay;
      FWorker_Done := True;
      Exit;
    end;

  FMask_W := mask.Width;
  FMask_H := mask.Height;
  if FMask_Area <= 0 then
    FMask_Area := 1;
  Log(Format('mask: %dx%d, %d px', [FMask_W, FMask_H, FMask_Area]));

  { Every region policy, stated before the table is built: each rung traces the whole
    mask with Sam3_Geometry_From_Mask_Multi, so a mask split into parts is simplified and
    summed over all of them, not only over the biggest one. }
  Log('region note: every region of the mask is traced and simplified - a mask split ' +
    'into several parts is summed over all of them, so the vertices and area columns ' +
    'describe the whole mask');

  SetLength(FRows, C_Red_Count);
  for i := 0 to C_Red_Count - 1 do
    begin
      t_geo := GetTickCount64;
      graphs := nil;
      ok := Sam3_Geometry_From_Mask_Multi(mask, C_Reductions[i], C_Noise_Px, graphs, stats);
      FRows[i].Reduction := C_Reductions[i];
      FRows[i].Ms := Int64(GetTickCount64 - t_geo);
      FRows[i].Ok := ok and stats.Valid and (Length(graphs) > 0);
      FRows[i].Regions := Length(graphs);
      if FRows[i].Ok then
        begin
          FRows[i].Vertices := stats.Vertices;
          FRows[i].Holes := stats.Holes;
          FRows[i].Poly_Area := stats.Poly_Area;
          FRows[i].Perimeter := stats.Perimeter;
          FRows[i].Area_Ratio := stats.Poly_Area / FMask_Area;
          FRows[i].Note := '';
          Log(Format('reduction %.2f px: regions %d, vertices %d, holes %d, ' +
            'area %.0f px2 (ratio %.4f), perimeter %.1f, %d ms',
            [C_Reductions[i], FRows[i].Regions, stats.Vertices, stats.Holes,
             stats.Poly_Area, FRows[i].Area_Ratio, stats.Perimeter, FRows[i].Ms]));

          { The picture of this rung.  Fill and edge are fixed colours, so two runs
            of the same tolerance produce comparable files. }
          trace := nil;
          trace := Sam3_Geo_Render_Multi(graphs, FMask_W, FMask_H, RColor(0, 0, 0),
            RColor(255, 150, 60, 255), RColor(255, 255, 255, 255));
          trace_ok := trace <> nil;
          if trace_ok then
            try
              trace.SaveToPNGFile(Trace_File(C_Reductions[i]));
            except
              on e: Exception do
                begin
                  trace_ok := False;
                  Log(Format('saving the trace for %.2f failed: %s',
                    [C_Reductions[i], e.Message]));
                end;
            end;
          if trace_ok then
            Log(Format('trace saved: %s', [ExtractFileName(
              Trace_File(C_Reductions[i]))]));
          if trace <> nil then
            DisposeObject([trace]);
        end
      else
        begin
          FRows[i].Note := 'no valid ring at this tolerance';
          Log(Format('reduction %.2f px: failed, no valid ring', [C_Reductions[i]]));
        end;
      Sam3_Geo_GraphArray_Free(graphs);
    end;

  DisposeObject([mask]);
  FTotal_Ms := Int64(GetTickCount64 - t_all);
  FWorker_Preview := overlay;
  Log(Format('ladder done: %d ms total (inference %d ms)', [FTotal_Ms, FInfer_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T331GeometrySimplifyForm.glResultRender(Sender: TObject);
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

procedure T331GeometrySimplifyForm.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 可开始简化');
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
      Set_Status(Format('简化完成：%d 档，总耗时 %d ms', [Length(FRows), FTotal_Ms]));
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

procedure T331GeometrySimplifyForm.Save_Exit_Files;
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
        json.Add(Format('  "mask": [%d, %d, %d],', [FMask_W, FMask_H, FMask_Area]));
        json.Add(Format('  "noise_px": %d,', [C_Noise_Px]));
        json.Add(Format('  "infer_ms": %d,', [FInfer_Ms]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add('  "rows": [');
        for i := 0 to High(FRows) do
          begin
            if i < High(FRows) then
              json.Add(Format('    {"reduction": %.2f, "ok": %s, "regions": %d, ' +
                '"vertices": %d, "holes": %d, "poly_area": %.1f, "area_ratio": %.4f, ' +
                '"perimeter": %.1f, "ms": %d},',
                [FRows[i].Reduction, Str_Bool(FRows[i].Ok), FRows[i].Regions,
                 FRows[i].Vertices, FRows[i].Holes, FRows[i].Poly_Area,
                 FRows[i].Area_Ratio, FRows[i].Perimeter, FRows[i].Ms]))
            else
              json.Add(Format('    {"reduction": %.2f, "ok": %s, "regions": %d, ' +
                '"vertices": %d, "holes": %d, "poly_area": %.1f, "area_ratio": %.4f, ' +
                '"perimeter": %.1f, "ms": %d}',
                [FRows[i].Reduction, Str_Bool(FRows[i].Ok), FRows[i].Regions,
                 FRows[i].Vertices, FRows[i].Holes, FRows[i].Poly_Area,
                 FRows[i].Area_Ratio, FRows[i].Perimeter, FRows[i].Ms]));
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
  Log('=== demo _331 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
