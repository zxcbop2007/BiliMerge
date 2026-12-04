# BiliMerge · B站缓存合并工具 & Via M3U8 下载器

把 **B 站缓存 / m3u8(HLS) / 夸克 `*_contents` 分片** 无损封装成普通 mp4，外加一个 **安卓 Via 浏览器的 m3u8 嗅探下载脚本**。

全程 `-c copy`，不重新编码 —— 画质音质零损失，速度快。

> BiliMerge: losslessly remux Bilibili cache, HLS/m3u8 playlists and Quark `*_contents` fragments into plain MP4 — plus a Via-browser userscript that sniffs and downloads m3u8 videos on Android.

![platform](https://img.shields.io/badge/platform-Windows%20%7C%20Android%20%7C%20Linux-1a73e8?style=flat-square)
![license](https://img.shields.io/badge/license-MIT-2e9e4f?style=flat-square)
![version](https://img.shields.io/badge/version-v1.6-1a73e8?style=flat-square)
![ffmpeg](https://img.shields.io/badge/ffmpeg-5.0%2B-007808?style=flat-square)

---

## 目录

- [功能一览](#功能一览)
- [界面](#界面)
- [快速开始](#快速开始)
  - [Windows 图形版](#windows-图形版)
  - [Windows 命令行版](#windows-命令行版)
  - [安卓 Via 油猴脚本](#安卓-via-油猴脚本)
  - [Termux / Linux / macOS](#termux--linux--macos)
- [三种输入源](#三种输入源)
- [命令行参数](#命令行参数)
- [常见问题](#常见问题)
- [目录结构](#目录结构)
- [自行编译](#自行编译)
- [免责声明](#免责声明)
- [许可证](#许可证)

---

## 功能一览

| 能力 | Windows 图形版 | Windows 命令行版 | Termux/Linux/macOS | Via 油猴脚本 |
| --- | :---: | :---: | :---: | :---: |
| B 站缓存 `c_*/video.m4s + audio.m4s` | ✅ | ✅ | ✅ | — |
| 本地 m3u8 / HLS（ts、fMP4、AES-128） | ✅ | ✅ | ✅ | ✅ |
| 夸克 `*_contents`（数字分片 + `0.key` / `0.inis`） | ✅ | ✅ | ✅ | — |
| 远程 m3u8 网址 | ✅ | ✅ | — | ✅（浏览器内直接下） |
| 远程网址交给 yt-dlp | ✅ | ✅ | — | — |
| 按编码打 mp4 标签（hvc1/av01/avc1/vp09） | ✅ | ✅ | ✅ | — |
| 勾选/序号选择、断点续跑（同名跳过） | ✅ | ✅ | ✅ | — |
| 实时进度条 | ✅ | ✅ | ✅ | ✅ |
| 免安装（单 exe / 单脚本） | ✅ | ✅ | ✅ | ✅ |

**为什么快**：只做「解封装 + 重新封装」，不解码不编码，CPU 几乎不干活，速度受限于硬盘。
**为什么稳**：m3u8 先校验再合并（空文件、JSON、主播放列表会被跳过并计数）；夸克分片用「符号链接 → 硬链接 → 复制」三级回退补扩展名。

---

## 界面

![GUI 界面](docs/images/gui-preview.png)

> 图形版截图（v1.5，v1.6 界面相同，只多了夸克条目和 yt-dlp 探测）。

Via 脚本的下载面板：

```text
┌──────────────────────────────────────┐
│ 准备下载                    列表  ×  │
│ 分片 619 个 · 约 30:55 · AES-128 · TS│
│ ████████████████░░░░░░  72%          │
│ 72% · 448 / 619 段 · 63.2 MB · 2.1 MB/s · 剩余 1:18 │
│ [开始下载] [取消]                    │
└──────────────────────────────────────┘
```

---

## 快速开始

### Windows 图形版

1. 到 [Releases](../../releases) 下载 `BiliMerge.exe`（或整个压缩包）。
2. 需要有 **ffmpeg**：放到 exe 同目录、或 `C:\ffmpeg\bin`、或在 `PATH` 里；
   程序里也可以点「下载 FFmpeg」自动装，或「指定路径」手选。
3. 双击 `BiliMerge.exe` → 选输入目录 → 点「扫描」→ 勾选 → 「开始合并」。

详细说明见 [`gui/使用说明.txt`](gui/使用说明.txt)。

### Windows 命令行版

```bat
:: 交互式：选目录 + 选条目
cli\bilimerge.bat

:: 直接给目录，条目交互选
cli\bilimerge.bat "D:\B站缓存" "D:\输出"

:: 全自动：全部合并
cli\bilimerge.bat "D:\B站缓存" "D:\输出" all

:: 只合并第 1~10 条和第 15 条
cli\bilimerge.bat "D:\B站缓存" "D:\输出" "1-10,15"

:: 远程 m3u8（装了 yt-dlp 会先交给它）
cli\bilimerge.bat "https://example.com/hls/index.m3u8" "D:\输出" all

:: 只给一个夸克目录也行
cli\bilimerge.bat "D:\Quark\xxx.vdat_contents" "D:\输出" all
```

需要 Windows 自带的 PowerShell 5.1（Win10/11 默认就有）+ ffmpeg。

详细说明见 [`cli/使用说明-命令行.txt`](cli/使用说明-命令行.txt)。

### 安卓 Via 油猴脚本

1. 把 [`via/via-m3u8.user.js`](via/via-m3u8.user.js) 传到手机；
2. Via → 菜单 → 设置 → **脚本** → 新建/导入 → 粘贴全文 → 保存并启用；
3. 回视频页刷新、播放，右下角出现 72px 的「M3U8」按钮（可拖动、自动贴边、位置记忆）；
4. 点按钮 → 解析 → 选清晰度 → 开始下载 → 等浏览器保存。

脚本会自己嗅探 m3u8、解析主列表/分片列表、AES-128 解密、按序合并成一个文件。
详细说明见 [`via/使用说明.txt`](via/使用说明.txt)。

### Termux / Linux / macOS

```bash
pkg install ffmpeg          # Termux；Debian/Ubuntu 用 apt，macOS 用 brew
chmod +x cli/bilimerge.sh
./cli/bilimerge.sh                          # 全自动找目录
./cli/bilimerge.sh "/输入目录" "/输出目录"      # 指定目录
./cli/bilimerge.sh "/输入目录" "/输出目录" "1-10,15"
```

`.sh` 是 POSIX 写法，Termux 的 bash、iSH 的 ash、Linux 的 dash 都能跑。

---

## 三种输入源

### 1. B 站缓存

```text
download/
  12345678/
    c_987654321/
      entry.json           ← 标题、avid、cid
      64/
        video.m4s
        audio.m4s
```

自动递归找所有 `c_*` 目录，按 `avid + cid` 排序编号，标题取 `entry.json`。
没有 `audio.m4s` 的（纯伴奏/学唱类）会自动只封视频轨。

### 2. m3u8 / HLS

```text
某个目录/
  index.m3u8
  seg0.ts seg1.ts ...      （或 .m4s；加密时还有 key 文件）
```

- 扫描阶段先校验：没有 `#EXTM3U` 的、0 字节的、主播放列表（`#EXT-X-STREAM-INF`）会被跳过并计数；
- 合并参数固定带 `-allowed_extensions ALL`、`-allowed_segment_extensions ALL`、`-protocol_whitelist`；
- 支持 `#EXT-X-KEY`（AES-128，本地或远程 key）、`#EXT-X-MAP`（fMP4）、`#EXT-X-BYTERANGE`。

### 3. 夸克 / Quark `*_contents`

```text
1118945519.vdat_contents/
  0 1 2 3 ...        ← 无扩展名的数字分片
  0.key              ← 16 字节 AES-128 密钥
  964223fa...e6      ← 原播放列表（里面是远程 URL，不能直接用）
```

程序会：临时目录里给分片补 `.ts`/`.m4s` 扩展名（**符号链接 → 硬链接 → 复制**三级回退）→ 自己生成一份本地播放列表 → 交给 ffmpeg 解密合并 → 删临时目录。
有 `0.inis` 时按 fMP4 的 `#EXT-X-MAP` 处理；原列表写了 `IV=0x...` 会沿用。

---

## 命令行参数

```text
bilimerge.bat "输入目录或 m3u8 网址" "输出目录" [选择表达式]
```

| 参数 | 说明 |
| --- | --- |
| 第 1 个 | 输入目录（B站缓存根目录 / 含 `*_contents` 的目录 / m3u8 网址） |
| 第 2 个 | 输出目录，省略则交互输入 |
| 第 3 个 | 选择表达式：`all`、`n`、`1-10`、`1,3,5-9`；省略则交互选 |

输出命名：`标题_序号.mp4`（<100 条两位补零）；已存在的同名文件自动跳过。

环境变量（都可省略）：

| 变量 | 作用 |
| --- | --- |
| `BILI_LINK_MODE=hardlink\|copy` | 夸克分片强制用硬链接/复制，跳过符号链接（调试用） |
| `BILI_YTDLP=0` | 禁用 yt-dlp |
| `BILI_YTDLP=D:\yt-dlp.exe` | 指定 yt-dlp 路径 |

图形版还有无界面模式：

```bat
BiliMerge.exe --run "输入目录" "输出目录" 0   :: 0 = 全部
type headless.txt
```

---

## 常见问题

**Q：输出比源文件小 / 大，正常吗？**
TS 源封装成 MP4 会小 3%~4%（去掉 TS 包头）；fMP4 源会大 0.1%~0.2%（MP4 索引）。都正常。

**Q：会重新编码吗？画质会掉吗？**
不会。全程 `-c copy`，只是换容器。

**Q：夸克目录合并失败？**
常见原因：分片不是从 0 开始的完整数字序列（没下完）、目录里没有 `0.key` 但分片是加密的、`0.key` 和分片不是同一次下载的。补全后重跑即可。

**Q：Via 脚本下载完为什么还要等？**
脚本的活在"合并完成"就结束了，剩下的写盘是浏览器下载器在做；这段没有进度 API，只能看浏览器的下载通知。急可以点「分享到…」走系统保存。

**Q：支持 DRM 吗？**
不支持。Widevine / SAMPLE-AES 需要密钥，前端脚本无解。

**Q：手机能跑 Windows 版吗？**
不能。手机用 `.sh`（Termux）或 Via 脚本。

---

## 目录结构

```text
.
├── cli/                      # 命令行版
│   ├── bilimerge.bat         #   Windows（PowerShell 段内嵌）
│   ├── bilimerge.sh          #   Termux / Linux / macOS
│   └── 使用说明-命令行.txt
├── gui/                      # 图形版
│   ├── BiliMerge.cs          #   源码（.NET Framework 4.x，单文件）
│   ├── BiliMerge.exe         #   已编译，可直接用
│   └── 使用说明.txt
├── via/                      # 安卓 Via 油猴脚本
│   ├── via-m3u8.user.js
│   └── 使用说明.txt
├── docs/
│   ├── images/gui-preview.png
│   └── 发布清单.md            # 仓库名/描述/topics/发布步骤
├── build/
│   ├── build-gui.bat         # 一键编译 exe
│   └── build-gui.ps1
├── .github/workflows/build.yml   # 打 tag 自动编译并上传 artifact
├── CHANGELOG.md
└── LICENSE
```

---

## 自行编译

图形版只有**一个 .cs 文件**，用 .NET Framework 自带的 `csc` 即可，不需要 Visual Studio：

```bat
build\build-gui.bat
```

等价于：

```bat
%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe ^
  /target:winexe /codepage:65001 /optimize+ ^
  /reference:System.Windows.Forms.dll /reference:System.Drawing.dll ^
  /reference:System.Web.Extensions.dll ^
  /reference:System.IO.Compression.dll /reference:System.IO.Compression.FileSystem.dll ^
  /out:gui\BiliMerge.exe gui\BiliMerge.cs
```

> `.bat` 是 UTF-8 无 BOM + **CRLF** 行尾，PowerShell 段用 `LastIndexOf('::PSSTART')` 从自身截取，改动时别破坏这两点。

---

## 免责声明

本项目仅用于**备份你自己已经购买/已缓存的内容**，以及学习 FFmpeg 封装与 HLS 协议。
请遵守 B 站、夸克等服务条款和当地版权法，不要用于传播侵权内容。使用风险自负。

---

## 许可证

[MIT](LICENSE) © 2026 zxcbop2007

> 本项目不包含 FFmpeg。FFmpeg 由其各自许可证（LGPL/GPL）约束，请自行下载。
