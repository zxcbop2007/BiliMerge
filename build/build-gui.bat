@echo off
rem ============================================================
rem  编译 gui\BiliMerge.exe
rem  只依赖 .NET Framework 4.x 自带的 csc.exe，不需要 Visual Studio
rem ============================================================
setlocal
set "ROOT=%~dp0.."
set "CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if not exist "%CSC%" set "CSC=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe"
if not exist "%CSC%" (
    echo [x] 没找到 csc.exe，请先安装 .NET Framework 4.x
    exit /b 1
)

"%CSC%" /nologo /target:winexe /codepage:65001 /optimize+ ^
    /reference:System.Windows.Forms.dll ^
    /reference:System.Drawing.dll ^
    /reference:System.Web.Extensions.dll ^
    /reference:System.IO.Compression.dll ^
    /reference:System.IO.Compression.FileSystem.dll ^
    /out:"%ROOT%\gui\BiliMerge.exe" "%ROOT%\gui\BiliMerge.cs"

if errorlevel 1 (
    echo [x] 编译失败
    exit /b 1
)
echo [ok] %ROOT%\gui\BiliMerge.exe
endlocal
