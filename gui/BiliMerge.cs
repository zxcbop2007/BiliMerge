using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Forms;

namespace BiliMerge
{
    public class Item
    {
        public string Dir;
        public string Title;
        public string Part;
        public long Aid;
        public long Cid;
        public string Video;
        public string Audio;
        public string Kind = "m4s";   // m4s = B站缓存；hls = m3u8 切片；quark = 夸克 *_contents
        public bool Remote;           // 播放列表里的分片是 http(s) 地址
        public long Size;
        public string Status = "待处理";
    }

    /// <summary>跑外部程序：自己拼参数，避免 stderr 被当成异常，也避免管道死锁。</summary>
    internal static class Proc
    {
        public static bool Run(string exe, string args, out string text, out Process running, out int exitCode)
        {
            text = "";
            running = null;
            exitCode = -1;
            ProcessStartInfo psi = new ProcessStartInfo(exe, args);
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.RedirectStandardError = true;
            psi.RedirectStandardOutput = true;
            try { psi.StandardErrorEncoding = Encoding.UTF8; } catch { }
            try { psi.StandardOutputEncoding = Encoding.UTF8; } catch { }

            Process p = new Process();
            p.StartInfo = psi;
            try
            {
                p.Start();
                running = p;
                Task<string> te = p.StandardError.ReadToEndAsync();
                Task<string> to = p.StandardOutput.ReadToEndAsync();
                p.WaitForExit();
                string se = "";
                string so = "";
                try { se = te.Result; } catch { }
                try { so = to.Result; } catch { }
                exitCode = p.ExitCode;
                text = se + so;
                return exitCode == 0;
            }
            catch (Exception ex)
            {
                text = ex.Message;
                return false;
            }
        }
    }

    /// <summary>与界面无关的核心逻辑，GUI 和命令行共用。</summary>
    public static class Core
    {
        public static string SafeName(string s)
        {
            if (string.IsNullOrEmpty(s)) s = "untitled";
            StringBuilder sb = new StringBuilder();
            foreach (char c in s)
            {
                if (c < 32 || c == '\\' || c == '/' || c == ':' || c == '*' ||
                    c == '?' || c == '"' || c == '<' || c == '>' || c == '|')
                    sb.Append(' ');
                else
                    sb.Append(c);
            }
            string r = sb.ToString();
            while (r.Contains("  ")) r = r.Replace("  ", " ");
            r = r.Trim().TrimEnd('.', ' ');
            if (r.Length > 120) r = r.Substring(0, 120).TrimEnd('.', ' ');
            if (r.Length == 0) r = "untitled";
            return r;
        }

        public static string Short(string s)
        {
            if (string.IsNullOrEmpty(s)) return "";
            s = s.Replace("\r", " ").Replace("\n", " ").Trim();
            while (s.Contains("  ")) s = s.Replace("  ", " ");
            return s.Length > 300 ? s.Substring(s.Length - 300) : s;
        }

        /// <summary>扫描根目录：c_* 缓存 → m4s/HLS；没有 c_* 时按 m3u8 播放列表 + 夸克 *_contents 处理。</summary>
        public static List<Item> Scan(string root, out int missingEntry, out int badM3u8,
                                      out int masterM3u8, out List<string> errors)
        {
            errors = new List<string>();
            missingEntry = 0;
            badM3u8 = 0;
            masterM3u8 = 0;
            List<Item> list = new List<Item>();

            // 输入直接是远程 m3u8 地址：当成一条，交给 yt-dlp 或 ffmpeg
            if (IsUrl(root))
            {
                Item remote = new Item();
                remote.Title = UrlTitle(root);
                remote.Kind = "hls";
                remote.Video = root;
                remote.Remote = true;
                list.Add(remote);
                return list;
            }

            string[] dirs = Directory.GetDirectories(root, "c_*", SearchOption.AllDirectories);

            foreach (string dir in dirs)
            {
                string entry = Path.Combine(dir, "entry.json");
                if (!File.Exists(entry)) { missingEntry++; continue; }
                try
                {
                    Item it = Parse(dir, entry, ref badM3u8, ref masterM3u8);
                    if (it != null) list.Add(it);
                }
                catch (Exception ex)
                {
                    errors.Add(dir + " : " + ex.Message);
                }
            }
            list.Sort(delegate (Item a, Item b)
            {
                int c = a.Aid.CompareTo(b.Aid);
                return c != 0 ? c : a.Cid.CompareTo(b.Cid);
            });

            // 一个 c_* 都没有时：里面的 .m3u8 和夸克 *_contents 目录各算一条
            if (dirs.Length == 0)
            {
                try
                {
                    List<string> files = new List<string>(Directory.GetFiles(root, "*.m3u8", SearchOption.AllDirectories));
                    files.Sort(StringComparer.OrdinalIgnoreCase);
                    foreach (string f in files)
                    {
                        string kind = Hls.Kind(f);
                        if (kind == "ok")
                        {
                            Item it = new Item();
                            it.Dir = Path.GetDirectoryName(f);
                            it.Title = Path.GetFileNameWithoutExtension(f);
                            it.Kind = "hls";
                            it.Video = f;
                            it.Remote = Hls.IsRemote(f);
                            it.Size = Hls.EstimateSize(f);
                            list.Add(it);
                        }
                        else if (kind == "master") masterM3u8++;
                        else badM3u8++;
                    }
                }
                catch (Exception ex)
                {
                    errors.Add("HLS 扫描失败 : " + ex.Message);
                }

                // 夸克等下载器的 *_contents 目录（数字分片 + 0.key / 0.inis）
                try
                {
                    List<string> qdirs = new List<string>();
                    if (Quark.IsQuarkDir(root)) qdirs.Add(Path.GetFullPath(root));
                    foreach (string d in Directory.GetDirectories(root, "*_contents", SearchOption.AllDirectories))
                    {
                        if (Quark.IsQuarkDir(d)) qdirs.Add(d);
                    }
                    qdirs.Sort(StringComparer.OrdinalIgnoreCase);
                    foreach (string qd in qdirs)
                    {
                        Item it = new Item();
                        it.Dir = qd;
                        it.Title = Quark.Title(qd);
                        it.Kind = "quark";
                        it.Video = qd;
                        it.Size = Quark.Size(qd);
                        list.Add(it);
                    }
                }
                catch (Exception ex)
                {
                    errors.Add("夸克分片扫描失败 : " + ex.Message);
                }
            }
            return list;
        }

        public static bool IsUrl(string s)
        {
            if (string.IsNullOrEmpty(s)) return false;
            return s.StartsWith("http://", StringComparison.OrdinalIgnoreCase)
                || s.StartsWith("https://", StringComparison.OrdinalIgnoreCase);
        }

        private static string UrlTitle(string url)
        {
            try
            {
                string raw = url;
                int q = raw.IndexOfAny(new char[] { '?', '#' });
                if (q > 0) raw = raw.Substring(0, q);
                string name = Path.GetFileNameWithoutExtension(raw);
                return string.IsNullOrEmpty(name) ? "remote" : name;
            }
            catch { return "remote"; }
        }

        private static Item Parse(string dir, string entryFile, ref int badM3u8, ref int masterM3u8)
        {
            string json = File.ReadAllText(entryFile, Encoding.UTF8);
            JavaScriptSerializer ser = new JavaScriptSerializer();
            Dictionary<string, object> root = ser.Deserialize<Dictionary<string, object>>(json);

            Item it = new Item();
            it.Dir = dir;
            it.Title = (root.ContainsKey("title") && root["title"] != null) ? Convert.ToString(root["title"]) : "";
            it.Aid = (root.ContainsKey("avid") && root["avid"] != null) ? Convert.ToInt64(root["avid"]) : 0;

            object pdObj;
            if (root.TryGetValue("page_data", out pdObj) && pdObj is Dictionary<string, object>)
            {
                Dictionary<string, object> pd = (Dictionary<string, object>)pdObj;
                object v;
                if (pd.TryGetValue("part", out v) && v != null) it.Part = Convert.ToString(v);
                if (pd.TryGetValue("cid", out v) && v != null) it.Cid = Convert.ToInt64(v);
            }

            long best = -1;
            foreach (string sub in Directory.GetDirectories(dir))
            {
                string vfile = Path.Combine(sub, "video.m4s");
                if (!File.Exists(vfile)) continue;
                long sz = new FileInfo(vfile).Length;
                if (sz > best)
                {
                    best = sz;
                    it.Video = vfile;
                    string afile = Path.Combine(sub, "audio.m4s");
                    it.Audio = File.Exists(afile) ? afile : null;
                    it.Size = sz + (it.Audio != null ? new FileInfo(it.Audio).Length : 0);
                }
            }

            if (it.Video != null)
            {
                it.Kind = "m4s";
                return it;
            }

            // 没有 m4s 时退回 HLS（只接受真正的分片列表）
            string playlist = Hls.FindPlaylist(dir, ref badM3u8, ref masterM3u8);
            if (playlist == null) return null;
            it.Kind = "hls";
            it.Video = playlist;
            it.Audio = null;
            it.Remote = Hls.IsRemote(playlist);
            it.Size = Hls.EstimateSize(playlist);
            return it;
        }

        public static string ProbeCodec(string ffprobePath, string video)
        {
            if (string.IsNullOrEmpty(ffprobePath) || !File.Exists(ffprobePath)) return null;
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo(ffprobePath,
                    "-hide_banner -v error -select_streams v:0 -show_entries stream=codec_name " +
                    "-of default=noprint_wrappers=1:nokey=1 \"" + video + "\"");
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                psi.RedirectStandardOutput = true;
                psi.RedirectStandardError = true;
                using (Process p = Process.Start(psi))
                {
                    string s = p.StandardOutput.ReadToEnd();
                    p.StandardError.ReadToEnd();
                    p.WaitForExit(15000);
                    return s.Trim();
                }
            }
            catch { return null; }
        }

        /// <summary>把一条条目无损封装成 mp4（m4s / HLS / 夸克三种源）。</summary>
        public static bool MergeOne(string ffmpegPath, string ffprobePath, string ytdlpPath, Item it, string dest,
                                    out string errmsg, out Process running, out string note)
        {
            running = null;
            errmsg = "";
            note = "";

            if (it.Kind == "quark")
                return Quark.Merge(ffmpegPath, it.Video, dest, out errmsg, out running, out note);

            bool url = IsUrl(it.Video);
            bool remote = it.Remote || url;

            // 远程地址探一次编码要联网，跳过（标签不是必需的）
            string tag = null;
            if (!(it.Kind == "hls" && remote))
            {
                string codec = ProbeCodec(ffprobePath, it.Video);
                if (codec == "hevc") tag = "hvc1";
                else if (codec == "h264") tag = "avc1";
                else if (codec == "av1") tag = "av01";
                else if (codec == "vp9") tag = "vp09";
            }

            // 远程 m3u8 且装了 yt-dlp：先交给它，失败再回退 ffmpeg
            if (it.Kind == "hls" && url && !string.IsNullOrEmpty(ytdlpPath))
            {
                string yerr;
                Process yrunning;
                if (YtDlp.Download(ytdlpPath, ffmpegPath, it.Video, dest, out yerr, out yrunning))
                {
                    note = "用 yt-dlp 下载远程 m3u8";
                    return File.Exists(dest) && new FileInfo(dest).Length > 0;
                }
                note = "yt-dlp 没成功，回退 ffmpeg 直连";
                errmsg = yerr;
            }

            StringBuilder sb = new StringBuilder();
            sb.Append("-hide_banner -y -loglevel error ");
            if (it.Kind == "hls")
            {
                // m3u8：补扩展名 / 跨目录分片都放行，加密流的 key 也走同一白名单
                string wl = remote ? "file,http,https,tcp,tls,crypto,data" : "file,data,crypto";
                sb.Append("-allowed_extensions ALL ");
                sb.Append("-allowed_segment_extensions ALL ");
                sb.Append("-protocol_whitelist \"").Append(wl).Append("\" ");
                sb.Append("-i \"").Append(it.Video).Append("\" ");
                // 不显式 -map，保留播放列表里的默认音视频
            }
            else
            {
                sb.Append("-i \"").Append(it.Video).Append("\" ");
                if (it.Audio != null)
                {
                    sb.Append("-i \"").Append(it.Audio).Append("\" ");
                    sb.Append("-map 0:v:0 -map 1:a:0 ");
                }
                else sb.Append("-map 0:v:0 ");
            }
            sb.Append("-c copy ");
            if (tag != null) sb.Append("-tag:v ").Append(tag).Append(' ');
            sb.Append("-movflags +faststart ");
            sb.Append('"').Append(dest).Append('"');

            string err;
            int code;
            if (!Proc.Run(ffmpegPath, sb.ToString(), out err, out running, out code))
            {
                errmsg = errmsg.Length > 0 ? errmsg + "\n" + err : err;
                return false;
            }
            return File.Exists(dest) && new FileInfo(dest).Length > 0;
        }

        public static string FindFfmpeg(out string appDirCandidates)
        {
            List<string> cands = new List<string>();
            string app = Application.StartupPath;
            cands.Add(Path.Combine(app, "ffmpeg.exe"));
            cands.Add(Path.Combine(app, "bin", "ffmpeg.exe"));
            cands.Add(Path.Combine(app, "ffmpeg", "bin", "ffmpeg.exe"));
            cands.Add(@"C:\ffmpeg\bin\ffmpeg.exe");
            cands.Add(@"C:\ffmpeg\ffmpeg.exe");

            string pathVar = Environment.GetEnvironmentVariable("PATH");
            if (!string.IsNullOrEmpty(pathVar))
            {
                foreach (string p in pathVar.Split(';'))
                {
                    string d = p.Trim().Trim('"');
                    if (d.Length == 0) continue;
                    try { cands.Add(Path.Combine(d, "ffmpeg.exe")); } catch { }
                }
            }
            appDirCandidates = string.Join(";", cands.ToArray());
            foreach (string c in cands)
            {
                try { if (File.Exists(c)) return c; } catch { }
            }
            return null;
        }

        public static string Version(string ffmpegPath)
        {
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo(ffmpegPath, "-hide_banner -version");
                psi.RedirectStandardOutput = true;
                psi.RedirectStandardError = true;
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                using (Process p = Process.Start(psi))
                {
                    string so = p.StandardOutput.ReadToEnd();
                    p.StandardError.ReadToEnd();
                    if (!p.WaitForExit(8000)) { try { p.Kill(); } catch { } return null; }
                    if (p.ExitCode != 0) return null;
                    string line = so.Split('\n').FirstOrDefault();
                    return line == null ? "ffmpeg" : line.Trim();
                }
            }
            catch { return null; }
        }
    }

    /// <summary>m3u8 / HLS 相关的小工具。</summary>
    public static class Hls
    {
        private static readonly string[] SegExt = { ".ts", ".m4s", ".mp4", ".aac", ".m4a", ".m4v", ".mp3" };

        /// <summary>判断 m3u8 是否可用：ok / master / bad / empty / missing。</summary>
        public static string Kind(string file)
        {
            try
            {
                if (!File.Exists(file)) return "missing";
                if (new FileInfo(file).Length == 0) return "empty";
                string head = ReadHead(file, 4096);
                if (head.IndexOf("#EXTM3U", StringComparison.Ordinal) < 0) return "bad";
                if (head.IndexOf("#EXT-X-STREAM-INF", StringComparison.Ordinal) >= 0) return "master";
                return "ok";
            }
            catch { return "bad"; }
        }

        private static string ReadHead(string file, int n)
        {
            byte[] buf = new byte[n];
            using (FileStream fs = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
            {
                int read = fs.Read(buf, 0, n);
                return Encoding.UTF8.GetString(buf, 0, read);
            }
        }

        /// <summary>主列表（多清晰度索引）不是可合并对象。</summary>
        public static bool IsMasterPlaylist(string file)
        {
            return Kind(file) == "master";
        }

        /// <summary>播放列表里的分片是不是远程地址。</summary>
        public static bool IsRemote(string file)
        {
            try
            {
                if (Core.IsUrl(file)) return true;
                using (StreamReader r = new StreamReader(file, Encoding.UTF8, true))
                {
                    string line;
                    while ((line = r.ReadLine()) != null)
                    {
                        string t = line.Trim();
                        if (t.Length == 0 || t[0] == '#') continue;
                        if (t.IndexOf("://", StringComparison.Ordinal) > 0) return true;
                    }
                }
            }
            catch { }
            return false;
        }

        /// <summary>合并失败后，根据日志给出人话解释。</summary>
        public static string Explain(string file, string log)
        {
            string l = log == null ? "" : log;
            if (l.IndexOf("Invalid data found", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                switch (Kind(file))
                {
                    case "bad": return "这个文件不是有效的 m3u8（开头没有 #EXTM3U）。";
                    case "empty": return "这个文件是空的（0 字节）。";
                    case "master": return "这是主播放列表（多清晰度索引），不能直接合并。";
                    case "missing": return "播放列表文件不存在。";
                    default: return "HLS 解析失败，可能分片格式不受支持或列表被截断。";
                }
            }
            if (l.IndexOf("No such file", StringComparison.OrdinalIgnoreCase) >= 0)
                return "播放列表里引用的分片不存在（可能已被删除或路径变了）。";
            if (File.Exists(file))
            {
                try
                {
                    foreach (string line in File.ReadLines(file))
                    {
                        if (line.IndexOf("#EXT-X-KEY", StringComparison.OrdinalIgnoreCase) < 0) continue;
                        if (line.IndexOf("METHOD=NONE", StringComparison.OrdinalIgnoreCase) >= 0) break;
                        return "该流加密，key 不可用或缺失：" + (line.Length > 90 ? line.Substring(0, 90) : line);
                    }
                }
                catch { }
            }
            return "HLS 合并失败。";
        }

        /// <summary>在目录里找可用播放列表，优先分片体积最大的那个。</summary>
        public static string FindPlaylist(string dir, ref int badM3u8, ref int masterM3u8)
        {
            try
            {
                string[] files = Directory.GetFiles(dir, "*.m3u8", SearchOption.AllDirectories);
                if (files.Length == 0) return null;
                Array.Sort(files, StringComparer.OrdinalIgnoreCase);
                string bestPath = null;
                long bestSize = -1;
                bool anyOk = false;
                foreach (string f in files)
                {
                    string kind = Kind(f);
                    if (kind == "master") { masterM3u8++; continue; }
                    if (kind != "ok") { badM3u8++; continue; }
                    anyOk = true;
                    long sz = EstimateSize(f);
                    if (sz > bestSize) { bestSize = sz; bestPath = f; }
                }
                if (anyOk) return bestPath;
                return null;
            }
            catch { return null; }
        }

        /// <summary>按同目录分片文件总大小估算体积（仅用于显示）。</summary>
        public static long EstimateSize(string playlist)
        {
            try
            {
                string dir = Path.GetDirectoryName(playlist);
                if (string.IsNullOrEmpty(dir) || !Directory.Exists(dir)) return 0;
                long total = 0;
                foreach (string f in Directory.GetFiles(dir))
                {
                    string ext = Path.GetExtension(f).ToLowerInvariant();
                    if (Array.IndexOf(SegExt, ext) >= 0) total += new FileInfo(f).Length;
                }
                return total;
            }
            catch { return 0; }
        }
    }

    /// <summary>
    /// 夸克等下载器的 *_contents 目录：数字分片（0、1、2…）+ 0.key(AES-128) 或 0.inis(fMP4 init)。
    /// 原 .m3u8 里写的是远程 URL，所以要在临时目录里给分片补扩展名，自己生成一份本地播放列表。
    /// </summary>
    public static class Quark
    {
        // 返回类型是 1 字节 BOOLEAN，必须按 U1 编组，否则失败也会被读成 true
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.U1)]
        private static extern bool CreateSymbolicLink(string lpSymlinkFileName, string lpTargetFileName, uint dwFlags);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool CreateHardLink(string lpFileName, string lpExistingFileName, IntPtr lpSecurityAttributes);

        public static bool IsQuarkDir(string dir)
        {
            try
            {
                if (string.IsNullOrEmpty(dir) || !Directory.Exists(dir)) return false;
                string leaf = Path.GetFileName(dir.TrimEnd('\\', '/'));
                if (!leaf.EndsWith("_contents", StringComparison.OrdinalIgnoreCase)) return false;
                foreach (string f in Directory.GetFiles(dir))
                {
                    char c = Path.GetFileName(f)[0];
                    if (c >= '0' && c <= '9') return true;
                }
            }
            catch { }
            return false;
        }

        public static string Title(string dir)
        {
            string leaf = Path.GetFileName(dir.TrimEnd('\\', '/'));
            if (leaf.EndsWith("_contents", StringComparison.OrdinalIgnoreCase))
                leaf = leaf.Substring(0, leaf.Length - 9);
            if (leaf.EndsWith(".vdat", StringComparison.OrdinalIgnoreCase))
                leaf = leaf.Substring(0, leaf.Length - 5);
            if (leaf.EndsWith(".m3u8", StringComparison.OrdinalIgnoreCase))
                leaf = leaf.Substring(0, leaf.Length - 5);
            return leaf;
        }

        public static long Size(string dir)
        {
            long sum = 0;
            try
            {
                foreach (string f in Directory.GetFiles(dir))
                {
                    if (!IsAllDigits(Path.GetFileName(f))) continue;
                    sum += new FileInfo(f).Length;
                }
            }
            catch { }
            return sum;
        }

        private static bool IsAllDigits(string s)
        {
            if (string.IsNullOrEmpty(s)) return false;
            foreach (char c in s) if (c < '0' || c > '9') return false;
            return true;
        }

        private static long NumOf(string path)
        {
            long v;
            if (long.TryParse(Path.GetFileName(path), out v)) return v;
            return 0;
        }

        /// <summary>符号链接 → 硬链接 → 复制，三级回退。</summary>
        private static string MakeLink(string target, string link)
        {
            string forced = Environment.GetEnvironmentVariable("BILI_LINK_MODE");
            bool skipSym = forced == "hardlink" || forced == "copy";
            bool skipHard = forced == "copy";
            if (!skipSym)
            {
                // 0 = 文件符号链接；需要管理员或开发者模式
                if (CreateSymbolicLink(link, target, 0) && File.Exists(link)) return "symlink";
            }
            if (!skipHard)
            {
                if (CreateHardLink(link, target, IntPtr.Zero) && File.Exists(link)) return "hardlink";
            }
            try
            {
                File.Copy(target, link, true);
                return "copy";
            }
            catch { }
            return null;
        }

        public static bool Merge(string ffmpegPath, string dir, string dest,
                                 out string errmsg, out Process running, out string note)
        {
            errmsg = "";
            note = "";
            running = null;
            string tmp = null;
            string leaf = ".bilimerge_qk_" + Guid.NewGuid().ToString("N");
            // 临时目录优先放源目录旁（同卷→硬链接可用），不行再退 %TEMP%
            string[] bases = new string[] { Path.GetDirectoryName(dir.TrimEnd('\\', '/')), Path.GetTempPath() };
            foreach (string b in bases)
            {
                if (string.IsNullOrEmpty(b)) continue;
                try
                {
                    string t = Path.Combine(b, leaf);
                    Directory.CreateDirectory(t);
                    tmp = t;
                    break;
                }
                catch { }
            }
            if (tmp == null) { errmsg = "无法创建临时目录"; return false; }

            try
            {
                string[] files = Directory.GetFiles(dir);
                string inis = null;
                string key = null;
                foreach (string f in files)
                {
                    string e = Path.GetExtension(f).ToLowerInvariant();
                    if (inis == null && e == ".inis") inis = f;
                    if (key == null && e == ".key") key = f;
                }
                string ext = "ts";
                if (inis != null)
                {
                    File.Copy(inis, Path.Combine(tmp, "init.mp4"), true);
                    ext = "m4s";
                }
                if (key != null) File.Copy(key, Path.Combine(tmp, "key.bin"), true);

                List<string> nums = new List<string>();
                foreach (string f in files) if (IsAllDigits(Path.GetFileName(f))) nums.Add(f);
                if (nums.Count == 0) { errmsg = "没有数字命名的分片"; return false; }
                nums.Sort(delegate (string a, string b) { return NumOf(a).CompareTo(NumOf(b)); });

                // 原播放列表里若写了 IV，沿用它（不给 IV 时 ffmpeg 用分片序号当 IV）
                string iv = "";
                foreach (string f in files)
                {
                    string bn = Path.GetFileName(f);
                    if (IsAllDigits(bn)) continue;
                    string e = Path.GetExtension(f).ToLowerInvariant();
                    if (e == ".key" || e == ".inis") continue;
                    try
                    {
                        if (new FileInfo(f).Length > 2 * 1024 * 1024) continue;
                        string txt = File.ReadAllText(f);
                        if (!txt.StartsWith("#EXTM3U", StringComparison.Ordinal)) continue;
                        Match m = Regex.Match(txt, "#EXT-X-KEY[^\\r\\n]*?IV=(0x[0-9A-Fa-f]+)");
                        if (m.Success) iv = m.Groups[1].Value;
                    }
                    catch { }
                    break;
                }

                StringBuilder sb = new StringBuilder();
                sb.Append("#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:10\n#EXT-X-MEDIA-SEQUENCE:0\n");
                if (inis != null) sb.Append("#EXT-X-MAP:URI=\"init.mp4\"\n");
                if (key != null)
                {
                    if (iv.Length > 0)
                        sb.Append("#EXT-X-KEY:METHOD=AES-128,URI=\"key.bin\",IV=").Append(iv).Append('\n');
                    else
                        sb.Append("#EXT-X-KEY:METHOD=AES-128,URI=\"key.bin\"\n");
                }

                string mode = "";
                int idx = 0;
                foreach (string n in nums)
                {
                    string seg = string.Format("seg{0:D5}.{1}", idx, ext);
                    string how = MakeLink(n, Path.Combine(tmp, seg));
                    if (how == null) { errmsg = "无法为分片建立链接或复制"; return false; }
                    if (mode.Length == 0) mode = how;
                    sb.Append("#EXTINF:5,\n").Append(seg).Append('\n');
                    idx++;
                }
                sb.Append("#EXT-X-ENDLIST\n");
                string plist = Path.Combine(tmp, "p.m3u8");
                File.WriteAllText(plist, sb.ToString(), new UTF8Encoding(false));

                string args = "-hide_banner -y -loglevel error " +
                              "-allowed_extensions ALL -allowed_segment_extensions ALL " +
                              "-protocol_whitelist \"file,data,crypto\" " +
                              "-i \"" + plist + "\" -c copy -movflags +faststart \"" + dest + "\"";

                string err;
                int code;
                string text;
                bool ok = Proc.Run(ffmpegPath, args, out text, out running, out code);
                err = text;

                if (mode == "symlink") note = string.Format("分片已用符号链接接入（{0} 段）", nums.Count);
                else if (mode == "hardlink") note = string.Format("分片已用硬链接接入（{0} 段）", nums.Count);
                else note = string.Format("符号链接/硬链接不可用，已复制分片（{0} 段）", nums.Count);

                if (!ok) { errmsg = err; return false; }
                return File.Exists(dest) && new FileInfo(dest).Length > 0;
            }
            catch (Exception ex)
            {
                errmsg = ex.Message;
                return false;
            }
            finally
            {
                // 先删链接再删目录，避免误碰源文件
                try
                {
                    foreach (string f in Directory.GetFiles(tmp))
                    {
                        FileInfo fi = new FileInfo(f);
                        if (fi.Attributes.HasFlag(FileAttributes.ReparsePoint)) { try { File.Delete(f); } catch { } }
                    }
                }
                catch { }
                try { Directory.Delete(tmp, true); } catch { }
            }
        }
    }

    /// <summary>远程 m3u8 可选交给 yt-dlp：装了就用，没装或失败就回退 ffmpeg。</summary>
    public static class YtDlp
    {
        private static bool IsOff(string s)
        {
            if (string.IsNullOrEmpty(s)) return false;
            string v = s.Trim().ToLowerInvariant();
            return v == "0" || v == "off" || v == "no" || v == "false";
        }

        public static string Find(string ffmpegPath)
        {
            List<string> cands = new List<string>();
            string envv = Environment.GetEnvironmentVariable("BILI_YTDLP");
            if (!string.IsNullOrEmpty(envv) && !IsOff(envv)) cands.Add(envv);
            string app = Application.StartupPath;
            cands.Add(Path.Combine(app, "yt-dlp.exe"));
            cands.Add(Path.Combine(app, "bin", "yt-dlp.exe"));
            if (!string.IsNullOrEmpty(ffmpegPath))
            {
                try { cands.Add(Path.Combine(Path.GetDirectoryName(ffmpegPath), "yt-dlp.exe")); } catch { }
            }
            string pathVar = Environment.GetEnvironmentVariable("PATH");
            if (!string.IsNullOrEmpty(pathVar))
            {
                foreach (string p in pathVar.Split(';'))
                {
                    string d = p.Trim().Trim('"');
                    if (d.Length == 0) continue;
                    try { cands.Add(Path.Combine(d, "yt-dlp.exe")); } catch { }
                }
            }
            foreach (string c in cands)
            {
                try { if (File.Exists(c)) return c; } catch { }
            }
            return null;
        }

        public static bool Download(string ytdlp, string ffmpeg, string url, string dest,
                                    out string errmsg, out Process running)
        {
            errmsg = "";
            running = null;
            string ffdir = "";
            try { ffdir = Path.GetDirectoryName(ffmpeg); } catch { }
            string args = "--no-warnings --no-playlist --newline --no-mtime " +
                          "--ffmpeg-location \"" + ffdir + "\" " +
                          "-f \"bv*+ba/b/best\" --merge-output-format mp4 " +
                          "-o \"" + dest + "\" \"" + url + "\"";
            string text;
            int code;
            if (!Proc.Run(ytdlp, args, out text, out running, out code))
            {
                errmsg = text;
                return false;
            }
            errmsg = text;
            if (File.Exists(dest) && new FileInfo(dest).Length > 0) return true;

            // 少数版本会自己补扩展名
            try
            {
                string dir = Path.GetDirectoryName(dest);
                string name = Path.GetFileName(dest);
                string[] alt = Directory.GetFiles(dir, name + ".*");
                if (alt.Length > 0)
                {
                    File.Copy(alt[0], dest, true);
                    File.Delete(alt[0]);
                    return File.Exists(dest);
                }
            }
            catch { }
            return false;
        }
    }

    public class MainForm : Form
    {
        private Label lblFfmpeg;
        private Button btnDetect, btnBrowseFf, btnDownload;
        private TextBox txtIn, txtOut;
        private Button btnIn, btnOut;
        private Button btnScan, btnStart, btnStop, btnOpen;
        private Button btnAll, btnNone;
        private Label lblSel;
        private ProgressBar bar;
        private Label lblStatus;
        private ListView lv;
        private TextBox txtLog;

        private string ffmpegPath = "";
        private string ffprobePath = "";
        private string ytdlpPath = "";
        private List<Item> items = new List<Item>();
        private Thread worker;
        private volatile bool stopFlag = false;
        private Process currentProc;

        private static readonly string SettingsDir =
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "BiliMerge");
        private static readonly string SettingsFile = Path.Combine(SettingsDir, "settings.json");

        public MainForm()
        {
            BuildUi();
            LoadSettings();
            DetectFfmpeg(true);
            Log("B站缓存合并工具 v1.6   作者：zxcbop2007");
        }

        private void BuildUi()
        {
            Text = "B站缓存合并工具  v1.6   作者：zxcbop2007";
            ClientSize = new Size(1000, 730);
            MinimumSize = new Size(880, 620);
            StartPosition = FormStartPosition.CenterScreen;
            Font = new Font("Microsoft YaHei UI", 9F);

            Label l1 = MakeLabel("FFmpeg:", 12, 15, 60);
            lblFfmpeg = MakeLabel("检测中...", 78, 15, 610);
            lblFfmpeg.Font = new Font("Microsoft YaHei UI", 9F, FontStyle.Bold);

            btnDetect = MakeButton("重新检测", 700, 10, 88, 28);
            btnDetect.Click += delegate { DetectFfmpeg(true); };
            btnBrowseFf = MakeButton("指定路径", 794, 10, 88, 28);
            btnBrowseFf.Click += delegate { BrowseFfmpeg(); };
            btnDownload = MakeButton("下载 FFmpeg", 888, 10, 100, 28);
            btnDownload.Click += delegate { DownloadFfmpeg(); };

            Label l2 = MakeLabel("输入目录:", 12, 52, 68);
            txtIn = MakeText(84, 49, 790, 26);
            btnIn = MakeButton("浏览", 880, 48, 106, 28);
            btnIn.Click += delegate { PickFolder(txtIn); };

            Label l3 = MakeLabel("输出目录:", 12, 88, 68);
            txtOut = MakeText(84, 85, 790, 26);
            btnOut = MakeButton("浏览", 880, 84, 106, 28);
            btnOut.Click += delegate { PickFolder(txtOut); };

            btnScan = MakeButton("扫描", 84, 122, 90, 30);
            btnScan.Click += delegate { DoScan(true); };
            btnStart = MakeButton("开始合并", 182, 122, 110, 30);
            btnStart.Font = new Font("Microsoft YaHei UI", 9F, FontStyle.Bold);
            btnStart.Click += delegate { StartMerge(); };
            btnStop = MakeButton("停止", 300, 122, 80, 30);
            btnStop.Enabled = false;
            btnStop.Click += delegate { RequestStop(); };
            btnOpen = MakeButton("打开输出目录", 388, 122, 116, 30);
            btnOpen.Click += delegate { OpenOutDir(); };

            Label l4 = MakeLabel("勾选:", 520, 127, 40);
            btnAll = MakeButton("全选", 562, 122, 76, 30);
            btnAll.Click += delegate { SetAllChecked(true); };
            btnNone = MakeButton("全不选", 644, 122, 84, 30);
            btnNone.Click += delegate { SetAllChecked(false); };
            lblSel = MakeLabel("", 736, 127, 252);

            bar = new ProgressBar();
            bar.Location = new Point(12, 162);
            bar.Size = new Size(976, 18);
            bar.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right;
            bar.Style = ProgressBarStyle.Continuous;

            lblStatus = MakeLabel("就绪。请确认 FFmpeg 状态，选择目录后点「扫描」。", 12, 186, 976);

            lv = new ListView();
            lv.Location = new Point(12, 212);
            lv.Size = new Size(976, 300);
            lv.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right | AnchorStyles.Bottom;
            lv.View = View.Details;
            lv.CheckBoxes = true;
            lv.FullRowSelect = true;
            lv.GridLines = true;
            lv.HideSelection = false;
            lv.Columns.Add("#", 46);
            lv.Columns.Add("标题", 440);
            lv.Columns.Add("分P", 140);
            lv.Columns.Add("大小", 85, HorizontalAlignment.Right);
            lv.Columns.Add("状态", 250);

            txtLog = new TextBox();
            txtLog.Location = new Point(12, 520);
            txtLog.Size = new Size(976, 198);
            txtLog.Anchor = AnchorStyles.Bottom | AnchorStyles.Left | AnchorStyles.Right;
            txtLog.Multiline = true;
            txtLog.ScrollBars = ScrollBars.Vertical;
            txtLog.ReadOnly = true;
            txtLog.BackColor = Color.FromArgb(250, 250, 250);
            txtLog.Font = new Font("Consolas", 9F);

            Controls.Add(l1); Controls.Add(lblFfmpeg);
            Controls.Add(btnDetect); Controls.Add(btnBrowseFf); Controls.Add(btnDownload);
            Controls.Add(l2); Controls.Add(txtIn); Controls.Add(btnIn);
            Controls.Add(l3); Controls.Add(txtOut); Controls.Add(btnOut);
            Controls.Add(btnScan); Controls.Add(btnStart); Controls.Add(btnStop);
            Controls.Add(btnOpen); Controls.Add(l4); Controls.Add(btnAll); Controls.Add(btnNone); Controls.Add(lblSel);
            Controls.Add(bar); Controls.Add(lblStatus); Controls.Add(lv); Controls.Add(txtLog);

            lv.ItemCheck += delegate { BeginInvoke((MethodInvoker)delegate { UpdateSelectionLabel(); }); };
        }

        private Label MakeLabel(string text, int x, int y, int w)
        {
            Label l = new Label();
            l.Text = text;
            l.Location = new Point(x, y);
            l.Size = new Size(w, 20);
            l.AutoEllipsis = true;
            return l;
        }

        private Button MakeButton(string text, int x, int y, int w, int h)
        {
            Button b = new Button();
            b.Text = text;
            b.Location = new Point(x, y);
            b.Size = new Size(w, h);
            b.UseVisualStyleBackColor = true;
            return b;
        }

        private TextBox MakeText(int x, int y, int w, int h)
        {
            TextBox t = new TextBox();
            t.Location = new Point(x, y);
            t.Size = new Size(w, h);
            t.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right;
            return t;
        }

        // ================= FFmpeg =================
        private void DetectFfmpeg(bool verbose)
        {
            string dump;
            string found = Core.FindFfmpeg(out dump);

            string saved = LoadSetting("ffmpeg");
            if (found == null && !string.IsNullOrEmpty(saved) && File.Exists(saved))
            {
                // 用户上次指定的路径优先
                string v0 = Core.Version(saved);
                if (v0 != null) { found = saved; }
            }

            if (found == null)
            {
                ffmpegPath = "";
                lblFfmpeg.Text = "未找到 FFmpeg  →  点「下载 FFmpeg」自动安装，或点「指定路径」";
                lblFfmpeg.ForeColor = Color.Firebrick;
                btnDownload.Enabled = true;
                if (verbose) Log("未检测到 ffmpeg.exe。已查找：程序目录、PATH、C:\\ffmpeg\\bin。");
                return;
            }

            ffmpegPath = found;
            ffprobePath = Path.Combine(Path.GetDirectoryName(ffmpegPath), "ffprobe.exe");
            if (!File.Exists(ffprobePath)) ffprobePath = "";

            string ver = Core.Version(ffmpegPath);
            if (ver == null)
            {
                lblFfmpeg.Text = "找到 " + ffmpegPath + " 但无法运行";
                lblFfmpeg.ForeColor = Color.Firebrick;
                ffmpegPath = "";
                btnDownload.Enabled = true;
                return;
            }
            string shortVer = ver;
            int idx = ver.IndexOf(" Copyright");
            if (idx > 0) shortVer = ver.Substring(0, idx);
            lblFfmpeg.Text = "已就绪  " + shortVer + "   [" + ffmpegPath + "]";
            lblFfmpeg.ForeColor = Color.ForestGreen;
            btnDownload.Enabled = false;
            if (verbose) Log("FFmpeg: " + shortVer + " @ " + ffmpegPath);
            if (ffprobePath.Length == 0) Log("提示：同目录没有 ffprobe.exe，跳过编码探测（视频标签可能不精确）。");

            // 远程 m3u8 可选交给 yt-dlp（装了才用）
            ytdlpPath = YtDlp.Find(ffmpegPath);
            if (ytdlpPath != null)
            {
                if (verbose) Log("yt-dlp: " + ytdlpPath + "（远程 m3u8 会先交给它）");
            }
            else
            {
                if (verbose) Log("提示：没有 yt-dlp，远程 m3u8 直接用 ffmpeg 拉流（功能不受影响）。");
            }
        }

        private void BrowseFfmpeg()
        {
            using (OpenFileDialog d = new OpenFileDialog())
            {
                d.Title = "选择 ffmpeg.exe";
                d.Filter = "ffmpeg.exe|ffmpeg.exe|可执行文件|*.exe";
                if (d.ShowDialog(this) != DialogResult.OK) return;
                string ver = Core.Version(d.FileName);
                if (ver == null)
                {
                    MessageBox.Show(this, "这个文件无法运行，请换一个。", "无效", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    return;
                }
                ffmpegPath = d.FileName;
                ffprobePath = Path.Combine(Path.GetDirectoryName(ffmpegPath), "ffprobe.exe");
                if (!File.Exists(ffprobePath)) ffprobePath = "";
                ytdlpPath = YtDlp.Find(ffmpegPath);
                lblFfmpeg.Text = "已就绪  [" + ffmpegPath + "]";
                lblFfmpeg.ForeColor = Color.ForestGreen;
                btnDownload.Enabled = false;
                SaveSetting("ffmpeg", ffmpegPath);
                Log("已指定 FFmpeg: " + ffmpegPath);
            }
        }

        private void DownloadFfmpeg()
        {
            DialogResult r = MessageBox.Show(this,
                "将从 GitHub 下载官方构建的 FFmpeg（约 110 MB），自动解压到本程序目录下的 ffmpeg 文件夹。\n\n继续吗？",
                "下载 FFmpeg", MessageBoxButtons.OKCancel, MessageBoxIcon.Question);
            if (r != DialogResult.OK) return;

            btnDownload.Enabled = false;
            Thread t = new Thread(delegate ()
            {
                string url = "https://github.com/GyanD/codexffmpeg/releases/download/9.0.2/ffmpeg-9.0.2-essentials_build.zip";
                string zip = Path.Combine(Path.GetTempPath(), "ffmpeg_dl.zip");
                string target = Path.Combine(Application.StartupPath, "ffmpeg");
                try
                {
                    Log("开始下载 " + url);
                    ServicePointManager.SecurityProtocol = (SecurityProtocolType)3072;
                    using (WebClient wc = new WebClient())
                    {
                        wc.Headers.Add("User-Agent", "BiliMerge/1.1");
                        wc.DownloadProgressChanged += delegate (object s, DownloadProgressChangedEventArgs e)
                        {
                            int pct = e.ProgressPercentage;
                            BeginInvoke((MethodInvoker)delegate
                            {
                                bar.Value = Math.Max(0, Math.Min(100, pct));
                                lblStatus.Text = string.Format("下载 FFmpeg … {0}%  ({1:N1} / {2:N1} MB)",
                                    pct, e.BytesReceived / 1048576.0, e.TotalBytesToReceive / 1048576.0);
                            });
                        };
                        wc.DownloadFile(url, zip);
                    }
                    Log("下载完成，正在解压…");
                    BeginInvoke((MethodInvoker)delegate { lblStatus.Text = "解压 FFmpeg …"; });

                    if (Directory.Exists(target)) Directory.Delete(target, true);
                    string tmp = Path.Combine(Path.GetTempPath(), "ffmpeg_extract");
                    if (Directory.Exists(tmp)) Directory.Delete(tmp, true);
                    ZipFile.ExtractToDirectory(zip, tmp);

                    string inner = Directory.GetDirectories(tmp).FirstOrDefault(d => File.Exists(Path.Combine(d, "bin", "ffmpeg.exe")));
                    if (inner == null) throw new Exception("压缩包结构异常：未找到 bin\\ffmpeg.exe");
                    CopyDir(inner, target);
                    try { File.Delete(zip); } catch { }
                    try { Directory.Delete(tmp, true); } catch { }

                    BeginInvoke((MethodInvoker)delegate
                    {
                        bar.Value = 0;
                        SaveSetting("ffmpeg", Path.Combine(target, "bin", "ffmpeg.exe"));
                        DetectFfmpeg(true);
                        lblStatus.Text = "FFmpeg 安装完成。";
                        Log("FFmpeg 已安装到 " + target);
                    });
                }
                catch (Exception ex)
                {
                    BeginInvoke((MethodInvoker)delegate
                    {
                        bar.Value = 0;
                        btnDownload.Enabled = true;
                        lblStatus.Text = "下载失败。";
                        Log("下载失败: " + ex.Message);
                        MessageBox.Show(this, "下载失败：\n" + ex.Message + "\n\n可手动下载后点「指定路径」。",
                            "失败", MessageBoxButtons.OK, MessageBoxIcon.Error);
                    });
                }
            });
            t.IsBackground = true;
            t.Start();
        }

        private static void CopyDir(string from, string to)
        {
            Directory.CreateDirectory(to);
            foreach (string f in Directory.GetFiles(from))
                File.Copy(f, Path.Combine(to, Path.GetFileName(f)), true);
            foreach (string d in Directory.GetDirectories(from))
                CopyDir(d, Path.Combine(to, Path.GetFileName(d)));
        }

        // ================= 扫描 =================
        private void PickFolder(TextBox box)
        {
            using (FolderBrowserDialog d = new FolderBrowserDialog())
            {
                d.Description = "选择目录";
                if (Directory.Exists(box.Text)) d.SelectedPath = box.Text;
                if (d.ShowDialog(this) == DialogResult.OK)
                {
                    box.Text = d.SelectedPath;
                    SaveSettings();
                }
            }
        }

        private void DoScan(bool interactive)
        {
            string root = txtIn.Text.Trim();
            if (root.Length == 0 || (!Directory.Exists(root) && !Core.IsUrl(root)))
            {
                if (interactive) MessageBox.Show(this, "输入目录不存在。", "提示", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            items.Clear();
            lv.Items.Clear();
            Log("扫描 " + root);

            int missing, badM3u8, masterM3u8;
            List<string> errors;
            try
            {
                items = Core.Scan(root, out missing, out badM3u8, out masterM3u8, out errors);
            }
            catch (Exception ex)
            {
                Log("扫描失败: " + ex.Message);
                return;
            }
            foreach (string e in errors.Take(5)) Log("解析失败 " + e);

            foreach (Item it in items)
            {
                ListViewItem row = new ListViewItem((lv.Items.Count + 1).ToString("D3"));
                row.SubItems.Add(it.Title);
                if (it.Kind == "hls") row.SubItems.Add("[M3U8]");
                else if (it.Kind == "quark") row.SubItems.Add("[夸克]");
                else row.SubItems.Add(it.Part);
                row.SubItems.Add(string.Format("{0:N1} MB", it.Size / 1048576.0));
                row.SubItems.Add(it.Status);
                row.Tag = it;
                row.Checked = true;
                lv.Items.Add(row);
            }

            Log(string.Format("扫描完成：可用 {0} 条，缺 entry.json {1} 个，无效/空 m3u8 {2} 个，主播放列表 {3} 个，解析失败 {4} 个。",
                items.Count, missing, badM3u8, masterM3u8, errors.Count));
            lblStatus.Text = string.Format("共 {0} 条缓存，合计 {1:N1} GB。取消勾选不需要的条目后点「开始合并」。",
                items.Count, items.Sum(x => x.Size) / 1073741824.0);
            UpdateSelectionLabel();
            SaveSettings();
        }

        // ================= 合并 =================
        private void StartMerge()
        {
            if (ffmpegPath.Length == 0)
            {
                MessageBox.Show(this, "还没找到 ffmpeg，请先「指定路径」或「下载 FFmpeg」。", "缺少 FFmpeg",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            string outDir = txtOut.Text.Trim();
            if (outDir.Length == 0)
            {
                MessageBox.Show(this, "请选择输出目录。", "提示", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if (items.Count == 0) DoScan(false);
            if (items.Count == 0)
            {
                MessageBox.Show(this, "没有扫描到可处理的缓存。", "提示", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            try { Directory.CreateDirectory(outDir); }
            catch (Exception ex)
            {
                MessageBox.Show(this, "无法创建输出目录：\n" + ex.Message, "错误", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return;
            }

            // 预检：目录真能写才开跑，否则 1000 多个文件会全失败
            string werr;
            if (!EnsureWritable(outDir, out werr))
            {
                Log("输出目录不可写：" + werr);
                string why = "输出目录无法写入：\n" + outDir + "\n\n原因：" + werr + "\n\n" +
                    "常见情况：\n" +
                    "  1. 该目录没有写权限（换目录，或用管理员身份运行）\n" +
                    "  2. 杀毒/安全软件拦截了写入\n" +
                    "  3. 程序运行在受限环境里（只能写某个工作目录）\n\n" +
                    "建议输出到当前用户有完全控制权的目录，例如 D:\\视频 或 C:\\输出。";
                MessageBox.Show(this, why, "输出目录不可写", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return;
            }

            List<Item> run = new List<Item>();
            foreach (ListViewItem row in lv.Items)
            {
                if (row.Checked) run.Add((Item)row.Tag);
            }
            if (run.Count == 0)
            {
                MessageBox.Show(this, "一个都没勾选。请勾选要处理的条目，或点「全选」。", "没有选中项",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            Log(string.Format("本次处理 {0} / {1} 条勾选项目。", run.Count, lv.Items.Count));

            SetBusy(true);            stopFlag = false;
            SaveSettings();

            worker = new Thread(delegate () { RunMerge(run, outDir); });
            worker.IsBackground = true;
            worker.Start();
        }

        private void RunMerge(List<Item> run, string outDir)
        {
            Stopwatch sw = Stopwatch.StartNew();
            int ok = 0, skip = 0, fail = 0, permFail = 0, permStreak = 0;
            bool aborted = false;
            int width = items.Count >= 100 ? 3 : 2;

            for (int i = 0; i < run.Count; i++)
            {
                if (stopFlag) break;
                Item it = run[i];
                int no = items.IndexOf(it) + 1;
                string num = no.ToString("D" + width);
                string name = Core.SafeName(it.Title) + "_" + num + ".mp4";
                string dest = Path.Combine(outDir, name);

                SetItemStatus(it, "处理中...");
                UpdateProgress(i, run.Count, string.Format("({0}/{1}) {2}", i + 1, run.Count, it.Title));

                if (File.Exists(dest))
                {
                    it.Status = "已存在，跳过";
                    SetItemStatus(it, it.Status);
                    skip++;
                    Log(string.Format("[{0}] 跳过（已存在） {1}", num, name));
                    continue;
                }

                try
                {
                    string err;
                    string note;
                    Process running;
                    bool good = Core.MergeOne(ffmpegPath, ffprobePath, ytdlpPath, it, dest, out err, out running, out note);
                    currentProc = running;
                    if (!string.IsNullOrEmpty(note)) Log("    " + note);
                    if (good)
                    {
                        double mb = new FileInfo(dest).Length / 1048576.0;
                        it.Status = string.Format("完成  {0:N1} MB", mb);
                        ok++;
                        Log(string.Format("[{0}] 完成 {1}  ({2:N1} MB)", num, name, mb));
                    }
                    else
                    {
                        fail++;
                        if (IsPermissionError(err))
                        {
                            permFail++;
                            permStreak++;
                            it.Status = "失败：无写入权限";
                            Log(string.Format("[{0}] 失败（无写入权限） {1}", num, name));
                        }
                        else
                        {
                            permStreak = 0;
                            it.Status = "失败: " + Core.Short(err);
                            Log(string.Format("[{0}] 失败 {1}  {2}", num, name, Core.Short(err)));
                            if (it.Kind == "quark")
                                Log("    夸克分片没能合并：0.key 与分片不匹配、分片缺失，或分片不是完整的数字序列。");
                            else if (it.Kind == "hls")
                                Log("    " + Hls.Explain(it.Video, err));
                        }
                        try { if (File.Exists(dest)) File.Delete(dest); } catch { }

                        // 连续 3 个权限错误就停，避免把上千个都跑成失败
                        if (permStreak >= 3)
                        {
                            aborted = true;
                            Log("连续 3 个文件都因无写入权限失败，已自动停止。请检查输出目录权限。");
                            break;
                        }
                    }
                }
                catch (Exception ex)
                {
                    it.Status = "异常: " + ex.Message;
                    fail++;
                    Log(string.Format("[{0}] 异常 {1}  {2}", num, name, ex.Message));
                    try { if (File.Exists(dest)) File.Delete(dest); } catch { }
                }
                SetItemStatus(it, it.Status);
            }

            sw.Stop();
            UpdateProgress(run.Count, run.Count, "");
            BeginInvoke((MethodInvoker)delegate
            {
                SetBusy(false);
                bar.Value = 100;
                lblStatus.Text = string.Format("结束：成功 {0}，跳过 {1}，失败 {2}，用时 {3:N0} 秒。",
                    ok, skip, fail, sw.Elapsed.TotalSeconds);
                Log(string.Format("==== 结束：成功 {0} / 跳过 {1} / 失败 {2} / 用时 {3:N0}s ====", ok, skip, fail, sw.Elapsed.TotalSeconds));
                if (aborted)
                {
                    MessageBox.Show(this,
                        "连续多个文件都因「无写入权限」失败，已自动停止。\n\n" +
                        "输出目录：" + outDir + "\n\n" +
                        "请确认该目录可写（换一个当前用户有完全控制权的目录试试），" +
                        "并检查杀毒软件是否拦截。",
                        "输出目录不可写", MessageBoxButtons.OK, MessageBoxIcon.Error);
                }
                else if (permFail > 0)
                {
                    Log(string.Format("提示：其中 {0} 个文件因无写入权限失败，请检查输出目录权限。", permFail));
                }
            });
        }

        private void RequestStop()
        {
            stopFlag = true;
            Process p = currentProc;
            if (p != null)
            {
                try { if (!p.HasExited) p.Kill(); } catch { }
            }
            Log("正在停止…");
        }

        // ================= 辅助 =================
        private void SetAllChecked(bool value)
        {
            lv.BeginUpdate();
            foreach (ListViewItem row in lv.Items) row.Checked = value;
            lv.EndUpdate();
            UpdateSelectionLabel();
        }

        private int CountChecked()
        {
            int c = 0;
            foreach (ListViewItem row in lv.Items) if (row.Checked) c++;
            return c;
        }

        private void UpdateSelectionLabel()
        {
            int c = CountChecked();
            lblSel.Text = string.Format("已勾选 {0} / {1}", c, lv.Items.Count);
            lblSel.ForeColor = c == 0 ? Color.Firebrick : Color.Black;
        }

        private void SetBusy(bool busy)
        {
            btnStart.Enabled = !busy;
            btnScan.Enabled = !busy;
            btnStop.Enabled = busy;
            btnDetect.Enabled = !busy;
            btnBrowseFf.Enabled = !busy;
            btnAll.Enabled = !busy;
            btnNone.Enabled = !busy;
            if (busy) bar.Value = 0;
        }

        private void UpdateProgress(int done, int total, string text)
        {
            try
            {
                BeginInvoke((MethodInvoker)delegate
                {
                    if (total > 0) bar.Value = Math.Max(0, Math.Min(100, (int)(done * 100.0 / total)));
                    if (!string.IsNullOrEmpty(text)) lblStatus.Text = text;
                });
            }
            catch { }
        }

        private void SetItemStatus(Item it, string status)
        {
            try
            {
                BeginInvoke((MethodInvoker)delegate
                {
                    foreach (ListViewItem row in lv.Items)
                    {
                        if (row.Tag == it)
                        {
                            row.SubItems[4].Text = status;
                            row.EnsureVisible();
                            break;
                        }
                    }
                });
            }
            catch { }
        }

        private void Log(string msg)
        {
            try
            {
                if (txtLog.InvokeRequired)
                {
                    txtLog.BeginInvoke((MethodInvoker)delegate { Log(msg); });
                    return;
                }
                txtLog.AppendText(string.Format("[{0:HH:mm:ss}] {1}{2}", DateTime.Now, msg, Environment.NewLine));
            }
            catch { }
        }

        /// <summary>用真实写探针确认目录可写，避免跑完一大片才全部失败。</summary>
        private static bool EnsureWritable(string dir, out string err)
        {
            err = "";
            try
            {
                string probe = Path.Combine(dir, ".bilimerge_write_probe_" + Guid.NewGuid().ToString("N") + ".tmp");
                File.WriteAllBytes(probe, new byte[] { 0x42 });
                File.Delete(probe);
                return true;
            }
            catch (Exception ex)
            {
                err = ex.Message;
                return false;
            }
        }

        private static bool IsPermissionError(string msg)
        {
            if (string.IsNullOrEmpty(msg)) return false;
            return msg.IndexOf("Permission denied", StringComparison.OrdinalIgnoreCase) >= 0
                || msg.IndexOf("Access is denied", StringComparison.OrdinalIgnoreCase) >= 0
                || msg.IndexOf("拒绝访问", StringComparison.OrdinalIgnoreCase) >= 0
                || msg.IndexOf("访问被拒绝", StringComparison.OrdinalIgnoreCase) >= 0;
        }

        private void OpenOutDir()
        {
            string d = txtOut.Text.Trim();
            if (string.IsNullOrEmpty(d)) return;
            try
            {
                if (!Directory.Exists(d)) Directory.CreateDirectory(d);
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, "输出目录不存在且无法创建：\n" + ex.Message, "错误",
                    MessageBoxButtons.OK, MessageBoxIcon.Error);
                return;
            }
            OpenFolder(d);
        }

        /// <summary>
        /// 打开文件夹。优先交给系统外壳（ShellExecute），复用已运行的资源管理器；
        /// 直接 Process.Start("explorer.exe") 会新起进程，在受限环境里可能报 0xc0000142。
        /// </summary>
        private void OpenFolder(string path)
        {
            try
            {
                ProcessStartInfo shell = new ProcessStartInfo();
                shell.FileName = path;
                shell.UseShellExecute = true;
                Process.Start(shell);
                Log("已打开输出目录: " + path);
                return;
            }
            catch (Exception ex1)
            {
                Log("外壳打开失败，改用 explorer 参数方式: " + ex1.Message);
            }

            try
            {
                ProcessStartInfo psi = new ProcessStartInfo("explorer.exe");
                psi.Arguments = "\"" + path + "\"";
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                Process.Start(psi);
                Log("已用 explorer 打开: " + path);
                return;
            }
            catch (Exception ex2)
            {
                MessageBox.Show(this,
                    "无法打开目录：" + ex2.Message +
                    "\n\n路径已复制到剪贴板，可手动粘贴到资源管理器：\n" + path,
                    "打开失败", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                try { Clipboard.SetText(path); } catch { }
            }
        }

        // ================= 设置 =================
        private void LoadSettings()
        {
            // 先给默认值，再用保存的配置覆盖（修掉旧版没有配置文件时不填默认值的 bug）
            string guessIn = @"C:\ffmpeg\tv.danmaku.bili\download";
            txtIn.Text = Directory.Exists(guessIn) ? guessIn : "";
            txtOut.Text = Path.Combine(Application.StartupPath, "output");

            try
            {
                if (!File.Exists(SettingsFile)) return;
                JavaScriptSerializer ser = new JavaScriptSerializer();
                Dictionary<string, string> d = ser.Deserialize<Dictionary<string, string>>(File.ReadAllText(SettingsFile, Encoding.UTF8));
                if (d == null) return;
                string v;
                if (d.TryGetValue("input", out v) && !string.IsNullOrEmpty(v)) txtIn.Text = v;
                if (d.TryGetValue("output", out v) && !string.IsNullOrEmpty(v)) txtOut.Text = v;
            }
            catch { }
        }

        private static string LoadSetting(string key)
        {
            try
            {
                if (!File.Exists(SettingsFile)) return null;
                JavaScriptSerializer ser = new JavaScriptSerializer();
                Dictionary<string, string> d = ser.Deserialize<Dictionary<string, string>>(File.ReadAllText(SettingsFile, Encoding.UTF8));
                string v;
                if (d != null && d.TryGetValue(key, out v)) return v;
            }
            catch { }
            return null;
        }

        private void SaveSetting(string key, string value)
        {
            Dictionary<string, string> d = ReadSettings();
            d[key] = value;
            WriteSettings(d);
        }

        private void SaveSettings()
        {
            Dictionary<string, string> d = ReadSettings();
            d["input"] = txtIn.Text;
            d["output"] = txtOut.Text;
            WriteSettings(d);
        }

        private static Dictionary<string, string> ReadSettings()
        {
            try
            {
                if (File.Exists(SettingsFile))
                {
                    JavaScriptSerializer ser0 = new JavaScriptSerializer();
                    Dictionary<string, string> old = ser0.Deserialize<Dictionary<string, string>>(File.ReadAllText(SettingsFile, Encoding.UTF8));
                    if (old != null) return old;
                }
            }
            catch { }
            return new Dictionary<string, string>();
        }

        private static void WriteSettings(Dictionary<string, string> d)
        {
            try
            {
                Directory.CreateDirectory(SettingsDir);
                JavaScriptSerializer ser = new JavaScriptSerializer();
                File.WriteAllText(SettingsFile, ser.Serialize(d), new UTF8Encoding(false));
            }
            catch { }
        }
    }

    static class Program
    {
        [STAThread]
        static int Main(string[] args)
        {
            // 无界面自检模式：BiliMerge.exe --run <输入目录> <输出目录> <数量>
            if (args.Length > 0 && args[0] == "--run")
            {
                return HeadlessRun(args);
            }
            if (args.Length > 0 && args[0] == "--selftest")
            {
                string dump;
                string ff = Core.FindFfmpeg(out dump);
                int n = 0;
                if (args.Length > 1 && Directory.Exists(args[1]))
                    n = Directory.GetDirectories(args[1], "c_*", SearchOption.AllDirectories).Count(d => File.Exists(Path.Combine(d, "entry.json")));
                File.WriteAllText(Path.Combine(Application.StartupPath, "selftest.txt"),
                    "ffmpeg=" + (ff ?? "NOT_FOUND") + Environment.NewLine + "entries=" + n + Environment.NewLine,
                    new UTF8Encoding(false));
                return 0;
            }

            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new MainForm());
            return 0;
        }

        static int HeadlessRun(string[] args)
        {
            try
            {
                if (args.Length < 4) return 2;
                string inDir = args[1];
                string outDir = args[2];
                int count = int.Parse(args[3]);

                string dump;
                string ff = Core.FindFfmpeg(out dump);
                if (ff == null) return 3;
                string probe = Path.Combine(Path.GetDirectoryName(ff), "ffprobe.exe");
                if (!File.Exists(probe)) probe = "";
                string yt = YtDlp.Find(ff);

                int missing, badM3u8, masterM3u8;
                List<string> errs;
                List<Item> all = Core.Scan(inDir, out missing, out badM3u8, out masterM3u8, out errs);
                Directory.CreateDirectory(outDir);
                int width = all.Count >= 100 ? 3 : 2;

                StringBuilder rep = new StringBuilder();
                rep.AppendLine(string.Format("SCAN items={0} noentry={1} badm3u8={2} master={3} errors={4} ytdlp={5}",
                    all.Count, missing, badM3u8, masterM3u8, errs.Count, yt == null ? "none" : yt));
                int ok = 0, skip = 0, fail = 0;
                int limit = count <= 0 ? all.Count : Math.Min(count, all.Count);
                for (int i = 0; i < limit; i++)
                {
                    Item it = all[i];
                    string name = Core.SafeName(it.Title) + "_" + (i + 1).ToString("D" + width) + ".mp4";
                    string dest = Path.Combine(outDir, name);
                    if (File.Exists(dest)) { skip++; rep.AppendLine("SKIP " + name); continue; }
                    string e;
                    string note;
                    Process pr;
                    bool good = Core.MergeOne(ff, probe, yt, it, dest, out e, out pr, out note);
                    if (!string.IsNullOrEmpty(note)) rep.AppendLine("NOTE " + note);
                    if (good)
                    {
                        ok++;
                        long sz = new FileInfo(dest).Length;
                        rep.AppendLine("OK " + name + " :: " + sz + " bytes");
                    }
                    else { fail++; rep.AppendLine("FAIL " + name + " :: " + Core.Short(e)); }
                }
                rep.AppendLine(string.Format("RESULT ok={0} skip={1} fail={2} total={3}", ok, skip, fail, all.Count));
                File.WriteAllText(Path.Combine(Application.StartupPath, "headless.txt"), rep.ToString(), new UTF8Encoding(false));
                return 0;
            }
            catch (Exception ex)
            {
                try
                {
                    File.WriteAllText(Path.Combine(Application.StartupPath, "headless.txt"), "ERROR " + ex, new UTF8Encoding(false));
                }
                catch { }
                return 1;
            }
        }
    }
}
