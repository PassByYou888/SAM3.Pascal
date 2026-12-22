@echo off
rem Build a static zlib (x64, /MD) for sam3cpp / sam3_service.
rem Usage: build_zlib.bat <zlib-source-dir>
rem   <zlib-source-dir> is a zlib 1.2.x / 1.3.x source tree (contains adler32.c ... gzwrite.c).
rem Output: zlib_static\lib\zlib.lib  (header search path: zlib_static\include)
setlocal enabledelayedexpansion
if "%~1"=="" (
  echo Usage: build_zlib.bat ^<zlib-source-dir^>
  exit /b 1
)
set "ZLIB_SRC=%~1"
set "HERE=%~dp0"
set "VSROOT="
for /f "usebackq delims=" %%i in (`"%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VSROOT=%%i"
if defined VSROOT if exist "%VSROOT%\VC\Auxiliary\Build\vcvars64.bat" call "%VSROOT%\VC\Auxiliary\Build\vcvars64.bat" > nul
if not defined VSROOT call vcvars64.bat > nul 2>&1
where cl > nul 2>&1 || (echo cl.exe not found: open an x64 Native Tools prompt first & exit /b 1)
if not exist "%HERE%obj" mkdir "%HERE%obj"
if not exist "%HERE%lib" mkdir "%HERE%lib"
pushd "%HERE%obj"
del /q *.obj > nul 2>&1
cl /nologo /c /O2 /MD /D_CRT_SECURE_NO_WARNINGS /I "%HERE%include" "%ZLIB_SRC%\adler32.c" "%ZLIB_SRC%\crc32.c" "%ZLIB_SRC%\deflate.c" "%ZLIB_SRC%\inflate.c" "%ZLIB_SRC%\infback.c" "%ZLIB_SRC%\inffast.c" "%ZLIB_SRC%\inftrees.c" "%ZLIB_SRC%\trees.c" "%ZLIB_SRC%\zutil.c" "%ZLIB_SRC%\compress.c" "%ZLIB_SRC%\uncompr.c" "%ZLIB_SRC%\gzclose.c" "%ZLIB_SRC%\gzlib.c" "%ZLIB_SRC%\gzread.c" "%ZLIB_SRC%\gzwrite.c"
if errorlevel 1 (popd & exit /b 1)
lib /nologo /out:"%HERE%lib\zlib.lib" *.obj
if errorlevel 1 (popd & exit /b 1)
popd
echo ZLIB_MD_OK
