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

@MainActor final class CampusVPN: ObservableObject {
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
  private let monitor = NWPathMonitor()
  private var refreshNeeded = false
  private var lastCheck = Date.distantPast
  private var pathChange: Task<Void, Never>?
  private var wasActive = false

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

  func disconnect() {
    operation = UUID()
    pathChange?.cancel()
    pending?.cancel()
    pending = nil
    refreshNeeded = false
    busy = false
    wasActive = false
    release()
    status = "未连接"
    trace.vpnAuth = "未验证"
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
        config.excludedDomains = mode.directDomains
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
        Text("仅用于 GDAG 内的学校网页。自动模式在打开学校网页前连接，后续复用。连接失败时尝试直连。")
      }
      if vpn.mode != .off {
        Button(vpn.busy ? "取消连接" : (vpn.connected ? "断开连接" : "立即连接")) {
          if vpn.connected || vpn.busy { vpn.disconnect() }
          else { Task { _ = await vpn.connect(session) } }
        }
      }
    }.navigationTitle("校园网络")
  }
}
