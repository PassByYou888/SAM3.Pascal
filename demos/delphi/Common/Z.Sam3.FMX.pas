unit Z.Sam3.FMX;

{ ******************************************************************************
  Z.Sam3.FMX - small FMX side helpers shared by the SAM3 demos.

  These demos have to prove themselves without a human sitting in front of the
  screen, so every one of them grabs its own window before it closes and stores
  the picture next to the exe. Keeping the capture code here avoids four copies
  of the same GDI plumbing while leaving the demos free to own their own layout
  and logging.

  Only the capture lives here: everything raster related is in Z.Sam3.Raster and
  everything service related is in Z.Sam3.API / Z.Sam3.Runtime.
  ****************************************************************************** }

{$DEFINE FPC_DELPHI_MODE}
{$I Z.Define.inc}

interface

uses
  SysUtils, Classes, Windows,
  FMX.Types, FMX.Graphics, FMX.Platform, FMX.Platform.Win,
  Z.Sam3.API, Z.Sam3.Runtime;

{ Captures one window (client + frame) into a PNG file.

  PrintWindow is used first, so the picture is correct even when the demo is
  covered by another window; a screen blit is the fallback for the rare driver
  that refuses PW_RENDERFULLCONTENT. The captured DIB has no alpha channel, so
  every pixel is forced opaque - otherwise FMX would write a transparent PNG. }
function Sam3_Capture_Window_Png(Wnd: TWindowHandle; const FileName: string): Boolean;

{ Boots the SAM3 service: probes an already running service, otherwise starts
  sam3_service.exe from the exe folder (when the deployment files are present),
  waits for the loader banner and then connects. Same contract as the
  Sam3BootOrLaunch helper of the Lazarus suite Common unit. }
function Sam3BootOrLaunch(const AClient: TSam3_Client; const AEndpoint: string;
  out AError: string): Boolean;

implementation

{ user32 exports PrintWindow but Delphi's Winapi.Windows does not declare it. }
function PrintWindow(hWnd: HWND; hdcBlt: HDC; nFlags: Cardinal): BOOL; stdcall;
  external 'user32.dll' name 'PrintWindow';

function Sam3_Capture_Window_Png(Wnd: TWindowHandle; const FileName: string): Boolean;
var
  w, h: Integer;
  r: TRect;
  wnd_handle: HWND;
  screen_dc, mem_dc: HDC;
  bmi: TBitmapInfo;
  bits: Pointer;
  hbm: HBITMAP;
  old_obj: HGDIOBJ;
  fbx: TBitmap;
  data: TBitmapData;
  x, y: Integer;
  src, dst: PByte;
begin
  Result := False;
  if Wnd = nil then
    Exit;
  wnd_handle := WindowHandleToPlatform(Wnd).Wnd;
  if not GetWindowRect(wnd_handle, r) then
    Exit;
  w := r.Right - r.Left;
  h := r.Bottom - r.Top;
  if (w <= 0) or (h <= 0) then
    Exit;

  screen_dc := GetDC(0);
  if screen_dc = 0 then
    Exit;
  mem_dc := CreateCompatibleDC(screen_dc);
  if mem_dc = 0 then
    begin
      ReleaseDC(0, screen_dc);
      Exit;
    end;

  ZeroMemory(@bmi, SizeOf(bmi));
  bmi.bmiHeader.biSize := SizeOf(TBitmapInfoHeader);
  bmi.bmiHeader.biWidth := w;
  bmi.bmiHeader.biHeight := -h; { top down rows, same order as TBitmap }
  bmi.bmiHeader.biPlanes := 1;
  bmi.bmiHeader.biBitCount := 32;
  bmi.bmiHeader.biCompression := BI_RGB;

  bits := nil;
  hbm := CreateDIBSection(screen_dc, bmi, DIB_RGB_COLORS, bits, 0, 0);
  if (hbm = 0) or (bits = nil) then
    begin
      DeleteDC(mem_dc);
      ReleaseDC(0, screen_dc);
      Exit;
    end;

  old_obj := SelectObject(mem_dc, hbm);
  if not PrintWindow(wnd_handle, mem_dc, 2) then
    BitBlt(mem_dc, 0, 0, w, h, screen_dc, r.Left, r.Top, SRCCOPY);

  fbx := TBitmap.Create(w, h);
  try
    if fbx.Map(TMapAccess.Write, data) then
      try
        for y := 0 to h - 1 do
          begin
            src := PByte(NativeUInt(bits) + NativeUInt(y) * NativeUInt(w * 4));
            dst := PByte(NativeUInt(data.Data) + NativeUInt(y) * NativeUInt(data.Pitch));
            Move(src^, dst^, w * 4);
            for x := 0 to w - 1 do
              PByte(NativeUInt(dst) + NativeUInt(x * 4) + 3)^ := 255;
          end;
      finally
        fbx.Unmap(data);
      end;
    fbx.SaveToFile(FileName);
    Result := True;
  finally
    fbx.Free;
  end;

  SelectObject(mem_dc, old_obj);
  DeleteObject(hbm);
  DeleteDC(mem_dc);
  ReleaseDC(0, screen_dc);
end;

{ --------------------------------------------------------------------------
  service boot
  -------------------------------------------------------------------------- }

function Sam3BootOrLaunch(const AClient: TSam3_Client; const AEndpoint: string;
  out AError: string): Boolean;
var
  err, missing, launch_err, service_log, note: string;
  info: TSam3_Service_Launch;
  deadline: UInt64;
  attempt, boot_attempt: Integer;

  function Log_Has_Text(const AFile, AText: string): Boolean;
  var
    fs: TFileStream;
    buf: RawByteString;
    n: Integer;
  begin
    Result := False;
    if (AText = '') or (AFile = '') or (not FileExists(AFile)) then
      Exit;
    try
      fs := TFileStream.Create(AFile, fmOpenRead or fmShareDenyNone);
      try
        n := fs.Size;
        if n <= 0 then
          Exit;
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

  function Log_Tail(const AFile: string; const AMaxChars: Integer): string;
  var
    fs: TFileStream;
    buf: RawByteString;
    n: Integer;
  begin
    Result := '(no log)';
    if (AFile = '') or (not FileExists(AFile)) then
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

begin
  Result := False;
  AError := '';
  note := '';

  { Case 1: a live service is reused, exactly like the Lazarus suite does. }
  if Sam3_Service_Process_Running then
  begin
    if Sam3_Boot(AClient, AEndpoint, err) then
      Exit(True);
    AError := 'a sam3_service process is running but did not answer: ' + err;
    Exit;
  end;

  { Case 2: nothing runs. Start it from the exe folder when the deployment is
    complete; the loader log goes to the temp folder so the exe folder stays clean. }
  if not Sam3_Service_Files_Present(missing) then
  begin
    AError := 'no service is running and the deployment is incomplete next to ' +
      'the exe: ' + missing;
    Exit;
  end;

  SetLength(service_log, MAX_PATH);
  SetLength(service_log, GetTempPath(MAX_PATH, PChar(service_log)));
  service_log := service_log + 'sam3_service_boot.log';
  if FileExists(service_log) then
    SysUtils.DeleteFile(service_log);

  if not Sam3_Launch_Service(AEndpoint, info, service_log) then
  begin
    AError := 'launching sam3_service.exe failed: ' + info.Error_;
    Exit;
  end;
  launch_err := Format('launched sam3_service.exe pid %d', [info.Pid]);

  { Wait for the loader's own "ready: app=" banner before touching LingoFuse:
    connecting to a half loaded service leaves the prepare state dirty. }
  deadline := GetTickCount64 + UInt64(120000);
  attempt := 0;
  while GetTickCount64 < deadline do
  begin
    Sleep(400);
    Inc(attempt);
    if Log_Has_Text(service_log, 'ready: app=') then
      Break;
    if not Sam3_Service_Process_Running then
    begin
      AError := launch_err + ' | the service exited while loading, log: ' +
        Log_Tail(service_log, 400);
      Exit;
    end;
  end;
  if not Log_Has_Text(service_log, 'ready: app=') then
  begin
    AError := launch_err + ' | still loading after 120000 ms, log: ' +
      Log_Tail(service_log, 400);
    Exit;
  end;

  for boot_attempt := 1 to 3 do
  begin
    if Sam3_Boot(AClient, AEndpoint, err) then
    begin
      note := launch_err + Format(' | ready in %d ms, connected on attempt %d: ',
        [attempt * 400, boot_attempt]) + Sam3_Boot_Note;
      Sam3_Boot_Note := note;
      Exit(True);
    end;
    Sleep(1500);
  end;
  AError := launch_err + ' | service is up but the client could not connect: ' + err;
end;

end.
