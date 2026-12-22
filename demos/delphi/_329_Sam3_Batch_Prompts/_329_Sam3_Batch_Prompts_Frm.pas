unit _329_Sam3_Batch_Prompts_Frm;

{ ******************************************************************************
  Demo _329 - a prompt list in, a labelled batch out.

  What it shows
    1. One session, four prompts (person / hair / water / lamp). Only the first
       call pays for the visual encoding; the rest reuse it.
    2. Every prompt writes its own overlay and mask file, plus one summary CSV,
       which is the shape a batch labelling job actually needs.
    3. The screen shows a 2x2 contact sheet built from the returned overlays, so
       the whole batch can be judged in one glance.

  Why it matters
    Single prompt demos prove the API works; a batch proves the service can stay
    alive across a list and that failures are per item, not per run. One prompt
    that finds nothing must not take the others down.

  Command line
    _329_Sam3_Batch_Prompts.exe                          interactive
    _329_Sam3_Batch_Prompts.exe --auto                   the built in 4 prompts
    _329_Sam3_Batch_Prompts.exe --auto=person|hair|water  any list, | or , split
  ****************************************************************************** }

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.SyncObjs, System.IOUtils, System.Diagnostics, System.Math,
  System.Generics.Collections,
  {$IFDEF MSWINDOWS}Windows,{$ENDIF}
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.StdCtrls,
  FMX.Edit, FMX.Memo, FMX.Memo.Types, FMX.Objects, FMX.Controls.Presentation,
  FMX.ScrollBox, FMX.Platform, FMX.Platform.Win,

  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.DrawEngine, Z.MemoryRaster,
  Z.DrawEngine.SlowFMX,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.FMX;

type
  TBatch_Item = record
    Text: string;
    Presence: Single;
    Count: Integer;
    Best: Single;
    Mask_Px: Int64;
    Ms: Int64;
    Cached: Boolean;
    Ok: Boolean;
    Note_: string;
  end;

  T_329_Sam3_Batch_Prompts_Form = class(TForm)
    PanelTop: TPanel;
    LblWords: TLabel;
    EdWords: TEdit;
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
    FAuto_List: string;
    FDraw: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FPrompts: TStringList;
    FItems: array of TBatch_Item;
    FTotal_Ms: Int64;
    FSid: Integer;
    FSem_W: Integer;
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
    FCsv_Path: string;
    FJson_Path: string;
    FSheet_Path: string;
    FOut_Dir: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Parse_Prompts;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Batch_Worker;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _329_Sam3_Batch_Prompts_Form: T_329_Sam3_Batch_Prompts_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_329_Sam3_Batch_Prompts';
  C_Data_File     = '_329_Sam3_Batch_Prompts_data.jpg';
  C_Log_File      = '_329_Sam3_Batch_Prompts_run.log';
  C_Shot_File     = '_329_Sam3_Batch_Prompts_screen.png';
  C_Json_File     = '_329_Sam3_Batch_Prompts_result.json';
  C_Csv_File      = '_329_Sam3_Batch_Prompts_summary.csv';
  C_Sheet_File    = '_329_Sam3_Batch_Prompts_contact_sheet.png';
  C_Out_Subdir    = '_329_batch';
  C_Max_Prompts   = 8;
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;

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

function Safe_Name(const S: string): string;
var
  i: Integer;
  c: Char;
begin
  Result := '';
  for i := 1 to Length(S) do
    begin
      c := S[i];
      if CharInSet(c, ['a'..'z', 'A'..'Z', '0'..'9', '-', '_']) then
        Result := Result + c
      else if c = ' ' then
        Result := Result + '_';
    end;
  if Result = '' then
    Result := 'prompt';
end;

procedure T_329_Sam3_Batch_Prompts_Form.Log(const S: string);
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

procedure T_329_Sam3_Batch_Prompts_Form.Flush_Log_To_Memo;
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

procedure T_329_Sam3_Batch_Prompts_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_329_Sam3_Batch_Prompts_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：一次跑一批提示词（默认 person|hair|water|lamp），每个词各自出叠加图、掩膜、汇总行。');
    MemoIntro.Lines.Add('为什么要看：单条 demo 只证明接口通；批处理才证明服务能长时间活着、单个词失败不影响其他词。');
    MemoIntro.Lines.Add('会话复用：只有第一个词付视觉编码的钱，后面的词命中缓存，耗时掉到 1/3 左右。');
    MemoIntro.Lines.Add('怎么看：四宫格拼图是每张叠加图缩到 1/4 拼起来的；表格给 presence / 实例 / 最高分 / 掩膜像素 / 耗时。');
    MemoIntro.Lines.Add('产物：contact_sheet.png 四宫格 + _329_batch\<词>_overlay.png 与 _mask.png + summary.csv + 结果 JSON。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_329_Sam3_Batch_Prompts_Form.Show_Table;
var
  total_px: Int64;
  i, done: Integer;
begin
  if FSource = nil then
    Exit;
  total_px := Int64(FSource.Width) * Int64(FSource.Height);
  if total_px <= 0 then
    total_px := 1;

  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    if not FRan then
      begin
        MemoIntro.Lines.Add('本次没有跑出结果（服务未就绪或出错），详见下方日志。');
        Exit;
      end;
    done := 0;
    for i := 0 to High(FItems) do
      if FItems[i].Ok then
        Inc(done);
    MemoIntro.Lines.Add(Format('批处理 %d 个提示词，成功 %d 个，总耗时 %d ms（会话号 %d）',
      [Length(FItems), done, FTotal_Ms, FSid]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('提示词         presence  实例  最高分   掩膜 px   占画面    缓存     耗时');
    for i := 0 to High(FItems) do
      if FItems[i].Ok then
        MemoIntro.Lines.Add(Format('%-12s  %8.4f  %4d  %6.4f  %8d  %6.2f%%  %5s  %6d ms',
          [FItems[i].Text, FItems[i].Presence, FItems[i].Count, FItems[i].Best,
           FItems[i].Mask_Px, FItems[i].Mask_Px * 100.0 / total_px,
           Str_Bool(FItems[i].Cached), FItems[i].Ms]))
      else
        MemoIntro.Lines.Add(Format('%-12s  ---- 未出结果: %s',
          [FItems[i].Text, FItems[i].Note_]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('读法：presence 低的词（比如画面里没有 lamp）会给出 0 实例，这不是失败，是模型在说「没有」；');
    MemoIntro.Lines.Add('同一张图换个词不用重新编码，所以后几个词的耗时只有第一个词的 1/3 左右。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_329_Sam3_Batch_Prompts_Form.Parse_Prompts;
var
  raw: string;
  i: Integer;
  c: Char;
  cur: string;

  procedure Flush;
  begin
    cur := Trim(cur);
    if (cur <> '') and (FPrompts.Count < C_Max_Prompts) then
      FPrompts.Add(cur);
    cur := '';
  end;

begin
  FPrompts.Clear;
  raw := EdWords.Text;
  cur := '';
  for i := 1 to Length(raw) do
    begin
      c := raw[i];
      if CharInSet(c, ['|', ',', ';', #13, #10]) then
        Flush
      else
        cur := cur + c;
    end;
  Flush;
  if FPrompts.Count = 0 then
    FPrompts.Add('person');
end;

procedure T_329_Sam3_Batch_Prompts_Form.FormCreate(Sender: TObject);
var
  arg: string;
  i: Integer;
begin
  FLog_Lock := TCriticalSection.Create;
  FLog_Buffer := TStringList.Create;
  FLog_File := TStringList.Create;
  FLog_File.LineBreak := #13#10;
  FPrompts := TStringList.Create;

  FLog_Path := Demo_Dir + C_Log_File;
  FShot_Path := Demo_Dir + C_Shot_File;
  FImage_Path := Demo_Dir + C_Data_File;
  FJson_Path := Demo_Dir + C_Json_File;
  FCsv_Path := Demo_Dir + C_Csv_File;
  FSheet_Path := Demo_Dir + C_Sheet_File;
  FOut_Dir := Demo_Dir + C_Out_Subdir;

  FAuto := False;
  FAuto_List := 'person|hair|water|lamp';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if (Length(arg) > 7) and SameText(Copy(arg, 1, 7), '--auto=') then
        begin
          FAuto := True;
          FAuto_List := Trim(Copy(arg, Length('--auto=') + 1, MaxInt));
        end;
    end;
  EdWords.Text := FAuto_List;

  FRan := False;
  FTotal_Ms := 0;
  FSid := 0;
  FSem_W := 0;
  SetLength(FItems, 0);

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_329_batch_client');

  Show_Intro;
  Log('=== 演示 _329  SAM3 多提示词批处理 ===');
  Log('演示作用    : 一批提示词串行跑，逐条落盘并汇总 CSV，量化会话复用的批处理收益');
  Log('操作        : 填提示词列表（| 或 , 分隔）→ 点「开始批处理」；--auto[=列表] 无人值守');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log('提示词列表  : ' + EdWords.Text);
  Log('自动模式    : ' + Str_Bool(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_329_Sam3_Batch_Prompts_Form.FormClose(Sender: TObject;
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
  FreeAndNil(FPrompts);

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

procedure T_329_Sam3_Batch_Prompts_Form.Load_Source_Image;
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

procedure T_329_Sam3_Batch_Prompts_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_329_Sam3_Batch_Prompts_Form.Boot_Worker;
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

procedure T_329_Sam3_Batch_Prompts_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_329_Sam3_Batch_Prompts_Form.Start_Run;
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

  Parse_Prompts;
  if FPrompts.Count = 0 then
    begin
      Set_Status('至少填一个提示词');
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

  if not DirectoryExists(FOut_Dir) then
    ForceDirectories(FOut_Dir);

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FRan := False;
  FSid := 0;
  Set_Status(Format('正在批处理 %d 个提示词...', [FPrompts.Count]));
  Log(Format('请求: %d 个提示词 → %s', [FPrompts.Count, FPrompts.DelimitedText]));
  TCompute.RunM_NP(Batch_Worker);
end;

procedure T_329_Sam3_Batch_Prompts_Form.Batch_Worker;
var
  i, mi, x, y, cx, cy, sx, sy: Integer;
  p: TSam3_Rich_Prompt;
  job: TSam3_Job;
  sw, total_sw: TStopwatch;
  ok: Boolean;
  err: string;
  mask, overlay, sheet: TMRaster;
  cell_w, cell_h: Integer;
  c: TRColor;
  r, g, b: Byte;
begin
  err := '';
  sw := TStopwatch.StartNew;
  total_sw := TStopwatch.StartNew;

  SetLength(FItems, FPrompts.Count);
  for i := 0 to FPrompts.Count - 1 do
    begin
      FItems[i].Text := FPrompts[i];
      FItems[i].Presence := 0;
      FItems[i].Count := 0;
      FItems[i].Best := 0;
      FItems[i].Mask_Px := 0;
      FItems[i].Ms := 0;
      FItems[i].Cached := False;
      FItems[i].Ok := False;
      FItems[i].Note_ := '';
    end;

  sheet := NewRaster;
  sheet.SetSize(FSource.Width, FSource.Height, RColor(16, 16, 20));
  cell_w := FSource.Width div 2;
  cell_h := FSource.Height div 2;

  for i := 0 to FPrompts.Count - 1 do
    begin
      p := Sam3_Default_Rich_Prompt;
      p.Text := FItems[i].Text;
      p.Threshold := -1;
      p.Max_Keep := 1;
      p.Want_Semantic := False;
      p.Want_Detection_Masks := True;
      p.Want_Det_Png := True;
      p.Want_Overlay := True;
      p.Session_Mode := C_Sam3_Session_Open;
      p.Session_ID := FSid;

      sw := TStopwatch.StartNew;
      ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
        C_Artifact_Wait, job);
      sw.Stop;

      if (not ok) or (not job.Ok) then
        begin
          if ok then
            FItems[i].Note_ := job.Error_
          else
            FItems[i].Note_ := FClient.Last_Error;
          FItems[i].Ms := sw.ElapsedMilliseconds;
          Log(Format('[%d/%d] %s 失败: %s', [i + 1, FPrompts.Count,
            FItems[i].Text, FItems[i].Note_]));
          Continue;
        end;

      if job.Session_ID <> 0 then
        FSid := job.Session_ID;
      FItems[i].Ok := True;
      FItems[i].Presence := job.Presence;
      FItems[i].Count := Length(job.Detections);
      FItems[i].Cached := job.Cached;
      FItems[i].Ms := sw.ElapsedMilliseconds;
      if FItems[i].Count > 0 then
        begin
          FItems[i].Best := job.Detections[0].Score;
          FItems[i].Mask_Px := job.Detections[0].Mask_Area;
        end;

      { mask file }
      mi := job.Find_Detection_Mask(0);
      if mi >= 0 then
        mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err)
      else
        mask := nil;
      if mask <> nil then
        begin
          try
            mask.SaveToPNGFile(FOut_Dir + PathDelim + Safe_Name(FItems[i].Text) +
              '_mask.png');
          except
            on e: Exception do
              Log('掩膜写盘失败: ' + e.Message);
          end;
          DisposeObject([mask]);
        end;

      { overlay file + contact sheet cell }
      mi := job.Find_Artifact('overlay.png');
      if mi >= 0 then
        overlay := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err)
      else
        overlay := nil;
      if overlay <> nil then
        begin
          try
            overlay.SaveToPNGFile(FOut_Dir + PathDelim + Safe_Name(FItems[i].Text) +
              '_overlay.png');
          except
            on e: Exception do
              Log('叠加图写盘失败: ' + e.Message);
          end;
          cx := (i mod 2) * cell_w;
          cy := (i div 2) * cell_h;
          for y := 0 to cell_h - 1 do
            begin
              sy := y * overlay.Height div cell_h;
              if sy > overlay.Height - 1 then
                sy := overlay.Height - 1;
              for x := 0 to cell_w - 1 do
                begin
                  sx := x * overlay.Width div cell_w;
                  if sx > overlay.Width - 1 then
                    sx := overlay.Width - 1;
                  sheet.PixelDirect[cx + x, cy + y] := overlay.PixelDirect[sx, sy];
                end;
            end;
          DisposeObject([overlay]);
        end
      else
        begin
          cx := (i mod 2) * cell_w;
          cy := (i div 2) * cell_h;
          for y := 0 to cell_h - 1 do
            for x := 0 to cell_w - 1 do
              begin
                c := FSource.PixelDirect[x * FSource.Width div cell_w,
                  y * FSource.Height div cell_h];
                r := ((c shr 16) and $FF) div 3;
                g := ((c shr 8) and $FF) div 3;
                b := (c and $FF) div 3;
                sheet.PixelDirect[cx + x, cy + y] := RColor(r, g, b, 255);
              end;
        end;

      Log(Format('[%d/%d] %s: presence %.4f，实例 %d，掩膜 %d px，%d ms，cached=%s',
        [i + 1, FPrompts.Count, FItems[i].Text, FItems[i].Presence,
         FItems[i].Count, FItems[i].Mask_Px, FItems[i].Ms,
         Str_Bool(FItems[i].Cached)]));
    end;

  FTotal_Ms := total_sw.ElapsedMilliseconds;

  { 2x2 separators so the cells stay readable }
  for y := 0 to sheet.Height - 1 do
    begin
      if (y >= cell_h - 1) and (y <= cell_h + 1) then
        for x := 0 to sheet.Width - 1 do
          sheet.PixelDirect[x, y] := RColor(60, 60, 70, 255);
    end;
  for x := 0 to sheet.Width - 1 do
    begin
      if (x >= cell_w - 1) and (x <= cell_w + 1) then
        for y := 0 to sheet.Height - 1 do
          sheet.PixelDirect[x, y] := RColor(60, 60, 70, 255);
    end;

  try
    sheet.SaveToPNGFile(FSheet_Path);
    Log('四宫格已保存: ' + C_Sheet_File);
  except
    on e: Exception do
      Log('四宫格保存失败: ' + e.Message);
  end;

  Log(Format('完成: %d 个词，总耗时 %d ms', [FPrompts.Count, FTotal_Ms]));
  FRan := True;
  FWorker_Preview := sheet;
  FWorker_Done := True;
end;

procedure T_329_Sam3_Batch_Prompts_Form.Draw_One(Box: TPaintBox;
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

procedure T_329_Sam3_Batch_Prompts_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_329_Sam3_Batch_Prompts_Form.Timer1Timer(Sender: TObject);
var
  done, k: Integer;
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
      Set_Status('服务就绪 - 待批处理');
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
      done := 0;
      for k := 0 to High(FItems) do
        if FItems[k].Ok then
          Inc(done);
      Set_Status(Format('完成：%d/%d 个词出结果，总计 %d ms', [done,
        Length(FItems), FTotal_Ms]));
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

procedure T_329_Sam3_Batch_Prompts_Form.Save_Exit_Files;
var
  csv, json: TStringList;
  i, done: Integer;
  total_px: Int64;
  comma: string;
begin
  if FRan then
    begin
      total_px := 1;
      if FSource <> nil then
        total_px := Int64(FSource.Width) * Int64(FSource.Height);

      csv := TStringList.Create;
      try
        csv.LineBreak := #13#10;
        csv.Add('prompt,presence,instances,best_score,mask_px,area_pct,cached,ms,ok,note');
        for i := 0 to High(FItems) do
          csv.Add(Format('%s,%.4f,%d,%.4f,%d,%.2f,%s,%d,%s,%s',
            [FItems[i].Text, FItems[i].Presence, FItems[i].Count, FItems[i].Best,
             FItems[i].Mask_Px, FItems[i].Mask_Px * 100.0 / total_px,
             Str_Bool(FItems[i].Cached), FItems[i].Ms,
             Str_Bool(FItems[i].Ok), FItems[i].Note_]));
        try
          csv.SaveToFile(FCsv_Path, TEncoding.UTF8);
          Log('汇总表已保存: ' + C_Csv_File);
        except
          on e: Exception do
            Log('汇总表保存失败: ' + e.Message);
        end;
      finally
        csv.Free;
      end;

      done := 0;
      for i := 0 to High(FItems) do
        if FItems[i].Ok then
          Inc(done);

      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "source": "%s",', [ExtractFileName(FImage_Path)]));
        json.Add(Format('  "session_id": %d,', [FSid]));
        json.Add(Format('  "prompts": %d,', [Length(FItems)]));
        json.Add(Format('  "succeeded": %d,', [done]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add('  "items": [');
        for i := 0 to High(FItems) do
          begin
            if i < High(FItems) then
              comma := ','
            else
              comma := '';
            json.Add(Format('    {"prompt": "%s", "presence": %.4f, "instances": %d, ' +
              '"best_score": %.4f, "mask_px": %d, "cached": %s, "ms": %d, "ok": %s}%s',
              [FItems[i].Text, FItems[i].Presence, FItems[i].Count,
               FItems[i].Best, FItems[i].Mask_Px, Str_Bool(FItems[i].Cached),
               FItems[i].Ms, Str_Bool(FItems[i].Ok),
               comma]));
          end;
        json.Add('  ]');
        json.Add('}');
        try
          json.SaveToFile(FJson_Path, TEncoding.UTF8);
          Log('结果表已保存: ' + C_Json_File);
        except
          on e: Exception do
            Log('结果表保存失败: ' + e.Message);
        end;
      finally
        json.Free;
      end;
    end;

  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _329 结束 ===');
end;

end.
