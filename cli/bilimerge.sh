#!/usr/bin/env bash
# ============================================================
#  B站缓存合并工具 · 手机/Unix 版
#  作者：zxcbop2007
#
#  支持两种源：
#    1) B站缓存目录（c_* 里的 video.m4s + audio.m4s）
#    2) m3u8 / HLS 播放列表（本地切片，或 c_* 目录里只有 m3u8 的情况）
#
#  用法：
#    ./bilimerge.sh                                  交互式：选目录 + 选条目
#    ./bilimerge.sh "/输入目录" "/输出目录"            交互式选条目
#    ./bilimerge.sh "/输入目录" "/输出目录" "1-10,15"   直接指定
#    ./bilimerge.sh "/输入目录" "/输出目录" all         全部
#
#  Termux 准备：
#    pkg install ffmpeg
#    termux-setup-storage          # 授权访问手机存储（首次）
# ============================================================

# 不要用 set -e：单个文件失败不应该中断整批
set -u

VERSION="1.6"

# 临时目录：Termux 有 TMPDIR，Windows/其他环境兜底
TMPD="${TMPDIR:-}"
[ -z "$TMPD" ] && TMPD="${TMP:-}"
[ -z "$TMPD" ] && TMPD="/tmp"
[ -d "$TMPD" ] || TMPD="."

TAB=$(printf '\t')
SEP=$(printf '\037')

c_cyan=''; c_green=''; c_yellow=''; c_red=''; c_gray=''; c_off=''
if [ -t 1 ]; then
    c_cyan=$(printf '\033[36m'); c_green=$(printf '\033[32m')
    c_yellow=$(printf '\033[33m'); c_red=$(printf '\033[31m')
    c_gray=$(printf '\033[90m'); c_off=$(printf '\033[0m')
fi

say()   { printf '%s\n' "$*"; }
head1() { printf '\n%s%s%s\n' "$c_cyan" "$*" "$c_off"; }
ok()    { printf '%s%s%s\n' "$c_green" "$*" "$c_off"; }
warn()  { printf '%s%s%s\n' "$c_yellow" "$*" "$c_off"; }
err()   { printf '%s%s%s\n' "$c_red" "$*" "$c_off"; }
dim()   { printf '%s%s%s\n' "$c_gray" "$*" "$c_off"; }

printf '%s\n' "============================================================"
printf '%s\n' "  B站缓存合并工具 · 手机/Unix 版  v${VERSION}   作者：zxcbop2007"
printf '%s\n' "============================================================"

# ---------- 找 ffmpeg ----------
HERE=$(cd "$(dirname "$0")" 2>/dev/null && pwd)

find_ffmpeg() {
    for cand in \
        "$(command -v ffmpeg 2>/dev/null)" \
        "$HERE/ffmpeg" \
        "$HERE/bin/ffmpeg" \
        "$HERE/../bin/ffmpeg" \
        "/usr/bin/ffmpeg" \
        "/usr/local/bin/ffmpeg" \
        "/data/data/com.termux/files/usr/bin/ffmpeg" \
        "$HERE/ffmpeg.exe" \
        "$HERE/bin/ffmpeg.exe"
    do
        if [ -n "$cand" ] && [ -x "$cand" ] && [ ! -d "$cand" ]; then
            printf '%s' "$cand"
            return 0
        fi
    done
    return 1
}

FFMPEG=$(find_ffmpeg) || {
    err "没找到 ffmpeg。"
    say ""
    if command -v pkg >/dev/null 2>&1; then
        say "Termux 下请先安装："
        say "    pkg install ffmpeg"
    elif command -v apk >/dev/null 2>&1; then
        say "请先安装：apk add ffmpeg"
    elif command -v apt >/dev/null 2>&1; then
        say "请先安装：sudo apt install ffmpeg"
    elif command -v brew >/dev/null 2>&1; then
        say "请先安装：brew install ffmpeg"
    else
        say "请把 ffmpeg 放到本脚本同目录，或安装到 PATH。"
    fi
    exit 1
}

FFPROBE=""
PDIR=$(dirname "$FFMPEG")
for cand in "$PDIR/ffprobe" "$PDIR/ffprobe.exe"; do
    if [ -x "$cand" ] && [ ! -d "$cand" ]; then FFPROBE="$cand"; break; fi
done

dim "FFmpeg : $("$FFMPEG" -hide_banner -version 2>/dev/null | head -1)"
dim "路径   : $FFMPEG"
[ -z "$FFPROBE" ] && warn "提示：没有 ffprobe，将跳过编码探测（mp4 标签可能不精确）。"

# ---------- 自动定位输入目录 ----------
head1 "【1/4】定位目录"

ask_dir() {
    _prompt="$1"; _def="$2"
    # 提示必须写 stderr，否则会被 $(...) 当成返回值捕获
    if [ -n "$_def" ]; then
        printf '%s（回车默认 %s）: ' "$_prompt" "$_def" >&2
    else
        printf '%s: ' "$_prompt" >&2
    fi
    _ans=""
    read -r _ans || _ans=""
    [ -z "$_ans" ] && _ans="$_def"
    _ans=$(printf '%s' "$_ans" | sed 's/^"//; s/"$//; s/^[[:space:]]*//; s/[[:space:]]*$//')
    printf '%s' "$_ans"
}

CANDS="$TMPD/bilimerge_cands_$$"
RANKF="$TMPD/bilimerge_rank_$$"
PROBE="$TMPD/bilimerge_probe_$$"
: > "$CANDS"

add_cand() {
    [ -n "${1:-}" ] || return 0
    [ -d "$1" ] || return 0
    _p=$(cd -P "$1" 2>/dev/null && pwd) || return 0
    [ -z "$_p" ] && return 0
    grep -qxF "$_p" "$CANDS" 2>/dev/null && return 0
    printf '%s\n' "$_p" >> "$CANDS"
}

# 脚本所在目录、上一级、每个子目录，加上常见的共享存储位置
add_cand "$HERE"
add_cand "$(dirname "$HERE" 2>/dev/null)"
for _sub in "$HERE"/*/; do [ -d "$_sub" ] && add_cand "${_sub%/}"; done
add_cand "$(pwd 2>/dev/null)"
add_cand "$HOME"
add_cand "$HOME/storage/downloads"
# termux-setup-storage 之后 ~/storage/shared 就是整个共享存储，B站缓存常在这里
add_cand "$HOME/storage/shared"
add_cand "/sdcard/Download"
add_cand "/storage/emulated/0/Download"

# 返回 "entry数 m3u8数 ts数"，无权限返回 DENIED
probe_cand() {
    _d="$1"
    if ! ls "$_d" >/dev/null 2>&1; then
        printf 'DENIED'
        return
    fi
    # 跳过又大又不可能放缓存的地方，避免扫描太慢
    find "$_d" -maxdepth 6 \
        \( -name 'Android' -o -name 'DCIM' -o -name '.thumbnails' -o -name 'WhatsApp' \) -prune -o \
        \( -name 'entry.json' -o -name '*.m3u8' -o -name '*.ts' \) -print 2>/dev/null > "$PROBE"
    awk '{ n = split($0, a, "/"); f = a[n];
           if (f == "entry.json") e++;
           else if (f ~ /[.]m3u8$/) m++;
           else if (f ~ /[.]ts$/) t++; }
         END { printf "%d %d %d", e + 0, m + 0, t + 0 }' "$PROBE"
}

scan_candidates() {
    : > "$RANKF"
    while IFS= read -r d; do
        [ -z "$d" ] && continue
        info=$(probe_cand "$d")
        if [ "$info" = "DENIED" ]; then
            printf '%s\tDENIED\t0\t0\t0\t0\n' "$d" >> "$RANKF"
        else
            e=$(printf '%s' "$info" | cut -d' ' -f1)
            m=$(printf '%s' "$info" | cut -d' ' -f2)
            t=$(printf '%s' "$info" | cut -d' ' -f3)
            score=$(( e * 1000 + m * 10 + t ))
            printf '%s\tOK\t%s\t%s\t%s\t%s\n' "$d" "$e" "$m" "$t" "$score" >> "$RANKF"
        fi
    done < "$CANDS"
}

show_candidates() {
    _i=0
    while IFS="$TAB" read -r p st e m t sc; do
        _i=$((_i + 1))
        if [ "$st" = "DENIED" ]; then
            printf '  %2d) %s   %s✗ 无读取权限%s\n' "$_i" "$p" "$c_red" "$c_off"
        elif [ "${sc:-0}" -gt 0 ]; then
            desc=""
            [ "${e:-0}" -gt 0 ] && desc="$desc ${e} 个缓存"
            [ "${m:-0}" -gt 0 ] && desc="$desc ${m} 个 m3u8"
            [ "${t:-0}" -gt 0 ] && desc="$desc ${t} 个 ts"
            printf '  %2d) %s  %s(%s )%s\n' "$_i" "$p" "$c_gray" "$desc" "$c_off"
        else
            printf '  %2d) %s  %s(没有可合并的东西)%s\n' "$_i" "$p" "$c_gray" "$c_off"
        fi
    done < "$RANKF"
}

pick_by_index() {
    awk -F'\t' -v n="$1" 'NR == n { print $1 }' "$RANKF"
}

best_candidate() {
    awk -F'\t' '$2 == "OK" && $6 + 0 > 0 { print $6 "\t" $1 }' "$RANKF" | sort -rn | head -1 | cut -f2-
}

IN_DIR="${1:-}"
if [ -z "$IN_DIR" ]; then
    # Android/Termux：没授权存储时先引导授权，否则什么都扫不到
    if [ -z "${ANDROID_SKIP_STORAGE_CHECK:-}" ] \
       && [ ! -d "$HOME/storage" ] \
       && command -v termux-setup-storage >/dev/null 2>&1; then
        warn "还没有授权存储访问（找不到 ~/storage 目录）。"
        printf '现在执行 termux-setup-storage 授权吗？(Y/n): '
        _yn=""
        read -r _yn || _yn=""
        case "$_yn" in
            n|N|no|NO) dim "已跳过，稍后可手动执行 termux-setup-storage。" ;;
            *) termux-setup-storage 2>/dev/null || true ;;
        esac
        say ""
    fi

    scan_candidates
    BEST=$(best_candidate)
    say ""
    dim "自动扫描了这些位置（脚本所在目录、上一级、各子目录、常见存储目录）："
    show_candidates

    if grep -q "DENIED" "$RANKF" 2>/dev/null; then
        say ""
        warn "⚠ 上面标红的目录没有读取权限，脚本扫不进去。"
        warn "  Android 11+ 请到：设置 → 应用 → Termux → 权限 → 允许「所有文件访问」"
        warn "  或在 Termux 里执行 termux-setup-storage 授权存储，然后重跑本脚本。"
    fi

    say ""
    while :; do
        [ -n "$BEST" ] && printf '回车 = 用 %s\n' "$BEST"
        printf '输入编号直接选，也可粘贴完整路径；r = 重新扫描，q = 退出: '
        ans=""
        read -r ans || ans=""
        ans=$(printf '%s' "$ans" | sed 's/^"//; s/"$//; s/^[[:space:]]*//; s/[[:space:]]*$//')
        case "$ans" in
            '')
                if [ -n "$BEST" ]; then IN_DIR="$BEST"; break; fi
                warn "没自动找到，请输入目录路径，或按上面的提示打开存储权限。"
                continue
                ;;
            q|Q|quit|QUIT)
                say "已取消。"
                rm -f "$CANDS" "$RANKF" "$PROBE"
                exit 0
                ;;
            r|R|rescan|RESCAN)
                scan_candidates
                show_candidates
                BEST=$(best_candidate)
                continue
                ;;
            *[!0-9]*)
                IN_DIR="$ans"
                ;;
            *)
                IN_DIR=$(pick_by_index "$ans")
                if [ -z "$IN_DIR" ]; then warn "没有第 $ans 项。"; continue; fi
                ;;
        esac
        if [ -d "$IN_DIR" ] && [ -r "$IN_DIR" ]; then
            break
        fi
        warn "目录不存在或不可读：$IN_DIR"
        IN_DIR=""
    done
    rm -f "$CANDS" "$RANKF" "$PROBE"
fi

if [ -z "$IN_DIR" ] || [ ! -d "$IN_DIR" ]; then
    err "输入目录不存在：${IN_DIR:-（空）}"
    exit 1
fi
IN_DIR=$(cd "$IN_DIR" 2>/dev/null && pwd)

# ---------- 输出目录：默认放在 Download/video output ----------
OUT_DEFAULT=""
for _o in "$HOME/storage/downloads/video output" \
          "/sdcard/Download/video output" \
          "/storage/emulated/0/Download/video output" \
          "$HERE/output"; do
    _par=$(dirname "$_o")
    [ -d "$_par" ] || continue
    if ( : > "$_par/.bilimerge_w_$$" ) 2>/dev/null; then
        rm -f "$_par/.bilimerge_w_$$" 2>/dev/null
        OUT_DEFAULT="$_o"
        break
    fi
done
[ -z "$OUT_DEFAULT" ] && OUT_DEFAULT="$HERE/output"

OUT_DIR="${2:-}"
if [ -z "$OUT_DIR" ]; then
    OUT_DIR=$(ask_dir "输出目录" "$OUT_DEFAULT")
fi
if [ -z "$OUT_DIR" ]; then
    err "没有指定输出目录。"
    exit 1
fi
mkdir -p "$OUT_DIR" 2>/dev/null
if [ ! -d "$OUT_DIR" ]; then
    err "无法创建输出目录：$OUT_DIR"
    exit 1
fi

PROBE="$OUT_DIR/.bilimerge_probe_$$"
if ! ( : > "$PROBE" ) 2>/dev/null; then
    err "输出目录不可写：$OUT_DIR"
    warn "换个有写权限的目录，检查杀毒/存储权限（Android 上先跑 termux-setup-storage）。"
    exit 1
fi
rm -f "$PROBE" 2>/dev/null

dim "输入 : $IN_DIR"
dim "输出 : $OUT_DIR"

# ---------- 工具函数 ----------
get_title() {
    _t=$(sed -n 's/.*"title"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$1" 2>/dev/null | head -1)
    _t=$(printf '%s' "$_t" | sed 's/\\"/"/g; s|\\/|/|g; s/\\\\/\\/g')
    printf '%s' "$_t"
}

# 判断 m3u8 是否可用：ok / master / bad / empty / missing
m3u8_kind() {
    _f="$1"
    [ -f "$_f" ] || { printf 'missing'; return; }
    _sz=$(wc -c < "$_f" 2>/dev/null | tr -d ' ')
    [ "${_sz:-0}" -eq 0 ] && { printf 'empty'; return; }
    _head=$(head -c 4096 "$_f" 2>/dev/null)
    case "$_head" in
        *'#EXTM3U'*) ;;
        *) printf 'bad'; return ;;
    esac
    case "$_head" in
        *'#EXT-X-STREAM-INF'*) printf 'master' ;;
        *) printf 'ok' ;;
    esac
}

# 合并失败后，根据日志和文件内容给出人话解释
explain_m3u8_failure() {
    _f="$1"; _log="$2"
    if grep -qi 'Invalid data found' "$_log" 2>/dev/null; then
        _kind=$(m3u8_kind "$_f")
        case "$_kind" in
            bad)
                _fl=$(head -c 100 "$_f" 2>/dev/null | tr '\r\n' '  ' | tr -d '\000')
                printf '    这个文件不是有效的 m3u8（开头没有 #EXTM3U）。开头内容：%s\n' "$_fl"
                ;;
            empty)
                printf '    这个文件是空的（0 字节）。\n'
                ;;
            master)
                printf '    这是主播放列表（多清晰度索引），不能直接合并。\n'
                ;;
            *)
                printf '    HLS 解析失败，可能分片格式不受支持或列表被截断。\n'
                ;;
        esac
    fi
    if grep -qi 'No such file' "$_log" 2>/dev/null; then
        printf '    播放列表里引用的分片不存在（可能已被删除或路径变了）。\n'
    fi
    if [ -f "$_f" ] && grep -qi '#EXT-X-KEY' "$_f" 2>/dev/null; then
        _m=$(grep -i '#EXT-X-KEY' "$_f" | head -1)
        case "$_m" in
            *METHOD=NONE*) ;;
            *) printf '    该流加密，key 不可用或缺失：%s\n' "$(printf '%s' "$_m" | cut -c1-90)" ;;
        esac
    fi
}

hls_size() {
    _d=$(dirname "$1")
    _sum=0
    for _f in "$_d"/*; do
        [ -f "$_f" ] || continue
        case "$_f" in
            *.ts|*.m4s|*.mp4|*.aac|*.m4a|*.m4v|*.mp3)
                _n=$(wc -c < "$_f" 2>/dev/null | tr -d ' ')
                [ -n "$_n" ] && _sum=$((_sum + _n))
                ;;
        esac
    done
    printf '%s' "$_sum"
}

# Quark 等下载器的 *_contents 目录：数字命名的加密分片 + *.key
is_quark_dir() {
    [ -d "$1" ] || return 1
    case "$(basename "$1")" in
        *_contents) ;;
        *) return 1 ;;
    esac
    [ -n "$(find "$1" -maxdepth 1 -type f -name '[0-9]*' 2>/dev/null | head -1)" ] || return 1
    return 0
}

quark_size() {
    _sum=0
    for _f in "$1"/*; do
        [ -f "$_f" ] || continue
        case "$(basename "$_f")" in
            *[!0-9]*) continue ;;
        esac
        _n=$(wc -c < "$_f" 2>/dev/null | tr -d ' ')
        [ -n "$_n" ] && _sum=$((_sum + _n))
    done
    printf '%s' "$_sum"
}

# 用临时目录给分片补 .ts 后缀（符号链接，失败再退回硬链接/复制），
# 生成指向本地分片的播放列表后交给 ffmpeg 解密合并
quark_merge() {
    _dir="$1"; _out="$2"; _log="$3"
    _tmp="$TMPD/bilimerge_qk_$$"
    rm -rf "$_tmp"; mkdir -p "$_tmp" || return 1

    _inis=$(find "$_dir" -maxdepth 1 -name '*.inis' 2>/dev/null | head -1)
    _ext="ts"
    if [ -n "$_inis" ]; then
        cp "$_inis" "$_tmp/init.mp4" 2>/dev/null || { rm -rf "$_tmp"; return 2; }
        _ext="m4s"
    fi

    _key=$(find "$_dir" -maxdepth 1 -name '*.key' 2>/dev/null | head -1)
    if [ -n "$_key" ]; then
        cp "$_key" "$_tmp/key.bin" 2>/dev/null || { rm -rf "$_tmp"; return 2; }
    fi

    ls "$_dir" 2>/dev/null | grep -E '^[0-9]+$' | sort -n > "$_tmp/nums"
    _cnt=$(wc -l < "$_tmp/nums" | tr -d ' ')
    [ "$_cnt" -eq 0 ] && { rm -rf "$_tmp"; return 3; }

    # 原播放列表里若写了 IV，沿用它
    _iv=""
    _pl=$(grep -l -m1 '^#EXTM3U' "$_dir"/* 2>/dev/null | head -1)
    if [ -n "$_pl" ]; then
        _iv=$(grep -m1 '#EXT-X-KEY' "$_pl" 2>/dev/null | sed -n 's/.*IV=\(0x[0-9A-Fa-f]*\).*/\1/p')
    fi

    {
        printf '#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:10\n#EXT-X-MEDIA-SEQUENCE:0\n'
        [ -n "$_inis" ] && printf '#EXT-X-MAP:URI="init.mp4"\n'
        if [ -n "$_key" ]; then
            if [ -n "$_iv" ]; then
                printf '#EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=%s\n' "$_iv"
            else
                printf '#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n'
            fi
        fi
    } > "$_tmp/p.m3u8"

    _i=0
    while IFS= read -r _num; do
        _link=$(printf '%s/seg%05d.%s' "$_tmp" "$_i" "$_ext")
        if ! ln -s "$_dir/$_num" "$_link" 2>/dev/null; then
            if ! ln "$_dir/$_num" "$_link" 2>/dev/null; then
                cp "$_dir/$_num" "$_link" 2>/dev/null || { rm -rf "$_tmp"; return 4; }
            fi
        fi
        printf '#EXTINF:5,\nseg%05d.%s\n' "$_i" "$_ext" >> "$_tmp/p.m3u8"
        _i=$((_i + 1))
    done < "$_tmp/nums"
    printf '#EXT-X-ENDLIST\n' >> "$_tmp/p.m3u8"

    "$FFMPEG" -hide_banner -y -loglevel error \
        -allowed_extensions ALL -allowed_segment_extensions ALL \
        -protocol_whitelist "file,data,crypto" \
        -i "$_tmp/p.m3u8" -c copy -movflags +faststart "$_out" > "$_log" 2>&1
    _rc=$?
    rm -rf "$_tmp"
    return $_rc
}

# ---------- 扫描 ----------
head1 "【2/4】扫描缓存"

LIST_FILE="$TMPD/bilimerge_list_$$"
VALID_FILE="$TMPD/bilimerge_valid_$$"
SEL_FILE="$TMPD/bilimerge_sel_$$"
PLLIST="$TMPD/bilimerge_pl_$$"
: > "$LIST_FILE"
: > "$VALID_FILE"

# 按 aid、cid 数值排序：构造 12 位定长键再排序，避免字符串比较错序
find "$IN_DIR" -type d -name 'c_*' 2>/dev/null |
awk -F/ '{
    aid = $(NF-1);
    cid = $NF;
    sub(/^c_/, "", cid);
    if (aid !~ /^[0-9]+$/) aid = 0;
    if (cid !~ /^[0-9]+$/) cid = 0;
    printf "%012d%012d\t%s\n", aid, cid, $0;
}' | sort | cut -f2 > "$LIST_FILE"

NO_ENTRY=0
MASTER_M3U8=0
BAD_M3U8=0
IDX=0
# 字段：序号 \t 类型 \t 视频源 \t 音频源 \t 字节数 \t 标题
: > "$VALID_FILE"

if [ "$(wc -l < "$LIST_FILE" | tr -d ' ')" -eq 0 ]; then
    # 不是 B站缓存结构：把目录里的 m3u8 当成条目
    warn "没找到 c_* 缓存目录，改按 m3u8 播放列表处理。"
    find "$IN_DIR" -type f -name '*.m3u8' 2>/dev/null | sort > "$PLLIST"
    while IFS= read -r pl; do
        [ -z "$pl" ] && continue
        case "$(m3u8_kind "$pl")" in
            ok)
                IDX=$((IDX + 1))
                base=$(basename "$pl" .m3u8)
                sz=$(hls_size "$pl")
                printf '%s\037%s\037%s\037%s\037%s\037%s\n' "$IDX" "hls" "$pl" "" "$sz" "$base" >> "$VALID_FILE"
                ;;
            master)
                MASTER_M3U8=$((MASTER_M3U8 + 1))
                ;;
            *)
                BAD_M3U8=$((BAD_M3U8 + 1))
                ;;
        esac
    done < "$PLLIST"

    # Quark 等下载器的 *_contents 目录（本地加密分片，播放列表指向远程，不能直接用）
    find "$IN_DIR" -type d -name '*_contents' 2>/dev/null | sort > "$PLLIST"
    while IFS= read -r qd; do
        [ -z "$qd" ] && continue
        is_quark_dir "$qd" || continue
        IDX=$((IDX + 1))
        base=$(basename "$qd")
        base=${base%_contents}
        base=${base%.vdat}
        base=${base%.m3u8}
        sz=$(quark_size "$qd")
        printf '%s\037%s\037%s\037%s\037%s\037%s\n' "$IDX" "quark" "$qd" "" "$sz" "$base" >> "$VALID_FILE"
    done < "$PLLIST"
else
    while IFS= read -r d; do
        [ -z "$d" ] && continue
        if [ ! -f "$d/entry.json" ]; then
            NO_ENTRY=$((NO_ENTRY + 1))
            continue
        fi

        best=""
        bestsz=0
        for sub in "$d"/*/; do
            [ -f "${sub}video.m4s" ] || continue
            sz=$(wc -c < "${sub}video.m4s" 2>/dev/null | tr -d ' ')
            [ -z "$sz" ] && sz=0
            if [ "$sz" -gt "$bestsz" ]; then
                bestsz=$sz
                best="${sub%/}"
            fi
        done

        kind=""
        video=""
        audio=""
        size=0

        if [ -n "$best" ]; then
            kind="m4s"
            video="$best/video.m4s"
            [ -f "$best/audio.m4s" ] && audio="$best/audio.m4s"
            size=$bestsz
            if [ -n "$audio" ]; then
                an=$(wc -c < "$audio" 2>/dev/null | tr -d ' ')
                [ -n "$an" ] && size=$((size + an))
            fi
        else
            # 没有 m4s，退回 HLS：只接受真正的分片列表
            find "$d" -type f -name '*.m3u8' 2>/dev/null | sort > "$PLLIST"
            pl=""
            while IFS= read -r f; do
                [ -z "$f" ] && continue
                case "$(m3u8_kind "$f")" in
                    ok) pl="$f"; break ;;
                    master) MASTER_M3U8=$((MASTER_M3U8 + 1)) ;;
                    *) BAD_M3U8=$((BAD_M3U8 + 1)) ;;
                esac
            done < "$PLLIST"
            [ -z "$pl" ] && continue
            kind="hls"
            video="$pl"
            size=$(hls_size "$pl")
        fi

        IDX=$((IDX + 1))
        title=$(get_title "$d/entry.json")
        title=$(printf '%s' "$title" | tr '\t\n\r' '   ')
        printf '%s\037%s\037%s\037%s\037%s\037%s\n' "$IDX" "$kind" "$video" "$audio" "$size" "$title" >> "$VALID_FILE"
    done < "$LIST_FILE"
fi
rm -f "$PLLIST"

TOTAL=$(wc -l < "$VALID_FILE" | tr -d ' ')
if [ "$TOTAL" -eq 0 ]; then
    err "没有可处理的条目。"
    rm -f "$LIST_FILE" "$VALID_FILE"
    exit 1
fi

WIDTH=3
[ "$TOTAL" -lt 100 ] && WIDTH=2

_msg="找到 $TOTAL 条可合并的条目"
[ "$NO_ENTRY" -gt 0 ] && _msg="$_msg（跳过 $NO_ENTRY 个缺 entry.json 的目录"
if [ "$BAD_M3U8" -gt 0 ] || [ "$MASTER_M3U8" -gt 0 ]; then
    [ "$NO_ENTRY" -gt 0 ] && _msg="$_msg，" || _msg="$_msg（"
    _skip=""
    [ "$BAD_M3U8" -gt 0 ] && _skip="$_skip $BAD_M3U8 个无效或空的 m3u8"
    [ "$MASTER_M3U8" -gt 0 ] && _skip="$_skip $MASTER_M3U8 个主播放列表"
    _msg="$_msg略过${_skip}）"
elif [ "$NO_ENTRY" -gt 0 ]; then
    _msg="$_msg）"
fi
ok "$_msg"

# ---------- 选择 ----------
head1 "【3/4】选择要合并的条目"

show_list() {
    awk -F"$SEP" -v w="$WIDTH" '{
        mark = "";
        if ($2 == "hls") mark = "[M3U8] ";
        printf "  %0*d  %s%s\n", w, $1, mark, $6
    }' "$VALID_FILE"
}

select_expr() {
    awk -F"$SEP" -v e="$1" '
    BEGIN {
        n = split(e, parts, "[, ]+")
        c = 0
        for (i = 1; i <= n; i++) {
            p = parts[i]
            if (p == "") continue
            if (p ~ /^[0-9]+-[0-9]+$/) {
                split(p, ab, "-")
                a = ab[1] + 0; b = ab[2] + 0
                if (a > b) { t = a; a = b; b = t }
                c++; lo[c] = a; hi[c] = b
            } else if (p ~ /^[0-9]+$/) {
                c++; lo[c] = p + 0; hi[c] = p + 0
            }
        }
    }
    {
        idx = $1 + 0
        for (i = 1; i <= c; i++) {
            if (idx >= lo[i] && idx <= hi[i]) { print; next }
        }
    }' "$VALID_FILE"
}

SEL_ARG="${3:-}"

if [ -n "$SEL_ARG" ]; then
    # 兼容老用法：纯数字 = 前 N 个
    case "$SEL_ARG" in
        [0-9]*) SEL_ARG="1-$SEL_ARG" ;;
    esac
    case "$SEL_ARG" in
        a|A|all|ALL|'*')
            cp "$VALID_FILE" "$SEL_FILE"
            ;;
        *)
            select_expr "$SEL_ARG" > "$SEL_FILE"
            ;;
    esac
    dim "按参数选择：$3"
else
    show_list
    say ""
    dim "  输入序号选择，例如： 1-10,15,20-30"
    dim "  a = 全选    n = 全不选    l = 重新列出    q = 退出"

    while :; do
        printf '请选择（回车 = 全选 %s 条）: ' "$TOTAL"
        ans=""
        read -r ans || ans=""
        case "$ans" in
            ''|a|A|all|ALL|'*')
                cp "$VALID_FILE" "$SEL_FILE"
                break
                ;;
            n|N|none|NONE)
                warn "你选择了「全不选」，没有要处理的内容。"
                rm -f "$LIST_FILE" "$VALID_FILE" "$SEL_FILE"
                exit 0
                ;;
            q|Q|quit|QUIT)
                say "已取消。"
                rm -f "$LIST_FILE" "$VALID_FILE" "$SEL_FILE"
                exit 0
                ;;
            l|L|list|LIST)
                show_list
                continue
                ;;
            *)
                select_expr "$ans" > "$SEL_FILE"
                n=$(wc -l < "$SEL_FILE" | tr -d ' ')
                if [ "$n" -eq 0 ]; then
                    warn "没解析出有效的序号，请重新输入（例如 1-5,8,12-20）。"
                    continue
                fi
                break
                ;;
        esac
    done
fi

SEL_COUNT=$(wc -l < "$SEL_FILE" | tr -d ' ')
if [ "$SEL_COUNT" -eq 0 ]; then
    warn "没有选中任何条目。"
    rm -f "$LIST_FILE" "$VALID_FILE" "$SEL_FILE"
    exit 0
fi

SEL_BYTES=$(awk -F"$SEP" '{ s += $5 } END { printf "%d", s }' "$SEL_FILE" 2>/dev/null)
[ -z "$SEL_BYTES" ] && SEL_BYTES=0

if [ "$SEL_BYTES" -ge 1073741824 ]; then
    human=$(awk -v s="$SEL_BYTES" 'BEGIN{printf "%.2f GB", s/1073741824}')
else
    human=$(awk -v s="$SEL_BYTES" 'BEGIN{printf "%.1f MB", s/1048576}')
fi
ok "已选择 $SEL_COUNT / $TOTAL 条，约 $human。"

if [ -z "$SEL_ARG" ]; then
    printf '开始合并？(Y/n): '
    yn=""
    read -r yn || yn=""
    case "$yn" in
        n|N|no|NO) say "已取消。"; rm -f "$LIST_FILE" "$VALID_FILE" "$SEL_FILE"; exit 0 ;;
    esac
fi

# ---------- 合并 ----------
head1 "【4/4】开始合并"

clean_name() {
    _n=$(printf '%s' "$1" | tr '/\\:*?"<>|' '_________' | tr -s ' ')
    _n=$(printf '%s' "$_n" | sed 's/^[[:space:].]*//; s/[[:space:].]*$//')
    if [ -z "$_n" ]; then _n="untitled"; fi
    if [ "$(printf '%s' "$_n" | wc -c | tr -d ' ')" -gt 180 ]; then
        _n=$(printf '%s' "$_n" | cut -b1-180)
        if command -v iconv >/dev/null 2>&1; then
            _n=$(printf '%s' "$_n" | iconv -c -f UTF-8 -t UTF-8 2>/dev/null)
        fi
    fi
    printf '%s' "$_n"
}

get_tag() {
    [ -z "$FFPROBE" ] && return 0
    _c=$("$FFPROBE" -hide_banner -v error -select_streams v:0 \
         -show_entries stream=codec_name -of default=noprint_wrappers=1:nokey=1 "$1" 2>/dev/null | head -1)
    case "$_c" in
        hevc) printf 'hvc1' ;;
        h264) printf 'avc1' ;;
        av1)  printf 'av01' ;;
        vp9)  printf 'vp09' ;;
    esac
}

ok_n=0; skip_n=0; fail_n=0; perm_n=0; streak=0
done_n=0
start_ts=$(date +%s 2>/dev/null || echo 0)

while IFS="$SEP" read -r ridx kind video audio size title; do
    [ -z "$video" ] && continue
    done_n=$((done_n + 1))

    num=$(printf "%0${WIDTH}d" "$ridx")
    safe=$(clean_name "$title")
    name="${safe}_${num}.mp4"
    dest="$OUT_DIR/$name"
    tagstr="[$num/$TOTAL]"

    if [ -f "$dest" ]; then
        dim "$tagstr 跳过（已存在） $name"
        skip_n=$((skip_n + 1))
        continue
    fi

    ctag=$(get_tag "$video")
    TAG_ARGS=""
    [ -n "$ctag" ] && TAG_ARGS="-tag:v $ctag"

    logf="$TMPD/bilimerge_ff_$$.log"

    if [ "$kind" = "quark" ]; then
        quark_merge "$video" "$dest" "$logf"
        rc=$?
    elif [ "$kind" = "hls" ]; then
        "$FFMPEG" -hide_banner -y -loglevel error \
            -allowed_extensions ALL \
            -protocol_whitelist "file,http,https,tcp,tls,crypto" \
            -i "$video" -c copy $TAG_ARGS \
            -movflags +faststart "$dest" > "$logf" 2>&1
        rc=$?
    elif [ -n "$audio" ]; then
        "$FFMPEG" -hide_banner -y -loglevel error -i "$video" -i "$audio" \
            -map 0:v:0 -map 1:a:0 -c copy $TAG_ARGS \
            -movflags +faststart "$dest" > "$logf" 2>&1
        rc=$?
    else
        "$FFMPEG" -hide_banner -y -loglevel error -i "$video" \
            -map 0:v:0 -c copy $TAG_ARGS \
            -movflags +faststart "$dest" > "$logf" 2>&1
        rc=$?
    fi

    if [ "$rc" -ne 0 ] || [ ! -f "$dest" ]; then
        if grep -qiE 'permission denied|access is denied' "$logf" 2>/dev/null; then
            perm_n=$((perm_n + 1)); streak=$((streak + 1))
            err "$tagstr 失败（无写入权限） $name"
            rm -f "$dest" 2>/dev/null
            if [ "$streak" -ge 3 ]; then
                err "连续 3 个文件都因无写入权限失败，已停止。"
                warn "请检查输出目录权限，Android 上先执行 termux-setup-storage。"
                rm -f "$logf"
                break
            fi
        else
            streak=0
            fail_n=$((fail_n + 1))
            err "$tagstr 失败 $name"
            tail -2 "$logf" 2>/dev/null | while IFS= read -r l; do dim "    $l"; done
            [ "$kind" = "hls" ] && explain_m3u8_failure "$video" "$logf"
            rm -f "$dest" 2>/dev/null
        fi
        rm -f "$logf"
        continue
    fi

    streak=0
    ok_n=$((ok_n + 1))
    sz=$(wc -c < "$dest" 2>/dev/null | tr -d ' ')
    mb=$(awk -v s="${sz:-0}" 'BEGIN{printf "%.1f", s/1048576}')
    ok "$tagstr 完成 $name  (${mb} MB)"
    rm -f "$logf"
done < "$SEL_FILE"

rm -f "$LIST_FILE" "$VALID_FILE" "$SEL_FILE"

end_ts=$(date +%s 2>/dev/null || echo 0)
cost=$((end_ts - start_ts))
[ "$cost" -lt 0 ] && cost=0

printf '\n%s\n' "============================================================"
summary="结束：成功 $ok_n / 跳过 $skip_n / 失败 $fail_n / 用时 ${cost} 秒"
if [ "$fail_n" -eq 0 ]; then ok "$summary"; else warn "$summary"; fi
dim "输出目录：$OUT_DIR"
printf '%s\n' "============================================================"

if [ "$perm_n" -gt 0 ]; then
    err "其中 $perm_n 个文件因无写入权限失败。"
    exit 1
fi
[ "$fail_n" -gt 0 ] && exit 1
exit 0
