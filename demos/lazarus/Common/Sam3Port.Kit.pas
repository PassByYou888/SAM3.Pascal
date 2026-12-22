unit Sam3Port.Kit;

{ ******************************************************************************
  Sam3Port.Kit - the shared LCL half of the SAM3 demo port (the Lazarus demo tree).

  Why this unit exists
  --------------------
  The Delphi originals in the Delphi demo tree each carry four copies of the same
  plumbing: a thread safe run log written next to the exe, the "<exe>_<what>"
  path rule, the command line switches used by the automatic runs, and a window
  capture taken just before the window closes.  Keeping one copy here means a
  demo unit only holds what makes that demo different.

  Differences against the Delphi side, and why
  --------------------------------------------
  1. Z.Sam3.FMX.pas captured the window with PrintWindow and handed the DIB to
     an FMX bitmap.  FMX bitmaps are BGRA in memory, so a straight move worked.
     Z.MemoryRaster is RGBA in memory (Z.Agg.Color32: TAggRgba8 is
     (r, g, b, a) as bytes), so every row is converted here instead.
  2. A Lazarus window is a tree of real controls, and the two image panes are
     OpenGL surfaces (Z.DrawEngine.LCL.OpenGL).  PrintWindow paints the GDI
     children but an OpenGL child stays black in the composed bitmap, so each
     surface is read back with CaptureToRaster and stamped over the bitmap at
     the position Windows reports for it.  The result is what the user sees,
     not a redraw of it: the LCL controls come from PrintWindow and the GL
     panes come from their own framebuffers.
  3. The log is appended line by line through a long lived file stream instead
     of being saved from a TStringList on exit, so a demo that is killed still
     says where it got to.

  Everything here resolves paths from ParamStr(0); nothing takes an absolute
  path, so the exe and its data files can be copied to any folder and still run.
  ****************************************************************************** }

{$mode objfpc}{$H+}
{$CODEPAGE UTF8}

interface

uses
  SysUtils, Classes, StrUtils, SyncObjs, StdCtrls, Controls, Forms, Graphics,
  Z.Core, Z.PascalStrings, Z.Geometry2D, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL, Z.Sam3.API, Z.Sam3.Runtime,
  Windows;

const
  { The twelve point floor the porting rules require.  Font.Height is negative
    in LCL: -16 is twelve points at 96 dpi. }
  C_KitFontPt     = 12;
  C_KitFontHeight = -16;
  { How many log lines the memo keeps; the file keeps everything. }
  C_KitMemoLines  = 800;

{ Folder of the running exe, always with a trailing delimiter. }
function Sam3ExeDir: string;
{ File name of the running exe without extension - the runtime file prefix. }
function Sam3ExeBase: string;
{ "<exe folder>\<exe base><Suffix>", the only place a demo may read or write.
  Example: Sam3SideFile('_data.jpg').

  The underscore is added when the caller forgets it.  Before that, a caller
  writing Sam3SideFile('run.log') silently got "_320_Sam3_Session_Benchrun.log" -
  a legal file name, so nothing failed, and the run log simply was not where
  anyone looked for it.  Cheap to make impossible, so it is. }
function Sam3SideFile(const Suffix: string): string;

{ "--name=value" from the command line, or ADefault when absent. }
function CmdValue(const AName, ADefault: string): string;
function CmdInt(const AName: string; const ADefault: Integer): Integer;
{ True when the switch "--name" is present, with or without a value. }
function HasCmd(const AName: string): Boolean;
{ Lower case "true"/"false", the wording the Delphi demos log with. }
function BoolWord(const V: Boolean): string;

type
  { One run log: "<exe>_run.log" next to the exe.
    Note() may be called from a worker thread; the memo is only ever touched by
    DrainTo(), which the form's timer calls. }
  TSam3PortLog = class
  private
    { Qualified: the Windows unit is the last entry in the uses clause (it has
      to be, so Windows.TPoint wins over Types.TPoint in the capture code), and
      Windows also declares a TCriticalSection record type. }
    FLock: SyncObjs.TCriticalSection;
    FPath: string;
    FStream: TFileStream;
    FPending: TStringList;
    procedure OpenStream;
  public
    constructor Create(const APath: string);
    destructor Destroy; override;
    { Timestamped line, written to the file immediately. }
    procedure Note(const S: string);
    { Closes the file handle; the object stays usable (reopened on next Note). }
    procedure CloseFile;
    { Moves buffered lines into AMemo and trims the memo to AMaxLines. }
    procedure DrainTo(AMemo: TMemo; const AMaxLines: Integer = C_KitMemoLines);
    property Path: string read FPath;
  end;

{ Captures the whole window of AForm into a PNG file.

  The GDI half comes from PrintWindow (PW_RENDERFULLCONTENT, so a covered window
  still captures correctly) with a screen blit as fallback; every
  TDrawEngine_OpenGL found in the form is then rendered, read back and stamped
  at its own window position.  ADetail receives a short English report of which
  path ran, for the run log. }
function Sam3CaptureForm(AForm: TForm; const AFileName: string;
  out ADetail: string): Boolean;

{ Paints one raster into a draw engine, letterboxed into ADest, over the given
  backdrop.  Used by every demo that shows a photo or a mask, so the two panes
  of a page cannot drift apart. }
procedure Sam3PaintRaster(D: TDrawEngine; ARaster: TMRaster;
  const ADest: TRectV2; ABackdrop: TMRaster);

{ Boots the SAM3 service, starting it from the exe folder when nothing answers.

  Z.Sam3.Runtime.Sam3_Boot only *connects*: its documentation says the demo
  "starts (or re-uses) sam3_service.exe", but no code path inside src\Z.Sam3.Runtime.pas calls
  Sam3_Launch_Service (checked 2026-12-11), so a freshly copied demo folder
  stayed dead until somebody started the service by hand.  This wrapper does
  what the header promised: probe once, and if nothing answers and every
  deployment file is present, launch the service and probe again until the model
  is up (a 1.8 GB gguf takes a while to map).  The service is not owned: it
  stays resident after the demo closes, exactly like the Delphi runs left it.

  Must be called from a worker thread: LingoFuse makes the calling thread its
  message pump. ADetail is an English one liner for the run log.

  AServiceLog is the file the service's own stdout/stderr is redirected to. It
  is how "the service was started but never became ready" can be told apart from
  "the service is ready and the client is broken": the loader prints
  'loading model:', 'model loaded', 'prepare_service', 'ready: app=...'. }
function Sam3BootOrLaunch(const AClient: TSam3_Client; const AEndpoint: string;
  const AServiceLog: string; const AWaitMs: Integer; out ADetail: string): Boolean;

{ True when the tail of a text file already contains AText. Used to wait for the
  service loader's "ready: app=" banner instead of guessing a sleep length. }
function Sam3LogHasText(const AFile, AText: string): Boolean;
{ Last AMaxChars of a text file with line breaks folded into spaces, so the
  loader's own words fit on one line of the run log. }
function Sam3LogTail(const AFile: string; const AMaxChars: Integer): string;

{ Whole file as bytes, or nil when it cannot be read.  Every demo ships its
  request image beside the exe and the SAM3 client wants those exact bytes, so
  no string encoding may get in the way. }
function Sam3ReadFileBytes(const AFile: string): TBytes;

{ Writes AText as UTF-8 with CR+LF line breaks, replacing the file.  Used for
  the JSON tables and reports a human opens in Notepad: CR+LF is the line break
  rule of this port.  Returns False instead of raising, so a read-only folder
  cannot take a demo down; the caller logs the failure. }
function Sam3WriteFileText(const AFile, AText: string): Boolean;

implementation

{ FPC's windows unit does not declare PrintWindow (checked in fpc 3.2.2). }
function PrintWindow(hWnd: HWND; hdcBlt: HDC; nFlags: Cardinal): BOOL; stdcall;
  external 'user32.dll' name 'PrintWindow';

const
  C_PW_RENDERFULLCONTENT = 2;

function Sam3ExeDir: string;
begin
  Result := ExtractFilePath(ParamStr(0));
end;

function Sam3ExeBase: string;
begin
  Result := ChangeFileExt(ExtractFileName(ParamStr(0)), '');
end;

function Sam3SideFile(const Suffix: string): string;
begin
  if (Suffix = '') or (Suffix[1] = '_') then
    Result := Sam3ExeDir + Sam3ExeBase + Suffix
  else
    Result := Sam3ExeDir + Sam3ExeBase + '_' + Suffix;
end;

{ "--name=value" from the command line, or ADefault when absent.

  Both "name=value" and "--name=value" match, because the first version compared
  the bare name only: "--auto=elephant" was silently ignored and the demo sat
  there in interactive mode instead of running (found on _317, which then waited
  for a human while the run log stopped right after the boot line).  Accepting
  the dashed form here keeps the next demos honest whatever spelling they use. }
function CmdValue(const AName, ADefault: string): string;
var
  i: Integer;
  S, key: string;
begin
  Result := ADefault;
  key := AName;
  if Copy(key, 1, 2) <> '--' then
    key := '--' + key;
  for i := 1 to ParamCount do
  begin
    S := ParamStr(i);
    if SameText(Copy(S, 1, Length(key) + 1), key + '=') then
    begin
      Result := Copy(S, Length(key) + 2, MaxInt);
      Exit;
    end;
  end;
end;

function CmdInt(const AName: string; const ADefault: Integer): Integer;
begin
  Result := StrToIntDef(CmdValue(AName, IntToStr(ADefault)), ADefault);
end;

{ True when the switch "--name" is present, with or without a value.

  Same tolerance as CmdValue: "--auto", "auto", "--auto=x" and "auto=x" all
  report true, so a demo cannot end up half switched on. }
function HasCmd(const AName: string): Boolean;
var
  i: Integer;
  key, S: string;
begin
  Result := False;
  key := AName;
  if Copy(key, 1, 2) <> '--' then
    key := '--' + key;
  for i := 1 to ParamCount do
  begin
    S := ParamStr(i);
    if SameText(S, key) or SameText(S, Copy(key, 3, MaxInt)) then
    begin
      Result := True;
      Exit;
    end;
    if SameText(Copy(S, 1, Length(key) + 1), key + '=') then
    begin
      Result := True;
      Exit;
    end;
  end;
end;

function BoolWord(const V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

function Sam3ReadFileBytes(const AFile: string): TBytes;
var
  fs: TFileStream;
  n: Int64;
begin
  Result := nil;
  if not FileExists(AFile) then
    Exit;
  fs := TFileStream.Create(AFile, fmOpenRead or fmShareDenyWrite);
  try
    n := fs.Size;
    if n <= 0 then
      Exit;
    SetLength(Result, n);
    fs.ReadBuffer(Result[0], n);
  finally
    fs.Free;
  end;
end;

function Sam3WriteFileText(const AFile, AText: string): Boolean;
var
  body: string;
  buf: TBytes;
  fs: TFileStream;
begin
  Result := False;
  { Fold every line break shape to LF first, then expand to CR+LF: a caller
    that already passes CR+LF must not end up with CR+CR+LF. }
  body := StringReplace(AText, #13#10, #10, [rfReplaceAll]);
  body := StringReplace(body, #13, #10, [rfReplaceAll]);
  body := StringReplace(body, #10, #13#10, [rfReplaceAll]);
  buf := TEncoding.UTF8.GetBytes(UnicodeString(body));
  try
    fs := TFileStream.Create(AFile, fmCreate);
    try
      if Length(buf) > 0 then
        fs.WriteBuffer(buf[0], Length(buf));
    finally
      fs.Free;
    end;
    Result := True;
  except
    { read-only folder: the demo keeps running, the caller logs the failure }
    Result := False;
  end;
end;

{ --------------------------------------------------------------------------
  TSam3PortLog
  -------------------------------------------------------------------------- }
constructor TSam3PortLog.Create(const APath: string);
begin
  inherited Create;
  FPath := APath;
  FLock := SyncObjs.TCriticalSection.Create;
  FPending := TStringList.Create;
  FStream := nil;
end;

destructor TSam3PortLog.Destroy;
begin
  CloseFile;
  FreeAndNil(FPending);
  FreeAndNil(FLock);
  inherited Destroy;
end;

procedure TSam3PortLog.OpenStream;
begin
  if FStream <> nil then
    Exit;
  try
    { fmCreate truncates, which is what a fresh run of a demo wants; the
      previous run's log is not appended to a new run's. }
    FStream := TFileStream.Create(FPath, fmCreate or fmShareDenyWrite);
  except
    { A read only folder must not stop the demo: the memo still shows the log. }
    FStream := nil;
  end;
end;

procedure TSam3PortLog.CloseFile;
begin
  if FStream <> nil then
    FreeAndNil(FStream);
end;

procedure TSam3PortLog.Note(const S: string);
var
  line: RawByteString;
begin
  line := RawByteString(FormatDateTime('hh:nn:ss.zzz', Now) + '  ' + S + #13#10);
  FLock.Enter;
  try
    OpenStream;
    if FStream <> nil then
      try
        FStream.WriteBuffer(line[1], Length(line));
      except
        { never let a log write be the reason a demo dies }
      end;
    { The memo buffer is bounded: a five minute inference can log a lot, and the
      window only has to show the tail. }
    if FPending.Count < 8000 then
      FPending.Add(FormatDateTime('hh:nn:ss.zzz', Now) + '  ' + S);
  finally
    FLock.Leave;
  end;
end;

procedure TSam3PortLog.DrainTo(AMemo: TMemo; const AMaxLines: Integer);
var
  i: Integer;
begin
  if (AMemo = nil) or (FPending.Count = 0) then
    Exit;
  FLock.Enter;
  try
    AMemo.Lines.BeginUpdate;
    try
      for i := 0 to FPending.Count - 1 do
        AMemo.Lines.Add(FPending[i]);
      FPending.Clear;
      while AMemo.Lines.Count > AMaxLines do
        AMemo.Lines.Delete(0);
    finally
      AMemo.Lines.EndUpdate;
    end;
  finally
    FLock.Leave;
  end;
end;

{ --------------------------------------------------------------------------
  window capture
  -------------------------------------------------------------------------- }

{ Collects every OpenGL surface under AParent, in painting order. }
procedure CollectGLSurfaces(AParent: TWinControl; AList: TList);
var
  i: Integer;
  c: TControl;
begin
  for i := 0 to AParent.ControlCount - 1 do
  begin
    c := AParent.Controls[i];
    if c is TDrawEngine_OpenGL then
      AList.Add(c)
    else if c is TWinControl then
      CollectGLSurfaces(TWinControl(c), AList);
  end;
end;

function Sam3CaptureForm(AForm: TForm; const AFileName: string;
  out ADetail: string): Boolean;
var
  wr: TRect;
  w, h, x, y, row: Integer;
  screenDC, memDC: HDC;
  bmi: TBitmapInfo;
  bits: Pointer;
  hbm: HBITMAP;
  oldObj: HGDIOBJ;
  Raster, shot: TMRaster;
  src: PByte;
  dstLine: PRColorArray;
  printed: Boolean;
  pt: TPoint;
  glList: TList;
  i, gx, gy, cw, ch: Integer;
  gl: TDrawEngine_OpenGL;
  rowSrc: PRColorArray;
begin
  Result := False;
  ADetail := '';
  if (AForm = nil) or (not AForm.HandleAllocated) then
  begin
    ADetail := 'form has no window handle';
    Exit;
  end;
  if not GetWindowRect(AForm.Handle, wr) then
  begin
    ADetail := 'GetWindowRect failed';
    Exit;
  end;
  w := wr.Right - wr.Left;
  h := wr.Bottom - wr.Top;
  if (w <= 0) or (h <= 0) then
  begin
    ADetail := 'window has no area';
    Exit;
  end;

  screenDC := GetDC(0);
  if screenDC = 0 then
  begin
    ADetail := 'GetDC(0) failed';
    Exit;
  end;
  memDC := CreateCompatibleDC(screenDC);
  if memDC = 0 then
  begin
    ReleaseDC(0, screenDC);
    ADetail := 'CreateCompatibleDC failed';
    Exit;
  end;

  ZeroMemory(@bmi, SizeOf(bmi));
  bmi.bmiHeader.biSize := SizeOf(TBitmapInfoHeader);
  bmi.bmiHeader.biWidth := w;
  { Negative height: the DIB is handed to us top down, the same order the
    raster keeps its rows in, so no flip is needed later. }
  bmi.bmiHeader.biHeight := -h;
  bmi.bmiHeader.biPlanes := 1;
  bmi.bmiHeader.biBitCount := 32;
  bmi.bmiHeader.biCompression := BI_RGB;

  bits := nil;
  hbm := CreateDIBSection(screenDC, bmi, DIB_RGB_COLORS, bits, 0, 0);
  if (hbm = 0) or (bits = nil) then
  begin
    DeleteDC(memDC);
    ReleaseDC(0, screenDC);
    ADetail := 'CreateDIBSection failed';
    Exit;
  end;

  Raster := nil;
  oldObj := SelectObject(memDC, hbm);
  try
    printed := PrintWindow(AForm.Handle, memDC, C_PW_RENDERFULLCONTENT);
    if not printed then
      BitBlt(memDC, 0, 0, w, h, screenDC, wr.Left, wr.Top, SRCCOPY);

    Raster := NewRaster();
    Raster.SetSize(w, h, RColor(0, 0, 0));
    { DIB is BGRA (Windows), the raster is RGBA: swap the two ends of the pixel
      and force alpha opaque, otherwise the PNG comes out with a transparent
      window. }
    for y := 0 to h - 1 do
    begin
      src := PByte(NativeUInt(bits) + NativeUInt(y) * NativeUInt(w * 4));
      dstLine := Raster.ScanLine[y];
      for x := 0 to w - 1 do
        dstLine^[x] := RColor(src[x * 4 + 2], src[x * 4 + 1], src[x * 4 + 0], 255);
    end;

    { Stamp the OpenGL panes over their black rectangles. }
    glList := TList.Create;
    shot := nil;
    try
      CollectGLSurfaces(AForm, glList);
      for i := 0 to glList.Count - 1 do
      begin
        gl := TDrawEngine_OpenGL(glList[i]);
        if (not gl.Visible) or (gl.Width < 2) or (gl.Height < 2) then
          continue;
        { Render first: CaptureToRaster reads whatever is in the framebuffer,
          and a freshly resized control may not have painted yet. }
        gl.Render;
        if shot = nil then
          shot := NewRaster()
        else
          shot.SetSize(gl.Width, gl.Height, RColor(0, 0, 0));
        if not gl.CaptureToRaster(shot, True) then
        begin
          ADetail := ADetail + Format(' gl[%d]=capture_failed', [i]);
          continue;
        end;
        pt.X := 0;
        pt.Y := 0;
        Windows.ClientToScreen(gl.Handle, pt);
        gx := pt.X - wr.Left;
        gy := pt.Y - wr.Top;
        cw := gl.Width;
        ch := gl.Height;
        for row := 0 to ch - 1 do
        begin
          if (gy + row < 0) or (gy + row >= h) or (row >= shot.Height) then
            continue;
          rowSrc := shot.ScanLine[row];
          dstLine := Raster.ScanLine[gy + row];
          for x := 0 to cw - 1 do
          begin
            if (gx + x < 0) or (gx + x >= w) or (x >= shot.Width) then
              continue;
            { OR the alpha byte: a GL read back may return 0 there. }
            dstLine^[gx + x] := rowSrc^[x] or $FF000000;
          end;
        end;
      end;
      ADetail := Trim(Format('path=%s gl_surfaces=%d %s',
        [IfThen(printed, 'printwindow', 'bitblt'), glList.Count, ADetail]));
    finally
      if shot <> nil then
        DisposeObject(shot);
      FreeAndNil(glList);
    end;

    try
      Raster.SaveToPNGFile(AFileName);
      Result := True;
    except
      on e: Exception do
        ADetail := ADetail + ' save_failed=' + e.Message;
    end;
  finally
    if Raster <> nil then
      DisposeObject(Raster);
    SelectObject(memDC, oldObj);
    DeleteObject(hbm);
    DeleteDC(memDC);
    ReleaseDC(0, screenDC);
  end;
end;

{ --------------------------------------------------------------------------
  raster presentation
  -------------------------------------------------------------------------- }
procedure Sam3PaintRaster(D: TDrawEngine; ARaster: TMRaster;
  const ADest: TRectV2; ABackdrop: TMRaster);
begin
  if (D = nil) or (ADest[1, 0] <= ADest[0, 0]) or (ADest[1, 1] <= ADest[0, 1]) then
    Exit;
  D.ViewOptions := [];
  if (ABackdrop <> nil) and (ABackdrop.Width > 0) then
    { DrawTile's second parameter is the tile's *source* rectangle, which the
      engine repeats across the whole surface (Z.DrawEngine.DrawTile loops
      while i < Width / j < Height).  Passing the destination rectangle instead
      draws one stretched tile whose source is clipped to the image, i.e. a
      128x128 patch in the corner and nothing else - measured on the first run
      of this port.  Its own bounds is what a background plate wants. }
    D.DrawTile(ABackdrop, ABackdrop.BoundsRectV2, 1.0)
  else
    D.FillBox(ADest, DEColor(0.09, 0.09, 0.11, 1));
  if (ARaster = nil) or (ARaster.Width <= 0) or (ARaster.Height <= 0) then
    Exit;
  { Letterbox: keep the aspect ratio so a mask cannot be stretched away from the
    photo it belongs to. }
  D.FitDrawPicture(ARaster, RectV2(0, 0, ARaster.Width, ARaster.Height), ADest,
    0, 1.0);
end;

function Sam3BootOrLaunch(const AClient: TSam3_Client; const AEndpoint: string;
  const AServiceLog: string; const AWaitMs: Integer; out ADetail: string): Boolean;
var
  err, missing, launch_err: string;
  info: TSam3_Service_Launch;
  deadline: UInt64;
  attempt, boot_attempt: Integer;
begin
  Result := False;
  ADetail := '';

  { Case 1: somebody (an earlier demo, an operator, the previous run) keeps a
    service resident. That is the normal state of this machine, because the
    service is built in permanent mode. }
  if Sam3_Service_Process_Running then
  begin
    if Sam3_Boot(AClient, AEndpoint, err) then
    begin
      ADetail := 'reused a live service: ' + Sam3_Boot_Note;
      Exit(True);
    end;
    ADetail := 'a sam3_service process is running but did not answer: ' + err;
    Exit(False);
  end;

  { Case 2: nothing runs. Start it ourselves, but only from a complete
    deployment, and only when the endpoint is local. }
  if not Sam3_Service_Files_Present(missing) then
  begin
    ADetail := 'no service is running and the deployment is incomplete next to ' +
      'the exe: ' + missing;
    Exit(False);
  end;
  if not Sam3_Launch_Service(AEndpoint, info, AServiceLog) then
  begin
    ADetail := 'launching sam3_service.exe failed: ' + info.Error_;
    Exit(False);
  end;
  launch_err := Format('launched sam3_service.exe pid %d', [info.Pid]);

  { Wait for the loader's own "ready:" line before touching LingoFuse: a client
    start attempted against a half loaded service leaves LingoFuse's prepare
    state dirty, and the retries then never recover inside this process (seen
    on the first ported run). }
  deadline := GetTickCount64 + UInt64(AWaitMs);
  attempt := 0;
  while GetTickCount64 < deadline do
  begin
    Sleep(400);
    Inc(attempt);
    if Sam3LogHasText(AServiceLog, 'ready: app=') then
      Break;
    { A service that died during load prints nothing more; stop waiting. }
    if not Sam3_Service_Process_Running then
    begin
      ADetail := launch_err + ' | the service exited while loading, log: ' +
        Sam3LogTail(AServiceLog, 400);
      Exit(False);
    end;
  end;
  if not Sam3LogHasText(AServiceLog, 'ready: app=') then
  begin
    ADetail := launch_err + Format(' | still loading after %d ms, log: ', [AWaitMs]) +
      Sam3LogTail(AServiceLog, 400);
    Exit(False);
  end;

  for boot_attempt := 1 to 3 do
  begin
    if Sam3_Boot(AClient, AEndpoint, err) then
    begin
      ADetail := launch_err + Format(' | ready in %d ms, connected on attempt %d: ',
        [attempt * 400, boot_attempt]) + Sam3_Boot_Note;
      Exit(True);
    end;
    Sleep(1500);
  end;
  ADetail := launch_err + ' | service is up but the client could not connect: ' + err;
end;

function Sam3LogHasText(const AFile, AText: string): Boolean;
var
  fs: TFileStream;
  buf: RawByteString;
  n: Integer;
begin
  Result := False;
  if (AText = '') or (not FileExists(AFile)) then
    Exit;
  try
    fs := TFileStream.Create(AFile, fmOpenRead or fmShareDenyNone);
    try
      n := fs.Size;
      if n <= 0 then
        Exit;
      { The banner is printed early; the tail is enough and keeps the poll cheap. }
      if n > 65536 then
      begin
        fs.Position := n - 65536;
        n := 65536;
      end;
      SetLength(buf, n);
      fs.ReadBuffer(buf[1], n);
    finally
      fs.Free;
    end;
  except
    Exit;
  end;
  Result := Pos(AText, string(buf)) > 0;
end;

function Sam3LogTail(const AFile: string; const AMaxChars: Integer): string;
var
  fs: TFileStream;
  buf: RawByteString;
  n: Integer;
begin
  Result := '(no log: ' + ExtractFileName(AFile) + ')';
  if not FileExists(AFile) then
    Exit;
  try
    fs := TFileStream.Create(AFile, fmOpenRead or fmShareDenyNone);
    try
      n := fs.Size;
      if n <= 0 then
        Exit('(log is empty)');
      if n > AMaxChars then
      begin
        fs.Position := n - AMaxChars;
        n := AMaxChars;
      end;
      SetLength(buf, n);
      fs.ReadBuffer(buf[1], n);
    finally
      fs.Free;
    end;
  except
    Exit;
  end;
  Result := Trim(StringReplace(StringReplace(string(buf), #13, ' ',
    [rfReplaceAll]), #10, ' ', [rfReplaceAll]));
end;

end.
