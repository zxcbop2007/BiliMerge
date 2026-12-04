// ==UserScript==
// @name         Via M3U8 解析下载
// @namespace    local.via.m3u8
// @version      1.5
// @description  嗅探 m3u8，解析主/媒体播放列表，AES-128 解密，分片合并成一个文件下载（手机 Via 浏览器）；72px 可拖动按钮 + 顶层 dialog 面板 + 下载/写盘两段进度 + 保存重试/分享
// @author       zxcbop2007
// @match        *://*/*
// @run-at       document-start
// @grant        none
// ==/UserScript==
//
// 用法：播放视频后右下角出现「M3U8」按钮 → 点开 → 选条目 → 解析 → 选清晰度 → 开始下载。
// 产物：普通 TS 流是 .ts（用 VLC / MX / 迅雷 都能播，也可再扔给 bilimerge 转 mp4）；
//       fMP4 流（带 #EXT-X-MAP）是 .mp4。
//
// 已知限制：
//   * 跨域分片需要对方返回 Access-Control-Allow-Origin（hls.js 类站点一般都允许）；
//   * DRM（SAMPLE-AES / KEYFORMAT 非 identity）不支持；
//   * 手机内存有限，单个视频建议 800MB 以内；
//   * 只做「合并」，不做转封装：TS 出来还是 TS。
(function () {
  'use strict';
  if (window.__viaM3U8Installed) return;
  window.__viaM3U8Installed = true;

  // =====================================================================
  // 一、纯逻辑（不碰 DOM，可单独测试）
  // =====================================================================
  var HLS = {};

  // ---- 小工具 ----
  HLS.text = function (buf) {
    return new TextDecoder('utf-8').decode(buf);
  };
  HLS.resolve = function (u, base) {
    try { return new URL(u, base).href; } catch (e) { return u; }
  };

  // PKCS#7 去填充（HLS AES-128 分片都是补过 16 字节块的）
  HLS.unpad = function (u8) {
    if (!u8 || u8.length < 16) return u8;
    var n = u8[u8.length - 1];
    if (n < 1 || n > 16 || n > u8.length) return u8;
    for (var i = u8.length - n; i < u8.length; i++) if (u8[i] !== n) return u8;
    return u8.subarray(0, u8.length - n);
  };

  // 没写 IV 时，按 RFC 8216 用媒体序号当 IV（16 字节大端）
  HLS.ivFromSeq = function (seq) {
    var iv = new Uint8Array(16);
    var n = Number(seq) || 0;
    for (var i = 15; i >= 8; i--) { iv[i] = n & 0xff; n = Math.floor(n / 256); }
    return iv;
  };

  HLS.hexToBytes = function (s) {
    s = String(s || '').replace(/^0x/i, '');
    if (s.length % 2) s = '0' + s;
    var out = new Uint8Array(s.length / 2);
    for (var i = 0; i < out.length; i++) out[i] = parseInt(s.substr(i * 2, 2), 16);
    return out;
  };

  // ---- 纯 JS AES-128-CBC 解密（http 页面没有 crypto.subtle 时兜底） ----
  var AES = (function () {
    var sbox = new Uint8Array(256), inv = new Uint8Array(256);
    (function () {
      // 用有限域生成 S 盒，省得手抄 256 个字节
      var rotl = function (x, n) { return ((x << n) | (x >> (8 - n))) & 0xff; };
      var p = 1, q = 1;
      do {
        p = (p ^ ((p << 1) & 0xff) ^ (p & 0x80 ? 0x1b : 0)) & 0xff;
        // q = q / 3：必须按顺序做（每次都用刚更新过的 q）
        q ^= q << 1;
        q ^= q << 2;
        q ^= q << 4;
        q &= 0xff;
        if (q & 0x80) q ^= 0x09;
        var x = q ^ rotl(q, 1) ^ rotl(q, 2) ^ rotl(q, 3) ^ rotl(q, 4);
        sbox[p] = (x ^ 0x63) & 0xff;
      } while (p !== 1);
      sbox[0] = 0x63;
      for (var i = 0; i < 256; i++) inv[sbox[i]] = i;
    })();
    var xt = function (x) { return ((x << 1) ^ (x & 0x80 ? 0x1b : 0)) & 0xff; };
    var mul = function (a, b) {
      var r = 0;
      while (b) { if (b & 1) r ^= a; a = xt(a); b >>= 1; }
      return r;
    };
    function expand(key) {
      var w = new Uint8Array(176);
      w.set(key, 0);
      var rcon = 1;
      for (var i = 4; i < 44; i++) {
        var t = w.subarray((i - 1) * 4, i * 4), o = i * 4;
        if (i % 4 === 0) {
          w[o] = sbox[t[1]] ^ rcon;
          w[o + 1] = sbox[t[2]];
          w[o + 2] = sbox[t[3]];
          w[o + 3] = sbox[t[0]];
          rcon = xt(rcon);
        } else {
          w[o] = t[0]; w[o + 1] = t[1]; w[o + 2] = t[2]; w[o + 3] = t[3];
        }
        for (var k = 0; k < 4; k++) w[o + k] ^= w[o - 16 + k];
      }
      return w;
    }
    function addKey(s, w, r) {
      for (var i = 0; i < 16; i++) s[i] ^= w[r * 16 + i];
    }
    function invShift(s) {
      var t = s.slice();
      for (var c = 0; c < 4; c++) for (var r = 0; r < 4; r++) s[(c * 4 + r)] = t[((c + 4 - r) % 4) * 4 + r];
    }
    function invSub(s) { for (var i = 0; i < 16; i++) s[i] = inv[s[i]]; }
    function invMix(s) {
      for (var c = 0; c < 4; c++) {
        var a = s.slice(c * 4, c * 4 + 4);
        s[c * 4] = mul(a[0], 14) ^ mul(a[1], 11) ^ mul(a[2], 13) ^ mul(a[3], 9);
        s[c * 4 + 1] = mul(a[0], 9) ^ mul(a[1], 14) ^ mul(a[2], 11) ^ mul(a[3], 13);
        s[c * 4 + 2] = mul(a[0], 13) ^ mul(a[1], 9) ^ mul(a[2], 14) ^ mul(a[3], 11);
        s[c * 4 + 3] = mul(a[0], 11) ^ mul(a[1], 13) ^ mul(a[2], 9) ^ mul(a[3], 14);
      }
    }
    return {
      // key: 16 字节；iv: 16 字节；data: 密文（长度 16 的倍数），返回同一长度的明文
      cbcDecrypt: function (key, iv, data) {
        var w = expand(key);
        var out = new Uint8Array(data.length);
        var prev = iv, s = new Uint8Array(16);
        for (var off = 0; off < data.length; off += 16) {
          s.set(data.subarray(off, off + 16));
          var cipher = s.slice();
          addKey(s, w, 10);
          for (var r = 9; r >= 1; r--) { invShift(s); invSub(s); addKey(s, w, r); invMix(s); }
          invShift(s); invSub(s); addKey(s, w, 0);
          for (var i = 0; i < 16; i++) out[off + i] = s[i] ^ prev[i];
          prev = cipher;
        }
        return out;
      }
    };
  })();
  HLS.AES = AES;

  // ---- AES 解密：优先 WebCrypto，失败/不可用退纯 JS ----
  HLS.decrypt = async function (keyBytes, ivBytes, data) {
    var hex = function (u8) { return Array.prototype.map.call(u8, function (b) { return b.toString(16).padStart(2, '0'); }).join(''); };
    var clean = data;
    if (clean.length % 16 !== 0) clean = clean.subarray(0, clean.length - (clean.length % 16));
    if (!HLS.forceJsAes && typeof crypto !== 'undefined' && crypto.subtle) {
      try {
        var k = await crypto.subtle.importKey('raw', keyBytes, { name: 'AES-CBC' }, false, ['decrypt']);
        var plain = await crypto.subtle.decrypt({ name: 'AES-CBC', iv: ivBytes }, k, clean);
        return HLS.unpad(new Uint8Array(plain));
      } catch (e) { /* 落到纯 JS */ }
    }
    return HLS.unpad(AES.cbcDecrypt(keyBytes, ivBytes, clean));
  };

  // ---- 播放列表解析 ----
  function attr(line, name) {
    // 属性前面必须是 : 或 ,（避免把 AVERAGE-BANDWIDTH 当成 BANDWIDTH）
    var m = new RegExp('(?:[:,\\s])' + name + '\\s*=\\s*("[^"]*"|[^,]*)').exec(line);
    if (!m) return null;
    var v = m[1].trim();
    return v.charAt(0) === '"' ? v.slice(1, -1) : v;
  }

  HLS.parseMaster = function (text, base) {
    if (text.indexOf('#EXT-X-STREAM-INF') < 0) return null;
    var lines = text.split(/\r?\n/), out = [], i = 0;
    while (i < lines.length) {
      var l = lines[i].trim();
      if (l.indexOf('#EXT-X-STREAM-INF:') === 0) {
        var bw = attr(l, 'BANDWIDTH') || '0';
        var res = attr(l, 'RESOLUTION') || '';
        var codecs = attr(l, 'CODECS') || '';
        var j = i + 1;
        while (j < lines.length && (!lines[j].trim() || lines[j].trim().charAt(0) === '#')) j++;
        if (j < lines.length) {
          out.push({
            url: HLS.resolve(lines[j].trim(), base),
            bandwidth: Number(bw) || 0,
            resolution: res,
            codecs: codecs
          });
        }
        i = j;
      }
      i++;
    }
    out.sort(function (a, b) { return b.bandwidth - a.bandwidth; });
    return out.length ? { variants: out } : null;
  };

  HLS.parseMedia = function (text, base) {
    var lines = text.split(/\r?\n/);
    var segs = [], key = null, map = null, dur = 0, seq = 0, target = 0, endList = false, i;
    for (i = 0; i < lines.length; i++) {
      var l = lines[i].trim();
      if (!l) continue;
      if (l.indexOf('#EXT-X-TARGETDURATION:') === 0) target = parseFloat(l.split(':')[1]) || 0;
      else if (l.indexOf('#EXT-X-MEDIA-SEQUENCE:') === 0) seq = parseInt(l.split(':')[1], 10) || 0;
      else if (l.indexOf('#EXT-X-ENDLIST') === 0) endList = true;
      else if (l.indexOf('#EXT-X-KEY:') === 0) {
        var method = (attr(l, 'METHOD') || '').toUpperCase();
        var fmt = (attr(l, 'KEYFORMAT') || 'identity').toLowerCase();
        if (method === 'NONE') { key = null; }
        else if (fmt !== 'identity') { key = { method: method, unsupported: true, format: fmt }; }
        else {
          var uri = attr(l, 'URI');
          var iv = attr(l, 'IV');
          key = {
            method: method,
            uri: uri ? HLS.resolve(uri, base) : null,
            iv: iv ? HLS.hexToBytes(iv) : null,
            unsupported: method !== 'AES-128'
          };
        }
      } else if (l.indexOf('#EXT-X-MAP:') === 0) {
        var mapUri = attr(l, 'URI');
        if (mapUri) {
          var br = attr(l, 'BYTERANGE');
          map = { url: HLS.resolve(mapUri, base), range: br ? parseRange(br) : null };
        }
      } else if (l.indexOf('#EXTINF:') === 0) {
        dur += parseFloat(l.substring(8)) || 0;
        var uriLine = '', brLine = null;
        while (i + 1 < lines.length) {
          i++;
          var n = lines[i].trim();
          if (!n) continue;
          if (n.charAt(0) === '#') { if (n.indexOf('#EXT-X-BYTERANGE:') === 0) brLine = n.split(':')[1]; continue; }
          uriLine = n;
          break;
        }
        if (uriLine) {
          segs.push({
            url: HLS.resolve(uriLine, base),
            range: brLine ? parseRange(brLine) : null,
            key: key,
            seq: seq + segs.length,
            map: map
          });
        }
      }
    }
    return {
      segments: segs,
      duration: dur,
      targetDuration: target,
      endList: endList,
      live: !endList
    };
  };

  function parseRange(s) {
    var m = /^(\d+)(?:@(\d+))?$/.exec(String(s).trim());
    return m ? { length: parseInt(m[1], 10), offset: m[2] ? parseInt(m[2], 10) : null } : null;
  }

  // ---- 加载播放列表 ----
  HLS.load = async function (url, opt) {
    var fetchBytes = (opt && opt.fetchBytes) || defaultFetchBytes;
    var buf = await fetchBytes(url, null, opt);
    var text = HLS.text(buf);
    if (text.indexOf('#EXTM3U') < 0) throw new Error('不是有效的 m3u8');
    var master = HLS.parseMaster(text, url);
    if (master) return { kind: 'master', variants: master.variants, url: url };
    var media = HLS.parseMedia(text, url);
    if (!media.segments.length) throw new Error('播放列表里没有分片');
    return { kind: 'media', playlist: media, url: url };
  };

  // ---- 下载并合并 ----
  HLS.download = async function (url, playlist, opt) {
    opt = opt || {};
    var fetchBytes = opt.fetchBytes || defaultFetchBytes;
    var onProgress = opt.onProgress || function () { };
    var signal = opt.signal;
    var concurrency = opt.concurrency || 6;
    var segs = playlist.segments;
    if (!segs.length) throw new Error('没有分片');

    var keyCache = {}, gotBytes = 0, done = 0;

    // 取 key
    async function keyFor(k) {
      if (!k || !k.method || !k.uri) return null;
      if (k.unsupported) throw new Error('不支持的加密方式：' + (k.method || k.format || '未知'));
      if (!keyCache[k.uri]) keyCache[k.uri] = fetchBytes(k.uri, null, opt);
      var b = await keyCache[k.uri];
      return new Uint8Array(b);
    }

    var parts = new Array(segs.length + 1);
    var mapBytes = null;

    if (segs[0].map) {
      mapBytes = new Uint8Array(await fetchBytes(segs[0].map.url, segs[0].map.range, opt));
      parts[0] = mapBytes;
      gotBytes += mapBytes.length;
    }

    var i = 0;
    async function worker() {
      while (i < segs.length) {
        var idx = i++;
        if (signal && signal.aborted) throw new Error('已取消');
        var s = segs[idx];
        var raw = new Uint8Array(await fetchBytes(s.url, s.range, opt));
        if (s.key) {
          var kb = await keyFor(s.key);
          var iv = s.key.iv || HLS.ivFromSeq(s.seq);
          raw = await HLS.decrypt(kb, iv, raw);
        }
        parts[idx + 1] = raw;
        gotBytes += raw.length;
        done++;
        onProgress(done, segs.length, gotBytes);
      }
    }
    var pool = [];
    for (var w = 0; w < Math.min(concurrency, segs.length); w++) pool.push(worker());
    await Promise.all(pool);

    var ext = segs[0].map ? 'mp4' : 'ts';
    var blob = new Blob(parts.filter(Boolean), { type: ext === 'mp4' ? 'video/mp4' : 'video/mp2t' });
    return { blob: blob, ext: ext, bytes: blob.size, segments: segs.length };
  };

  // ---- 默认取字节：优先 GM_xmlhttpRequest（若脚本引擎支持，可绕 CORS），否则 fetch/XHR ----
  function defaultFetchBytes(url, range, opt) {
    if (typeof GM_xmlhttpRequest === 'function') {
      return new Promise(function (resolve, reject) {
        GM_xmlhttpRequest({
          method: 'GET', url: url, responseType: 'arraybuffer',
          headers: range ? { Range: 'bytes=' + range.offset + '-' + (range.offset + range.length - 1) } : {},
          onload: function (r) {
            if (r.status >= 200 && r.status < 300) resolve(new Uint8Array(r.response));
            else reject(new Error('HTTP ' + r.status));
          },
          onerror: function () { reject(new Error('网络错误')); }
        });
      });
    }
    var sameOrigin = false;
    try { sameOrigin = new URL(url, location.href).origin === location.origin; } catch (e) { }
    var headers = {};
    if (range && range.length) headers.Range = 'bytes=' + range.offset + '-' + (range.offset + range.length - 1);
    if (typeof fetch === 'function') {
      return fetch(url, { headers: headers, credentials: sameOrigin ? 'include' : 'omit' }).then(function (r) {
        if (!r.ok) throw new Error('HTTP ' + r.status);
        return r.arrayBuffer();
      }).then(function (b) { return new Uint8Array(b); });
    }
    return new Promise(function (resolve, reject) {
      var x = new XMLHttpRequest();
      x.open('GET', url, true);
      x.responseType = 'arraybuffer';
      x.withCredentials = sameOrigin;
      Object.keys(headers).forEach(function (k) { x.setRequestHeader(k, headers[k]); });
      x.onload = function () {
        if (x.status >= 200 && x.status < 300) resolve(new Uint8Array(x.response));
        else reject(new Error('HTTP ' + x.status));
      };
      x.onerror = function () { reject(new Error('网络错误')); };
      x.send();
    });
  }
  HLS.defaultFetchBytes = defaultFetchBytes;

  // 供 Node 测试用
  window.__viaHls = HLS;
  window.__viaM3U8Download = HLS.download;

  if (typeof document === 'undefined' || !document.documentElement) return;

  // =====================================================================
  // 二、嗅探 + UI
  // =====================================================================
  var found = [];          // [{url, from}]
  var fab = null, panel = null, listEl = null, logEl = null, busy = false;
  var job = null;          // 当前下载任务的进度界面引用（重绘时保住进度）

  function addUrl(u, from) {
    if (!u) return;
    u = String(u);
    if (!/\.m3u8(\?|#|$)/i.test(u)) return;
    if (u.indexOf('blob:') === 0) return;
    try { u = new URL(u, location.href).href; } catch (e) { }
    for (var i = 0; i < found.length; i++) if (found[i].url === u) return;
    if (window.top !== window) {
      try { window.top.postMessage({ __viaM3u8: u, from: from || 'iframe' }, '*'); } catch (e) { }
      return;
    }
    found.push({ url: u, from: from || 'net' });
    render();
  }

  // 2.1 网络嗅探
  (function hookNet() {
    var open = XMLHttpRequest.prototype.open, send = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.open = function (m, u) {
      try { this.__u = u; } catch (e) { }
      return open.apply(this, arguments);
    };
    XMLHttpRequest.prototype.send = function () {
      try { if (this.__u) addUrl(this.__u, 'xhr'); } catch (e) { }
      return send.apply(this, arguments);
    };
    if (typeof window.fetch === 'function') {
      var of = window.fetch;
      window.fetch = function (input) {
        try { addUrl(typeof input === 'string' ? input : (input && input.url), 'fetch'); } catch (e) { }
        return of.apply(this, arguments);
      };
    }
  })();

  // 2.2 资源 / DOM 扫描
  function scanPerf() {
    try {
      var es = performance.getEntriesByType('resource') || [];
      for (var i = 0; i < es.length; i++) addUrl(es[i].name, 'performance');
    } catch (e) { }
  }
  function scanDom() {
    try {
      var vs = document.querySelectorAll('video,source,audio');
      for (var i = 0; i < vs.length; i++) addUrl(vs[i].currentSrc || vs[i].src, 'dom');
    } catch (e) { }
  }
  function rescan() { scanPerf(); scanDom(); }

  if (window.top === window) {
    try {
      window.addEventListener('message', function (e) {
        var d = e.data;
        if (d && typeof d === 'object' && d.__viaM3u8) addUrl(d.__viaM3u8, d.from || 'iframe');
      }, false);
    } catch (e) { }
  }

  // =====================================================================
  // 三、界面
  // =====================================================================
  var CSS = '' +
    '#__vm3{position:fixed!important;z-index:2147483647!important;width:72px!important;height:72px!important;' +
    'left:auto;top:auto;right:12px;bottom:96px;margin:0!important;padding:0!important;border:0!important;' +
    'border-radius:50%!important;background:#1a73e8!important;color:#fff!important;' +
    'display:flex!important;align-items:center!important;justify-content:center!important;' +
    'font:700 15px/1 -apple-system,"Microsoft YaHei",sans-serif!important;letter-spacing:.5px;' +
    'box-shadow:0 4px 14px rgba(0,0,0,.4)!important;opacity:.92;' +
    'user-select:none!important;-webkit-user-select:none!important;-webkit-tap-highlight-color:transparent!important;' +
    'touch-action:none!important;cursor:grab!important;will-change:left,top;' +
    'transition:opacity .15s,transform .15s}' +
    '#__vm3.drag{cursor:grabbing!important;opacity:1!important;transform:scale(1.08)!important;transition:none!important}' +
    '#__vm3.on{background:#e8710a!important}' +
    '#__vmp{position:fixed!important;z-index:2147483647!important;left:8px;right:8px;bottom:8px;' +
    'max-height:76vh;overflow:auto;overscroll-behavior:contain;-webkit-overflow-scrolling:touch;' +
    'background:#fff!important;color:#222!important;border-radius:14px;box-shadow:0 8px 30px rgba(0,0,0,.4);' +
    'font:13px/1.55 -apple-system,"Microsoft YaHei",sans-serif!important;padding:10px 12px;' +
    'margin:0!important;width:auto!important;max-width:calc(100vw - 16px)!important;border:0!important;' +
    'top:auto!important;right:8px!important;bottom:8px!important;left:8px!important}' +
    'div#__vmp{display:none}' +
    'div#__vmp.show{display:block!important}' +
    '#__vmp::backdrop{background:rgba(0,0,0,.35)}' +
    '#__vmp h3{margin:2px 0 8px;font-size:15px;display:flex;justify-content:space-between;align-items:center}' +
    '#__vmp .x{color:#888;font-weight:400;padding:0 6px;font-size:18px}' +
    '#__vmp .x.back{font-size:12px;background:#f1f3f5;border-radius:6px;padding:3px 8px;margin-right:4px}' +
    '#__vmp h3>span{display:flex;align-items:center}' +
    '#__vmp .row{display:flex;gap:6px;align-items:center;padding:7px 0;border-top:1px solid #eee}' +
    '#__vmp .row .t{flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-size:12px;color:#444}' +
    '#__vmp button{border:0;border-radius:8px;padding:6px 11px;font-size:12px;background:#eef2ff;color:#1a56db}' +
    '#__vmp button.go{background:#1a73e8;color:#fff}' +
    '#__vmp button.danger{background:#fdecec;color:#c62828}' +
    '#__vmp .hint{color:#888;font-size:11px;margin:6px 0}' +
    '#__vmp .bar{position:relative;height:14px;background:#e6e9ee;border-radius:7px;overflow:hidden;margin:8px 0 2px;' +
    'box-shadow:inset 0 1px 2px rgba(0,0,0,.08)}' +
    '#__vmp .bar i{display:block;height:100%;width:0;background:linear-gradient(90deg,#1a73e8,#4f9bff);' +
    'transition:width .25s ease-out}' +
    '#__vmp .bar.done i{background:linear-gradient(90deg,#2e9e4f,#5cc47a)}' +
    '#__vmp .bar.indet i{width:35%;animation:vm3slide 1.1s linear infinite}' +
    '@keyframes vm3slide{0%{transform:translateX(-100%)}100%{transform:translateX(300%)}}' +
    '#__vmp .row{flex-wrap:wrap}' +
    '#__vmp .stat{font-size:11px;color:#333;margin:2px 0 6px;font-variant-numeric:tabular-nums}' +
    '#__vmp .log{white-space:pre-wrap;font:11px/1.5 monospace;color:#555;max-height:22vh;overflow:auto;' +
    'background:#fafafa;border-radius:8px;padding:6px;margin-top:6px}' +
    '#__vmp input{flex:1;min-width:0;border:1px solid #ddd;border-radius:8px;padding:6px 8px;font-size:12px}';

  function el(tag, cls, text) {
    var e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text != null) e.textContent = text;
    return e;
  }

  function log(s) {
    if (!logEl) return;
    logEl.textContent += (logEl.textContent ? '\n' : '') + s;
    logEl.scrollTop = logEl.scrollHeight;
  }

  var FAB_SIZE = 72, POS_KEY = '__viaM3U8.pos';

  function loadPos() {
    try {
      var s = localStorage.getItem(POS_KEY);
      if (s) { var p = JSON.parse(s); if (p && typeof p.rx === 'number' && typeof p.ry === 'number') return p; }
    } catch (e) { }
    return null;
  }
  function savePos(rx, ry) {
    try { localStorage.setItem(POS_KEY, JSON.stringify({ rx: rx, ry: ry })); } catch (e) { }
  }
  function clamp(v, lo, hi) { return v < lo ? lo : (v > hi ? hi : v); }

  // 把记住的相对位置换算成像素；不记住就用默认右下角
  function applyPos(animate) {
    if (!fab) return;
    var w = window.innerWidth || document.documentElement.clientWidth;
    var h = window.innerHeight || document.documentElement.clientHeight;
    var maxX = Math.max(0, w - FAB_SIZE - 6), maxY = Math.max(0, h - FAB_SIZE - 6);
    var p = loadPos();
    if (!p) {
      fab.style.left = 'auto'; fab.style.top = 'auto';
      fab.style.right = '12px'; fab.style.bottom = '96px';
      return;
    }
    var x = clamp(p.rx * maxX, 6, maxX);
    var y = clamp(p.ry * maxY, 6, maxY);
    if (animate) fab.style.transition = 'left .18s ease-out, top .18s ease-out';
    fab.style.left = Math.round(x) + 'px';
    fab.style.top = Math.round(y) + 'px';
    fab.style.right = 'auto'; fab.style.bottom = 'auto';
    if (animate) setTimeout(function () { if (fab) fab.style.transition = ''; }, 220);
  }

  function snapToEdge() {
    var w = window.innerWidth || document.documentElement.clientWidth;
    var h = window.innerHeight || document.documentElement.clientHeight;
    var maxX = Math.max(0, w - FAB_SIZE - 6), maxY = Math.max(0, h - FAB_SIZE - 6);
    var r = fab.getBoundingClientRect();
    var x = r.left + FAB_SIZE / 2 < w / 2 ? 6 : maxX;
    var y = clamp(r.top, 6, maxY);
    fab.style.transition = 'left .18s ease-out, top .18s ease-out';
    fab.style.left = Math.round(x) + 'px';
    fab.style.top = Math.round(y) + 'px';
    fab.style.right = 'auto'; fab.style.bottom = 'auto';
    setTimeout(function () { if (fab) fab.style.transition = ''; }, 220);
    if (maxX > 0 && maxY > 0) savePos(x / maxX, y / maxY);
  }

  // 拖动 + 点按：拖动超过 10px 算拖，松手吸到左右边；没动就是打开面板
  function makeDraggable() {
    var drag = null;
    fab.addEventListener('pointerdown', function (e) {
      if (e.button != null && e.button !== 0) return;
      e.preventDefault(); e.stopPropagation();
      try { fab.setPointerCapture(e.pointerId); } catch (err) { }
      var r = fab.getBoundingClientRect();
      drag = { id: e.pointerId, sx: e.clientX, sy: e.clientY, ox: r.left, oy: r.top, moved: false };
      fab.classList.add('drag');
    }, true);

    fab.addEventListener('pointermove', function (e) {
      if (!drag || e.pointerId !== drag.id) return;
      e.preventDefault(); e.stopPropagation();
      var dx = e.clientX - drag.sx, dy = e.clientY - drag.sy;
      if (!drag.moved && Math.abs(dx) + Math.abs(dy) > 10) drag.moved = true;
      if (!drag.moved) return;
      var w = window.innerWidth, h = window.innerHeight;
      var x = clamp(drag.ox + dx, 6, Math.max(6, w - FAB_SIZE - 6));
      var y = clamp(drag.oy + dy, 6, Math.max(6, h - FAB_SIZE - 6));
      fab.style.left = Math.round(x) + 'px';
      fab.style.top = Math.round(y) + 'px';
      fab.style.right = 'auto'; fab.style.bottom = 'auto';
    }, true);

    function finish(e, cancelled) {
      if (!drag || (e && e.pointerId !== drag.id)) return;
      var moved = drag.moved;
      drag = null;
      fab.classList.remove('drag');
      try { fab.releasePointerCapture(e.pointerId); } catch (err) { }
      if (moved || cancelled) snapToEdge();
      else togglePanel();
    }
    fab.addEventListener('pointerup', function (e) { e.preventDefault(); e.stopPropagation(); finish(e, false); }, true);
    fab.addEventListener('pointercancel', function (e) { finish(e, true); }, true);

    // 拦掉冒泡出去的 click，免得触发页面上广告/播放器的点击
    fab.addEventListener('click', function (e) { e.preventDefault(); e.stopPropagation(); }, true);
    fab.addEventListener('mousedown', function (e) { e.preventDefault(); e.stopPropagation(); }, true);
    fab.addEventListener('touchstart', function (e) { e.stopPropagation(); }, { passive: true, capture: true });
    fab.addEventListener('contextmenu', function (e) { e.preventDefault(); });

    window.addEventListener('resize', function () { applyPos(); }, false);
    window.addEventListener('orientationchange', function () { setTimeout(function () { applyPos(); }, 250); }, false);
  }

  function resetPos() {
    try { localStorage.removeItem(POS_KEY); } catch (e) { }
    applyPos(true);
    log('按钮位置已重置到右下角');
  }

  function render() {
    if (window.top !== window) return;
    if (!fab) {
      var st = document.createElement('style');
      st.textContent = CSS;
      (document.head || document.documentElement).appendChild(st);

      fab = el('div');
      fab.id = '__vm3';
      fab.textContent = 'M3U8';
      document.documentElement.appendChild(fab);
      makeDraggable();
      applyPos();

    }
    ensurePanel();
    // 每次有更新都把按钮/面板重新插到 <html> 末尾，保证压在广告层上面
    if (!fab.classList.contains('drag')) {
      try {
        if (panel.tagName !== 'DIALOG') document.documentElement.appendChild(panel);
        document.documentElement.appendChild(fab);
      } catch (e) { }
    }
    fab.style.display = 'block';
    fab.classList.toggle('on', found.length > 0);
    if (isPanelOpen() && !job) drawList();
  }

  // 面板优先用 <dialog>.showModal()：顶层渲染，页面里任何 z-index / 广告层都盖不住
  function ensurePanel() {
    if (panel) return;
    var d = null;
    try {
      d = document.createElement('dialog');
      if (typeof d.showModal !== 'function') d = null;
    } catch (e) { d = null; }
    if (d) {
      panel = d;
      panel.id = '__vmp';
      panel.addEventListener('cancel', function (e) { e.preventDefault(); closePanel(); });
      panel.addEventListener('click', function (e) { if (e.target === panel) closePanel(); });
    } else {
      panel = el('div');
      panel.id = '__vmp';
    }
    isolateEvents(panel);
    document.documentElement.appendChild(panel);
  }

  // 面板里所有事件都别再冒泡出去，免得触发页面/广告挂在 document 上的点击
  function isolateEvents(node) {
    ['click', 'dblclick', 'mousedown', 'mouseup', 'touchstart', 'touchend',
      'pointerdown', 'pointerup', 'wheel', 'contextmenu'].forEach(function (t) {
        node.addEventListener(t, function (e) { e.stopPropagation(); }, false);
      });
  }

  function isPanelOpen() {
    if (!panel) return false;
    return panel.tagName === 'DIALOG' ? !!panel.open : panel.classList.contains('show');
  }

  function openPanel() {
    if (!job || !panel.children.length) drawList();
    if (panel.tagName === 'DIALOG') {
      try { panel.showModal(); return; } catch (e) { }
    }
    panel.classList.add('show');
    try { document.documentElement.appendChild(panel); } catch (e) { }
  }

  function closePanel() {
    if (!panel) return;
    if (panel.tagName === 'DIALOG') { try { panel.close(); } catch (e) { } }
    panel.classList.remove('show');
  }

  // 页面广告常常也是「固定定位 + 最大 z-index」，谁在后面谁在上面。
  // 每 3 秒检查一次，把该在最上面的那个（面板打开时是面板，否则是按钮）挪到末尾。
  function keepOnTop() {
    setInterval(function () {
      if (!fab || fab.classList.contains('drag')) return;
      try {
        // 面板是 dialog 时它在顶层，不用管；div 兜底时打开就压到按钮上面
        var want = (panel && panel.tagName !== 'DIALOG' && panel.classList.contains('show')) ? panel : fab;
        if (document.documentElement.lastElementChild !== want) document.documentElement.appendChild(want);
      } catch (e) { }
    }, 3000);
  }

  function togglePanel() {
    if (isPanelOpen()) closePanel();
    else openPanel();
  }

  function drawList() {
    if (job) return;   // 有任务时不覆盖进度界面
    panel.innerHTML = '';
    var h = el('h3');
    h.appendChild(el('span', '', 'M3U8 解析下载'));
    var x = el('span', 'x', '×');
    x.addEventListener('click', closePanel);
    h.appendChild(x);
    panel.appendChild(h);

    var bar = el('div', 'row');
    var inp = document.createElement('input');
    inp.placeholder = '手动粘贴 m3u8 链接';
    var addBtn = el('button', '', '添加');
    addBtn.addEventListener('click', function () {
      if (inp.value.trim()) { addUrl(inp.value.trim(), 'manual'); inp.value = ''; drawList(); }
    });
    bar.appendChild(inp); bar.appendChild(addBtn);
    panel.appendChild(bar);

    listEl = el('div');
    panel.appendChild(listEl);

    var foot = el('div', 'row');
    foot.appendChild(el('div', 't', '按住按钮可拖动，松手自动贴边，位置会记住'));
    var rst = el('button', '', '重置按钮位置');
    rst.addEventListener('click', resetPos);
    foot.appendChild(rst);
    panel.appendChild(foot);

    logEl = el('div', 'log');
    panel.appendChild(logEl);

    if (!found.length) {
      listEl.appendChild(el('div', 'hint', '还没发现 m3u8。先播放视频，等几秒再点这个按钮；也可以手动粘贴链接。'));
    }
    found.slice().reverse().forEach(function (item, idx) {
      var row = el('div', 'row');
      var t = el('div', 't', shortUrl(item.url));
      t.title = item.url;
      row.appendChild(t);

      var copy = el('button', '', '复制');
      copy.addEventListener('click', function () { copyText(item.url); });
      row.appendChild(copy);

      var go = el('button', 'go', '解析');
      go.addEventListener('click', function () { parseAndShow(item.url); });
      row.appendChild(go);
      listEl.appendChild(row);
    });
  }

  function shortUrl(u) {
    try {
      var x = new URL(u);
      var p = x.pathname.split('/').pop() || '/';
      return x.host + ' …/' + decodeURIComponent(p).slice(0, 28);
    } catch (e) { return u.slice(0, 40); }
  }

  function copyText(s) {
    try {
      if (navigator.clipboard && navigator.clipboard.writeText) { navigator.clipboard.writeText(s); }
      else {
        var ta = document.createElement('textarea');
        ta.value = s; document.body.appendChild(ta); ta.select(); document.execCommand('copy');
        document.body.removeChild(ta);
      }
      log('已复制链接');
    } catch (e) { log('复制失败：' + e.message); }
  }

  function notice(msg) {
    log(msg);
  }

  // 解析：主列表 → 选清晰度；媒体列表 → 直接下载
  async function parseAndShow(url) {
    if (busy) return;
    busy = true;
    try {
      log('解析 ' + shortUrl(url));
      var r = await HLS.load(url, {});
      if (r.kind === 'master') {
        busy = false;
        showVariants(r, url);
        return;
      }
      busy = false;
      showMedia(r.playlist, url);
    } catch (e) {
      busy = false;
      log('失败：' + e.message + '（跨域被拦时可试试复制链接到外部下载器）');
    }
  }

  function showVariants(r, url) {
    panel.innerHTML = '';
    var h = el('h3');
    h.appendChild(el('span', '', '选择清晰度'));
    var x = el('span', 'x', '×'); x.addEventListener('click', closePanel); h.appendChild(x);
    panel.appendChild(h);
    r.variants.forEach(function (v, i) {
      var row = el('div', 'row');
      var t = el('div', 't', (v.resolution || '未知分辨率') + '  ' + Math.round(v.bandwidth / 1000) + ' kbps' + (v.codecs ? '  ' + v.codecs : ''));
      row.appendChild(t);
      var b = el('button', 'go', '选这个');
      b.addEventListener('click', async function () {
        try {
          log('读取分片列表…');
          var r2 = await HLS.load(v.url, {});
          if (r2.kind === 'master') { showVariants(r2, v.url); return; }
          showMedia(r2.playlist, v.url);
        } catch (e) { log('失败：' + e.message); }
      });
      row.appendChild(b);
      panel.appendChild(row);
    });
    panel.appendChild(el('div', 'hint', '如果列表里有独立音轨（AUDIO 分组），本脚本只下视频轨。'));
    logEl = el('div', 'log');
    panel.appendChild(logEl);
  }

  function showMedia(pl, url) {
    panel.innerHTML = '';
    var total = pl.segments.length;
    // job 存住进度界面的引用，面板重绘/重开也不会丢进度
    job = { total: total, done: 0, bytes: 0, startAt: 0, running: false, fill: null, stat: null, bar: null };

    var h = el('h3');
    h.appendChild(el('span', '', '准备下载'));
    var right = el('span');
    var back = el('span', 'x back', '列表');
    back.title = '返回列表';
    back.addEventListener('click', function () {
      if (job && job.running) { log('正在下载，先「取消」或等完成再回列表'); return; }
      job = null; drawList();
    });
    right.appendChild(back);
    var x = el('span', 'x', '×');
    x.addEventListener('click', closePanel);
    right.appendChild(x);
    h.appendChild(right);
    panel.appendChild(h);

    panel.appendChild(el('div', 'hint',
      '分片 ' + total + ' 个 · 约 ' + fmtTime(pl.duration) +
      (pl.live ? ' · ⚠ 直播列表' : '') +
      (pl.segments[0].key && pl.segments[0].key.method ? ' · ' + pl.segments[0].key.method : ' · 未加密') +
      (pl.segments[0].map ? ' · fMP4' : ' · TS')));

    var bar = el('div', 'bar');
    var fill = el('i');
    bar.appendChild(fill);
    panel.appendChild(bar);
    var stat = el('div', 'stat', '0% · 0 / ' + total + ' 段 · 0.0 MB');
    panel.appendChild(stat);
    job.bar = bar; job.fill = fill; job.stat = stat;

    var row = el('div', 'row');
    var start = el('button', 'go', '开始下载');
    var cancel = el('button', 'danger', '取消');
    cancel.style.display = 'none';
    row.appendChild(start); row.appendChild(cancel);
    panel.appendChild(row);
    logEl = el('div', 'log');
    panel.appendChild(logEl);

    function paint(done, bytes) {
      var t = job || { total: total, startAt: 0 };
      var pct = t.total ? done * 100 / t.total : 0;
      if (fill.parentNode) fill.style.width = pct.toFixed(1) + '%';
      var secs = t.startAt ? (Date.now() - t.startAt) / 1000 : 0;
      var speed = (secs > 0.8 && bytes > 0) ? bytes / secs / 1048576 : 0;
      var eta = (done > 0 && t.total > done && secs > 0) ? secs * (t.total - done) / done : 0;
      var txt = pct.toFixed(0) + '% · ' + done + ' / ' + t.total + ' 段 · ' + (bytes / 1048576).toFixed(1) + ' MB';
      if (speed > 0) txt += ' · ' + speed.toFixed(1) + ' MB/s';
      if (eta > 0 && eta < 36000) txt += ' · 剩余 ' + fmtTime(eta);
      if (stat.parentNode) stat.textContent = txt;
    }
    job.paint = paint;

    var ctrl = null;
    cancel.addEventListener('click', function () {
      if (ctrl) ctrl.abort();
    });

    start.addEventListener('click', async function () {
      start.disabled = true;
      cancel.style.display = '';
      ctrl = typeof AbortController !== 'undefined' ? new AbortController() : null;
      if (!job) job = { total: total, done: 0, bytes: 0, startAt: 0, fill: fill, stat: stat, bar: bar };
      if (writeTimer) { clearInterval(writeTimer); writeTimer = null; }
      job.startAt = Date.now(); job.running = true;
      log('开始下载 ' + total + ' 个分片…');
      try {
        var res = await HLS.download(url, pl, {
          signal: ctrl ? ctrl.signal : null,
          concurrency: 6,
          onProgress: function (done, totalN, bytes) {
            paint(done, bytes);
            if (done === totalN || done % 50 === 0) {
              log('  ' + done + '/' + totalN + '  ' + (bytes / 1048576).toFixed(1) + ' MB');
            }
          }
        });
        job.running = false;
        if (fill.parentNode) fill.style.width = '100%';
        if (bar.parentNode) bar.classList.add('done');
        if (stat.parentNode) stat.textContent = '100% · 合并完成 · ' + (res.bytes / 1048576).toFixed(1) + ' MB';
        var name = guessName(url, res.ext);
        log('合并完成：' + (res.bytes / 1048576).toFixed(1) + ' MB');
        finishSave(res.blob, name, res.bytes);
      } catch (e) {
        job.running = false;
        if (stat.parentNode) stat.textContent = '已停止 · ' + (e && e.message ? e.message : e);
        log('失败：' + (e && e.message ? e.message : e));
      }
      start.disabled = false;
      cancel.style.display = 'none';
    });
  }

  function guessName(url, ext) {
    var t = (document.title || '').replace(/[\\\/:*?"<>|\r\n\t]/g, ' ').replace(/\s+/g, ' ').trim();
    if (!t) {
      try { t = decodeURIComponent((new URL(url).pathname.split('/').pop() || 'video').replace(/\.m3u8$/i, '')); } catch (e) { t = 'video'; }
    }
    if (t.length > 60) t = t.slice(0, 60);
    return t + '.' + ext;
  }

  // ---- 保存 ----
  // blob 只做一次，<a download> 一直留着：重试保存不用重新下载，
  // 也不会因为「等不及点新窗口」把整份文件再加载一遍。
  var saves = {};
  var writeTimer = null;

  // 浏览器把 Blob 写进存储这一段没有 API 能读进度，
  // 只能用“滚动条 + 计时”告诉用户还在动，别当成卡死。
  function watchWrite(bytes) {
    if (writeTimer) { clearInterval(writeTimer); writeTimer = null; }
    if (!job || !job.bar) return;
    var bar = job.bar, stat = job.stat;
    var mb = (bytes / 1048576).toFixed(1);
    bar.classList.remove('done');
    bar.classList.add('indet');
    if (bar.children[0]) { bar.children[0].style.width = '35%'; }
    var t0 = Date.now(), warned = false;
    if (stat.parentNode) stat.textContent = '浏览器写盘中… 0s · ' + mb + ' MB（这段进度系统不给接口，只能看时间来）';
    job.writeDone = function () {
      if (writeTimer) { clearInterval(writeTimer); writeTimer = null; }
      bar.classList.remove('indet');
      bar.classList.add('done');
      if (bar.children[0]) bar.children[0].style.width = '100%';
      if (stat.parentNode) stat.textContent = '已交给浏览器 · ' + mb + ' MB';
    };
    writeTimer = setInterval(function () {
      if (!bar.parentNode) { clearInterval(writeTimer); writeTimer = null; return; }
      var sec = Math.round((Date.now() - t0) / 1000);
      if (stat.parentNode) {
        stat.textContent = '浏览器写盘中… ' + sec + 's · ' + mb + ' MB（这段进度系统不给接口，只能看时间来）';
      }
      if (!warned && sec >= 15) {
        warned = true;
        log('15 秒了还在写是正常的（100MB 以上常见）。别点「浏览器打开」，那是重新加载一遍。');
      }
    }, 1000);
  }

  function makeSave(blob, name) {
    var s = saves[name];
    if (s) return s;
    var url = URL.createObjectURL(blob);
    var a = document.createElement('a');
    a.href = url; a.download = name; a.rel = 'noopener';
    a.style.display = 'none';
    // 别让这次点击冒泡出去触发页面/广告的 document 监听
    a.addEventListener('click', function (e) { e.stopPropagation(); }, false);
    document.documentElement.appendChild(a);
    s = saves[name] = { url: url, a: a, blob: blob, name: name };
    return s;
  }

  function fireSave(s) {
    try { s.a.click(); return true; }
    catch (e) { log('保存失败：' + e.message); return false; }
  }

  function releaseSaves() {
    Object.keys(saves).forEach(function (k) {
      try { URL.revokeObjectURL(saves[k].url); } catch (e) { }
      try { if (saves[k].a.parentNode) saves[k].a.parentNode.removeChild(saves[k].a); } catch (e) { }
    });
    saves = {};
  }

  function shareFile(s) {
    try {
      var f = new File([s.blob], s.name, { type: s.blob.type || 'application/octet-stream' });
      if (navigator.canShare && navigator.canShare({ files: [f] })) {
        navigator.share({ files: [f], title: s.name }).then(function () {
          log('已通过系统分享保存');
        }).catch(function (e) { log('分享取消或失败：' + (e && e.message ? e.message : e)); });
      } else {
        log('这个浏览器不支持「分享文件」，用「重新保存」吧');
      }
    } catch (e) { log('分享失败：' + e.message); }
  }

  function finishSave(blob, name, bytes) {
    var s = makeSave(blob, name);
    var mb = (bytes / 1048576).toFixed(1);
    log('已交给浏览器保存：' + name + '（' + mb + ' MB）');
    log('浏览器要把这份数据写进手机存储，不是脚本在算：50MB 约 5~15 秒，150MB 可能 30~90 秒甚至更久。');
    log('这段时间别关页面、也别点「浏览器打开」——那是把同一个文件重新加载一遍，只会更慢。');
    fireSave(s);
    watchWrite(bytes);

    var row = el('div', 'row');
    var again = el('button', 'go', '重新保存');
    again.addEventListener('click', function () {
      if (fireSave(s)) log('已重新触发保存（数据在内存里，不会重新下载）');
    });
    row.appendChild(again);

    var share = el('button', '', '分享到…');
    share.addEventListener('click', function () { shareFile(s); });
    row.appendChild(share);

    var done = el('button', '', '写完了');
    done.addEventListener('click', function () {
      if (job && job.writeDone) job.writeDone();
      log('已确认写入完成（如果浏览器下载通知还在转圈，说明还没完）');
    });
    row.appendChild(done);

    var open = el('button', '', '浏览器打开');
    open.addEventListener('click', function () {
      if (!confirm('「浏览器打开」会把整份文件重新加载一遍，大文件会非常慢。\n\n确定要打开吗？')) return;
      try { window.open(s.url, '_blank'); } catch (e) { log('打开失败：' + e.message); }
    });
    row.appendChild(open);
    panel.appendChild(row);
  }

  if (typeof window !== 'undefined') window.__viaM3U8Test = { finishSave: finishSave, releaseSaves: releaseSaves, showMedia: showMedia, openPanel: openPanel, getJob: function () { return job; } };

  function fmtTime(s) {
    s = Math.round(s || 0);
    var m = Math.floor(s / 60), h = Math.floor(m / 60);
    m = m % 60; s = s % 60;
    return (h ? h + ':' : '') + (m < 10 && h ? '0' : '') + m + ':' + (s < 10 ? '0' : '') + s;
  }

  // =====================================================================
  // 四、启动扫描
  // =====================================================================
  if (window.top === window) {
    try { render(); } catch (e) { }
    try { keepOnTop(); } catch (e) { }
    try { window.addEventListener('pagehide', releaseSaves, false); } catch (e) { }
    setTimeout(rescan, 800);
    setTimeout(rescan, 2500);
    var n = 0, timer = setInterval(function () {
      rescan();
      if (++n > 20) clearInterval(timer);
    }, 1500);
    try {
      new MutationObserver(function () { scanDom(); }).observe(document.documentElement, {
        childList: true, subtree: true, attributes: true, attributeFilter: ['src']
      });
    } catch (e) { }
  } else {
    // iframe 里也嗅探，但只往顶层发消息
    setTimeout(rescan, 800);
  }
})();
