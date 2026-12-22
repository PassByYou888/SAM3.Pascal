unit _312_Sam3_Prompt_Sweep_Frm;

{ ******************************************************************************
  Demo _312 - SAM3 prompt sweep.

  One photo, three prompts, three previews. The sweep runs sequentially on a
  Z.Core compute thread (the service handles one request at a time anyway) and
  every finished preview is handed to the UI through a lock protected queue, so
  the first result shows up while the second one is still running.

  This is the "compare prompt wording" demo: it makes it obvious that SAM3 is a
  concept segmenter - "person" returns a body mask while "shirt" returns just
  the garment, and a prompt the model does not know returns nothing.

  Command line:
    _312_Sam3_Prompt_Sweep.exe          interactive
    _312_Sam3_Prompt_Sweep.exe --auto   run the three prompts and exit
  ****************************************************************************** }

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.SyncObjs, System.IOUtils, System.Diagnostics, System.Generics.Collections,
  {$IFDEF MSWINDOWS}Windows,{$ENDIF}
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.StdCtrls,
  FMX.Edit, FMX.Memo, FMX.Memo.Types, FMX.Objects, FMX.Controls.Presentation,
  FMX.ScrollBox,

  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.DrawEngine, Z.MemoryRaster,
  Z.DrawEngine.SlowFMX,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Morph, Z.Sam3.MorphUI,
  Z.Sam3.FMX;

type
  { One finished prompt run, produced by the worker and consumed by the UI. }
  TSam3_Sweep_Item = class(TObject)
  public
    Prompt: string;
    Elapsed_Ms: Int64;
    Detections: Integer;
    Raster: TMRaster;
    constructor Create;
    destructor Destroy; override;
  end;

  T_312_Sam3_Prompt_Sweep_Form = class(TForm)
    PanelTop: TPanel;
    LblPrompt1: TLabel;
    EdPrompt1: TEdit;
    EdPrompt2: TEdit;
    EdPrompt3: TEdit;
    BtnRun: TButton;
    LblStatus: TLabel;
    LblMorph: TLabel;
    ChkMorphOpen: TCheckBox;
    ChkMorphClose: TCheckBox;
    ChkMorphErode: TCheckBox;
    ChkMorphDilate: TCheckBox;
    LblMorphInfo: TLabel;
    PanelLog: TPanel;
    MemoLog: TMemo;
    PanelSource: TPanel;
    BoxSource: TPaintBox;
    Panel1: TPanel;
    Box1: TPaintBox;
    Panel2: TPanel;
    Box2: TPaintBox;
    Panel3: TPanel;
    Box3: TPaintBox;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure BtnRunClick(Sender: TObject);
    procedure BoxSourcePaint(Sender: TObject);
    procedure Box1Paint(Sender: TObject);
    procedure Box2Paint(Sender: TObject);
    procedure Box3Paint(Sender: TObject);
    procedure ChkMorphChange(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAuto_Morph: string;
    FMorph_Switch: TSam3_Morph_Switch;
    FRequest_Morph: TSam3_Morph_Options;
    FDraw_Source: TDrawEngineInterface_FMX;
    FDraw_1: TDrawEngineInterface_FMX;
    FDraw_2: TDrawEngineInterface_FMX;
    FDraw_3: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FResults: array [0 .. 2] of TMRaster;
    FResult_Labels: array [0 .. 2] of string;
    FClient: TSam3_Client;
    FBoot_Started: Boolean;
    FBooted: Boolean;
    FBoot_Error: string;
    FBusy: Boolean;
    FAuto_Queued: Boolean;
    FDone_Count: Integer;
    FQueue: TObjectList<TSam3_Sweep_Item>;
    FQueue_Lock: TCriticalSection;
    FExit_At: UInt64;
    FFinished: Boolean;
    FLog_Lock: TCriticalSection;
    FLog_Buffer: TStringList;
    FLog_File: TStringList;
    FLog_Path: string;
    FShot_Path: string;
    FImage_Path: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Sweep;
    procedure Sweep_Worker;
    procedure Drain_Queue;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster; const Caption: string);
    procedure Save_Exit_Files;
  public
  end;

var
  _312_Sam3_Prompt_Sweep_Form: T_312_Sam3_Prompt_Sweep_Form;

implementation

{$R *.fmx}

const
  C_Data_File = '_312_Sam3_Prompt_Sweep_data.jpg';
  C_Log_File = '_312_Sam3_Prompt_Sweep_run.log';
  C_Shot_File = '_312_Sam3_Prompt_Sweep_screen.png';
  C_Infer_Timeout = 300000;

function Demo_Dir: string;
begin
  Result := IncludeTrailingPathDelimiter(Sam3_Exe_Dir);
end;

constructor TSam3_Sweep_Item.Create;
begin
  inherited Create;
  Raster := nil;
end;

destructor TSam3_Sweep_Item.Destroy;
begin
  if Raster <> nil then
    FreeAndNil(Raster);
  inherited Destroy;
end;

{ --------------------------------------------------------------------------
  logging
  -------------------------------------------------------------------------- }
procedure T_312_Sam3_Prompt_Sweep_Form.Log(const S: string);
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
      FLog_File.SaveToFile(FLog_Path);
    except
    end;
  finally
    FLog_Lock.Leave;
  end;
end;

procedure T_312_Sam3_Prompt_Sweep_Form.Flush_Log_To_Memo;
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

procedure T_312_Sam3_Prompt_Sweep_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T_312_Sam3_Prompt_Sweep_Form.FormCreate(Sender: TObject);
var
  i: Integer;
  arg: string;
begin
  FLog_Lock := TCriticalSection.Create;
  FLog_Buffer := TStringList.Create;
  FLog_File := TStringList.Create;
  FLog_File.LineBreak := #13#10;
  FQueue := TObjectList<TSam3_Sweep_Item>.Create(True);
  FQueue_Lock := TCriticalSection.Create;

  FLog_Path := Demo_Dir + C_Log_File;
  FShot_Path := Demo_Dir + C_Shot_File;
  FImage_Path := Demo_Dir + C_Data_File;

  FAuto := False;
  FAuto_Morph := '';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if (Length(arg) > 8) and SameText(Copy(arg, 1, 8), '--morph=') then
        FAuto_Morph := Copy(arg, 9, MaxInt);
    end;

  FDraw_Source := TDrawEngineInterface_FMX.Create;
  FDraw_1 := TDrawEngineInterface_FMX.Create;
  FDraw_2 := TDrawEngineInterface_FMX.Create;
  FDraw_3 := TDrawEngineInterface_FMX.Create;

  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_312_sweep_client');

  { One switch set for the whole sweep: all three previews are composed with the
    same options so the comparison between prompts stays fair. }
  FMorph_Switch := TSam3_Morph_Switch.Create(ChkMorphOpen, ChkMorphClose,
    ChkMorphErode, ChkMorphDilate, LblMorphInfo);
  FMorph_Switch.Reset(FAuto_Morph);
  FRequest_Morph := FMorph_Switch.Options;

  for i := 0 to 2 do
    begin
      FResults[i] := nil;
      FResult_Labels[i] := '';
    end;

  Log('=== 演示 _312  SAM3 提示词扫掠 ===');

  Log('演示作用：同一张图连跑三个词，比较不同名词的分数、掩膜面积与耗时，用来判断模型对哪个词理解得更稳。');

  Log('操作：三个词用英文逗号分隔 → 点「开始扫描」，逐张出图。');
  Log('程序目录   : ' + Sam3_Exe_Dir);
  Log('提示词     : ' + Trim(EdPrompt1.Text) + ' / ' + Trim(EdPrompt2.Text) +
    ' / ' + Trim(EdPrompt3.Text));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_312_Sam3_Prompt_Sweep_Form.FormClose(Sender: TObject;
  var Action: TCloseAction);
var
  guard: UInt64;
  i: Integer;
begin
  guard := GetTickCount64 + 5000;
  while FBusy and (GetTickCount64 < guard) do
    begin
      Application.ProcessMessages;
      Sleep(20);
    end;

  Log('关闭演示，忙=' + BoolToStr(FBusy, True));
  Save_Exit_Files;

  if FMorph_Switch <> nil then
    FreeAndNil(FMorph_Switch);

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  { Sweep demo: several prompts share the same tunnel, so tear LingoFuse down
    once here instead of per job. }
  Sam3_Shutdown;

  EnginePool.Clear;
  for i := 0 to 2 do
    if FResults[i] <> nil then
      FreeAndNil(FResults[i]);
  FQueue_Lock.Enter;
  try
    FQueue.Clear;
  finally
    FQueue_Lock.Leave;
  end;
  DisposeObject([FDraw_Source, FDraw_1, FDraw_2, FDraw_3, FBackdrop, FSource]);

  FLog_Lock.Enter;
  try
    try
      FLog_File.SaveToFile(FLog_Path);
    except
    end;
  finally
    FLog_Lock.Leave;
  end;
  FreeAndNil(FLog_File);
  FreeAndNil(FLog_Buffer);
  FreeAndNil(FLog_Lock);
  FreeAndNil(FQueue);
  FreeAndNil(FQueue_Lock);
end;

procedure T_312_Sam3_Prompt_Sweep_Form.Load_Source_Image;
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
      Exit;
    end;
  Log(Format('素材图: %s (%dx%d)', [ExtractFileName(FImage_Path),
    FSource.Width, FSource.Height]));
  Set_Status('图片已载入 - 点“开始扫掠”');
end;

{ --------------------------------------------------------------------------
  boot
  -------------------------------------------------------------------------- }
procedure T_312_Sam3_Prompt_Sweep_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_312_Sam3_Prompt_Sweep_Form.Boot_Worker;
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

{ --------------------------------------------------------------------------
  sweep
  -------------------------------------------------------------------------- }
procedure T_312_Sam3_Prompt_Sweep_Form.BtnRunClick(Sender: TObject);
begin
  Start_Sweep;
end;

procedure T_312_Sam3_Prompt_Sweep_Form.Start_Sweep;
var
  i: Integer;
begin
  if FBusy then
    Exit;
  if not FBooted then
    begin
      if FBoot_Error <> '' then
        Set_Status('服务未就绪: ' + FBoot_Error)
      else
        Set_Status('服务还在启动，请稍候...');
      Exit;
    end;
  if FSource = nil then
    Exit;

  for i := 0 to 2 do
    begin
      if FResults[i] <> nil then
        FreeAndNil(FResults[i]);
      FResult_Labels[i] := '';
    end;
  FQueue_Lock.Enter;
  try
    FQueue.Clear;
  finally
    FQueue_Lock.Leave;
  end;

  FDone_Count := 0;
  FBusy := True;
  FRequest_Morph := FMorph_Switch.Options;
  Set_Status('扫掠进行中...');
  Log('扫掠: 开始');
  TCompute.RunM_NP(Sweep_Worker);
end;

procedure T_312_Sam3_Prompt_Sweep_Form.Sweep_Worker;
var
  prompts: array [0 .. 2] of string;
  i: Integer;
  job: TSam3_Job;
  bytes: TBytes;
  sw: TStopwatch;
  item: TSam3_Sweep_Item;
  ok: Boolean;
  morph_opt: TSam3_Compose_Options;
begin
  prompts[0] := Trim(EdPrompt1.Text);
  prompts[1] := Trim(EdPrompt2.Text);
  prompts[2] := Trim(EdPrompt3.Text);
  morph_opt := C_Sam3_Default_Compose;
  morph_opt.Morph := FRequest_Morph;
  try
    bytes := TFile.ReadAllBytes(FImage_Path);
  except
    on e: Exception do
      begin
        Log('读取素材图失败: ' + e.Message);
        FBusy := False;
        Exit;
      end;
  end;

  for i := 0 to 2 do
    begin
      if prompts[i] = '' then
        Continue;
      sw := TStopwatch.StartNew;
      ok := FClient.Segment_Text(prompts[i], bytes, C_Infer_Timeout, 3000, job);
      sw.Stop;
      if not ok then
        Log(Format('扫掠[%d] "%s" 传输错误: %s', [i, prompts[i],
          FClient.Last_Error]))
      else if not job.Ok then
        Log(Format('扫掠[%d] "%s" 服务错误: %s', [i, prompts[i], job.Error_]))
      else
        Log(Format('扫掠[%d] "%s" -> %d 个实例，%d ms',
          [i, prompts[i], Length(job.Detections), sw.ElapsedMilliseconds]));

      item := TSam3_Sweep_Item.Create;
      item.Prompt := prompts[i];
      item.Elapsed_Ms := sw.ElapsedMilliseconds;
      item.Detections := Length(job.Detections);
      if ok and job.Ok and (FSource <> nil) then
        item.Raster := Sam3_Compose_Preview(FSource, job, morph_opt);

      FQueue_Lock.Enter;
      try
        FQueue.Add(item);
      finally
        FQueue_Lock.Leave;
      end;
    end;
end;

procedure T_312_Sam3_Prompt_Sweep_Form.Drain_Queue;
var
  item: TSam3_Sweep_Item;
  idx: Integer;
  done: Boolean;
begin
  done := False;
  repeat
    item := nil;
    FQueue_Lock.Enter;
    try
      if FQueue.Count > 0 then
        begin
          item := FQueue[0];
          FQueue.Extract(item);
        end;
    finally
      FQueue_Lock.Leave;
    end;
    if item = nil then
      Break;

    idx := FDone_Count;
    if idx <= 2 then
      begin
        if FResults[idx] <> nil then
          FreeAndNil(FResults[idx]);
        FResults[idx] := item.Raster;
        item.Raster := nil; { ownership moved to the form }
        FResult_Labels[idx] := Format('%s (%d det, %d ms)',
          [item.Prompt, item.Detections, item.Elapsed_Ms]);
        Log(Format('界面: 第 %d 栏显示 "%s"', [idx + 1, item.Prompt]));
        case idx of
          0: Box1.Repaint;
          1: Box2.Repaint;
          2: Box3.Repaint;
        end;
      end;
    Inc(FDone_Count);
    item.Free;
    if FDone_Count >= 3 then
      done := True;
  until done;

  { Completion must be latched exactly once: Drain_Queue runs on every timer
    tick, so an unguarded check would keep re-logging "finished" forever. }
  if (FDone_Count >= 3) and (not FFinished) then
    begin
      FFinished := True;
      FBusy := False;
      Set_Status('扫掠完成');
      Log('扫掠: 完成');
      if FAuto then
        begin
          FExit_At := GetTickCount64 + 1200;
          Log('自动: 即将关闭');
        end;
    end;
end;

{ --------------------------------------------------------------------------
  painting
  -------------------------------------------------------------------------- }
procedure T_312_Sam3_Prompt_Sweep_Form.Draw_One(Box: TPaintBox;
  Intf: TDrawEngineInterface_FMX; Raster: TMRaster; const Caption: string);
var
  d: TDrawEngine;
  capRect: TDERect;
  sr: TDERect;
begin
  Intf.SetSurface(Box.Canvas, Box);
  d := DrawPool(Box, Intf);
  d.ViewOptions := [];
  d.DrawTile(FBackdrop, FBackdrop.BoundsRectV2, 1.0);
  if (Raster <> nil) and (Raster.Width > 0) and (Raster.Height > 0) then
    d.FitDrawPicture(Raster, Raster.BoundsRectV2, d.ScreenRect, 0, 1.0);
  if Caption <> '' then
    begin
      { A caption strip at the bottom of the pane, so each preview is labelled
        even in a screenshot with no tooltip. }
      sr := d.ScreenRect;
      { TRectV2 is array[0..1] of TVec2, and TVec2 itself is array[0..1] of
        float, so the bottom-right corner is sr[1][0] = right, sr[1][1] = bottom. }
      capRect := DERect(TDEFloat(0), sr[1][1] - 26, sr[1][0], sr[1][1]);
      { The engine pool has no FillRect: the batched fill call is FillBox. }
      d.FillBox(capRect, TDEFloat(0), DEColor(0, 0, 0, 0.7));
      d.DrawText(Caption, TDEFloat(12), capRect, DEColor(1, 1, 1, 1), True);
    end;
  d.Flush;
end;

procedure T_312_Sam3_Prompt_Sweep_Form.BoxSourcePaint(Sender: TObject);
begin
  Draw_One(BoxSource, FDraw_Source, FSource, 'source photo');
end;

procedure T_312_Sam3_Prompt_Sweep_Form.Box1Paint(Sender: TObject);
begin
  Draw_One(Box1, FDraw_1, FResults[0], FResult_Labels[0]);
end;

procedure T_312_Sam3_Prompt_Sweep_Form.Box2Paint(Sender: TObject);
begin
  Draw_One(Box2, FDraw_2, FResults[1], FResult_Labels[1]);
end;

procedure T_312_Sam3_Prompt_Sweep_Form.Box3Paint(Sender: TObject);
begin
  Draw_One(Box3, FDraw_3, FResults[2], FResult_Labels[2]);
end;

{ --------------------------------------------------------------------------
  timer + auto driver
  -------------------------------------------------------------------------- }
procedure T_312_Sam3_Prompt_Sweep_Form.ChkMorphChange(Sender: TObject);
begin
  if (FMorph_Switch = nil) or (not FMorph_Switch.Sync) then
    Exit;
  Log('掩膜开关: ' + Sam3_Morph_Summary(FMorph_Switch.Options) +
    ' (applies to the next sweep)');
end;

procedure T_312_Sam3_Prompt_Sweep_Form.Timer1Timer(Sender: TObject);
begin
  CheckThread;
  EnginePool.Progress();
  Flush_Log_To_Memo;
  Drain_Queue;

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
  else if FBooted and (not FBusy) and (FDone_Count = 0) and (not FAuto_Queued) then
    begin
      Set_Status('服务就绪 - 点“开始扫掠”');
      if FAuto then
        begin
          FAuto_Queued := True;
          Start_Sweep;
        end;
    end;

  { The sweep-complete latch and the auto-exit deadline are both handled in
    Drain_Queue, so the timer only has to honour FExit_At. }
  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T_312_Sam3_Prompt_Sweep_Form.Save_Exit_Files;
begin
  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _312 结束 ===');
end;

end.
