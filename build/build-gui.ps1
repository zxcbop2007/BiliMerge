# 编译 gui\BiliMerge.exe（.NET Framework 自带 csc，无需 Visual Studio）
# 用法： powershell -ExecutionPolicy Bypass -File build\build-gui.ps1

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path $csc)) { throw '没找到 csc.exe，请先安装 .NET Framework 4.x' }

$args = @(
    '/nologo', '/target:winexe', '/codepage:65001', '/optimize+',
    '/reference:System.Windows.Forms.dll',
    '/reference:System.Drawing.dll',
    '/reference:System.Web.Extensions.dll',
    '/reference:System.IO.Compression.dll',
    '/reference:System.IO.Compression.FileSystem.dll',
    '/out:' + (Join-Path $root 'gui\BiliMerge.exe'),
    (Join-Path $root 'gui\BiliMerge.cs')
)

& $csc @args
if ($LASTEXITCODE -ne 0) { throw "编译失败（exit $LASTEXITCODE）" }

$exe = Join-Path $root 'gui\BiliMerge.exe'
Write-Host ("[ok] {0}  ({1:N0} 字节)" -f $exe, (Get-Item $exe).Length)
