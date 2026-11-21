import AppKit
import WebKit

// 路由探针（2026-11-21）：用 macOS 的 WKWebView 加载一个站点，回答
// 「卡片到底是真实 <a href> 还是 JS/SPA 跳转」——决定浏览页要不要上 JS 劫持。
//
// 为什么不在 App 里做：模拟器读不到 print、真机常锁屏；而且部分站点的 WAF 按 TLS
// 指纹掐 curl/Python，WebKit 却放行，Mac 上跑同一引擎最省事。
//
// 用法（不要传站点以外的参数，站点地址由命令行给，代码内不硬编码）：
//   swiftc -O -o wkrouteprobe wkrouteprobe.swift -framework AppKit -framework WebKit
//   ./wkrouteprobe "<首页 URL>" [等渲染秒数]
//   ./wkrouteprobe "<首页 URL>" 5 click     # 再合成点一次首张剧集卡，看走哪条路
//
// 判读：
//   PROBE policy nav=link  → 真实链接点击（decidePolicyFor 能拦，可 .cancel 推原生）
//   PROBE policy nav=other → 脚本/SPA 跳转（拦不到，只能靠 URL KVO 事后补推）
//   PROBE CLICK/AFTER 的 prevented=true + push=N → Vue Router 之类劫持了点击，走 pushState
//
// 硬性禁止：本工具只打印文本，**不得对浏览页截图**（AGENTS 硬性禁止第 1 条）。

guard CommandLine.arguments.count > 1 else {
    print("usage: wkrouteprobe <url> [waitSeconds] [click]")
    exit(1)
}
let urlString = CommandLine.arguments[1]
let waitSeconds = CommandLine.arguments.count > 2 ? Double(CommandLine.arguments[2]) ?? 5 : 5
let clickMode = CommandLine.arguments.count > 3 && CommandLine.arguments[3] == "click"

let probeJS = """
(function(){
  var anchors = Array.prototype.slice.call(document.querySelectorAll('a[href]'));
  var dramaA = anchors.filter(function(a){ return (a.getAttribute('href')||'').indexOf('/drama/') >= 0; });
  var onclickAll = Array.prototype.slice.call(document.querySelectorAll('[onclick]'));
  var onclickDrama = onclickAll.filter(function(e){ return (e.getAttribute('onclick')||'').indexOf('drama') >= 0; });
  var dataEls = Array.prototype.slice.call(document.querySelectorAll('[data-href],[data-url],[data-id]'));
  var inline = Array.prototype.slice.call(document.scripts).filter(function(s){
    return !s.src && /pushState|replaceState|location[.]href/.test(s.textContent||'');
  }).length;
  return JSON.stringify({
    url: location.href,
    title: document.title,
    anchors: anchors.length,
    dramaAnchors: dramaA.length,
    sampleAnchors: dramaA.slice(0,8).map(function(a){ return (a.getAttribute('href')||'') + ' | parent=' + (a.parentElement ? a.parentElement.tagName + '.' + (a.parentElement.className||'').slice(0,60) : ''); }),
    onclickAll: onclickAll.length,
    onclickDrama: onclickDrama.length,
    sampleOnclick: onclickDrama.slice(0,3).map(function(e){ return (e.getAttribute('onclick')||'').slice(0,120); }),
    dataAttrs: dataEls.length,
    sampleData: dataEls.slice(0,5).map(function(e){ return e.tagName + ':' + (e.getAttribute('data-href')||e.getAttribute('data-url')||e.getAttribute('data-id')); }),
    inlineScriptsWithNav: inline,
    vue: !!(window.Vue || window.__VUE__ || window.__NUXT__ || document.querySelector('#app[data-v-app]')),
    next: !!window.__NEXT_DATA__
  });
})();
"""

final class Probe: NSObject, WKNavigationDelegate {
    var web: WKWebView!
    private var finished = false

    func start() {
        let config = WKWebViewConfiguration()
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 402, height: 874), configuration: config)
        web.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        web.navigationDelegate = self
        web.load(URLRequest(url: URL(string: urlString)!, timeoutInterval: 25))
    }

    /// 真实点击走哪条路：linkActivated（可拦截）还是 other（脚本跳转）
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let type: String
        switch navigationAction.navigationType {
        case .linkActivated: type = "link"
        case .other: type = "other"
        case .formSubmitted: type = "form"
        case .backForward: type = "backForward"
        case .reload: type = "reload"
        case .formResubmitted: type = "formResubmitted"
        @unknown default: type = "unknown"
        }
        print("PROBE policy nav=\(type) main=\(navigationAction.targetFrame?.isMainFrame == true) url=\(navigationAction.request.url?.absoluteString ?? "nil")")
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        print("PROBE didStartProvisional \(webView.url?.absoluteString ?? "?")")
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        print("PROBE redirect \(webView.url?.absoluteString ?? "?")")
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        print("PROBE didCommit \(webView.url?.absoluteString ?? "?")")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !finished else { return }
        finished = true
        print("PROBE didFinish \(webView.url?.absoluteString ?? "?")")
        if clickMode {
            DispatchQueue.main.asyncAfter(deadline: .now() + waitSeconds) { [weak self] in
                self?.syntheticClick()
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + waitSeconds) {
            self.web.evaluateJavaScript(probeJS) { result, error in
                if let json = result as? String {
                    print("PROBE RESULT \(json)")
                } else {
                    print("PROBE FAIL \(error?.localizedDescription ?? "nil")")
                }
                exit(0)
            }
        }
    }

    /// 合成一次首张剧集卡点击：劫持 history 计数 + 记录 cancelable/preventDefault 结果
    private func syntheticClick() {
        let clickJS = """
        (function(){
          window.__probe = {push:0, repl:0, prevented:null, before: location.href};
          var p = history.pushState, r = history.replaceState;
          history.pushState = function(){ window.__probe.push++; return p.apply(this, arguments); };
          history.replaceState = function(){ window.__probe.repl++; return r.apply(this, arguments); };
          var list = Array.prototype.slice.call(document.querySelectorAll('a[href*="/drama/detail/"]'));
          var visible = list.filter(function(a){ var r = a.getBoundingClientRect(); return r.width > 40 && r.height > 40; });
          var target = visible[0] || list[0];
          if (!target) return JSON.stringify({error: 'no card'});
          window.__probe.href = target.getAttribute('href');
          target.addEventListener('click', function(e){ window.__probe.prevented = e.defaultPrevented; }, false);
          target.dispatchEvent(new MouseEvent('click', {bubbles: true, cancelable: true, view: window}));
          return JSON.stringify(window.__probe);
        })();
        """
        web.evaluateJavaScript(clickJS) { result, error in
            print("PROBE CLICK \(result ?? error?.localizedDescription ?? "nil")")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            self.web.evaluateJavaScript("JSON.stringify({push: window.__probe.push, repl: window.__probe.repl, prevented: window.__probe.prevented, before: window.__probe.before, href: window.__probe.href, after: location.href})") { result, _ in
                print("PROBE AFTER \(result ?? "nil")")
                exit(0)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        print("PROBE didFail \(error.localizedDescription)")
        exit(2)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        print("PROBE didFailProvisional \(error.localizedDescription)")
        exit(3)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
// 离屏窗口：WKWebView 需要宿主窗口才会真正渲染并执行 JS（窗口移到屏幕外，用户看不到）
let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 402, height: 874),
                      styleMask: [.borderless], backing: .buffered, defer: false)
let probe = Probe()
window.contentView = NSView(frame: window.contentRect(forFrameRect: window.frame))
probe.start()
window.contentView?.addSubview(probe.web)

// 心跳：站点慢或被掐时能看出卡在哪个阶段
var tick = 0
Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { _ in
    tick += 1
    print("PROBE TICK \(tick) url=\(probe.web.url?.absoluteString ?? "nil") progress=\(probe.web.estimatedProgress)")
}
DispatchQueue.main.asyncAfter(deadline: .now() + 100) {
    print("PROBE TIMEOUT")
    exit(4)
}
app.run()
