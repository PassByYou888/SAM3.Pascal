unit _332_Sam3_Mask_Union_Frm;

{ ******************************************************************************
  Demo _332 - merge every instance of one prompt into a single union mask.

  What it shows
    One text prompt at a lower threshold returns several instances. The demo
    decodes each det_<i>.mask.png, merges them into one union raster, and
    reports instance count, per instance area, union area, the largest single
    instance, how much of the union that one instance covers, and the union
    bounding box.

  Why it matters
    Downstream code rarely wants "the best instance". Dataset export, foreground
    matting and region-of-interest maths all want "everything this word means in
    this frame". The union is one image, but which instance dominates decides
    whether you can drop the rest. This page prints both numbers instead of
    letting the caller guess.

  Command line
    _332_Sam3_Mask_Union.exe          interactive
    _332_Sam3_Mask_Union.exe --auto   prompt "person", merge, screenshot, exit
    _332_Sam3_Mask_Union.exe --auto --prompt=hair --thr=0.2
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
    BBox: string;
    Got_Mask: Boolean;
  end;

  T_332_Sam3_Mask_Union_Form = class(TForm)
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
    FPoint_X: Single;
    FPoint_Y: Single;
    FThreshold: Single;
    FDraw: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FUnion: TMRaster;
    FRows: array of TInst_Row;
    FUnion_Area: Integer;
    FUnion_BBox: string;
    FInstances: Integer;
    FBest_Index: Integer;
    FBest_Area: Integer;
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
    FWorker_Union: TMRaster;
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
    FUnion_Path: string;
    FCsv_Path: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Union_Worker;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _332_Sam3_Mask_Union_Form: T_332_Sam3_Mask_Union_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_332_Sam3_Mask_Union';
  C_Data_File     = '_332_Sam3_Mask_Union_data.jpg';
  C_Log_File      = '_332_Sam3_Mask_Union_run.log';
  C_Shot_File     = '_332_Sam3_Mask_Union_screen.png';
  C_Json_File     = '_332_Sam3_Mask_Union_result.json';
  C_Union_File    = '_332_Sam3_Mask_Union_union.png';
  C_Csv_File      = '_332_Sam3_Mask_Union_instances.csv';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 8000;
  C_Mask_Gray     = 128;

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

procedure T_332_Sam3_Mask_Union_Form.Log(const S: string);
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

procedure T_332_Sam3_Mask_Union_Form.Flush_Log_To_Memo;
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

procedure T_332_Sam3_Mask_Union_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_332_Sam3_Mask_Union_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：点 (0.62,0.42)、阈值 0.25，把回来的每个候选掩膜逐张解码，合并成一张 union 掩膜并落盘。');
    MemoIntro.Lines.Add('为什么要看：数据集导出、抠图、ROI 统计要的是「这块前景的全部」，而不是最高分那一个候选。');
    MemoIntro.Lines.Add('怎么看：先看「最大实例占并集」的百分比。接近 100% 说明合并没用（一个候选已经盖住全部），必须先调阈值；明显偏低才说明合并有收益。');
    MemoIntro.Lines.Add('预期：本图点提示在 0.25 下只回来 2 个候选，最大那个已包住整幅（约 22.5 万 px），并集几乎等于它——这正是「别急着合并，先看占比」的例子。');
    MemoIntro.Lines.Add('产物：union.png（白=前景，可直接喂下游）+ instances.csv + result.json + 截图 + 日志；下方显示服务端叠加图。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_332_Sam3_Mask_Union_Form.Show_Table;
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
    MemoIntro.Lines.Add(Format('点 (%.2f,%.2f)，阈值 %.2f：%d 个实例，推理 %d ms，端到端 %d ms',
      [FPoint_X, FPoint_Y, FThreshold, FInstances, FInfer_Ms, FTotal_Ms]));
    MemoIntro.Lines.Add(Format('并集 %d px（%s），最大实例 #%d 为 %d px，占并集 %.2f%%',
      [FUnion_Area, FUnion_BBox, FBest_Index, FBest_Area,
       (FBest_Area * 100.0) / Max(1, FUnion_Area)]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('实例   分数    掩膜px    包围盒');
    for i := 0 to High(FRows) do
      MemoIntro.Lines.Add(Format('#%-4d  %.4f  %8d  %s',
        [FRows[i].Index, FRows[i].Score, FRows[i].Area,
         IfThen(FRows[i].Got_Mask, FRows[i].BBox, '掩膜未解出')]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('读法：占比接近 100% 说明这一档合并等于白做（一个候选已盖住全部），要调阈值或换提示方式；');
    MemoIntro.Lines.Add('占比明显低于 100% 才说明合并有收益。union.png 是白前景黑背景，可直接当下游 alpha 用。');
    MemoIntro.Lines.Add('union.png 是可以直接喂给下游的白前景黑背景图，尺寸与原图一致。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_332_Sam3_Mask_Union_Form.FormCreate(Sender: TObject);
var
  arg, FPoint_Txt: string;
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
  FUnion_Path := Demo_Dir + C_Union_File;
  FCsv_Path := Demo_Dir + C_Csv_File;

  FAuto := False;
  FPrompt := 'person';
  FPoint_X := 0.62;
  FPoint_Y := 0.42;
  FThreshold := 0.25;
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if Copy(arg, 1, 9) = '--prompt=' then
        FPrompt := Copy(arg, 10, Length(arg))
      else if Copy(arg, 1, 5) = '--pt=' then
        begin
          FPoint_Txt := Copy(arg, 6, Length(arg));
          if Pos(',', FPoint_Txt) > 1 then
            begin
              FPoint_X := StrToFloatDef(Copy(FPoint_Txt, 1, Pos(',', FPoint_Txt) - 1), 0.50);
              FPoint_Y := StrToFloatDef(Copy(FPoint_Txt, Pos(',', FPoint_Txt) + 1, Length(FPoint_Txt)), 0.50);
            end;
        end
      else if Copy(arg, 1, 6) = '--thr=' then
        begin
          try
            FThreshold := StrToFloat(Copy(arg, 7, Length(arg)));
          except
            FThreshold := 0.30;
          end;
        end;
    end;

  FRan := False;
  FTotal_Ms := 0;
  FInfer_Ms := 0;
  FInstances := 0;
  FUnion_Area := 0;
  FBest_Index := -1;
  FBest_Area := 0;
  FUnion_BBox := '';
  SetLength(FRows, 0);

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_332_union_client');

  Show_Intro;
  Log('=== 演示 _332  多实例掩膜并集 ===');
  Log('演示作用    : 点提示低阈值多实例逐张解码合并成 union 掩膜，量出最大实例占并集的比重');
  Log('操作        : 点「开始合并」；--auto 无人值守；--pt=0.45,0.55 换点；--thr=0.2 换阈值');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log(Format('点/阈值     : (%.2f,%.2f) / %.2f', [FPoint_X, FPoint_Y, FThreshold]));
  Log('自动模式    : ' + Str_Bool(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_332_Sam3_Mask_Union_Form.FormClose(Sender: TObject;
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
  DisposeObject([FDraw, FBackdrop, FSource, FUnion]);
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  if FWorker_Union <> nil then
    FreeAndNil(FWorker_Union);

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

procedure T_332_Sam3_Mask_Union_Form.Load_Source_Image;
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

procedure T_332_Sam3_Mask_Union_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_332_Sam3_Mask_Union_Form.Boot_Worker;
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

procedure T_332_Sam3_Mask_Union_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_332_Sam3_Mask_Union_Form.Start_Run;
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
  Set_Status('正在取多实例并合并...');
  Log(Format('请求: 点 (%.2f,%.2f) 阈值 %.2f（多实例 + 并集）', [FPoint_X, FPoint_Y, FThreshold]));
  TCompute.RunM_NP(Union_Worker);
end;

procedure T_332_Sam3_Mask_Union_Form.Union_Worker;
var
  sw, total_sw: TStopwatch;
  ok: Boolean;
  err: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  overlay, mask: TMRaster;
  mi, i, x, y, n, area, w, h: Integer;
  c: TRColor;
  minx, miny, maxx, maxy: Integer;
  r, g, b: Byte;
begin
  err := '';
  total_sw := TStopwatch.StartNew;
  overlay := nil;
  FUnion_Area := 0;
  FBest_Index := -1;
  FBest_Area := 0;
  FUnion_BBox := '';

  sw := TStopwatch.StartNew;
  p := Sam3_Default_Rich_Prompt;
  { point prompt at a low threshold: the same subject comes back as several
    overlapping candidates, which is exactly the case the union is for }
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
  p.Want_Overlay := True;
  p.Session_Mode := C_Sam3_Session_None;
  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  sw.Stop;
  FInfer_Ms := sw.ElapsedMilliseconds;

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
  FInstances := n;
  Log(Format('推理: presence %.4f，实例 %d，artifact %d 个，%d ms',
    [job.Presence, n, Length(job.Artifacts), FInfer_Ms]));

  mi := job.Find_Artifact('overlay.png');
  if mi >= 0 then
    overlay := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);

  SetLength(FRows, n);
  FWorker_Union := NewRaster;
  w := job.Width;
  h := job.Height;
  if (w <= 0) or (h <= 0) then
    begin
      w := FSource.Width;
      h := FSource.Height;
    end;
  FWorker_Union.SetSize(w, h, $FF000000);
  minx := w;
  miny := h;
  maxx := -1;
  maxy := -1;

  for i := 0 to n - 1 do
    begin
      FRows[i].Index := i;
      FRows[i].Score := job.Detections[i].Score;
      FRows[i].Area := job.Detections[i].Mask_Area;
      FRows[i].BBox := Format('[%d,%d,%d,%d]', [job.Detections[i].Mask_BBox[0],
        job.Detections[i].Mask_BBox[1], job.Detections[i].Mask_BBox[2],
        job.Detections[i].Mask_BBox[3]]);
      FRows[i].Got_Mask := False;

      mi := job.Find_Detection_Mask(i);
      mask := nil;
      if mi >= 0 then
        mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
      if mask <> nil then
        begin
          FRows[i].Got_Mask := True;
          area := 0;
          for y := 0 to Min(h, mask.Height) - 1 do
            for x := 0 to Min(w, mask.Width) - 1 do
              begin
                c := mask.PixelDirect[x, y];
                r := Byte((c shr 16) and $FF);
                if r >= C_Mask_Gray then
                  begin
                    Inc(area);
                    if r >= C_Mask_Gray then
                      FWorker_Union.PixelDirect[x, y] := $FFFFFFFF;
                    if x < minx then
                      minx := x;
                    if y < miny then
                      miny := y;
                    if x > maxx then
                      maxx := x;
                    if y > maxy then
                      maxy := y;
                  end;
              end;
          if area > FBest_Area then
            begin
              FBest_Area := area;
              FBest_Index := i;
            end;
          Log(Format('实例 #%d: 分数 %.4f，掩膜 %d px，包围盒 %s',
            [i, FRows[i].Score, area, FRows[i].BBox]));
          DisposeObject([mask]);
        end
      else
        Log(Format('实例 #%d: det_%d.mask.png 没取到', [i, i]));
    end;

  { union area by counting white pixels (cheap second pass) }
  area := 0;
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      begin
        c := FWorker_Union.PixelDirect[x, y];
        g := Byte((c shr 8) and $FF);
        if g >= C_Mask_Gray then
          Inc(area);
      end;
  FUnion_Area := area;
  if maxx >= minx then
    FUnion_BBox := Format('[%d,%d,%d,%d]  %dx%d', [minx, miny, maxx, maxy,
      maxx - minx + 1, maxy - miny + 1])
  else
    FUnion_BBox := '空';

  try
    FWorker_Union.SaveToFile(FUnion_Path);
    Log('并集掩膜已保存: ' + ExtractFileName(FUnion_Path));
  except
    on e: Exception do
      Log('并集掩膜保存失败: ' + e.Message);
  end;

  { csv: instance, score, area, bbox }
  with TStringList.Create do
    try
      LineBreak := #13#10;
      Add('instance,score,mask_area_px,bbox,got_mask');
      for i := 0 to High(FRows) do
        Add(Format('%d,%.4f,%d,"%s",%s', [FRows[i].Index, FRows[i].Score,
          FRows[i].Area, FRows[i].BBox, Str_Bool(FRows[i].Got_Mask)]));
      SaveToFile(FCsv_Path, TEncoding.UTF8);
      Log('实例表已保存: ' + ExtractFileName(FCsv_Path));
    finally
      Free;
    end;

  FWorker_Preview := overlay;
  FTotal_Ms := total_sw.ElapsedMilliseconds;
  Log(Format('并集: %d px，%s；最大实例 #%d 占 %.2f%%', [FUnion_Area, FUnion_BBox,
    FBest_Index, (FBest_Area * 100.0) / Max(1, FUnion_Area)]));
  Log(Format('合并结束，总耗时 %d ms（含推理 %d ms）', [FTotal_Ms, FInfer_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T_332_Sam3_Mask_Union_Form.Draw_One(Box: TPaintBox;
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

procedure T_332_Sam3_Mask_Union_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_332_Sam3_Mask_Union_Form.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 可开始合并');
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
      if FUnion <> nil then
        FreeAndNil(FUnion);
      if FWorker_Union <> nil then
        begin
          FUnion := FWorker_Union;
          FWorker_Union := nil;
        end;
      Show_Table;
      Set_Status(Format('合并完成：%d 实例，并集 %d px', [FInstances, FUnion_Area]));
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

procedure T_332_Sam3_Mask_Union_Form.Save_Exit_Files;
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
        json.Add(Format('  "threshold": %.2f,', [FThreshold]));
        json.Add(Format('  "instances": %d,', [FInstances]));
        json.Add(Format('  "union_area": %d,', [FUnion_Area]));
        json.Add(Format('  "union_bbox": "%s",', [FUnion_BBox]));
        json.Add(Format('  "best_index": %d,', [FBest_Index]));
        json.Add(Format('  "best_area": %d,', [FBest_Area]));
        json.Add(Format('  "infer_ms": %d,', [FInfer_Ms]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add('  "rows": [');
        comma := '';
        for i := 0 to High(FRows) do
          begin
            json.Add(comma + '    {');
            json.Add(Format('      "index": %d,', [FRows[i].Index]));
            json.Add(Format('      "score": %.4f,', [FRows[i].Score]));
            json.Add(Format('      "mask_area": %d,', [FRows[i].Area]));
            json.Add(Format('      "bbox": "%s",', [FRows[i].BBox]));
            json.Add(Format('      "got_mask": %s', [Str_Bool(FRows[i].Got_Mask)]));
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
  Log('=== 演示 _332 结束 ===');
end;

end.
