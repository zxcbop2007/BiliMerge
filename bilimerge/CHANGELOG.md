# 更新日志

版本号按组件走（Windows 命令行 / 图形版 / Via 脚本各自迭代），下面按日期记录。

## 2026-12-04

### Via 油猴脚本 v1.5

- 新增**写盘阶段**的不确定进度条（条纹滚动 + 计时 + 已写大小 + 「写完了」确认）：
  浏览器下载没有进度 API，只能这样提示"还在动"。
- 合并阶段的进度条改成 14px 渐变条，显示 `百分比 / 段数 / 已下大小 / 速度 / 剩余时间`。
- 进度状态挂在 `job` 上：页面重绘、面板关掉再打开都不会归零。
- 标题栏加「列表」，可随时回链接列表（下载中拦下）。
- 修复：面板重绘会把进度条和"开始下载"按钮冲掉的 bug。

### Via 油猴脚本 v1.4

- 新增实时进度条（百分比 / 段数 / 大小 / 速度 / ETA）。

### Via 油猴脚本 v1.3

- 保存流程重做：Blob 只创建一次、链接常驻，「重新保存」不再重新下载；
- 去掉 120 秒自动 `revokeObjectURL`（大文件保存会因此半路失败）；
- 「浏览器打开」加二次确认；新增「分享到…」绕过浏览器下载器。

### Via 油猴脚本 v1.2

- 面板改用 `<dialog>.showModal()` 顶层渲染 + 整页 inert，广告层压不住也点不到；
- 面板内 `click/touch/pointer/wheel` 事件在面板边界截停，不再触发页面广告的 document 监听；
- 关面板：右上角 ×、点遮罩、返回键。

### Via 油猴脚本 v1.1

- 悬浮按钮 46px → 72px，可拖动、松手吸附左右边、位置记忆（`localStorage`）；
- 每 3 秒把自己重插到 `<html>` 末尾，压过同样用最大 z-index 的广告层；
- 按钮上的点击事件全部拦截，避免误触底下广告；
- 面板里加「重置按钮位置」。

### Via 油猴脚本 v1.0

- 首个版本：嗅探 m3u8（XHR/fetch hook + performance + DOM）、主/媒体列表解析、
  AES-128 解密（WebCrypto + 纯 JS 兜底）、分片并发下载合并、Blob 保存。

## 2026-12-03

### Windows 命令行版 v1.6 / 图形版 v1.6

与 `bilimerge.sh` 1.6 逻辑对齐：

- **m3u8 校验**：`missing / empty / bad / master / ok` 五种判定，扫描阶段跳过坏文件并计数；
- **HLS 参数**：`-allowed_extensions ALL`、`-allowed_segment_extensions ALL`、
  `-protocol_whitelist`（本地 `file,data,crypto`；远程再放开 http/tls）；
- **夸克 `*_contents`**：数字分片 + `0.key`(AES-128) / `0.inis`(fMP4 → `#EXT-X-MAP`)，
  临时目录补扩展名，三级回退 **符号链接 → 硬链接 → 复制**，沿用原列表 IV；
- **远程 m3u8**：输入可直接是网址；有 yt-dlp 先交给它，失败回退 ffmpeg；`BILI_YTDLP=0` 关闭；
- 图形版另修了一个 P/Invoke 坑：`CreateSymbolicLink` 返回 1 字节 BOOLEAN，
  用 `bool` 编组会把失败读成成功（段文件不存在、ffmpeg 报 Invalid data），
  改成 `[return: MarshalAs(UnmanagedType.U1)]` + `File.Exists` 双校验。

用 4 个真实目录验证：与 `.sh` 产物逐字节一致（MD5 相同），时长与源播放列表误差 ≤ 0.08 s。

### 手机版 v1.6

- m3u8 校验、HLS 参数、夸克 `*_contents` 支持（详见 `cli/bilimerge.sh`）。

## 更早

- v1.5：图形版支持 m3u8；夸克 `*_contents` 支持进入 `.sh`。
- v1.4：输出目录写探针 + 连续 3 次权限失败自动停止。
- v1.3：修「打开输出目录」导致的 explorer.exe 0xc0000142。
