/**
 * m3u8 嗅探脚本 - 注入到用户访问的每个页面
 *
 * 功能:
 * 1. 网络层嗅探: Hook XHR / fetch，捕获播放器动态请求的 m3u8 (含 auth_key 等签名参数)
 * 2. 历史嗅探: 读取 performance 资源记录，覆盖注入前已发生的请求
 * 3. DOM 扫描: 扫描 video/source 标签 + MutationObserver 监听后续插入
 * 4. 悬浮工具栏: 后退/前进/地址栏/视频选择器/下载按钮/实时进度
 */
(function () {
  if (window.__m3u8SnifferLoaded) return;
  window.__m3u8SnifferLoaded = true;

  var found = []; // [{url, source}]，按发现顺序，最新的在末尾

  function isM3u8Url(u) {
    try { return /\.m3u8(\?|#|$)/i.test(u); } catch (e) { return false; }
  }

  // 已下载完成的视频 URL：完成按钮变「已下载 ✓」禁用，换视频才恢复
  //（2026-12-11 用户实报「下载完显示下载视频，不会再次误点击下载吗」——
  //  终态后任务已出队，再点会真的重新下载）
  var downloadedURL = null;

  function record(u, source) {
    if (!u) return;
    u = String(u);
    if (!isM3u8Url(u)) return;
    for (var i = 0; i < found.length; i++) {
      if (found[i].url === u) return;
    }
    found.push({ url: u, source: source });
    renderSelect();
    updateButton();
  }

  // ---- 网络嗅探: Hook XHR ----
  var origOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (method, url) {
    try { record(url, '网络'); } catch (e) {}
    return origOpen.apply(this, arguments);
  };

  // ---- 网络嗅探: Hook fetch ----
  if (window.fetch) {
    var origFetch = window.fetch;
    window.fetch = function (input) {
      try {
        var u = typeof input === 'string' ? input : (input && input.url);
        record(u, '网络');
      } catch (e) {}
      return origFetch.apply(this, arguments);
    };
  }

  // ---- 历史请求 (注入前播放器已加载的) ----
  try {
    var entries = performance.getEntriesByType('resource');
    for (var j = 0; j < entries.length; j++) record(entries[j].name, '历史');
  } catch (e) {}

  // ---- DOM 扫描 ----
  function scanDom() {
    var nodes = document.querySelectorAll('video, source');
    for (var i = 0; i < nodes.length; i++) {
      var s = nodes[i].src || nodes[i].getAttribute('src');
      if (s) record(s, '元素');
    }
  }
  scanDom();
  var mo = new MutationObserver(function () { scanDom(); });
  mo.observe(document.documentElement, { childList: true, subtree: true });

  // ---- 悬浮工具栏 ----
  // Swift 壳已有原生地址栏/前进后退：只保留右下角「候选流 + 下载」。
  // pywebview 旧壳没有 __sdNativeShell，仍显示完整顶部工具栏。
  var nativeShell = !!window.__sdNativeShell;
  if (nativeShell && !document.getElementById('sd-paper-style')) {
    var style = document.createElement('style');
    style.id = 'sd-paper-style';
    style.textContent =
      // 播放器控制条贴着画面底边，右下角浮层原本 bottom:12 会盖住字幕/弹幕/全屏等按钮；
      // 上移到 76pt 让整条控制条露出来（浮层自身高约 44pt，顶边落在控制条上方）。
      '.sd-paper-bar{position:fixed;right:12px;bottom:88px;z-index:2147483647;display:flex;align-items:center;gap:8px;padding:8px 10px;' +
      'background:rgba(242,240,234,.96);color:#1C1E1F;border:1px solid #E4E0D6;border-radius:8px;' +
      'font:13px -apple-system,"Helvetica Neue","PingFang SC",sans-serif;box-shadow:0 1px 4px rgba(28,30,31,.10)}' +
      '.sd-paper-handle{cursor:grab;user-select:none;-webkit-user-select:none;touch-action:none;padding:0 2px 0 0;' +
      'font:13px -apple-system,sans-serif;letter-spacing:-2px;color:#8C9190}' +
      '.sd-paper-handle:active{cursor:grabbing}' +
      '.sd-paper-select{max-width:200px;border:1px solid #C2BFB8;border-radius:6px;padding:5px 6px;background:#E7E4DE;color:#1C1E1F;' +
      'font:12px -apple-system,"PingFang SC",sans-serif;outline:none}' +
      '.sd-paper-button{border:0;border-radius:6px;padding:6px 14px;white-space:nowrap;font:500 13px -apple-system,"PingFang SC",sans-serif;' +
      'color:#F2F0EA;background:#A05243;cursor:pointer}' +
      '.sd-paper-button:disabled{background:#8C9190;cursor:not-allowed}' +
      '@media(prefers-color-scheme:dark){' +
      '.sd-paper-bar{background:rgba(20,23,26,.96);color:#EDEAE2;border-color:#262A2B;box-shadow:0 1px 4px rgba(0,0,0,.25)}' +
      '.sd-paper-select{background:#1F2325;color:#EDEAE2;border-color:#3A4041}' +
      '.sd-paper-button{color:#14171A;background:#C46F5D}.sd-paper-button:disabled{background:#6E7476}}';
    (document.head || document.documentElement).appendChild(style);
  }
  var bar = document.createElement('div');
  if (nativeShell) {
    bar.className = 'sd-paper-bar';
  } else {
    bar.setAttribute('style',
      'position:fixed;top:0;left:0;right:0;z-index:2147483647;' +
      'display:flex;align-items:center;gap:8px;padding:8px 12px;' +
      'background:#F2F0EA;color:#1C1E1F;border-bottom:1px solid #E4E0D6;' +
      'font:13px -apple-system,"Helvetica Neue","PingFang SC",sans-serif;' +
      'box-shadow:0 1px 4px rgba(28,30,31,.10);');
  }

  if (nativeShell) {
    // 左侧把手：按住拖动浮层；位置记在 localStorage，下次打开沿用。
    var handle = document.createElement('span');
    handle.className = 'sd-paper-handle';
    handle.textContent = '⁞⁞';
    handle.title = '拖动调整位置';
    var KEY = 'sd-bar-pos';
    var pos = null;
    try { pos = JSON.parse(localStorage.getItem(KEY) || 'null'); } catch (e) {}
    function place(p) {
      bar.style.right = 'auto';
      bar.style.bottom = 'auto';
      bar.style.left = Math.round(p.x) + 'px';
      bar.style.top = Math.round(p.y) + 'px';
    }
    if (pos && isFinite(pos.x) && isFinite(pos.y)) place(pos);
    var drag = null;
    handle.addEventListener('mousedown', function (e) {
      var r = bar.getBoundingClientRect();
      drag = { dx: e.clientX - r.left, dy: e.clientY - r.top };
      e.preventDefault();
    });
    document.addEventListener('mousemove', function (e) {
      if (!drag) return;
      var x = Math.max(0, Math.min(window.innerWidth - bar.offsetWidth, e.clientX - drag.dx));
      var y = Math.max(0, Math.min(window.innerHeight - bar.offsetHeight, e.clientY - drag.dy));
      place({ x: x, y: y });
    });
    document.addEventListener('mouseup', function () {
      if (!drag) return;
      drag = null;
      try { localStorage.setItem(KEY, JSON.stringify({ x: bar.offsetLeft, y: bar.offsetTop })); } catch (e) {}
    });
    bar.appendChild(handle);
  }

  function makeBtn() {
    var b = document.createElement('button');
    b.setAttribute('style',
      'border:0;border-radius:6px;padding:5px 10px;white-space:nowrap;' +
      'font:13px -apple-system,sans-serif;');
    return b;
  }

  var backBtn = makeBtn();
  backBtn.textContent = '←';
  backBtn.title = '后退';
  backBtn.setAttribute('style', backBtn.getAttribute('style') + 'background:#3a3a3c;color:#fff;cursor:pointer;');
  backBtn.onclick = function () { pywebview.api.back(); };

  var fwdBtn = makeBtn();
  fwdBtn.textContent = '→';
  fwdBtn.title = '前进';
  fwdBtn.setAttribute('style', fwdBtn.getAttribute('style') + 'background:#3a3a3c;color:#fff;cursor:pointer;');
  fwdBtn.onclick = function () { pywebview.api.forward(); };

  var addr = document.createElement('input');
  addr.setAttribute('style',
    'flex:1;min-width:120px;border:1px solid #48484a;border-radius:6px;padding:5px 8px;' +
    'background:#2c2c2e;color:#fff;font:13px -apple-system,sans-serif;outline:none;');
  addr.value = location.href;
  addr.addEventListener('keydown', function (e) {
    if (e.key === 'Enter' && addr.value.trim()) {
      var u = addr.value.trim();
      if (!/^https?:\/\//i.test(u)) u = 'https://' + u;
      pywebview.api.navigate(u);
    }
  });

  // 视频选择器: 发现多个 m3u8 时可切换，默认选最新 (通常是实际媒体列表)
  var sel = document.createElement('select');
  if (nativeShell) {
    sel.className = 'sd-paper-select';
  } else {
    sel.setAttribute('style',
      'max-width:200px;border:1px solid #48484a;border-radius:6px;padding:5px 6px;' +
      'background:#2c2c2e;color:#fff;font:12px -apple-system,sans-serif;outline:none;');
  }

  function renderSelect() {
    var previous = sel.value;
    while (sel.options.length) sel.remove(0);
    if (!found.length) {
      sel.appendChild(new Option('未检测到视频', ''));
      return;
    }
    for (var i = found.length - 1; i >= 0; i--) {
      var f = found[i];
      var short = f.url.length > 60 ? f.url.slice(0, 57) + '...' : f.url;
      sel.appendChild(new Option('[' + f.source + '] ' + short, f.url));
    }
    if (previous && found.some(function(f) { return f.url === previous; })) sel.value = previous;
  }
  renderSelect();

  var dlBtn = makeBtn();

  function setBtn(text, bg, color, disabled) {
    if (window.__sdDbg) console.log('[SNIFFER] setBtn:', text);
    if (nativeShell && dlBtn.textContent === text && dlBtn.disabled === !!disabled) return;
    dlBtn.textContent = text;
    dlBtn.disabled = !!disabled;
    if (nativeShell) {
      dlBtn.className = 'sd-paper-button';
      return;
    }
    dlBtn.setAttribute('style',
      'border:0;border-radius:6px;padding:5px 12px;white-space:nowrap;' +
      'font:13px -apple-system,sans-serif;color:' + color + ';' +
      'background:' + bg + ';cursor:' + (disabled ? 'not-allowed' : 'pointer') + ';');
  }

  function updateButton() {
    if (!found.length) {
      setBtn('未检测到视频', '#48484a', '#8e8e93', true);
      return;
    }
    var url = sel.value || (found.length ? found[found.length - 1].url : '');
    if (url && url === downloadedURL) {
      setBtn('已下载 ✓', '#48484a', '#fff', true);
      return;
    }
    // 本集已在下载库（原生注入 __sdDownloadedSorts）：再进页面浮层直接显示已下载
    // （2026-12-11 用户实报：ep09.mp4 已有，浮层却还是「下载视频」）
    var epNum = null;
    try {
      var m = (location.pathname || '').match(/\/ep-(\d+)/);
      if (m) epNum = parseInt(m[1], 10);
    } catch (e) {}
    if (epNum && window.__sdDownloadedSorts && window.__sdDownloadedSorts.indexOf(epNum) >= 0) {
      setBtn('已下载 ✓', '#48484a', '#fff', true);
      return;
    }
    setBtn('下载视频', '#30d158', '#fff', false);
  }
  updateButton();
  // 原生重注入已下载集号表（SPA 软导航进 ep-N 页）后重算按钮态
  document.addEventListener('sd-downloaded-sorts', function () { updateButton(); });

  // 取消 / 重试：下载中显示「取消」，失败后显示「重试」（B4）。
  var lastKnownURL = '';
  var taskByURL = new Map();
  var pendingURLs = new Set();
  function selectedURL() { return sel.value || (found.length ? found[found.length - 1].url : ''); }
  var cancelBtn = makeBtn();
  cancelBtn.className = nativeShell ? 'sd-paper-button' : '';
  cancelBtn.style.display = 'none';
  cancelBtn.onclick = function () {
    if (cancelBtn.dataset.mode === 'cancel') {
      if (nativeShell) {
        var id = taskByURL.get(selectedURL());
        if (id) pywebview.api.cancel_download(id);
      } else pywebview.api.cancel_download();
    } else if (cancelBtn.dataset.mode === 'retry') {
      if (nativeShell) startDownload();
      else if (lastKnownURL) pywebview.api.download(lastKnownURL, document.title || '');
    }
  };
  function showCancel() {
    cancelBtn.dataset.mode = 'cancel';
    cancelBtn.textContent = '取消';
    cancelBtn.style.display = '';
  }
  function showRetry() {
    cancelBtn.dataset.mode = 'retry';
    cancelBtn.textContent = '重试';
    cancelBtn.style.display = '';
  }
  function hideAux() { cancelBtn.style.display = 'none'; }

  function startDownload() {
    var url = selectedURL();
    if (!url || pendingURLs.has(url)) return;
    lastKnownURL = url;
    pendingURLs.add(url);
    setBtn('开始下载...', '#0a84ff', '#fff', true);
    if (!nativeShell) showCancel(); else hideAux();
    pywebview.api.download(url, document.title || '').then(function (r) {
      pendingURLs.delete(url);
      if (nativeShell && r && r.taskID) {
        taskByURL.set(url, r.taskID);
        pywebview.api.get_status(r.taskID, url).then(applyState);
      } else if (r && r.ok === false && url === selectedURL()) {
        setBtn('已在下载队列', '#5e5ce6', '#fff', false);
        setTimeout(updateButton, 1500);
        hideAux();
      }
    }).catch(function () {
      pendingURLs.delete(url);
      if (url === selectedURL()) { updateButton(); hideAux(); }
    });
  }
  dlBtn.onclick = startDownload;

  if (nativeShell) {
    bar.appendChild(sel);
    bar.appendChild(dlBtn);
    bar.appendChild(cancelBtn);
  } else {
    bar.appendChild(backBtn);
    bar.appendChild(fwdBtn);
    bar.appendChild(addr);
    bar.appendChild(sel);
    bar.appendChild(dlBtn);
    bar.appendChild(cancelBtn);
  }

  if (document.body) {
    document.body.appendChild(bar);
    // 旧 pywebview 壳的顶部工具栏需要留白；Swift 壳浮在右下角，不碰页面布局
    if (!nativeShell) {
      try {
        var pt = parseFloat(getComputedStyle(document.body).paddingTop || 0);
        document.body.style.paddingTop = (pt + 44) + 'px';
      } catch (e) {}
    }
  } else {
    document.documentElement.appendChild(bar);
  }

  // ---- 轮询下载状态 ----
  // 主通道：window.__sdStatus（原生每次状态变化经 __sdSetStatus 推送，同步变量）。
  // 2026-12-11 用户实报「浮层一直开始下载...」：原轮询走 pywebview.api.get_status()
  // 桥调用——桥 Promise 任何一环断掉（页面导航重注入/桥重建）按钮就永远卡死。
  // 现在轮询读推送变量（无桥依赖），桥 get_status 只做兜底（每 2s 一次）。
  var lastState = 'idle';
  var lastBridgePoll = 0;
  function applyState(st) {
    if (!st) return;
    if (nativeShell) {
      var url = selectedURL();
      if (pendingURLs.has(url)) return;
      if (st.state === 'idle') { updateButton(); hideAux(); return; }
      if (!st.id || st.url !== url) return;
      if (taskByURL.get(url) && taskByURL.get(url) !== st.id) return;
      taskByURL.set(url, st.id);
    }
    if (window.__sdDbg && st.state !== lastState) console.log('[SNIFFER] poll state:', lastState, '→', st.state);
    if (st.state === 'downloading') {
      var pct = st.total ? Math.round(st.current / st.total * 100) : 0;
      setBtn('下载中 ' + st.current + '/' + st.total + ' (' + pct + '%)', '#0a84ff', '#fff', true);
      showCancel();
    } else if (st.state === 'waiting' || st.state === 'parsing' || st.state === 'saving') {
      setBtn(st.state === 'waiting' ? '排队中...' : st.state === 'saving' ? '正在保存 MP4...' : '解析中...', '#5e5ce6', '#fff', true);
      showCancel();
    } else if (st.state === 'done' || st.state === 'error') {
      // 终态：完成 →「已下载 ✓」禁用（防止误点重复下载，2026-12-11 用户实报）；
      // 失败 → 恢复「下载视频」+ 重试入口。详情都在原生顶栏。
      if (st.state === 'done') {
        var finURL = nativeShell ? st.url : selectedURL();
        if (finURL) downloadedURL = finURL;
        setBtn('已下载 ✓', '#48484a', '#fff', true);
        hideAux();
      } else {
        hideAux();
        setBtn('下载视频', '#30d158', '#fff', false);
        if (nativeShell ? taskByURL.has(selectedURL()) : lastKnownURL) showRetry();
      }
    } else if (st.state === 'idle' && st.state !== lastState) {
      updateButton();
    }
    lastState = st.state;
  }
  sel.addEventListener('change', function () {
    hideAux();
    updateButton();
    if (!nativeShell) return;
    var url = selectedURL();
    pywebview.api.get_status(taskByURL.get(url) || '', url).then(function(st) {
      if (url === selectedURL()) applyState(st);
    }).catch(function(){});
  });
  setInterval(function () {
    var url = selectedURL();
    if (nativeShell) {
      var status = window.__sdStatusByURL && window.__sdStatusByURL.get(url);
      if (status) applyState(status);
    } else if (window.__sdStatus) applyState(window.__sdStatus);
    var now = Date.now();
    if (now - lastBridgePoll > 2000 && window.pywebview && pywebview.api) {
      lastBridgePoll = now;
      if (nativeShell) pywebview.api.get_status(taskByURL.get(url) || '', url).then(function(st) {
        if (url === selectedURL()) applyState(st);
      }).catch(function(){});
      else pywebview.api.get_status().then(applyState).catch(function(){});
    }
  }, 500);
})();
