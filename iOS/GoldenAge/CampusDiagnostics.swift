import SwiftUI
import WebKit
import Network
import JinnianCore

@MainActor final class NetworkTrace: ObservableObject {
  @Published var network = "未检测"
  @Published var identity = "未验证"
  @Published var vpnAuth = "未验证"
  @Published var web = "未验证"
  @Published var gateway = "未验证"
  @Published var connectedSince: Date?
  @Published var connectMS = 0
  @Published var refreshes = 0
  @Published var reconnects = 0
  @Published var service = "—"
  @Published var host = "—"
  @Published var route = "—"
  private(set) var visit = ""
  @Published var dials = [String: String]()
  @Published var certificates = [String: String]()
  @Published var load = "未访问"
  @Published var incident = ""
  @Published private(set) var previousFailures = [String]()
  var visitFailure = ""
  private var visitNetwork = ""
  @Published var probe = "尚未诊断"
  @Published private(set) var events = [String]()
  private let clock: DateFormatter = {
    let format = DateFormatter()
    format.dateFormat = "HH:mm:ss.SSS"
    return format
  }()
  static func ms(_ start: Date) -> Int { max(0, Int(Date().timeIntervalSince(start) * 1000)) }

  func begin(_ url: URL, id: String) {
    if !visitFailure.isEmpty {
      previousFailures.insert(visitFailure + "\n" + visitSummary, at: 0)
      if previousFailures.count > 2 { previousFailures.removeLast() }
    }
    visitFailure = ""
    visitNetwork = network
    visit = id
    certificates.removeAll()
    dials.removeAll()
    service = CampusReport.service(url)
    host = CampusReport.host(url)
    load = "准备中"
    route = "待选择"
    note("[\(id)] 打开" + service + " · " + host)
  }

  // Callers supply fixed stage labels. No raw URLs, server responses or credentials.
  func note(_ message: String) {
    events.append(clock.string(from: Date()) + "  " + message)
    if events.count > 80 { events.removeFirst(events.count - 80) }
  }

  func fail(_ issue: CampusIssue, stage: String, error: Error? = nil, url: URL? = nil) {
    let system = error.map { $0 as NSError }
    let code = system?.domain == NSURLErrorDomain ? " · NSURLError \((system?.code) ?? 0)" : ""
    let target = url.map { " · " + CampusReport.host($0) } ?? ""
    let message = "\(stage)\(target) · \(issue.rawValue)\(code) · \(issue.localizedDescription)"
    let detail = (issue == .tls || issue == .ats) ? error.map { CampusReport.underlyingCodes($0) } ?? "" : ""
    note(detail.isEmpty ? message : message + " · 底层 " + detail)
    incident = "\(events.last ?? message)\n\(network) · \(route)"
    if issue == .expired { identity = "已失效" }
  }

  func reset() {
    previousFailures.removeAll()
    visitFailure = ""
    visit = ""
    certificates.removeAll()
    dials.removeAll()
    events.removeAll()
    identity = "未验证"; web = "未验证"; gateway = "未验证"; vpnAuth = "未验证"
    incident = ""; host = "—"; route = "—"; service = "—"; load = "未访问"
    refreshes = 0; reconnects = 0; connectMS = 0; connectedSince = nil; probe = "尚未诊断"
  }

  private var visitSummary: String {
    """
    实访 [\(visit)] \(visitNetwork) · \(service) · \(host) · \(route) · \(load)
    同期代理拨号（同域可能并发或复用）
    \(dials.isEmpty ? "无新记录，实际路径未知" : dials.values.sorted().joined(separator: "\n"))
    WebKit 证书
    \(certificates.isEmpty ? "未获取" : certificates.values.sorted().joined(separator: "\n"))
    """
  }

  func report(_ vpn: CampusVPN) -> String {
    """
    GDAG v1.0.0-rc.2 · 六站分流 R2 · \(network) · \(vpn.mode.rawValue)
    证书例外限制 \(vpn.restrictCertificateExceptions ? "开启" : "关闭")
    业务 \(identity) · 网页 \(web) · WebVPN \(gateway)
    VPN \(vpnAuth) · \(vpn.status) · 核心/代理 \(vpn.healthy ? "就绪" : "未就绪")
    连接 \(connectMS) ms · 刷新 \(refreshes) · 重建 \(reconnects)
    \(visitSummary)
    \(previousFailures.isEmpty ? "" : "此前网页故障\n" + previousFailures.joined(separator: "\n"))
    独立探测 \(probe)
    最近异常 \(incident.isEmpty ? "无" : incident)
    \(events.joined(separator: "\n"))
    """
  }
}

struct CampusDiagnostics: View {
  @ObservedObject var vpn: CampusVPN
  @ObservedObject var trace: NetworkTrace
  @EnvironmentObject private var session: Session
  @State private var checking = false
  @State private var signingIn = false
  @State private var copied = false

  var body: some View {
    List {
      Section("当前状态") {
        LabeledContent("网络环境", value: trace.network)
        LabeledContent("连接模式", value: vpn.mode.rawValue)
        LabeledContent("校园 VPN", value: vpn.connected && !vpn.healthy ? "等待恢复" : vpn.status)
        LabeledContent("网页代理", value: session.webStore.proxyConfigurations.isEmpty ? "未配置" : "已配置")
      }
      Section("身份认证") {
        LabeledContent("业务账号", value: session.isDemo ? "离线体验" : session.isSignedIn ? "已登录" : "未登录")
        LabeledContent("业务 Token", value: trace.identity)
        LabeledContent("学工网页", value: trace.web)
        LabeledContent("WebVPN", value: trace.gateway)
        LabeledContent("VPN 认证", value: trace.vpnAuth)
      }
      Section("校园网络") {
        LabeledContent("核心与代理", value: vpn.healthy ? "就绪" : "未就绪")
        LabeledContent("上次连接耗时", value: trace.connectMS > 0 ? "\(trace.connectMS) ms" : "—")
        if let since = trace.connectedSince {
          LabeledContent("已连接时间") { Text(since, style: .timer).monospacedDigit() }
        }
        LabeledContent("节点刷新次数", value: "\(trace.refreshes)")
        LabeledContent("自动重连次数", value: "\(trace.reconnects)")
      }
      Section("最近一次网页访问") {
        LabeledContent("服务", value: trace.service)
        LabeledContent("域名", value: trace.host)
        LabeledContent("入口配置", value: trace.route)
        LabeledContent("网页状态", value: trace.load)
      }
      if !trace.visit.isEmpty {
        Section("同期代理拨号 · 同域可能并发或复用") {
          if trace.dials.isEmpty { Text("无新记录，实际路径未知").foregroundStyle(.secondary) }
          ForEach(trace.dials.keys.sorted(), id: \.self) { host in
            Text(trace.dials[host] ?? "")
          }
        }
        Section("WebKit 证书 · 仅供诊断") {
          if trace.certificates.isEmpty { Text("未获取").foregroundStyle(.secondary) }
          ForEach(trace.certificates.keys.sorted(), id: \.self) { host in
            DisclosureGroup(host) {
              Text(trace.certificates[host] ?? "").font(.footnote).textSelection(.enabled)
            }
          }
        }
      }
      if !trace.previousFailures.isEmpty {
        Section("此前网页故障") {
          ForEach(trace.previousFailures, id: \.self) { failure in
            DisclosureGroup(String(failure.prefix { $0 != "\n" })) {
              Text(failure).font(.footnote).textSelection(.enabled)
            }
          }
        }
      }
      if !trace.incident.isEmpty {
        Section("最近一次异常") {
          Label(trace.incident, systemImage: "exclamationmark.triangle")
            .font(.callout).foregroundStyle(.orange).textSelection(.enabled)
        }
      }
      Section("诊断与恢复") {
        Button(checking ? "诊断中…" : "一键诊断") { Task { await diagnose() } }.disabled(checking)
        Text(trace.probe).font(.footnote).foregroundStyle(.secondary)
        if session.isSignedIn && !session.isDemo {
          Button("重新连接校园网络") {
            vpn.disconnect()
            Task { await vpn.connectManually(session) }
          }.disabled(vpn.mode == .off || vpn.busy || checking)
          Button("重新建立网页认证") {
            session.retryWebLogin()
            signingIn = true
          }.disabled(checking)
        }
        NavigationLink("查看详细日志") {
          ScrollView {
            Text(trace.events.isEmpty ? "暂无记录" : trace.events.joined(separator: "\n"))
              .font(.footnote.monospaced()).frame(maxWidth: .infinity, alignment: .leading)
              .padding().textSelection(.enabled)
          }.navigationTitle("详细日志")
        }
        Button(copied ? "已复制诊断报告" : "复制诊断报告") {
          UIPasteboard.general.string = trace.report(vpn)
          Haptics.play(.crisp)
          copied = true
        }
      }
    }.navigationTitle("调试面板")
      .sheet(isPresented: $signingIn) { SchoolBrowser(url: SchoolWeb.leaveRecords, session: session, manualAuthentication: true) }
  }

  @MainActor private func diagnose() async {
    guard !checking else { return }
    checking = true
    defer { checking = false }
    let epoch = session.generation
    trace.note("开始只读诊断")
    if session.isDemo { trace.probe = "离线体验不访问学校，登录后可诊断真实网络。"; return }
    if session.isSignedIn {
      do {
        try await session.diagnoseIdentity()
        guard epoch == session.generation else { return }
        trace.identity = "校验通过"
        trace.note("业务凭证校验通过")
      } catch {
        guard epoch == session.generation else { return }
        trace.identity = "校验未通过"
        trace.fail(.classify(error, fallback: .restore), stage: "校验业务身份", error: error)
      }
      if vpn.mode != .off { _ = await vpn.connect(session, refresh: true) }
      if epoch == session.generation && trace.network == "未联网" { Haptics.play(.warning); trace.probe = "设备未联网"; return }
    }
    guard epoch == session.generation else { return }
    let direct = await checkEndpoint(using: [], epoch: epoch)
    guard epoch == session.generation else { return }
    let proxies = session.webStore.proxyConfigurations
    var result = direct
    if !proxies.isEmpty {
      // Probe the proxy separately even when automatic routing excludes the public page.
      let comparison = proxies.map { original in
        var copy = original
        copy.excludedDomains = []
        return copy
      }
      let routed = await checkEndpoint(using: comparison, epoch: epoch)
      guard epoch == session.generation else { return }
      result += "\n" + routed
    }
    Haptics.play(.crisp)
    trace.probe = result + "\n仅检查学工入口的网络连通性，登录状态见上方。"
  }

  @MainActor private func checkEndpoint(using proxies: [ProxyConfiguration], epoch: UUID) async -> String {
    let config = URLSessionConfiguration.ephemeral
    config.proxyConfigurations = proxies
    let channel = URLSession(configuration: config)
    defer { channel.invalidateAndCancel() }
    let start = Date()
    var request = URLRequest(url: URL(string: "https://xuegong.jhc.cn/webapp/index.html")!, timeoutInterval: 12)
    request.httpMethod = "GET"
    let path = config.proxyConfigurations.isEmpty ? "直连" : "校园代理"
    do {
      let (_, response) = try await channel.data(for: request)
      guard epoch == session.generation else { return "" }
      guard let http = response as? HTTPURLResponse else { throw CampusIssue.unknown }
      if let issue = CampusIssue.response(http.statusCode) { throw issue }
      let result = "\(path) · HTTP \(http.statusCode) · \(NetworkTrace.ms(start)) ms"
      trace.note("独立探测 · " + result)
      return result
    } catch {
      guard epoch == session.generation else { return "" }
      let issue = CampusIssue.classify(error)
      trace.note("独立探测 · " + path + " · " + issue.rawValue)
      return path + " · " + issue.rawValue + " · " + issue.localizedDescription
    }
  }
}
