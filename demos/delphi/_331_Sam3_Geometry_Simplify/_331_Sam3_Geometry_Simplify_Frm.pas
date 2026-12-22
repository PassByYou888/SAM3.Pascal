unit _331_Sam3_Geometry_Simplify_Frm;

{ ******************************************************************************
  Demo _331 - polygon simplification ladder for one SAM3 mask.

  What it shows
    One text prompt, one mask, then the same mask traced four times with a
    different reduction tolerance (0.5 / 1.0 / 2.0 / 4.0 pixel, noise floor
    32 px). Each row reports vertices, holes, polygon area, area against the
    mask pixel count, perimeter and cost.

  Why it matters
    The tracer has one knob that decides how many points a downstream consumer
    has to carry. Too small and a 900x600 mask turns into 4000+ vertices; too
    large and thin parts (arms, hair tips) collapse. This page puts the whole
    ladder side by side so the number is chosen by looking, not by guessing.

  Command line
    _331_Sam3_Geometry_Simplify.exe          interactive
    _331_Sam3_Geometry_Simplify.exe --auto   prompt "person", trace, screenshot, exit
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
  TSimp_Row = record
    Reduction: Single;
    Vertices: Integer;
    Holes: Integer;
    Poly_Area: Single;
    Perimeter: Single;
    Area_Ratio: Single;
    Ms: Int64;
    Ok: Boolean;
    Note: string;
  end;

  T_331_Sam3_Geometry_Simplify_Form = class(TForm)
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
    procedure Simplify_Worker;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _331_Sam3_Geometry_Simplify_Form: T_331_Sam3_Geometry_Simplify_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_331_Sam3_Geometry_Simplify';
  C_Data_File     = '_331_Sam3_Geometry_Simplify_data.jpg';
  C_Log_File      = '_331_Sam3_Geometry_Simplify_run.log';
  C_Shot_File     = '_331_Sam3_Geometry_Simplify_screen.png';
  C_Json_File     = '_331_Sam3_Geometry_Simplify_result.json';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  C_Noise_Px      = 32;

  C_Reductions: array[0..3] of Single = (0.5, 1.0, 2.0, 4.0);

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

procedure T_331_Sam3_Geometry_Simplify_Form.Log(const S: string);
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

procedure T_331_Sam3_Geometry_Simplify_Form.Flush_Log_To_Memo;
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

procedure T_331_Sam3_Geometry_Simplify_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_331_Sam3_Geometry_Simplify_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：一句话出掩膜，然后用 4 个简化容差（0.5 / 1 / 2 / 4 px）各追一次轮廓，四行结果并排比。');
    MemoIntro.Lines.Add('为什么要看：轮廓点数决定下游要背多少数据；容差小则顶点上千，容差大则细胳膊、发梢会塌掉。');
    MemoIntro.Lines.Add('怎么看：重点看「顶点」和「面积/掩膜」两列——顶点降下来而面积比仍在 1.00 附近，才算简化没伤形状。');
    MemoIntro.Lines.Add('预期：掩膜约 21.7 万 px，顶点从 2000 级一路降到 200 级，面积比 0.97~1.03。');
    MemoIntro.Lines.Add('产物：result.json（四行数字）+ 截图 + 日志；下方显示服务端烤好的叠加图。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_331_Sam3_Geometry_Simplify_Form.Show_Table;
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
    MemoIntro.Lines.Add(Format('提示词 "%s"：掩膜 %d x %d，%d px，推理 %d ms；四条轮廓总耗时 %d ms',
      [FPrompt, FMask_W, FMask_H, FMask_Area, FInfer_Ms, FTotal_Ms]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('容差px   顶点   孔洞   多边形面积     面积/掩膜   周长px    耗时ms');
    for i := 0 to High(FRows) do
      if FRows[i].Ok then
        MemoIntro.Lines.Add(Format('%5.2f  %6d  %5d  %12.0f  %9.4f  %8.1f  %7d',
          [FRows[i].Reduction, FRows[i].Vertices, FRows[i].Holes,
           FRows[i].Poly_Area, FRows[i].Area_Ratio, FRows[i].Perimeter,
           FRows[i].Ms]))
      else
        MemoIntro.Lines.Add(Format('%5.2f  %s', [FRows[i].Reduction,
          FRows[i].Note]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('读法：面积比 > 1 是轮廓绕过凹陷、< 1 是把细部吃掉；');
    MemoIntro.Lines.Add('顶点数掉到几百而面积比仍接近 1 的那一档，就是这条流水线的可用档。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_331_Sam3_Geometry_Simplify_Form.FormCreate(Sender: TObject);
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
  FMask_Area := 0;
  FMask_W := 0;
  FMask_H := 0;
  SetLength(FRows, 0);

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_331_simplify_client');

  Show_Intro;
  Log('=== 演示 _331  掩膜轮廓简化阶梯 ===');
  Log('演示作用    : 同一掩膜用 4 档容差追轮廓，比顶点数 / 面积比 / 周长，挑可用档');
  Log('操作        : 点「开始简化」；--auto 无人值守跑完退出；--prompt=xxx 换提示词');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log('提示词      : ' + FPrompt);
  Log('自动模式    : ' + Str_Bool(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_331_Sam3_Geometry_Simplify_Form.FormClose(Sender: TObject;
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

procedure T_331_Sam3_Geometry_Simplify_Form.Load_Source_Image;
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

procedure T_331_Sam3_Geometry_Simplify_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_331_Sam3_Geometry_Simplify_Form.Boot_Worker;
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

procedure T_331_Sam3_Geometry_Simplify_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_331_Sam3_Geometry_Simplify_Form.Start_Run;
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
  SetLength(FRows, 0);
  Set_Status('正在取掩膜并追轮廓...');
  Log('请求: ' + FPrompt + '（一次富提示 + 四档轮廓）');
  TCompute.RunM_NP(Simplify_Worker);
end;

procedure T_331_Sam3_Geometry_Simplify_Form.Simplify_Worker;
var
  sw, total_sw, geo_sw: TStopwatch;
  ok: Boolean;
  err: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  mask, overlay: TMRaster;
  mi, i, n: Integer;
  graph: T2DPolygonGraph;
  stats: TSam3_Geo_Stats;
begin
  err := '';
  total_sw := TStopwatch.StartNew;
  mask := nil;
  overlay := nil;
  FMask_Area := 0;

  { one rich request: masks + det png + overlay, single instance }
  sw := TStopwatch.StartNew;
  p := Sam3_Default_Rich_Prompt;
  p.Text := FPrompt;
  p.Max_Keep := 1;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := True;
  p.Session_Mode := C_Sam3_Session_None;
  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  sw.Stop;
  FInfer_Ms := sw.ElapsedMilliseconds;

  if ok and job.Ok then
    begin
      Log(Format('推理: presence %.4f，实例 %d，耗时 %d ms',
        [job.Presence, Length(job.Detections), FInfer_Ms]));
      mi := job.Find_Detection_Mask(0);
      if mi >= 0 then
        mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
      mi := job.Find_Artifact('overlay.png');
      if mi >= 0 then
        overlay := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
      if (mask <> nil) and (Length(job.Detections) > 0) then
        FMask_Area := job.Detections[0].Mask_Area;
    end
  else if ok then
    Log('服务错误: ' + job.Error_)
  else
    Log('传输失败: ' + FClient.Last_Error);

  if mask = nil then
    begin
      FTotal_Ms := total_sw.ElapsedMilliseconds;
      Log('没有拿到掩膜，轮廓阶梯无法进行');
      FWorker_Done := True;
      Exit;
    end;

  FMask_W := mask.Width;
  FMask_H := mask.Height;
  if FMask_Area <= 0 then
    FMask_Area := 1;
  Log(Format('掩膜: %dx%d，%d px', [FMask_W, FMask_H, FMask_Area]));

  n := Length(C_Reductions);
  SetLength(FRows, n);
  for i := 0 to n - 1 do
    begin
      geo_sw := TStopwatch.StartNew;
      ok := Sam3_Geometry_From_Mask(mask, C_Reductions[i], C_Noise_Px, graph,
        stats);
      geo_sw.Stop;
      FRows[i].Reduction := C_Reductions[i];
      FRows[i].Ms := geo_sw.ElapsedMilliseconds;
      if ok and stats.Valid then
        begin
          FRows[i].Ok := True;
          FRows[i].Vertices := stats.Vertices;
          FRows[i].Holes := stats.Holes;
          FRows[i].Poly_Area := stats.Poly_Area;
          FRows[i].Perimeter := stats.Perimeter;
          FRows[i].Area_Ratio := stats.Poly_Area / FMask_Area;
          FRows[i].Note := '';
          Log(Format('容差 %.2f px: 顶点 %d，孔洞 %d，面积 %.0f px2（比 %.4f），周长 %.1f，%d ms',
            [C_Reductions[i], stats.Vertices, stats.Holes, stats.Poly_Area,
             FRows[i].Area_Ratio, stats.Perimeter, FRows[i].Ms]));
        end
      else
        begin
          FRows[i].Ok := False;
          FRows[i].Note := '追轮廓失败（该容差下没留下有效环）';
          Log(Format('容差 %.2f px: 失败', [C_Reductions[i]]));
        end;
    end;

  DisposeObject([mask]);
  FTotal_Ms := total_sw.ElapsedMilliseconds;
  FWorker_Preview := overlay;
  Log(Format('简化阶梯结束: 四档耗时 %d ms（含推理 %d ms）', [FTotal_Ms,
    FInfer_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T_331_Sam3_Geometry_Simplify_Form.Draw_One(Box: TPaintBox;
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

procedure T_331_Sam3_Geometry_Simplify_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_331_Sam3_Geometry_Simplify_Form.Timer1Timer(Sender: TObject);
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
      Set_Status(Format('简化完成：%d 档，总耗时 %d ms', [Length(FRows),
        FTotal_Ms]));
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

procedure T_331_Sam3_Geometry_Simplify_Form.Save_Exit_Files;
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
        json.Add(Format('  "mask": [%d, %d, %d],', [FMask_W, FMask_H,
          FMask_Area]));
        json.Add(Format('  "noise_px": %d,', [C_Noise_Px]));
        json.Add(Format('  "infer_ms": %d,', [FInfer_Ms]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add('  "rows": [');
        comma := '';
        for i := 0 to High(FRows) do
          begin
            json.Add(comma + '    {');
            json.Add(Format('      "reduction": %.2f,', [FRows[i].Reduction]));
            json.Add(Format('      "ok": %s,', [Str_Bool(FRows[i].Ok)]));
            json.Add(Format('      "vertices": %d,', [FRows[i].Vertices]));
            json.Add(Format('      "holes": %d,', [FRows[i].Holes]));
            json.Add(Format('      "poly_area": %.1f,', [FRows[i].Poly_Area]));
            json.Add(Format('      "area_ratio": %.4f,', [FRows[i].Area_Ratio]));
            json.Add(Format('      "perimeter": %.1f,', [FRows[i].Perimeter]));
            json.Add(Format('      "ms": %d', [FRows[i].Ms]));
            json.Add('    }');
            comma := ',';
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
  Log('=== 演示 _331 结束 ===');
end;

end.
