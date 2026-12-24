import JinnianCore
import SwiftUI
import WebKit

struct SchoolBrowser: View {
  let url: URL
  let session: Session
  var fromMenu = false
  @Environment(\.dismiss) private var dismiss
  @State private var problem = ""
  @State private var loading = true
  @State private var attempt = 0
  @State private var ready = false
  @State private var refreshNodes = false
  @State private var recovery = WebRecovery()
  @State private var title = ""
  @State private var started = Date()

  private func restart(repair: Bool) {
    if !repair { recovery = WebRecovery() }
    ready = false
    problem = ""
    loading = true
    refreshNodes = repair
    attempt += 1
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        if loading { ProgressView().padding() }
        if !problem.isEmpty {
          RetryView(text: problem) { restart(repair: false) }.padding()
        }
        if ready {
          Page(url: url, session: session, menu: fromMenu, started: started, problem: $problem,
               loading: $loading, title: $title, recovery: $recovery) { restart(repair: true) }
            .id(attempt)
        }
      }
      .navigationTitle(title.isEmpty ? (url.host ?? "校园服务") : title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("关闭") { dismiss() } }
      .task(id: attempt) {
        let epoch = session.generation
        let vpn = session.vpn
        let trace = vpn.trace
        started = Date()
        trace.begin(url)
        var routed = false
        if vpn.mode.prepareBeforeOpening(url) && !session.isDemo {
          routed = await vpn.connect(session, refresh: refreshNodes)
        }
        guard !Task.isCancelled, epoch == session.generation else { return }
        trace.route = routed ? "校园代理" : "直连"
        trace.note("开始加载 · " + trace.route)
        // Configure the data store before WebKit creates the page and its first connection.
        ready = true
      }
    }
  }

  private struct Page: UIViewRepresentable {
    let url: URL
    let session: Session
    let menu: Bool
    let started: Date
    @Binding var problem: String
    @Binding var loading: Bool
    @Binding var title: String
    @Binding var recovery: WebRecovery
    let repair: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
      let config = WKWebViewConfiguration()
      config.websiteDataStore = session.webStore
      let view = WKWebView(frame: .zero, configuration: config)
      view.allowsBackForwardNavigationGestures = true
      view.navigationDelegate = context.coordinator
      view.uiDelegate = context.coordinator
      context.coordinator.start(view)
      return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
      coordinator.pending?.cancel()
      coordinator.endLogin()
      view.navigationDelegate = nil
      view.uiDelegate = nil
      view.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
      let page: Page
      let epoch: UUID
      let loginID = UUID()
      func endLogin() { page.session.endWebLogin(loginID) }
      var pending: Task<Void, Never>?
      private var flow: SchoolWebFlow
      private var responseCode = 0
      private var initial = true
      private var trace: NetworkTrace { page.session.vpn.trace }
      init(_ page: Page) {
        self.page = page
        epoch = page.session.generation
        flow = SchoolWebFlow(destination: page.url)
      }

      func start(_ view: WKWebView) {
        perform(flow.start(newProfile: page.session.newWebProfile), in: view)
      }

      private func perform(_ action: SchoolWebFlow.Action, in view: WKWebView) {
        switch action {
        case .show:
          endLogin()
          let url = view.url ?? page.url
          let challenge = SchoolWeb.requiresLogin(url) || responseCode == 401
          if challenge {
            if SchoolWeb.gateway(url) { trace.gateway = "等待人工验证" }
            else { trace.web = "等待人工验证" }
            trace.fail(.challenge, stage: "统一认证", url: url)
          } else if SchoolWeb.gateway(url) && !url.path.hasPrefix("/wengine-auth") {
            trace.gateway = "页面已到达，身份未验证"
          }
          initial = false
          page.recovery.finish()
          page.loading = false
          trace.load = (challenge ? "等待登录" : "页面已打开") + " · \(NetworkTrace.ms(page.started)) ms"
          trace.note(trace.load + " · " + CampusReport.host(url))
        case .load(let url):
          let target = page.menu && url == page.url ? page.session.menuDestination(url) : url
          view.load(URLRequest(url: target))
        case .authenticate:
          let session = page.session
          pending = Task { [weak self, weak view] in
            guard let self, !Task.isCancelled, self.epoch == session.generation else { return }
            let leader = await session.beginWebLogin(self.loginID)
            guard let view, !Task.isCancelled, self.epoch == session.generation else {
              self.endLogin()
              return
            }
            guard leader else {
              self.perform(.load(self.page.url), in: view)
              self.flow = SchoolWebFlow(destination: self.page.url)
              return
            }
            self.trace.web = "认证中"
            self.trace.note("准备网页登录凭证")
            do {
              let ticket = try await session.webTicket(fresh: self.responseCode == 401 || view.url != nil)
              guard !Task.isCancelled, self.epoch == session.generation else { return }
              guard let request = SchoolWeb.signIn(ticket: ticket) else { throw CampusIssue.webTicket }
              self.trace.note("开始统一身份认证")
              view.load(request)
            } catch {
              guard !Task.isCancelled, self.epoch == session.generation else { return }
              self.endLogin()
              self.trace.web = "取票失败"
              self.trace.fail(.classify(error, fallback: .webTicket), stage: "网页取票", error: error)
              self.perform(self.flow.unavailable(), in: view)
            }
          }
        }
      }

      func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                   decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.targetFrame?.isMainFrame == true {
          responseCode = 0
          page.recovery.observe(action.request.httpMethod)
          if action.request.httpMethod != "GET" { initial = false }
        }
        decisionHandler(.allow)
      }

      func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                   decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse {
          responseCode = http.statusCode
          trace.note("HTTP \(responseCode) · " + CampusReport.host(http.url))
        }
        decisionHandler(.allow)
      }

      func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard epoch == page.session.generation, let url = webView.url else { page.loading = false; return }
        page.title = url.host ?? "校园服务"
        if responseCode != 401, let issue = CampusIssue.response(responseCode) {
          fail(issue, stage: "HTTP \(responseCode)", url: url)
          return
        }
        let prior = flow.authenticated
        let action = flow.finished(url, challenged: responseCode == 401)
        if !prior && flow.authenticated {
          endLogin()
          page.session.webDidAuthenticate()
          trace.web = "已返回学工系统"
          trace.note("统一认证返回学工系统")
        }
        if action == .authenticate && !initial {
          perform(.show, in: webView)
          return
        }
        perform(action, in: webView)
      }

      func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                   for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil { webView.load(action.request) }
        return nil
      }

      private func fail(_ issue: CampusIssue, stage: String, url: URL?, error: Error? = nil) {
        guard epoch == page.session.generation else { return }
        endLogin()
        trace.fail(issue, stage: stage, error: error, url: url)
        trace.load = "失败 · \(issue.rawValue)"
        if initial, page.session.vpn.connected, page.recovery.consume(issue, target: page.url) {
          trace.note("刷新节点并重试首次读取")
          page.repair()
          return
        }
        page.loading = false
        page.problem = "\(issue.localizedDescription)（\(issue.rawValue)）"
      }

      private func failed(_ error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        let issue = CampusIssue.classify(error)
        let url = (error as? URLError)?.failingURL ?? page.url
        fail(issue, stage: issue == .tls ? "TLS 握手" : "网页连接", url: url, error: error)
      }
      func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
      func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                   withError error: Error) { failed(error) }
      func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        fail(.webProcess, stage: "网页进程", url: webView.url)
      }
    }
  }
}
