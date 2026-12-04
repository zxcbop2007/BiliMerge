@echo off
rem ============================================================
rem  BiliMerge CLI for Windows 10 / 11
rem  Author: zxcbop2007
rem
rem  Usage:
rem    bilimerge.bat                        interactive (choose items)
rem    bilimerge.bat "in dir" "out dir"
rem    bilimerge.bat "in dir" "out dir" 1-10,15,20-30
rem    bilimerge.bat "in dir" "out dir" all
rem    bilimerge.bat "https://host/index.m3u8" "out dir" all   (remote HLS)
rem
rem  v1.6  与 bilimerge.sh 1.6 对齐：
rem        m3u8 校验 / HLS 白名单 / 夸克 *_contents / 远程 m3u8(可交给 yt-dlp)
rem
rem  可调环境变量（都可省略）：
rem    BILI_LINK_MODE=hardlink|copy   跳过符号链接，强制用硬链接/复制（调试用）
rem    BILI_YTDLP=0                   禁用 yt-dlp；BILI_YTDLP=D:\yt-dlp.exe 指定路径
rem ============================================================
title BiliMerge CLI
set "BILI_DIR=%~dp0"
set "BILI_IN=%~1"
set "BILI_OUT=%~2"
rem cmd 会把逗号当参数分隔符，这里把第 3 个及之后的参数拼回一个选择表达式
set "BILI_SEL=%~3"
if not "%~4"=="" set "BILI_SEL=%BILI_SEL%,%~4"
if not "%~5"=="" set "BILI_SEL=%BILI_SEL%,%~5"
if not "%~6"=="" set "BILI_SEL=%BILI_SEL%,%~6"
if not "%~7"=="" set "BILI_SEL=%BILI_SEL%,%~7"
if not "%~8"=="" set "BILI_SEL=%BILI_SEL%,%~8"
if not "%~9"=="" set "BILI_SEL=%BILI_SEL%,%~9"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$p=Join-Path $env:BILI_DIR 'bilimerge.bat'; $t=[IO.File]::ReadAllText($p,[Text.Encoding]::UTF8); $i=$t.LastIndexOf('::PSSTART'); iex $t.Substring($i+9)"
set "RC=%ERRORLEVEL%"
rem 无参数运行（含双击）时停一下，方便看结果
if "%~1"=="" pause
exit /b %RC%
::PSSTART
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
$OutputEncoding = [Text.Encoding]::UTF8

$VERSION = '1.6'

function Write-Head($t)  { Write-Host ""; Write-Host $t -ForegroundColor Cyan }
function Write-Ok($t)    { Write-Host $t -ForegroundColor Green }
function Write-Warn2($t) { Write-Host $t -ForegroundColor Yellow }
function Write-Err($t)   { Write-Host $t -ForegroundColor Red }
function Write-Dim($t)   { Write-Host $t -ForegroundColor DarkGray }

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ("  B站缓存合并工具 · 命令行版  v" + $VERSION + "   作者：zxcbop2007") -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan

# ---------- 找 ffmpeg ----------
function Find-Ffmpeg {
    $here = $env:BILI_DIR
    $cands = @()
    if ($here) {
        $cands += (Join-Path $here 'ffmpeg.exe')
        $cands += (Join-Path $here 'bin\ffmpeg.exe')
        $cands += (Join-Path $here '..\bin\ffmpeg.exe')
        $cands += (Join-Path $here '..\ffmpeg.exe')
    }
    $cmd = Get-Command ffmpeg.exe -ErrorAction SilentlyContinue
    if ($cmd) { $cands += $cmd.Source }
    $cands += 'C:\ffmpeg\bin\ffmpeg.exe'
    $cands += 'C:\ffmpeg\ffmpeg.exe'
    foreach ($c in $cands) {
        try { if ($c -and (Test-Path -LiteralPath $c)) { return (Resolve-Path -LiteralPath $c).Path } } catch { }
    }
    return $null
}

# ---------- 跑外部程序（自己拼参数，避免 PowerShell 把 stderr 当异常） ----------
function Quote-Arg([string]$s) {
    if ([string]::IsNullOrEmpty($s)) { return '""' }
    if ($s -notmatch '[\s"]') { return $s }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $bs = 0
    foreach ($ch in $s.ToCharArray()) {
        if ($ch -eq '\') { $bs++; continue }
        if ($ch -eq '"') {
            [void]$sb.Append(('\' * ($bs * 2 + 1))); [void]$sb.Append('"'); $bs = 0; continue
        }
        if ($bs -gt 0) { [void]$sb.Append(('\' * $bs)); $bs = 0 }
        [void]$sb.Append($ch)
    }
    if ($bs -gt 0) { [void]$sb.Append(('\' * ($bs * 2))) }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Invoke-Native([string]$exe, [string[]]$argv) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $exe
    $psi.Arguments = (($argv | ForEach-Object { Quote-Arg $_ }) -join ' ')
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    try { $psi.StandardOutputEncoding = [Text.Encoding]::UTF8 } catch { }
    try { $psi.StandardErrorEncoding = [Text.Encoding]::UTF8 } catch { }
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    [void]$p.Start()
    $to = $p.StandardOutput.ReadToEndAsync()
    $te = $p.StandardError.ReadToEndAsync()
    $p.WaitForExit()
    $so = ''; $se = ''
    try { $so = $to.Result } catch { }
    try { $se = $te.Result } catch { }
    $code = $p.ExitCode
    try { $p.Dispose() } catch { }
    return [pscustomobject]@{ Code = $code; Out = $so; Err = $se; Log = ($se + $so) }
}

$ffmpeg = Find-Ffmpeg
if (-not $ffmpeg) {
    Write-Err "没找到 ffmpeg.exe。"
    Write-Host "请把 ffmpeg.exe 放到本脚本同目录，或同目录的 bin\ 下，" -ForegroundColor Gray
    Write-Host "或加入系统 PATH（现在的位置：C:\ffmpeg\bin\）。" -ForegroundColor Gray
    exit 1
}
$ffprobe = Join-Path (Split-Path $ffmpeg -Parent) 'ffprobe.exe'
if (-not (Test-Path -LiteralPath $ffprobe)) { $ffprobe = $null }

$ffVer = ''
try {
    $vr = Invoke-Native $ffmpeg @('-hide_banner','-version')
    $ffVer = (($vr.Out -split "`r?`n") | Where-Object { $_.Trim() -ne '' } | Select-Object -First 1)
} catch { }
Write-Host ("FFmpeg : " + $ffVer) -ForegroundColor Green
Write-Host ("路径   : " + $ffmpeg) -ForegroundColor Gray
if (-not $ffprobe) { Write-Warn2 "提示：同目录没有 ffprobe.exe，将跳过编码探测（mp4 标签可能不精确）。" }

# ---------- 找 yt-dlp（远程 m3u8 可选交给它） ----------
function Find-Ytdlp {
    $cands = @()
    $envv = $env:BILI_YTDLP
    if ($envv -and $envv -notmatch '^(0|off|no|false)$') {
        $cands += $envv
    }
    $cands += (Join-Path $env:BILI_DIR 'yt-dlp.exe')
    $cands += (Join-Path $env:BILI_DIR 'bin\yt-dlp.exe')
    $c1 = Get-Command yt-dlp.exe -ErrorAction SilentlyContinue
    if ($c1) { $cands += $c1.Source }
    $c2 = Get-Command yt-dlp -ErrorAction SilentlyContinue
    if ($c2) { $cands += $c2.Source }
    foreach ($c in $cands) {
        try { if ($c -and (Test-Path -LiteralPath $c)) { return (Resolve-Path -LiteralPath $c).Path } } catch { }
    }
    return $null
}

$script:useYtdlp = $true
if ($env:BILI_YTDLP -match '^(0|off|no|false)$') { $script:useYtdlp = $false }
$script:ytdlp = $null
if ($script:useYtdlp) { $script:ytdlp = Find-Ytdlp }
if ($script:ytdlp) {
    Write-Host ("yt-dlp : " + $script:ytdlp) -ForegroundColor Gray
} else {
    Write-Host "yt-dlp : 未安装（远程 m3u8 直接用 ffmpeg 拉流，功能不受影响）" -ForegroundColor DarkGray
}

# ---------- m3u8 / HLS 工具 ----------
# 判断 m3u8 是否可用：ok / master / bad / empty / missing
function Get-M3u8Kind([string]$file) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return 'missing' }
    $len = 0
    try { $len = (New-Object System.IO.FileInfo $file).Length } catch { return 'missing' }
    if ($len -eq 0) { return 'empty' }
    $head = ''
    try {
        $fs = [IO.File]::Open($file, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            $buf = New-Object byte[] 4096
            $n = $fs.Read($buf, 0, $buf.Length)
            $head = [Text.Encoding]::UTF8.GetString($buf, 0, $n)
        } finally { $fs.Dispose() }
    } catch { return 'bad' }
    if ($head.IndexOf('#EXTM3U', [StringComparison]::Ordinal) -lt 0) { return 'bad' }
    if ($head.IndexOf('#EXT-X-STREAM-INF', [StringComparison]::Ordinal) -ge 0) { return 'master' }
    return 'ok'
}

function Get-HeadPreview([string]$file) {
    try {
        $buf = New-Object byte[] 100
        $fs = [IO.File]::Open($file, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try { $n = $fs.Read($buf, 0, $buf.Length) } finally { $fs.Dispose() }
        $s = [Text.Encoding]::UTF8.GetString($buf, 0, $n)
        return ($s -replace "[`r`n`0]", ' ')
    } catch { return '' }
}

# 播放列表里的分片是不是远程地址（决定 protocol_whitelist 和是否交给 yt-dlp）
function Test-RemoteHls([string]$file) {
    if ($file -match '^(?i)https?://') { return $true }
    try {
        foreach ($line in [IO.File]::ReadLines($file)) {
            $t = $line.Trim()
            if ($t -eq '' -or $t.StartsWith('#')) { continue }
            if ($t -match '^(?i)[a-z][a-z0-9+.-]*://') { return $true }
        }
    } catch { }
    return $false
}

# 同目录分片总大小（HLS 用，仅作显示）
function Get-HlsSize([string]$playlist) {
    $sum = 0L
    try {
        $dir = Split-Path $playlist -Parent
        if (-not $dir) { return 0 }
        foreach ($seg in @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue)) {
            if ($seg.Extension -match '^\.(ts|m4s|mp4|aac|m4a|m4v|mp3)$') { $sum += $seg.Length }
        }
    } catch { }
    return $sum
}

# 合并失败后，根据日志和文件内容给出人话解释
function Show-M3u8Failure([string]$file, [string]$log) {
    if ($log -match '(?i)Invalid data found') {
        switch (Get-M3u8Kind $file) {
            'bad'     { Write-Dim ("    这个文件不是有效的 m3u8（开头没有 #EXTM3U）。开头内容：" + (Get-HeadPreview $file)) }
            'empty'   { Write-Dim "    这个文件是空的（0 字节）。" }
            'master'  { Write-Dim "    这是主播放列表（多清晰度索引），不能直接合并。" }
            'missing' { Write-Dim "    播放列表文件不存在。" }
            default   { Write-Dim "    HLS 解析失败，可能分片格式不受支持或列表被截断。" }
        }
    }
    if ($log -match '(?i)No such file') {
        Write-Dim "    播放列表里引用的分片不存在（可能已被删除或路径变了）。"
    }
    if (Test-Path -LiteralPath $file -PathType Leaf) {
        try {
            $hit = Select-String -LiteralPath $file -Pattern '#EXT-X-KEY' -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($hit -and ($hit.Line -notmatch 'METHOD=NONE')) {
                $ln = $hit.Line
                if ($ln.Length -gt 90) { $ln = $ln.Substring(0, 90) }
                Write-Dim ("    该流加密，key 不可用或缺失：" + $ln)
            }
        } catch { }
    }
}

# ---------- 夸克 / Quark 的 *_contents 目录 ----------
# 这类下载器把分片存成无扩展名的数字文件（0、1、2…），key 存成 0.key，
# 而 .m3u8 里写的是远程 URL，直接合并必失败。
function Test-QuarkDir([string]$dir) {
    if (-not [IO.Directory]::Exists($dir)) { return $false }
    $name = Split-Path $dir -Leaf
    if (-not $name.EndsWith('_contents', [StringComparison]::OrdinalIgnoreCase)) { return $false }
    try {
        foreach ($f in [IO.Directory]::EnumerateFiles($dir)) {
            if ([IO.Path]::GetFileName($f) -match '^[0-9]') { return $true }
        }
    } catch { }
    return $false
}

function Get-QuarkSize([string]$dir) {
    $sum = 0L
    try {
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -File -Force -ErrorAction SilentlyContinue)) {
            if ($f.Name -notmatch '^[0-9]+$') { continue }
            $sum += $f.Length
        }
    } catch { }
    return $sum
}

# 给分片补扩展名：符号链接 → 硬链接 → 复制，三级回退
function New-SegLink([string]$target, [string]$link) {
    $mode = $env:BILI_LINK_MODE
    if ($mode -ne 'hardlink' -and $mode -ne 'copy') {
        try {
            New-Item -ItemType SymbolicLink -Path $link -Target $target -ErrorAction Stop | Out-Null
            if (Test-Path -LiteralPath $link) { return 'symlink' }
        } catch { }
    }
    if ($mode -ne 'copy') {
        try {
            New-Item -ItemType HardLink -Path $link -Target $target -ErrorAction Stop | Out-Null
            if (Test-Path -LiteralPath $link) { return 'hardlink' }
        } catch { }
    }
    try {
        Copy-Item -LiteralPath $target -Destination $link -Force -ErrorAction Stop
        return 'copy'
    } catch { }
    return $null
}

# 在临时目录里生成指向本地分片的播放列表，再交给 ffmpeg 解密拼接
function Merge-Quark([string]$dir, [string]$dest, [string[]]$tagArgs) {
    $res = [pscustomobject]@{ Code = 1; Log = ''; Mode = ''; Segs = 0 }
    $tmp = $null
    $leaf = '.bilimerge_qk_' + [guid]::NewGuid().ToString('N')
    # 临时目录优先放在源目录旁（同卷→硬链接可用），不行再退 %TEMP%
    foreach ($base in @((Split-Path $dir -Parent), $env:TEMP)) {
        if ([string]::IsNullOrEmpty($base)) { continue }
        $try = Join-Path $base $leaf
        try { [void][IO.Directory]::CreateDirectory($try); $tmp = $try; break } catch { }
    }
    if (-not $tmp) { $res.Log = '无法创建临时目录'; return $res }

    try {
        $files = @(Get-ChildItem -LiteralPath $dir -File -Force -ErrorAction SilentlyContinue)
        $inis = @($files | Where-Object { $_.Extension -eq '.inis' })
        $ext = 'ts'
        if ($inis.Count -gt 0) {
            Copy-Item -LiteralPath $inis[0].FullName -Destination (Join-Path $tmp 'init.mp4') -Force
            $ext = 'm4s'
        }
        $keyFile = @($files | Where-Object { $_.Extension -eq '.key' })
        if ($keyFile.Count -gt 0) {
            Copy-Item -LiteralPath $keyFile[0].FullName -Destination (Join-Path $tmp 'key.bin') -Force
        }

        $nums = @($files | Where-Object { $_.Name -cmatch '^[0-9]+$' } |
                  Sort-Object -Property @{ Expression = { [long]$_.Name } })
        if ($nums.Count -eq 0) { $res.Code = 3; $res.Log = '没有数字命名的分片'; return $res }

        # 原播放列表里若写了 IV，沿用它（不给 IV 时 ffmpeg 用分片序号当 IV）
        $iv = ''
        foreach ($f in $files) {
            if ($f.Name -cmatch '^[0-9]+$') { continue }
            if ($f.Extension -eq '.key' -or $f.Extension -eq '.inis') { continue }
            if ($f.Length -gt 2097152) { continue }
            $head = ''
            try { $head = [IO.File]::ReadAllText($f.FullName) } catch { continue }
            if (-not $head.StartsWith('#EXTM3U')) { continue }
            $m = [regex]::Match($head, '#EXT-X-KEY[^\r\n]*?IV=(0x[0-9A-Fa-f]+)')
            if ($m.Success) { $iv = $m.Groups[1].Value }
            break
        }

        $sb = New-Object System.Text.StringBuilder
        [void]$sb.Append("#EXTM3U`n#EXT-X-VERSION:7`n#EXT-X-TARGETDURATION:10`n#EXT-X-MEDIA-SEQUENCE:0`n")
        if ($inis.Count -gt 0) { [void]$sb.Append("#EXT-X-MAP:URI=`"init.mp4`"`n") }
        if ($keyFile.Count -gt 0) {
            if ($iv) { [void]$sb.Append("#EXT-X-KEY:METHOD=AES-128,URI=`"key.bin`",IV=$iv`n") }
            else     { [void]$sb.Append("#EXT-X-KEY:METHOD=AES-128,URI=`"key.bin`"`n") }
        }

        $mode = ''
        $i = 0
        foreach ($n in $nums) {
            $segName = 'seg{0:D5}.{1}' -f $i, $ext
            $how = New-SegLink -target $n.FullName -link (Join-Path $tmp $segName)
            if (-not $how) { $res.Code = 4; $res.Log = '无法为分片建立链接或复制'; return $res }
            if ($mode -eq '') { $mode = $how }
            [void]$sb.Append("#EXTINF:5,`n$segName`n")
            $i++
        }
        [void]$sb.Append("#EXT-X-ENDLIST`n")
        [IO.File]::WriteAllText((Join-Path $tmp 'p.m3u8'), $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))

        $argv = @('-hide_banner','-y','-loglevel','error',
                  '-allowed_extensions','ALL',
                  '-allowed_segment_extensions','ALL',
                  '-protocol_whitelist','file,data,crypto',
                  '-i',(Join-Path $tmp 'p.m3u8'),'-c','copy')
        if ($tagArgs) { $argv += $tagArgs }
        $argv += @('-movflags','+faststart',$dest)

        $r = Invoke-Native $ffmpeg $argv
        $res.Code = $r.Code
        $res.Log = $r.Log
        $res.Mode = $mode
        $res.Segs = $nums.Count
        return $res
    } catch {
        $res.Code = 5
        $res.Log = $_.Exception.Message
        return $res
    } finally {
        # 先删链接再删目录，避免误碰源文件
        try {
            Get-ChildItem -LiteralPath $tmp -File -Force -ErrorAction SilentlyContinue |
                Where-Object { $_.LinkType } | Remove-Item -Force -ErrorAction SilentlyContinue
        } catch { }
        try { [IO.Directory]::Delete($tmp, $true) } catch { }
    }
}

# ---------- HLS 合并 ----------
function Merge-Hls([string]$playlist, [string]$dest, [string[]]$tagArgs, [bool]$remote) {
    $wl = 'file,data,crypto'
    if ($remote) { $wl = 'file,http,https,tcp,tls,crypto,data' }
    $argv = @('-hide_banner','-y','-loglevel','error',
              '-allowed_extensions','ALL',
              '-allowed_segment_extensions','ALL',
              '-protocol_whitelist',$wl,
              '-i',$playlist,'-c','copy')
    if ($tagArgs) { $argv += $tagArgs }
    $argv += @('-movflags','+faststart',$dest)
    return Invoke-Native $ffmpeg $argv
}

# 远程 m3u8 交给 yt-dlp（装了才用；失败由调用方回退到 ffmpeg）
function Merge-RemoteYtdlp([string]$url, [string]$dest) {
    if (-not $script:ytdlp) { return $null }
    $ffdir = Split-Path $ffmpeg -Parent
    $argv = @('--no-warnings','--no-playlist','--newline','--no-mtime',
              '--ffmpeg-location',$ffdir,
              '-f','bv*+ba/b/best','--merge-output-format','mp4',
              '-o',$dest,$url)
    $r = Invoke-Native $script:ytdlp $argv
    if ($r.Code -eq 0 -and (Test-Path -LiteralPath $dest)) { return $r }
    # 少数版本会自己补扩展名
    $dir = Split-Path $dest -Parent
    $leafName = Split-Path $dest -Leaf
    $alt = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue |
             Where-Object { $_.Name -like ($leafName + '.*') } | Sort-Object Length -Descending)
    if ($r.Code -eq 0 -and $alt.Count -gt 0) {
        try {
            [IO.File]::Copy($alt[0].FullName, $dest, $true)
            [IO.File]::Delete($alt[0].FullName)
            return $r
        } catch { }
    }
    return $r
}

# ---------- 选目录 ----------
Write-Head "【1/4】选择目录"

function Ask-Dir($prompt, $default) {
    $v = Read-Host ("$prompt" + $(if ($default) { "（直接回车 = $default）" } else { "" }))
    if ([string]::IsNullOrWhiteSpace($v)) { $v = $default }
    if ([string]::IsNullOrWhiteSpace($v)) { return $null }
    return $v.Trim('"').Trim()
}

$inDir = $env:BILI_IN
$isRemoteInput = $false
if ($inDir -match '^(?i)https?://') { $isRemoteInput = $true }

if ([string]::IsNullOrWhiteSpace($inDir)) {
    # 自动在这些位置找：脚本目录、上一级、各子目录、当前目录、下载目录
    $cands = New-Object System.Collections.Generic.List[string]
    foreach ($c in @($env:BILI_DIR, (Split-Path $env:BILI_DIR -Parent), (Get-Location).Path,
                     (Join-Path $env:USERPROFILE 'Downloads'),
                     'C:\ffmpeg\tv.danmaku.bili\download')) {
        if ($c -and (Test-Path -LiteralPath $c)) { $cands.Add($c) }
    }
    foreach ($sub in @(Get-ChildItem -LiteralPath $env:BILI_DIR -Directory -ErrorAction SilentlyContinue)) {
        $cands.Add($sub.FullName)
    }

    Write-Host "正在自动查找缓存目录…" -ForegroundColor Gray
    $best = ''; $bestScore = 0
    foreach ($c in ($cands | Select-Object -Unique)) {
        try {
            $hits = @(Get-ChildItem -LiteralPath $c -Recurse -Depth 5 -File -ErrorAction SilentlyContinue |
                      Where-Object { $_.Name -eq 'entry.json' -or $_.Extension -eq '.m3u8' -or $_.Extension -eq '.ts' })
        } catch { continue }
        if ($hits.Count -eq 0) { continue }
        $e = @($hits | Where-Object { $_.Name -eq 'entry.json' }).Count
        $m = @($hits | Where-Object { $_.Extension -eq '.m3u8' }).Count
        $t2 = @($hits | Where-Object { $_.Extension -eq '.ts' }).Count
        $score = $e * 1000 + $m * 100 + $t2
        Write-Host ("  找到 {0}  （缓存 {1} / m3u8 {2} / ts {3}）" -f $c, $e, $m, $t2) -ForegroundColor DarkGray
        if ($score -gt $bestScore) { $bestScore = $score; $best = $c }
    }
    if ($best) { Write-Host ("建议使用：" + $best) -ForegroundColor Green }

    $inDir = Ask-Dir "输入目录（B站缓存根目录 / 含 *_contents 的目录 / m3u8 的 URL）" $best
    if ($inDir -match '^(?i)https?://') { $isRemoteInput = $true }
}
if (-not $isRemoteInput) {
    if (-not $inDir -or -not (Test-Path -LiteralPath $inDir)) {
        Write-Err "输入目录不存在：$inDir"
        exit 1
    }
    $inDir = (Resolve-Path -LiteralPath $inDir).Path
}

$outDir = $env:BILI_OUT
if ([string]::IsNullOrWhiteSpace($outDir)) {
    # 默认输出到 用户下载目录\video output；不可写就回退到脚本目录
    $dl = (Join-Path $env:USERPROFILE 'Downloads')
    $defOut = if (Test-Path -LiteralPath $dl) { Join-Path $dl 'video output' } else { Join-Path $env:BILI_DIR 'output' }
    try {
        [void][IO.Directory]::CreateDirectory($defOut)
        $probe0 = Join-Path $defOut ('.bilimerge_probe_' + [guid]::NewGuid().ToString('N') + '.tmp')
        [IO.File]::WriteAllBytes($probe0, [byte[]](1))
        Remove-Item -LiteralPath $probe0 -Force
    } catch {
        $defOut = Join-Path $env:BILI_DIR 'output'
        Write-Host ("下载目录不可写，输出默认改为：" + $defOut) -ForegroundColor Yellow
    }
    $outDir = Ask-Dir "输出目录" $defOut
}
if (-not $outDir) { Write-Err "没有指定输出目录。"; exit 1 }

try { [void][IO.Directory]::CreateDirectory($outDir) }
catch { Write-Err ("无法创建输出目录：" + $_.Exception.Message); exit 1 }
$outDir = (Resolve-Path -LiteralPath $outDir).Path

try {
    $probe = Join-Path $outDir ('.bilimerge_probe_' + [guid]::NewGuid().ToString('N') + '.tmp')
    [IO.File]::WriteAllBytes($probe, [byte[]](1))
    Remove-Item -LiteralPath $probe -Force
} catch {
    Write-Err ("输出目录不可写：" + $outDir)
    Write-Err ("原因：" + $_.Exception.Message)
    Write-Host "换个有写权限的目录，或检查杀毒软件是否拦截。" -ForegroundColor Yellow
    exit 1
}

Write-Host ("输入 : " + $inDir) -ForegroundColor Gray
Write-Host ("输出 : " + $outDir) -ForegroundColor Gray

# ---------- 扫描 ----------
Write-Head "【2/4】扫描缓存"

$items = New-Object System.Collections.ArrayList
$noEntry = 0
$badM3u8 = 0
$masterM3u8 = 0

if ($isRemoteInput) {
    $url = $inDir
    $raw = ($url -split '[?#]')[0]
    $title = [IO.Path]::GetFileNameWithoutExtension($raw)
    if ([string]::IsNullOrWhiteSpace($title)) { $title = 'remote' }
    [void]$items.Add([pscustomobject]@{
        Aid = 0; Cid = 0; Title = $title; Video = $url; Audio = $null
        Size = 0; Kind = 'hls'; Remote = $true
    })
    Write-Host "输入是远程 m3u8：按 1 个条目处理。" -ForegroundColor Yellow
} else {
    $dirs = @(Get-ChildItem -LiteralPath $inDir -Recurse -Directory -ErrorAction SilentlyContinue |
              Where-Object { $_.Name -like 'c_*' })

    if ($dirs.Count -eq 0) {
        # 不是 B站缓存结构：把里面的 m3u8 和夸克 *_contents 目录当成条目
        Write-Host "没找到 c_* 缓存目录，改按 m3u8 播放列表 / 夸克 *_contents 分片目录处理。" -ForegroundColor Yellow

        foreach ($pl in @(Get-ChildItem -LiteralPath $inDir -Recurse -File -Filter '*.m3u8' -ErrorAction SilentlyContinue |
                          Sort-Object FullName)) {
            $k = Get-M3u8Kind $pl.FullName
            if ($k -eq 'ok') {
                $isRemote = Test-RemoteHls $pl.FullName
                [void]$items.Add([pscustomobject]@{
                    Aid = 0; Cid = 0; Title = $pl.BaseName; Video = $pl.FullName; Audio = $null
                    Size = (Get-HlsSize $pl.FullName); Kind = 'hls'; Remote = $isRemote
                })
            } elseif ($k -eq 'master') {
                $masterM3u8++
            } else {
                $badM3u8++
            }
        }

        $qdirs = New-Object System.Collections.ArrayList
        if (Test-QuarkDir $inDir) { [void]$qdirs.Add((Get-Item -LiteralPath $inDir)) }
        foreach ($qd in @(Get-ChildItem -LiteralPath $inDir -Recurse -Directory -ErrorAction SilentlyContinue |
                          Where-Object { $_.Name -like '*_contents' } | Sort-Object FullName)) {
            if (Test-QuarkDir $qd.FullName) { [void]$qdirs.Add($qd) }
        }
        foreach ($qd in $qdirs) {
            $base = $qd.Name
            if ($base.EndsWith('_contents', [StringComparison]::OrdinalIgnoreCase)) { $base = $base.Substring(0, $base.Length - 9) }
            if ($base.EndsWith('.vdat', [StringComparison]::OrdinalIgnoreCase)) { $base = $base.Substring(0, $base.Length - 5) }
            if ($base.EndsWith('.m3u8', [StringComparison]::OrdinalIgnoreCase)) { $base = $base.Substring(0, $base.Length - 5) }
            [void]$items.Add([pscustomobject]@{
                Aid = 0; Cid = 0; Title = $base; Video = $qd.FullName; Audio = $null
                Size = (Get-QuarkSize $qd.FullName); Kind = 'quark'; Remote = $false
            })
        }
    } else {
        foreach ($d in $dirs) {
            $entry = Join-Path $d.FullName 'entry.json'
            if (-not (Test-Path -LiteralPath $entry)) { $noEntry++; continue }

            $best = $null; $bestSize = -1
            foreach ($sub in @(Get-ChildItem -LiteralPath $d.FullName -Directory -ErrorAction SilentlyContinue)) {
                $v = Join-Path $sub.FullName 'video.m4s'
                if (-not (Test-Path -LiteralPath $v)) { continue }
                $sz = (Get-Item -LiteralPath $v).Length
                if ($sz -gt $bestSize) { $bestSize = $sz; $best = $sub.FullName }
            }

            $kind = 'm4s'
            $videoPath = $null
            $audio = $null
            $size = 0
            $remote = $false
            if ($best) {
                $videoPath = Join-Path $best 'video.m4s'
                $a = Join-Path $best 'audio.m4s'
                if (Test-Path -LiteralPath $a) {
                    $audio = $a
                    $size = $bestSize + (Get-Item -LiteralPath $a).Length
                } else {
                    $size = $bestSize
                }
            } else {
                # 没有 m4s，退回 HLS：只接受真正的分片列表
                $pl = $null
                foreach ($f in @(Get-ChildItem -LiteralPath $d.FullName -Recurse -File -Filter '*.m3u8' -ErrorAction SilentlyContinue |
                                 Sort-Object FullName)) {
                    $k = Get-M3u8Kind $f.FullName
                    if ($k -eq 'ok') { $pl = $f.FullName; break }
                    elseif ($k -eq 'master') { $masterM3u8++ } else { $badM3u8++ }
                }
                if (-not $pl) { continue }
                $kind = 'hls'
                $videoPath = $pl
                $remote = Test-RemoteHls $pl
                $size = Get-HlsSize $pl
            }

            $title = ''
            try { $j = Get-Content -LiteralPath $entry -Raw -Encoding UTF8 | ConvertFrom-Json } catch { continue }
            if ($null -ne $j.title) { $title = [string]$j.title }

            $aid = 0; $cid = 0
            try { if ($j.avid) { $aid = [long]$j.avid } } catch { }
            try { if ($j.page_data -and $j.page_data.cid) { $cid = [long]$j.page_data.cid } } catch { }

            [void]$items.Add([pscustomobject]@{
                Aid = $aid; Cid = $cid; Title = $title; Video = $videoPath; Audio = $audio
                Size = $size; Kind = $kind; Remote = $remote
            })
        }
    }
}

# B站缓存按 aid/cid 排；HLS/夸克条目排在后面，按路径排
$items = @($items | Sort-Object -Property @(
    @{ Expression = { if ($_.Kind -eq 'm4s') { 0 } else { 1 } } },
    @{ Expression = { [long]$_.Aid } },
    @{ Expression = { [long]$_.Cid } },
    @{ Expression = { [string]$_.Video } }
))
if ($items.Count -eq 0) { Write-Err "没有可处理的条目。"; exit 1 }
$total = $items.Count

$width = 3
if ($total -lt 100) { $width = 2 }

$skipParts = @()
if ($noEntry -gt 0) { $skipParts += "$noEntry 个缺 entry.json 的目录" }
if ($badM3u8 -gt 0) { $skipParts += "$badM3u8 个无效或空的 m3u8" }
if ($masterM3u8 -gt 0) { $skipParts += "$masterM3u8 个主播放列表" }
$msg = "找到 $total 条可合并的条目"
if ($skipParts.Count -gt 0) { $msg = $msg + "（跳过 " + ($skipParts -join '、') + "）" }
Write-Ok $msg

$totalBytes = ($items | Measure-Object -Property Size -Sum).Sum
if ($totalBytes -ge 1GB) {
    Write-Host ("合计约 {0:N2} GB。" -f ($totalBytes / 1GB)) -ForegroundColor Gray
} else {
    Write-Host ("合计约 {0:N1} MB。" -f ($totalBytes / 1MB)) -ForegroundColor Gray
}

# ---------- 选择 ----------
Write-Head "【3/4】选择要合并的条目"

function Format-Line($i, $it) {
    $t = $it.Title
    if ($null -eq $t) { $t = '' }
    if ($it.Kind -eq 'hls') { $t = '[M3U8] ' + $t }
    elseif ($it.Kind -eq 'quark') { $t = '[夸克] ' + $t }
    if ($t.Length -gt 36) { $t = $t.Substring(0, 36) + '…' }
    $mb = $it.Size / 1MB
    return ("  {0}  {1,-38} {2,8:N1} MB" -f $i.ToString("D$width"), $t, $mb)
}

function Show-List {
    for ($k = 0; $k -lt $total; $k++) {
        Write-Host (Format-Line ($k + 1) $items[$k])
    }
}

# 解析选择表达式：支持 a/all/*、n/none、1,3,5-10
function Parse-Selection([string]$expr) {
    $set = New-Object 'System.Collections.Generic.HashSet[int]'
    $e = $expr.Trim()
    if ($e -eq '' -or $e -cmatch '^(a|A|all|ALL|\*)$') {
        for ($k = 1; $k -le $total; $k++) { [void]$set.Add($k) }
        return ,$set
    }
    if ($e -cmatch '^(n|N|none|NONE)$') { return ,$set }

    foreach ($part in ($e -split '[,\s]+')) {
        $p = $part.Trim()
        if ($p -eq '') { continue }
        if ($p -match '^(\d+)-(\d+)$') {
            $a = [int]$Matches[1]; $b = [int]$Matches[2]
            if ($a -gt $b) { $tmp = $a; $a = $b; $b = $tmp }
            for ($k = $a; $k -le $b; $k++) {
                if ($k -ge 1 -and $k -le $total) { [void]$set.Add($k) }
            }
        } elseif ($p -match '^\d+$') {
            $k = [int]$p
            if ($k -ge 1 -and $k -le $total) { [void]$set.Add($k) }
        }
    }
    return ,$set
}

$selExpr = $env:BILI_SEL
$selected = New-Object 'System.Collections.Generic.List[int]'

if (-not [string]::IsNullOrWhiteSpace($selExpr)) {
    # 兼容老用法：纯数字 = 前 N 个
    $e = $selExpr.Trim()
    if ($e -match '^\d+$' -and [int]$e -ge 1) {
        $e = "1-" + $e
    }
    $set = Parse-Selection $e
    foreach ($k in ($set | Sort-Object)) { $selected.Add($k) }
    Write-Host ("按参数选择：{0}" -f $selExpr) -ForegroundColor Gray
} else {
    Show-List
    Write-Host ""
    Write-Host "  输入序号选择，例如： 1-10,15,20-30" -ForegroundColor Gray
    Write-Host "  a = 全选    n = 全不选    l = 重新列出    q = 退出" -ForegroundColor Gray

    while ($true) {
        $ans = Read-Host ("请选择（回车 = 全选 {0} 条）" -f $total)
        if ([string]::IsNullOrWhiteSpace($ans)) {
            $ans = 'a'
        }
        $e = $ans.Trim()
        if ($e -cmatch '^(q|Q|quit|QUIT)$') { Write-Host "已取消。"; exit 0 }
        if ($e -cmatch '^(l|L|list|LIST)$') { Show-List; continue }

        $set = Parse-Selection $e
        if ($set.Count -eq 0) {
            if ($e -cmatch '^(n|N|none|NONE)$') {
                Write-Warn2 "你选择了「全不选」，没有要处理的内容。"
                exit 0
            }
            Write-Warn2 "没解析出有效的序号，请重新输入（例如 1-5,8,12-20）。"
            continue
        }
        foreach ($k in ($set | Sort-Object)) { $selected.Add($k) }
        break
    }
}

if ($selected.Count -eq 0) {
    Write-Warn2 "没有选中任何条目。"
    exit 0
}

# 汇总
$selItems = New-Object System.Collections.ArrayList
$selBytes = 0L
foreach ($k in $selected) {
    $it = $items[$k - 1]
    [void]$selItems.Add([pscustomobject]@{ Idx = $k; Item = $it })
    $selBytes += $it.Size
}
$selText = if ($selBytes -ge 1GB) { "{0:N2} GB" -f ($selBytes / 1GB) } else { "{0:N1} MB" -f ($selBytes / 1MB) }
Write-Ok ("已选择 {0} / {1} 条，约 {2}。" -f $selected.Count, $total, $selText)

# 交互模式下再确认一次
if ([string]::IsNullOrWhiteSpace($selExpr)) {
    $yes = Read-Host "开始合并？(Y/n)"
    if ($yes -and $yes.Trim().ToLower() -eq 'n') { Write-Host "已取消。"; exit 0 }
}

# ---------- 合并 ----------
Write-Head "【4/4】开始合并"

function ConvertTo-SafeName([string]$s) {
    if ([string]::IsNullOrWhiteSpace($s)) { return 'untitled' }
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $s.ToCharArray()) {
        if ([int]$ch -lt 32 -or "\\/:*?`"<>|".Contains([string]$ch)) { [void]$sb.Append(' ') }
        else { [void]$sb.Append($ch) }
    }
    $r = $sb.ToString()
    while ($r.Contains('  ')) { $r = $r.Replace('  ', ' ') }
    $r = $r.Trim().TrimEnd('.', ' ')
    if ($r.Length -gt 120) { $r = $r.Substring(0, 120).TrimEnd('.', ' ') }
    if ($r.Length -eq 0) { return 'untitled' }
    return $r
}

function Get-Tag([string]$video) {
    if (-not $ffprobe) { return $null }
    try {
        $r = Invoke-Native $ffprobe @('-hide_banner','-v','error','-select_streams','v:0',
                                      '-show_entries','stream=codec_name',
                                      '-of','default=noprint_wrappers=1:nokey=1',$video)
        $c = (($r.Out -split "`r?`n") | Where-Object { $_.Trim() -ne '' } | Select-Object -First 1)
        if ($c) { $c = $c.Trim() }
        switch ($c) {
            'hevc' { return 'hvc1' }
            'h264' { return 'avc1' }
            'av1'  { return 'av01' }
            'vp9'  { return 'vp09' }
        }
    } catch { }
    return $null
}

$ok = 0; $skip = 0; $fail = 0; $perm = 0; $streak = 0
$sw = [Diagnostics.Stopwatch]::StartNew()
$done = 0

foreach ($s in $selItems) {
    $done++
    $it = $s.Item
    $num = $s.Idx.ToString("D$width")
    $name = (ConvertTo-SafeName $it.Title) + '_' + $num + '.mp4'
    $dest = Join-Path $outDir $name
    $tag = "[$num/$total]"

    if (Test-Path -LiteralPath $dest) {
        Write-Host ("{0} 跳过（已存在） {1}" -f $tag, $name) -ForegroundColor DarkGray
        $skip++
        continue
    }

    $code = 1
    $logText = ''
    $tagArgs = @()
    $ctag = $null

    if ($it.Kind -eq 'quark') {
        # 夸克：不探编码（源是加密/无扩展名分片，ffprobe 直接读不了）
        $qr = Merge-Quark $it.Video $dest $null
        $code = $qr.Code
        $logText = $qr.Log
        if ($qr.Mode) {
            switch ($qr.Mode) {
                'symlink'  { Write-Host ("    分片已用符号链接接入（{0} 段）" -f $qr.Segs) -ForegroundColor DarkGray }
                'hardlink' { Write-Host ("    分片已用硬链接接入（{0} 段）" -f $qr.Segs) -ForegroundColor DarkGray }
                'copy'     { Write-Host ("    符号链接/硬链接不可用，已复制分片（{0} 段）" -f $qr.Segs) -ForegroundColor DarkGray }
            }
        }
    } elseif ($it.Kind -eq 'hls') {
        $remote = [bool]$it.Remote
        # 本地播放列表才探编码；远程 URL 探一次要联网，跳过（标签不是必需）
        if (-not ($it.Video -match '^(?i)https?://')) {
            $ctag = Get-Tag $it.Video
            if ($ctag) { $tagArgs = @('-tag:v', $ctag) }
        }
        $usedYtdlp = $false
        if ($remote -and $script:ytdlp -and $it.Video -match '^(?i)https?://') {
            Write-Host "    远程 m3u8，先交给 yt-dlp…" -ForegroundColor DarkGray
            $yr = Merge-RemoteYtdlp $it.Video $dest
            if ($yr -and $yr.Code -eq 0 -and (Test-Path -LiteralPath $dest)) {
                $code = 0; $logText = $yr.Log; $usedYtdlp = $true
            } else {
                Write-Host "    yt-dlp 没成功，回退 ffmpeg 直连。" -ForegroundColor Yellow
                if ($yr) { $logText = $yr.Log }
            }
        }
        if (-not $usedYtdlp) {
            $r = Merge-Hls $it.Video $dest $tagArgs $remote
            $code = $r.Code
            $logText = $logText + $r.Log
        }
    } else {
        $ctag = Get-Tag $it.Video
        if ($ctag) { $tagArgs = @('-tag:v', $ctag) }
        $argv = @('-hide_banner','-y','-loglevel','error','-i',$it.Video)
        if ($it.Audio) { $argv += @('-i',$it.Audio,'-map','0:v:0','-map','1:a:0') }
        else           { $argv += @('-map','0:v:0') }
        $argv += @('-c','copy')
        if ($tagArgs) { $argv += $tagArgs }
        $argv += @('-movflags','+faststart',$dest)
        $r = Invoke-Native $ffmpeg $argv
        $code = $r.Code
        $logText = $r.Log
    }

    if ($code -ne 0 -or -not (Test-Path -LiteralPath $dest)) {
        $fail++
        if ($logText -match '(?i)Permission denied|Access is denied|拒绝访问|访问被拒绝') {
            $perm++; $streak++
            Write-Err ("{0} 失败（无写入权限） {1}" -f $tag, $name)
            if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Force -ErrorAction SilentlyContinue }
            if ($streak -ge 3) {
                Write-Err "连续 3 个文件都因无写入权限失败，已停止。请检查输出目录权限或杀毒软件。"
                break
            }
        } else {
            $streak = 0
            $lines = @($logText -split "`r?`n" | Where-Object { $_.Trim() -ne '' })
            $brief = ($lines | Select-Object -Last 2) -join ' | '
            Write-Err ("{0} 失败 {1}  {2}" -f $tag, $name, $brief)
            if ($it.Kind -eq 'hls') { Show-M3u8Failure $it.Video $logText }
            elseif ($it.Kind -eq 'quark') {
                Write-Dim "    夸克分片没能合并：0.key 与分片不匹配、分片缺失，或分片不是完整的数字序列。"
                Write-Dim "    先用同名 .m3u8 或原下载工具确认文件是否下载完整。"
            }
            if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Force -ErrorAction SilentlyContinue }
        }
        continue
    }

    $streak = 0
    $ok++
    $mb = (Get-Item -LiteralPath $dest).Length / 1MB
    Write-Host ("{0} 完成 {1}  ({2:N1} MB)" -f $tag, $name, $mb) -ForegroundColor Green
    Write-Progress -Activity "合并中" -Status "$done / $($selItems.Count)" -PercentComplete (($done * 100) / $selItems.Count)
}

$sw.Stop()
Write-Progress -Activity "合并中" -Completed

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
$summary = "结束：成功 $ok / 跳过 $skip / 失败 $fail / 用时 {0:N0} 秒" -f $sw.Elapsed.TotalSeconds
if ($fail -eq 0) { Write-Ok $summary } else { Write-Warn2 $summary }
Write-Host ("输出目录：" + $outDir) -ForegroundColor Gray
Write-Host "============================================================" -ForegroundColor Cyan

if ($perm -gt 0) {
    Write-Err ("其中 $perm 个文件因无写入权限失败。")
    exit 1
}
if ($fail -gt 0) { exit 1 }
exit 0
