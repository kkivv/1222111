import CampusBridge
import JinnianCore
import Network
import SwiftUI
import UIKit
import WebKit

private enum VPNBackend {
  static func read(_ handle: Int64, failure: Bool) -> String {
    var buffer = [CChar](repeating: 0, count: 512)
    let size = failure ? VpnFailureStage(handle, &buffer, 512) : VpnProxyInfo(handle, &buffer, 512)
    return size > 0 ? String(cString: buffer) : ""
  }

  static func start(_ handle: Int64, profile: Data, ticket: String) throws -> CampusProxy {
    var json = [CChar](String(decoding: profile, as: UTF8.self).utf8CString)
    let length = Int32(json.count - 1)
    guard VpnSetProfile(handle, &json, length) == 0 else { throw CampusIssue.proxy }
    var bytes = Array(ticket.utf8CString)
    let count = Int32(bytes.count - 1)
    let state = VpnConnect(handle, &bytes, count)
    guard state == 8 else { throw CampusIssue.stage(read(handle, failure: true)) }
    guard let endpoint = CampusProxy(read(handle, failure: false)) else { throw CampusIssue.proxy }
    return endpoint
  }
}

// A probe never follows a login redirect, carries credentials or loads business URLs.
private final class DirectProbe: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask,
                  willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                  completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }

  static func check(_ host: String) async -> (String, Bool, String) {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.timeoutIntervalForResource = 2
    let channel = URLSession(configuration: config, delegate: DirectProbe(), delegateQueue: nil)
    defer { channel.invalidateAndCancel() }
    let root = URL(string: "https://\(host)/")!
    var request = URLRequest(url: root, timeoutInterval: 2)
    request.httpMethod = "HEAD"
    do {
      let (_, response) = try await channel.data(for: request)
      guard let http = response as? HTTPURLResponse else { return (host, false, "非 HTTP 响应") }
      let target = http.value(forHTTPHeaderField: "Location").flatMap { URL(string: $0, relativeTo: root)?.absoluteURL }
      let reachable = CampusGateway.directlyReachable(host: host, status: http.statusCode, redirect: target)
      var result = "HTTP \(http.statusCode)"
      if (300...399).contains(http.statusCode) {
        let destination = target.map { ($0.scheme ?? "未知") + " · " + CampusReport.host($0) } ?? "未提供有效跳转目标"
        result += " → " + destination
      }
      return (host, reachable, result + (reachable ? " · 原站直连" : " · 准备代理"))
    } catch {
      return (host, false, "错误 \((error as NSError).code)")
    }
  }
}

@MainActor final class CampusVPN: ObservableObject {
  @Published var restrictCertificateExceptions = UserDefaults.standard.bool(forKey: "restrictCertificateExceptions") {
    didSet { UserDefaults.standard.set(restrictCertificateExceptions, forKey: "restrictCertificateExceptions") }
  }
  @Published private(set) var mode = CampusVPNMode(rawValue: UserDefaults.standard.string(forKey: "campusVPNMode") ?? "") ?? .automatic
  @Published private(set) var status = "未连接"
  @Published private(set) var connected = false
  @Published private(set) var busy = false
  let trace = NetworkTrace()
  private var handle: Int64 = 0
  private var pending: Task<Bool, Never>?
  private weak var store: WKWebsiteDataStore?
  private weak var owner: Session?
  private var operation = UUID()
  @Published private(set) var pathID = UUID()
  private let monitor = NWPathMonitor()
  private var refreshNeeded = false
  private var lastCheck = Date.distantPast
  private var pathChange: Task<Void, Never>?
  private var wasActive = false
  private var directTargets = Set<String>()

  // WebKit keeps cookies and site storage on the account store. Routing may change
  // independently, so update only exclusions and keep other active services intact.
  private func applyDirectTargets() {
    guard let store, var proxy = store.proxyConfigurations.first else { return }
    let excluded = mode.directDomains + directTargets.sorted()
    guard proxy.excludedDomains != excluded else { return }
    proxy.excludedDomains = excluded
    store.proxyConfigurations = [proxy]
  }

  init() {
    monitor.pathUpdateHandler = { [weak self] path in
      let kind = path.usesInterfaceType(.wifi) ? "Wi-Fi" : path.usesInterfaceType(.cellular) ? "蜂窝数据" : "其他网络"
      let online = path.status == .satisfied
      Task { @MainActor [weak self] in self?.networkChanged(online ? kind : "未联网") }
    }
    monitor.start(queue: DispatchQueue(label: "GDAG.campus.path"))
  }

  deinit { monitor.cancel() }

  private func networkChanged(_ network: String) {
    pathID = UUID()
    directTargets.removeAll()
    applyDirectTargets()
    let previous = trace.network
    trace.network = network
    guard previous != "未检测", network != previous, connected || busy || wasActive else { return }
    trace.note("网络变化 · " + network)
    refreshNeeded = true
    pathChange?.cancel()
    if network == "未联网" {
      trace.fail(.offline, stage: "网络切换")
      return
    }
    pathChange = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(450))
      guard !Task.isCancelled, let self, let owner else { return }
      _ = await connect(owner, refresh: true)
    }
  }

  func foreground() {
    guard let owner, wasActive, mode != .off, !busy else { return }
    if Date().timeIntervalSince(lastCheck) > 45 || !healthy {
      Task { _ = await connect(owner, refresh: true) }
    }
  }

  func tunnelDial(_ host: String) -> Int64 {
    healthy ? WebTunnelDial(handle, host) : 0
  }

  func preparePage(_ url: URL, session: Session, recovery: WebRecovery.Action?) async -> WKWebsiteDataStore? {
    let shared = session.webStore
    // A node probe doesn't check the current proxy listener or renew its session.
    // A redirected host may need the proxy even when the entry itself is direct.
    if recovery == .rebuildProxy, mode != .off, !session.isDemo {
      if connected {
        trace.reconnects += 1
        stopConnection()
      }
      guard await connect(session) else { return nil }
      return shared
    }
    guard mode.prepareBeforeOpening(url), !session.isDemo else { return shared }
    let epoch = session.generation
    let destinations = CampusGateway.probeHosts(for: url, wifi: monitor.currentPath.usesInterfaceType(.wifi))
    var direct = [String]()
    if mode == .automatic && !destinations.isEmpty {
      let network = pathID
      await withTaskGroup(of: (String, Bool, String).self) { group in
        for host in destinations { group.addTask { await DirectProbe.check(host) } }
        for await (host, reachable, status) in group {
          guard epoch == session.generation, network == pathID, !Task.isCancelled else { continue }
          trace.note("直连检查 · \(host) · \(status)")
          if reachable { direct.append(host) }
        }
      }
      if network != pathID { direct.removeAll() }
    }
    guard epoch == session.generation, !Task.isCancelled else { return shared }
    if mode == .automatic {
      directTargets.subtract(destinations)
      directTargets.formUnion(direct)
      applyDirectTargets()
    }
    let bypass = !destinations.isEmpty && direct.count == destinations.count
    if !bypass { _ = await connect(session, refresh: recovery == .refreshNodes) }
    if !direct.isEmpty && epoch == session.generation {
      trace.note("优先直连 · " + direct.sorted().joined(separator: "、"))
    }
    return shared
  }

  func lastDial(_ host: String) -> String {
    guard handle != 0 else { return "" }
    var buffer = [CChar](repeating: 0, count: 512)
    let count = WebLastDial(handle, host, &buffer, 512)
    return count > 0 ? String(cString: buffer) : ""
  }

  var healthy: Bool {
    handle != 0 && VpnStatus(handle) == 8 && store?.proxyConfigurations.count == 1
  }

  func select(_ choice: CampusVPNMode, session: Session) {
    disconnect()
    mode = choice
    UserDefaults.standard.set(choice.rawValue, forKey: "campusVPNMode")
    launch(session)
  }

  func launch(_ session: Session) {
    owner = session
    guard mode == .always else { return }
    Task { _ = await connect(session) }
  }

  private func release() {
    pathID = UUID()
    store?.proxyConfigurations = []
    store = nil
    connected = false
    trace.connectedSince = nil
    let old = handle
    handle = 0
    if old != 0 {
      Task.detached {
        _ = VpnCancel(old)
        _ = VpnRelease(old)
      }
    }
  }

  private func stopConnection() {
    operation = UUID()
    pathChange?.cancel()
    pending?.cancel()
    pending = nil
    refreshNeeded = false
    busy = false
    release()
    status = "未连接"
    trace.vpnAuth = "未验证"
  }

  func disconnect() {
    directTargets.removeAll()
    wasActive = false
    stopConnection()
    trace.note("已断开校园代理")
  }

  func connect(_ session: Session, refresh: Bool = false) async -> Bool {
    guard mode != .off, session.isSignedIn, !session.isDemo else { return false }
    if let pending {
      let epoch = operation
      let ready = await pending.value
      return epoch == operation && ready
    }
    if trace.network == "未联网" {
      wasActive = true
      trace.fail(.offline, stage: "校园网络")
      return false
    }
    if !refresh && !refreshNeeded && healthy && Date().timeIntervalSince(lastCheck) < 120 {
      trace.note("复用校园代理")
      return true
    }
    busy = true
    wasActive = true
    let id = operation
    let work = Task { @MainActor in
      guard id == operation else { return false }
      if healthy {
        let current = handle
        trace.refreshes += 1
        trace.note("校验校园节点")
        let state = await Task.detached { VpnRefreshNodes(current) }.value
        guard id == operation else { return false }
        if state == 8 && healthy {
          refreshNeeded = false
          lastCheck = Date()
          trace.note("节点校验通过")
          return true
        }
        trace.fail(.nodes, stage: "节点刷新")
      }
      if handle != 0 {
        trace.reconnects += 1
        trace.fail(.lost, stage: "重建代理")
        release()
      }
      refreshNeeded = false
      let start = Date()
      trace.vpnAuth = "取票中"
      status = "正在获取校园网络票据…"
      trace.note(status)
      do {
        let ticket = try await session.campusVPNTicket()
        guard id == operation else { return false }
        trace.vpnAuth = "已取票，待认证"
        trace.note("VPN 取票成功")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.0"
        let profile = try JSONSerialization.data(withJSONObject: [
          "platformVersion": UIDevice.current.systemVersion, "appName": "GDAG", "appVersion": version,
          "language": "zh-CN",
          "pinnedSpki": "66b3c1273307d9b8b8c26fafb33b0442b72424a3f8477c3f3fad183e2e667c1d",
          "nodeSpki": "a1fc19f2ad345aad86734ec5a03e0b5eb22d82c5af77e264c7e6930ae671d5bf",
          "process": ["Name": ProcessInfo.processInfo.processName, "Path": Bundle.main.executablePath ?? "",
                      "Platform": "iOS", "Version": version, "TrustStatus": "UNVERIFIED"]
        ] as [String: Any])
        status = "正在连接校园网络…"
        trace.note(status)
        let native = VpnCreate()
        guard native != 0 else { throw CampusIssue.proxy }
        handle = native
        let endpoint = try await Task.detached {
          try VPNBackend.start(native, profile: profile, ticket: ticket)
        }.value
        guard id == operation else { return false }
        guard VpnStatus(native) == 8, let port = NWEndpoint.Port(rawValue: endpoint.port) else { throw CampusIssue.proxy }
        var config = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: port))
        config.applyCredential(username: "local", password: endpoint.password)
        config.matchDomains = ["jhc.cn"]
        config.excludedDomains = mode.directDomains + directTargets.sorted()
        store = session.webStore
        session.webStore.proxyConfigurations = [config]
        guard healthy else { throw CampusIssue.proxy }
        connected = true
        status = "校园代理已就绪"
        lastCheck = Date()
        trace.connectedSince = lastCheck
        trace.connectMS = NetworkTrace.ms(start)
        trace.vpnAuth = "已认证"
        trace.note("已配置 WebKit 代理 · \(trace.connectMS) ms")
        return true
      } catch {
        guard operation == id else { return false }
        release()
        let issue = CampusIssue.classify(error, fallback: .vpnTicket)
        trace.vpnAuth = "未就绪"
        trace.fail(issue, stage: status, error: error)
        status = issue.localizedDescription
        return false
      }
    }
    pending = work
    let result = await work.value
    if id == operation { pending = nil; busy = false }
    return result && id == operation
  }
}

extension CampusVPN {
  func connectManually(_ session: Session) async {
    let id = operation
    let ready = await connect(session)
    guard id == operation else { return }
    Haptics.play(ready ? .success : .error)
  }
}

struct CampusVPNSettings: View {
  @ObservedObject var vpn: CampusVPN
  @EnvironmentObject private var session: Session
  var body: some View {
    Form {
      Section {
        Picker("校园 VPN", selection: Binding(get: { vpn.mode }, set: { vpn.select($0, session: session) })) {
          ForEach(CampusVPNMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        LabeledContent("当前状态", value: vpn.status)
      } footer: {
        Text("自动模式下官网直连，六个服务站点会在蜂窝数据和 Wi‑Fi 下先检查直连。学工和教务保留原有 Wi‑Fi 检测。")
      }
      Section {
        Toggle("限制证书例外", isOn: $vpn.restrictCertificateExceptions)
      } footer: {
        Text("关闭时，网站证书不受信任会询问你是否继续。开启后，仅匹配校园隧道、指定网站和预设证书时才允许确认。")
      }
      if vpn.mode != .off {
        Button(vpn.busy ? "取消连接" : (vpn.connected ? "断开连接" : "立即连接")) {
          if vpn.connected || vpn.busy {
            if !vpn.busy { Haptics.play(.crisp, .simple) }
            vpn.disconnect()
          } else {
            Task { await vpn.connectManually(session) }
          }
        }
      }
    }.navigationTitle("校园网络")
  }
}
