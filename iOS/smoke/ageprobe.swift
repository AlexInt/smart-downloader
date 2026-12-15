import AppKit
import WebKit
import SwiftDownloadCore

// 年龄门探针（2026-12-04）：在 macOS 的 WKWebView 里装入 App 同一份
// AgeGateScript / AdCleanerScript，回答「首次进站年龄弹框为什么没显示」：
//  1. 弹窗节点什么时候被加进 DOM、又是不是被广告清理藏/删掉了（时间轴日志）
//  2. 关掉 AdCleaner 或 AgeGate 后行为是否不同（对照跑）
//
// 为什么在 Mac 上跑：iPhone 模拟器读不到 print，真机不方便反复「全新首次访问」；
// macOS 用非持久化数据存储即可每次都复现「第一次进站」。
//
// 用法（站点地址由命令行给，代码内不硬编码；绝不截图，只打印文本）：
//   bash iOS/smoke/build.sh        # 脚本已在共享包 SwiftDownloadCore 里
//   （或手动：swiftc -O -o ageprobe ageprobe.swift -I out/modules -L out/modules \
//      -lSwiftDownloadCore -framework AppKit -framework WebKit）
//   ./ageprobe "<首页 URL>" [等渲染秒数，默认 20] [both|adonly|ageonly|none] [宽 默认402] [高 默认874]
//
// 本地回归用例（年龄门正文命中广告词表，2026-12-04）：先起一个静态服务
//   python3 -m http.server 8899 --bind 127.0.0.1     # 在 iOS/smoke 目录里
//   ./ageprobe "http://127.0.0.1:8899/agegate-fixture.html" 6 both 402 569
//   ./ageprobe "http://127.0.0.1:8899/agegate-fixture.html?noga=1" 6 both 402 569
// 第一条期望 `ageGateKept` → `clicked` → `age-ok`；第二条期望页面级「继续观看」没被点
// （htmlClass 里不出现 wrongclick）。
//
// 判读：
//   ADDED/REMOVED  → 疑似年龄门的节点加/删（带 position/visibility/rect/时间）
//   BROWSER: adClean candidate/restored/removed → 广告清理对这个层的动作
//   BROWSER: ageGate scan/clicked/confirmed → 年龄门脚本的判定
//   DOM → 收尾快照：readyState / html.class / 还活着的全屏层 / data-dwhidden 数

/// 观察器：先于 App 脚本注入，记录「年龄门疑似节点」的加/删与广告层隐藏属性变化。
let watcherJS = #"""
(function () {
  var t0 = Date.now();
  function say(s) {
    try { window.webkit.messageHandlers.probe.postMessage(s); } catch (e) {}
  }
  function ageTxt(t) {
    if (!t) return false;
    if (/周岁|十八|成年|年龄|adult|age\s*(verification|gate|check)/i.test(t)) return true;
    return /(^|[^0-9])1[8８]([^0-9]|$)/.test(t);
  }
  function mark(kind, el) {
    var r = null, cs = null;
    try { r = el.getBoundingClientRect(); } catch (e) {}
    try { cs = getComputedStyle(el); } catch (e) {}
    var cls = '';
    try { cls = String(el.className || '').slice(0, 50); } catch (e) {}
    say(kind + ' <' + String(el.tagName).toLowerCase() + (el.id ? '#' + el.id : '') + '>' +
        (cls ? '.' + cls : '') +
        ' pos=' + (cs ? cs.position : '?') +
        ' vis=' + (cs ? cs.visibility : '?') +
        ' rect=' + (r ? Math.round(r.width) + 'x' + Math.round(r.height) : '?') +
        ' t=' + (Date.now() - t0) + 'ms');
  }
  function scan(nodes, kind) {
    for (var i = 0; i < nodes.length; i++) {
      var n = nodes[i];
      if (!n || n.nodeType !== 1) continue;
      var text = '';
      try { text = n.textContent || ''; } catch (e) {}
      if (text.length > 4000) continue;          // 整页容器不做文本判定，太贵
      if (ageTxt(text)) mark(kind, n);
    }
  }
  try {
    new MutationObserver(function (recs) {
      for (var i = 0; i < recs.length; i++) {
        scan(recs[i].addedNodes, 'ADDED');
        scan(recs[i].removedNodes, 'REMOVED');
      }
    }).observe(document, { childList: true, subtree: true });
  } catch (e) {}
  say('watcher-on');
})();
"""#

/// 收尾快照：只报告判定用的结构信息（不输出页面内容全文）。
let reportJS = #"""
(function () {
  function cs(el) { try { return getComputedStyle(el); } catch (e) { return null; } }
  function fullscreen(el) {
    try {
      var r = el.getBoundingClientRect();
      return r.width >= innerWidth * 0.9 && r.height >= innerHeight * 0.85;
    } catch (e) { return false; }
  }
  var layers = [];
  try {
    var kids = document.body ? document.body.children : [];
    for (var i = 0; i < kids.length; i++) {
      var k = kids[i];
      var s = cs(k);
      if (!s || s.position !== 'fixed') continue;
      if (!fullscreen(k)) continue;
      var t = '';
      try { t = (k.innerText || k.textContent || '').replace(/\s+/g, ' ').slice(0, 60); } catch (e) {}
      var html = '';
      try { html = String(k.outerHTML || '').replace(/\s+/g, ' ').slice(0, 800); } catch (e) {}
      layers.push({
        tag: k.tagName.toLowerCase(),
        cls: String(k.className || '').slice(0, 60),
        vis: s.visibility,
        hiddenByUs: k.getAttribute('data-dwhidden') === '1',
        text: t,
        html: html
      });
    }
  } catch (e) {}
  var dialogs = 0;
  try { dialogs = document.querySelectorAll('[role="dialog"],[role="alertdialog"],dialog[open]').length; } catch (e) {}
  // 年龄门几何：弹框/内容/按钮是否真的落在可视区内（只量尺寸，不截图）
  var gate = null;
  try {
    var g = document.querySelector('[role="dialog"],[role="alertdialog"],dialog[open]');
    if (g) {
      var gr = g.getBoundingClientRect();
      var gs = cs(g);
      var btns = [];
      var bl = g.querySelectorAll('button,[role="button"],a');
      for (var bi = 0; bi < bl.length && bi < 10; bi++) {
        var br = bl[bi].getBoundingClientRect();
        var label = (bl[bi].innerText || '').replace(/\s+/g, '').slice(0, 20);
        if (!label) continue;
        btns.push({ text: label, top: Math.round(br.top), bottom: Math.round(br.bottom),
                    h: Math.round(br.height), inViewport: br.top >= 0 && br.bottom <= innerHeight });
      }
      gate = {
        pos: gs.position,
        vis: gs.visibility,
        top: Math.round(gr.top),
        bottom: Math.round(gr.bottom),
        h: Math.round(gr.height),
        scrollH: g.scrollHeight,
        clientH: g.clientHeight,
        scrollTop: g.scrollTop,
        overflowY: gs.overflowY,
        alignItems: gs.alignItems,
        justify: gs.justifyContent,
        viewport: innerWidth + 'x' + innerHeight,
        buttons: btns
      };
    }
  } catch (e) {}
  var htmlStyle = {}, bodyStyle = {};
  try {
    var hs = cs(document.documentElement), bs = cs(document.body);
    htmlStyle = { overflow: hs.overflowY, filter: hs.filter, opacity: hs.opacity };
    bodyStyle = { overflow: bs.overflowY, position: bs.position, filter: bs.filter, opacity: bs.opacity };
  } catch (e) {}
  var hiddenByUs = 0;
  var all = [];
  try { all = document.querySelectorAll('[data-dwhidden]'); } catch (e) {}
  hiddenByUs = all.length;
  return JSON.stringify({
    url: location.href,
    ready: document.readyState,
    htmlClass: (document.documentElement.className || '').slice(0, 120),
    textLen: document.body ? document.body.innerText.length : 0,
    dialogs: dialogs,
    hiddenByUs: hiddenByUs,
    htmlStyle: htmlStyle,
    bodyStyle: bodyStyle,
    gate: gate,
    fullscreenFixedLayers: layers
  });
})();
"""#

final class Probe: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    let urlString: String
    let mode: String
    let waitSeconds: Double
    let viewWidth: Double
    let viewHeight: Double
    let bootAt = Date()
    var web: WKWebView!

    init(urlString: String, mode: String, waitSeconds: Double, viewWidth: Double, viewHeight: Double) {
        self.urlString = urlString
        self.mode = mode
        self.waitSeconds = waitSeconds
        self.viewWidth = viewWidth
        self.viewHeight = viewHeight
        super.init()
    }

    func stamp() -> String {
        String(format: "t=%.1fs", Date().timeIntervalSince(bootAt))
    }

    func start() {
        let config = WKWebViewConfiguration()
        // 非持久化存储 = 每次都等价「装上 App 后第一次进站」（没有 cookie/localStorage）
        config.websiteDataStore = WKWebsiteDataStore.nonPersistent()
        let controller = config.userContentController

        // 1) 观察器最先装，才能看到 App 脚本对节点的动作
        controller.addUserScript(WKUserScript(source: watcherJS,
                                              injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false))
        controller.add(self, name: "probe")

        // 2) 与 BrowserView.makeUIView 同序同参数（省掉与本次判定无关的嗅探/滚动脚本）
        if mode == "both" || mode == "adonly" {
            controller.addUserScript(WKUserScript(source: AdCleanerScript.source,
                                                  injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: false))
            controller.add(self, name: "adClean")
        }
        if mode == "both" || mode == "ageonly" {
            controller.addUserScript(WKUserScript(source: AgeGateScript.source,
                                                  injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: true))
            controller.add(self, name: "ageGate")
        }

        web = WKWebView(frame: NSRect(x: 0, y: 0, width: viewWidth, height: viewHeight), configuration: config)
        web.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        web.navigationDelegate = self
        print("PROBE mode=\(mode) \(stamp()) start \(urlString)")
        web.load(URLRequest(url: URL(string: urlString)!, timeoutInterval: 30))
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        let tag: String
        switch message.name {
        case "adClean": tag = "BROWSER: adClean"
        case "ageGate": tag = "BROWSER: ageGate"
        default: tag = "WATCH"
        }
        print("\(stamp()) \(tag) \(message.body)")
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        print("PROBE \(stamp()) didCommit \(webView.url?.absoluteString ?? "?")")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        print("PROBE \(stamp()) didFinish \(webView.url?.absoluteString ?? "?")")
    }

    /// 收尾：先打 DOM 快照，再停
    func report(andExit code: Int32) {
        web.evaluateJavaScript(reportJS) { result, error in
            if let json = result as? String {
                print("PROBE DOM \(json)")
            } else {
                print("PROBE DOM-FAIL \(error?.localizedDescription ?? "nil")")
            }
            exit(code)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        print("PROBE \(self.stamp()) didFail \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        print("PROBE \(self.stamp()) didFailProvisional \(error.localizedDescription)")
        report(andExit: 3)
    }
}

@main
struct AgeProbeMain {
    static func main() {
        guard CommandLine.arguments.count > 1 else {
            print("usage: ageprobe <url> [waitSeconds] [both|adonly|ageonly|none] [width] [height]")
            exit(1)
        }
        let urlString = CommandLine.arguments[1]
        let waitSeconds = CommandLine.arguments.count > 2 ? Double(CommandLine.arguments[2]) ?? 20 : 20
        let mode = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : "both"
        let viewWidth = CommandLine.arguments.count > 4 ? Double(CommandLine.arguments[4]) ?? 402 : 402
        let viewHeight = CommandLine.arguments.count > 5 ? Double(CommandLine.arguments[5]) ?? 874 : 874

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        // 离屏窗口：WKWebView 需要宿主窗口才会执行/渲染（屏幕外，用户看不到）
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: viewWidth, height: viewHeight),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let probe = Probe(urlString: urlString, mode: mode, waitSeconds: waitSeconds, viewWidth: viewWidth, viewHeight: viewHeight)
        window.contentView = NSView(frame: window.contentRect(forFrameRect: window.frame))
        probe.start()
        window.contentView?.addSubview(probe.web)

        var tick = 0
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            tick += 1
            print("PROBE TICK \(tick) url=\(probe.web.url?.absoluteString ?? "nil") progress=\(String(format: "%.2f", probe.web.estimatedProgress))")
        }
        // 到点直接收尾（首次进站冷加载可能很久，固定等待比 didFinish 更可控）
        DispatchQueue.main.asyncAfter(deadline: .now() + waitSeconds) {
            probe.report(andExit: 0)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + waitSeconds + 20) {
            print("PROBE TIMEOUT")
            exit(4)
        }
        app.run()
    }
}
