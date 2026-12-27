import JinnianCore
import SwiftUI
import WebKit
import Security
import CampusBridge
import Combine

private struct CertificateWarning: Identifiable {
  let id = UUID()
  let host: String
  let subject: String
  let answer: (Bool) -> Void
}

struct SchoolBrowser: View {
  let url: URL
  let session: Session
  var fromMenu = false
  var manualAuthentication = false
  @State private var authenticationReported = false
  @Environment(\.dismiss) private var dismiss
  @State private var problem = ""
  @State private var loading = true
  @State private var attempt = 0
  @State private var store: WKWebsiteDataStore?
  @State private var rules: WKContentRuleList?
  @State private var warning: CertificateWarning?

  // Domain-specific ATS settings permit manual HTTPS trust evaluation. Keep plain HTTP
  // and WebSocket loads for ATS exception domains blocked, including subresources.
  @MainActor private static let httpsRules = Task {
    let filters = CampusGateway.httpsOnlyHosts.flatMap { host in
      ["http", "ws"].map { scheme in
        ["trigger": ["url-filter": "^\(scheme)://([^/]*@)?\(host.replacingOccurrences(of: ".", with: "[.]"))[.:/]"],
         "action": ["type": "block"]]
      }
    }
    let data = try JSONEncoder().encode(filters)
    return try await WKContentRuleListStore.default().compileContentRuleList(
      forIdentifier: "GDAG.GatewayHTTPS", encodedContentRuleList: String(decoding: data, as: UTF8.self))
  }
  @State private var retryAction: WebRecovery.Action?
  @State private var recovery = WebRecovery()
  @State private var title = ""
  @State private var visit = ""
  @State private var started = Date()

  private func restart(_ action: WebRecovery.Action? = nil) {
    if action == nil { recovery = WebRecovery() }
    store = nil
    problem = ""
    loading = true
    retryAction = action
    attempt += 1
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        if loading { ProgressView().padding() }
        if !problem.isEmpty {
          RetryView(text: problem) { restart() }.padding()
        }
        if let store, let rules {
          Page(url: url, session: session, menu: fromMenu, started: started, visit: visit,
               store: store, rules: rules, warning: $warning, problem: $problem,
               loading: $loading, title: $title, recovery: $recovery,
               authenticated: {
                 guard manualAuthentication, !authenticationReported else { return }
                 authenticationReported = true
                 Haptics.play(.success)
               }, repair: { restart($0) })
            .id(attempt)
        }
      }
      .navigationTitle(title.isEmpty ? (url.host ?? "校园服务") : title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("关闭") { dismiss() } }
      .alert(item: $warning) { question in
        Alert(title: Text("无法验证网站身份"),
              message: Text("iOS 无法验证 \(question.host) 的身份。\n证书名称：\(question.subject)\n\n继续可能会将登录凭据和个人信息发给冒充该网站的服务器。仅在确认这张证书可信时继续，本次选择不会保存到下次打开。"),
              primaryButton: .cancel(Text("取消")) { question.answer(false) },
              secondaryButton: .destructive(Text("继续")) { question.answer(true) })
      }
      .onReceive(session.vpn.$pathID.dropFirst()) { _ in
        guard session.vpn.restrictCertificateExceptions else { return }
        warning?.answer(false)
        warning = nil
      }
      .task(id: attempt) {
        let epoch = session.generation
        let vpn = session.vpn
        let trace = vpn.trace
        started = Date()
        visit = String(UUID().uuidString.prefix(8))
        trace.begin(url, id: visit)
        do {
          guard let list = try await Self.httpsRules.value else { throw CampusIssue.transport }
          rules = list
        } catch {
          trace.fail(.transport, stage: "加载 HTTPS 规则")
          problem = "无法加载网页安全规则，请重新打开应用。"
          loading = false
          return
        }
        guard !Task.isCancelled, epoch == session.generation else { return }
        let prepared = await vpn.preparePage(url, session: session, recovery: retryAction)
        guard !Task.isCancelled, epoch == session.generation else { return }
        guard let prepared else {
          loading = false
          problem = "校园代理重连失败 · " + vpn.status
          trace.load = problem
          return
        }
        if trace.visit == visit {
          if prepared.proxyConfigurations.isEmpty {
            trace.route = "未配置应用代理"
          } else if prepared.proxyConfigurations.first?.excludedDomains.contains(url.host?.lowercased() ?? "") == true {
            trace.route = "自动分流 · 入口绕过校园代理"
          } else {
            trace.route = SchoolWeb.campusHost(url) ? "校园代理范围内" : "校园代理范围外"
          }
          trace.note("[\(visit)] 开始加载 · " + trace.route)
        }
        // Configure the data store before WebKit creates the page and its first connection.
        store = prepared
      }
    }
  }

  private struct Page: UIViewRepresentable {
    let url: URL
    let session: Session
    let menu: Bool
    let started: Date
    let visit: String
    let store: WKWebsiteDataStore
    let rules: WKContentRuleList
    @Binding var warning: CertificateWarning?
    @Binding var problem: String
    @Binding var loading: Bool
    @Binding var title: String
    @Binding var recovery: WebRecovery
    let authenticated: () -> Void
    let repair: (WebRecovery.Action) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
      let config = WKWebViewConfiguration()
      config.websiteDataStore = store
      config.userContentController.add(rules)
      let view = WKWebView(frame: .zero, configuration: config)
      view.allowsBackForwardNavigationGestures = true
      view.navigationDelegate = context.coordinator
      view.uiDelegate = context.coordinator
      context.coordinator.start(view)
      return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
      coordinator.stop()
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
      private var readOnlyNavigation = true
      private var trace: NetworkTrace { page.session.vpn.trace }
      init(_ page: Page) {
        self.page = page
        epoch = page.session.generation
        flow = SchoolWebFlow(destination: page.url)
      }

      private var navigationStart = [String: Date]()
      private var mainHost: String?
      private var baseline = [String: String]()
      private var observations = [String: UUID]()

      private func observeDial(_ host: String) {
        guard trace.visit == page.visit, epoch == page.session.generation,
              let previous = baseline[host] else { return }
        let current = page.session.vpn.lastDial(host)
        if !current.isEmpty, current != previous {
          trace.dials[host] = host + " · #" + current
        }
      }

      private func inspect(_ trust: SecTrust, host: String, source: String) async -> (Int?, Data)? {
        guard active, epoch == page.session.generation else { return nil }
        let visit = page.visit
        let log = trace
        let token = UUID()
        let record = log.visit == visit && (host == "jhc.cn" || host.hasSuffix(".jhc.cn"))
          && (observations[host] != nil || observations.count < 16)
        if record {
          observeDial(host)
          observations[host] = token
          let elapsed = navigationStart[host].map { " · 导航后 \(NetworkTrace.ms($0)) ms" } ?? " · 早于导航记录"
          log.note("[\(visit)] \(source) · \(host)" + elapsed)
          log.certificates[host] = host + " · 评估中"
        }
        // Keep the trust object alive after WebKit closes a failed page. Never replace its policies.
        let work = Task.detached(priority: .userInitiated) { () -> (String, Int?, Data) in
          var error: CFError?
          let passed = SecTrustEvaluateWithError(trust, &error)
          var result = passed ? "系统信任通过" : "系统信任失败"
          if let error {
            let code = CFErrorGetCode(error)
            let reason = SecCopyErrorMessageString(OSStatus(truncatingIfNeeded: code), nil) as String?
            result += " (\(code)) " + (reason ?? "")
          }
          guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                let leaf = chain.first else { return (result + "\n未取得证书链", nil, Data()) }
          if !record {
            return ("", passed ? nil : error.map { CFErrorGetCode($0) }, SecCertificateCopyData(leaf) as Data)
          }
          let subjects = chain.map { SecCertificateCopySubjectSummary($0) as String? ?? "—" }
          let data = SecCertificateCopyData(leaf) as Data
          var output = [CChar](repeating: 0, count: 16384)
          let count = data.withUnsafeBytes { raw in
            WebCertificateReport(raw.bindMemory(to: CChar.self).baseAddress, Int32(raw.count),
                                 host, &output, 16384)
          }
          let details = count > 0 ? String(cString: output) : "无法生成证书摘要"
          return (result + "\n评估链 " + subjects.joined(separator: " → ") + "\n" + details,
                  passed ? nil : error.map { CFErrorGetCode($0) }, data)
        }
        let (report, code, leaf) = await work.value
        guard active, epoch == page.session.generation else { return nil }
        if record, log.visit == visit, observations[host] == token { log.certificates[host] = "\(host) · \(source)\n" + report }
        return (code, leaf)
      }

      private var active = true
      private struct Review: Hashable {
        let host: String
        let port: Int
        let leaf: Data
        var site: String { port == 443 ? host : "\(host):\(port)" }
      }

      // Consent belongs only to this page. Concurrent challenges for the same
      // certificate share a prompt; a different website or certificate gets its own.
      private var answers = [Review: Bool]()
      private var waiting = [Review: [CheckedContinuation<Bool, Never>]]()
      private var queue = [Review]()
      private var tunnelStart = [String: Int64]()
      private var network = UUID()

      func stop() {
        active = false
        if !queue.isEmpty { page.warning = nil }
        let callbacks = waiting.values.flatMap { $0 }
        waiting.removeAll()
        queue.removeAll()
        answers.removeAll()
        for callback in callbacks { callback.resume(returning: false) }
      }

      private func presentNext() {
        guard active, let item = queue.first else { return }
        let label = SecCertificateCreateWithData(nil, item.leaf as CFData)
          .flatMap { SecCertificateCopySubjectSummary($0) as String? } ?? "未提供名称"
        page.warning = CertificateWarning(host: item.site, subject: label) { [weak self] allow in
          guard let self, self.queue.first == item else { return }
          self.queue.removeFirst()
          self.answers[item] = allow
          let callbacks = self.waiting.removeValue(forKey: item) ?? []
          for callback in callbacks { callback.resume(returning: allow) }
          if !self.queue.isEmpty {
            Task { @MainActor in
              await Task.yield()
              self.presentNext()
            }
          }
        }
      }

      private func ask(_ item: Review) async -> Bool {
        guard active else { return false }
        if let known = answers[item] { return known }
        return await withCheckedContinuation { callback in
          let first = waiting[item] == nil
          waiting[item, default: []].append(callback)
          if first {
            queue.append(item)
            if queue.count == 1 { presentNext() }
          }
        }
      }

      private func matchesCampusPolicy(_ host: String, port: Int, code: Int?, leaf: Data) -> Bool {
        let vpn = page.session.vpn
        guard active, epoch == page.session.generation, network == vpn.pathID,
              trace.visit == page.visit, page.store === page.session.webStore,
              let start = tunnelStart[host], vpn.connected, vpn.mode != .off else { return false }
        let pinned = leaf.withUnsafeBytes { raw in
          WebMatchesGateway(raw.bindMemory(to: CChar.self).baseAddress, Int32(raw.count)) == 1
        }
        return CampusGateway.canAsk(host: host, port: port, trustCode: code, pinned: pinned,
                                    baseline: start, tunnel: vpn.tunnelDial(host))
      }

      func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust
        else { return (.performDefaultHandling, nil) }
        let host = space.host.lowercased()
        let result = await inspect(trust, host: host, source: "WebKit 信任挑战")
        guard active, epoch == page.session.generation else { return (.cancelAuthenticationChallenge, nil) }
        guard let (code, leaf) = result, code != nil else { return (.performDefaultHandling, nil) }
        let vpn = page.session.vpn
        @MainActor func policyAllowsReview() -> Bool {
          !vpn.restrictCertificateExceptions ||
            (space.protocol?.lowercased() == "https" &&
             matchesCampusPolicy(host, port: space.port, code: code, leaf: leaf))
        }
        guard policyAllowsReview() else {
          trace.note("[\(page.visit)] 已开启证书例外限制 · 使用系统验证")
          return (.performDefaultHandling, nil)
        }
        let site = CampusReport.host(URL(string: "https://" + host))
        let review = Review(host: host, port: space.port, leaf: leaf)
        let first = answers[review] == nil && waiting[review] == nil
        if first { trace.note("[\(page.visit)] 请求用户确认证书 · " + site) }
        let consent = await ask(review)
        guard active, epoch == page.session.generation else { return (.cancelAuthenticationChallenge, nil) }
        guard consent, policyAllowsReview() else {
          trace.note("[\(page.visit)] 已取消本次证书确认 · " + site)
          if page.loading && (host == page.url.host?.lowercased() || mainHost == host) {
            endLogin()
            page.loading = false
            page.problem = "已停止连接 \(host)。"
            if trace.visit == page.visit { trace.load = "已停止连接" }
          }
          return (.cancelAuthenticationChallenge, nil)
        }
        let action = first ? "用户已确认当前证书" : "复用本次证书确认"
        trace.note("[\(page.visit)] \(action) · " + site)
        return (.useCredential, URLCredential(trust: trust))
      }

      func start(_ view: WKWebView) {
        let vpn = page.session.vpn
        network = vpn.pathID
        for host in CampusGateway.destinations(page.url) {
          baseline[host] = vpn.lastDial(host)
          if let proxy = page.store.proxyConfigurations.first, !proxy.excludedDomains.contains(host) {
            tunnelStart[host] = vpn.tunnelDial(host)
          }
        }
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
          readOnlyNavigation = true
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
              self.flow.waitedForLogin()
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
        if let url = action.request.url, let host = url.host?.lowercased(),
           CampusGateway.httpsOnlyHosts.contains(host), url.scheme?.lowercased() == "http" {
          decisionHandler(.cancel)
          if action.targetFrame?.isMainFrame == true { fail(.transport, stage: "拒绝明文网页", url: url) }
          return
        }
        if action.targetFrame?.isMainFrame == true {
          mainHost = action.request.url?.host?.lowercased()
          if let url = action.request.url, SchoolWeb.campusHost(url), let host = url.host?.lowercased(),
             trace.visit == page.visit, epoch == page.session.generation {
            if baseline[host] == nil { baseline[host] = page.session.vpn.lastDial(host) }
            navigationStart[host] = Date()
            trace.note("[\(page.visit)] 主导航 · " + host)
          }
          responseCode = 0
          page.recovery.observe(action.request.httpMethod)
          if action.request.httpMethod != "GET" { readOnlyNavigation = false }
        }
        decisionHandler(.allow)
      }

      func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                   decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse {
          observeDial(http.url?.host?.lowercased() ?? "")
          responseCode = http.statusCode
          trace.note("HTTP \(responseCode) · " + CampusReport.host(http.url))
        }
        decisionHandler(.allow)
      }

      func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard active else { return }
        guard epoch == page.session.generation, let url = webView.url else { page.loading = false; return }
        page.title = url.host ?? "校园服务"
        if responseCode != 401, let issue = CampusIssue.response(responseCode) {
          fail(issue, stage: "HTTP \(responseCode)", url: url)
          return
        }
        let prior = flow.authenticated
        let action = flow.finished(url, challenged: responseCode == 401, mayRenew: readOnlyNavigation)
        if !prior && flow.authenticated {
          endLogin()
          page.session.webDidAuthenticate()
          page.authenticated()
          trace.web = "已返回学工系统"
          trace.note("统一认证返回学工系统")
        }
        perform(action, in: webView)
      }

      func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                   for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil { webView.load(action.request) }
        return nil
      }

      private func fail(_ issue: CampusIssue, stage: String, url: URL?, error: Error? = nil) {
        guard active, epoch == page.session.generation else { return }
        endLogin()
        trace.fail(issue, stage: stage, error: error, url: url)
        if trace.visit == page.visit {
          trace.load = "失败 · \(issue.rawValue)"
          trace.visitFailure = "\(issue.rawValue) · \(CampusReport.host(url))"
        }
        let exclusions = page.store.proxyConfigurations.first?.excludedDomains
        if let action = page.recovery.consume(issue, target: page.url, failedHost: url?.host ?? mainHost,
                                              proxyExclusions: exclusions) {
          switch action {
          case .rebuildProxy: trace.note("NET-05 · 重建校园代理并重试首次读取")
          case .reopen: trace.note("NET-05 · 重新判断直连路径并重开网页")
          case .refreshNodes: trace.note("刷新节点并重试首次读取")
          }
          stop()
          page.repair(action)
          return
        }
        page.loading = false
        page.problem = "\(issue.localizedDescription)（\(issue.rawValue)）"
      }

      private func failed(_ error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        let issue = CampusIssue.classify(error)
        let failure = error as? URLError
        let url = failure?.failingURL ?? ((error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL)
        if let host = url?.host?.lowercased() {
          observeDial(host)
          if observations[host] == nil, let trust = failure?.failureURLPeerTrust {
            Task { _ = await inspect(trust, host: host, source: "WebKit 失败回调") }
          }
        } else if trace.visit == page.visit {
          trace.note("[\(page.visit)] 未提供失败主机")
          for host in baseline.keys { observeDial(host) }
        }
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
