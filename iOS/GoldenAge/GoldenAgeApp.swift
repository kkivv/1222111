import CFNetwork
import Darwin
import JinnianCore
import SwiftUI
import UIKit

@main
struct GoldenAgeApp: App {
  @StateObject private var session = Session()
  @StateObject private var alerts = CourseAlerts()
  @State private var target: CourseTarget?
  @State private var recoveryPanel = false
  @State private var checkedVPN = false
  @State private var showVPNNotice = false
  @State private var showVPNGuide = false
  @AppStorage("hideAppPreview") private var hideAppPreview = false
  @AppStorage("appearance") private var appearance = 0
  @AppStorage("campusTheme") private var theme = CampusTheme.pine
  @Environment(\.scenePhase) private var phase

  var body: some Scene {
    WindowGroup {
      Group {
        switch session.mode {
        case .starting:
          VStack(spacing: 28) {
            LeafMark()
            ProgressView("正在恢复登录…")
          }
        case .deferred:
          VStack(spacing: 18) {
            LeafMark()
            Text("暂时无法恢复会话").font(.title2.bold())
            Text(session.notice).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("重新连接") { Task { await session.restore() } }.buttonStyle(.borderedProminent)
            Button("使用其他账号或离线体验") { session.useLoginScreen() }
            Button("调试面板") { recoveryPanel = true }
              .sheet(isPresented: $recoveryPanel) {
                NavigationStack {
                  CampusDiagnostics(vpn: session.vpn, trace: session.vpn.trace)
                    .toolbar { Button("关闭") { recoveryPanel = false } }
                }
              }
          }.padding()
        case .guest: Welcome()
        case .campus, .preview: CampusTabs().id(session.generation)
        }
      }
      .onChange(of: phase, initial: true) { _, value in
        guard value == .active, !checkedVPN else { return }
        checkedVPN = true
        showVPNNotice = hasActiveTunnel()
      }
      .alert("VPN 可能影响校园服务", isPresented: $showVPNNotice) {
        Button("查看设置教程") { showVPNGuide = true }
        Button("继续使用", role: .cancel) {}
      } message: {
        Text("检测到可能正在使用系统 VPN。若校园服务无法连接，请暂时断开 VPN 后重试。")
      }
      .sheet(isPresented: $showVPNGuide) {
        NavigationStack {
          List {
            Section("在「快捷指令」中设置") {
              Text("1. 打开「快捷指令」，进入「自动化」，轻点右上角的「＋」。")
              Text("2. 选择「App」，选中 GDAG，勾选「打开时」，选择「立即运行」，轻点「下一步」。")
              Text("3. 新建空白自动化，搜索并添加「设定 VPN」操作。")
              Text("4. 将操作改为「断开」，选择你使用的 VPN 配置，轻点「完成」。")
            }
            Section("注意事项") {
              Text("每次打开 GDAG 时，自动化都会断开所选 VPN。其他 App 的网络也会受到影响，离开 GDAG 后需自行重新连接。")
              Text("如果找不到对应配置，可在使用 GDAG 前手动断开 VPN。")
            }
          }
          .navigationTitle("自动断开 VPN")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar { Button("完成") { showVPNGuide = false } }
        }
      }
      .onOpenURL { url in
        if GDAGHandlePaymentURL(url) { return }
        guard url.scheme == "goldenage", url.host == "course",
              let seconds = Int(url.lastPathComponent),
              abs(Double(seconds) - Date().timeIntervalSince1970) < 7 * 86400 else { return }
        target = CourseTarget(id: seconds)
      }
      .sheet(item: Binding(get: { session.mode == .campus ? target : nil }, set: { target = $0 })) { route in
        NavigationStack {
          CourseFromAlert(start: Date(timeIntervalSince1970: Double(route.id)))
            .toolbar { Button("关闭") { target = nil } }
        }
      }
      .onChange(of: session.mode) { _, value in if value == .guest { target = nil } }
      .modifier(CourseAlertDriver())
      .tint(theme.color)
      .environment(\.campusTheme, theme)
      .environmentObject(alerts)
      .environmentObject(session)
      .environment(\.timeZone, CampusTime.zone)
      .environment(\.locale, Locale(identifier: "zh_CN"))
      .preferredColorScheme(appearance == 0 ? nil : appearance == 1 ? .light : .dark)
      .overlay {
        if hideAppPreview && phase != .active {
          ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            LeafMark()
          }
        }
      }
      .task { if session.mode == .starting { await session.restore() } }
      .onChange(of: phase) { _, value in
        if value == .active && session.mode == .campus {
          session.vpn.foreground()
          Task { await session.refreshIdentityIfNeeded() }
        }
        if value == .active && session.mode == .deferred {
          Task { await session.restore() }
        }
      }
    }
    .backgroundTask(.appRefresh(CourseAlerts.identifier)) {
      await CourseAlerts.advance()
    }
  }
}

// 系统服务也会创建 utun。仅当同一隧道有 IPv4 地址且出现在代理作用域中才提醒。
private func hasActiveTunnel() -> Bool {
  guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
        let scopes = settings["__SCOPED__"] as? [String: Any] else { return false }

  var first: UnsafeMutablePointer<ifaddrs>?
  guard getifaddrs(&first) == 0, let head = first else { return false }
  defer { freeifaddrs(head) }
  var current = first
  while let entry = current?.pointee {
    current = entry.ifa_next
    guard entry.ifa_flags & UInt32(IFF_UP) != 0,
          let address = entry.ifa_addr, Int32(address.pointee.sa_family) == AF_INET else { continue }
    let name = String(cString: entry.ifa_name)
    if scopes[name] != nil && ["utun", "ipsec", "ppp", "tun"].contains(where: { name.hasPrefix($0) }) {
      return true
    }
  }
  return false
}

private struct CourseTarget: Identifiable { let id: Int }
private struct CourseFromAlert: View {
  let start: Date
  var body: some View {
    if let week = TimetableWeek(containing: start, timeZone: CampusTime.zone) {
      WeekContent(week, refresh: 0) { lessons in
        let matches = lessons.filter { CourseWindow($0)?.start == start }
        if matches.count == 1, let lesson = matches.first {
          LessonDetail(item: lesson)
        } else { Timetable() }
      }
    }
  }
}

extension EnvironmentValues {
  var campusTheme: CampusTheme {
    get { self[CampusTheme.self] }
    set { self[CampusTheme.self] = newValue }
  }
}

struct LeafMark: View {
  var body: some View {
    Image("Emblem").resizable().scaledToFit().frame(width: 74, height: 74)
      .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous)).accessibilityHidden(true)
  }
}

struct Welcome: View {
  @EnvironmentObject private var session: Session
  @State private var account = ""
  @State private var password = ""
  @State private var code = ""
  @State private var phone = ""
  @State private var challenge = ""
  @State private var fields = [String: String]()
  @State private var remember = true
  @State private var showDiagnostics = false
  @State private var rememberPassword = false
  @State private var filledAccount: String?
  @State private var hasPassword = false
  @State private var consent = false
  @State private var busy = false
  @State private var retry = Date.distantPast
  @AppStorage("restore") private var saved = false
  private enum Field { case account, password, code }
  @FocusState private var focused: Field?

  var body: some View {
    ScrollViewReader { proxy in
      GeometryReader { viewport in
        form
          .onChange(of: viewport.size.height) { _, _ in
            if focused != nil { proxy.scrollTo("credentials", anchor: .center) }
          }
          .onChange(of: focused) { _, field in
            if field != nil { proxy.scrollTo("credentials", anchor: .center) }
          }
      }
    }
  }

  private var form: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        LeafMark().padding(.top, 36)
        VStack(alignment: .leading, spacing: 6) {
          Text(challenge.isEmpty ? "金年 Pro" : "短信验证").font(.largeTitle.bold())
          Text(challenge.isEmpty ? "课表、消息和校园服务，随手可查。" : "请用学校绑定的手机号完成验证。")
            .foregroundStyle(.secondary)
        }
        VStack(spacing: 14) {
          if challenge.isEmpty {
            VStack(spacing: 0) {
              TextField("学号", text: $account)
                .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($focused, equals: .account).submitLabel(.next)
                .onSubmit { focused = .password }.padding()
              Divider().padding(.leading)
              SecureField("统一身份认证密码", text: $password)
                .textContentType(.password).focused($focused, equals: .password)
                .submitLabel(.go).onSubmit { submit() }.padding()
            }.background(
              Color(uiColor: .secondarySystemGroupedBackground),
              in: RoundedRectangle(cornerRadius: 18))
          } else {
            HStack {
              TextField("验证码", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
                .focused($focused, equals: .code).textFieldStyle(.roundedBorder)
              TimelineView(.periodic(from: .now, by: 1)) { tick in
                let left = max(0, Int(ceil(retry.timeIntervalSince(tick.date))))
                Button(left == 0 ? "发送验证码" : "\(left) 秒后可再次发送") { sendCode() }.disabled(left > 0)
              }
            }
          }
          Button(action: submit) {
            HStack {
              if busy { ProgressView() }
              Text(challenge.isEmpty ? "登录校园账号" : "验证并登录").bold()
            }.frame(maxWidth: .infinity, minHeight: 32)
          }
          .buttonStyle(.borderedProminent).controlSize(.large)
          .disabled(!canSubmit)
          if challenge.isEmpty {
            Toggle(isOn: $consent) {
              Text("我同意将账号和加密密码发往学校进行验证。仅勾选记住密码时，在这台 iPhone 解锁后可自动填入。").font(.footnote)
            }
          }
        }.id("credentials")
        if challenge.isEmpty {
          Toggle("在这台 iPhone 上保持登录", isOn: $remember)
          Toggle("在本机钥匙串记住账号和密码", isOn: $rememberPassword)
          if hasPassword {
            Button("忘记本机账号和密码", role: .destructive) {
              Haptics.play(.confirm)
              session.forget(includingPassword: true)
              clearForm()
              hasPassword = !session.notice.isEmpty
            }
          }
        } else {
          Button("返回修改账号或密码") {
            fields = [:]
            code = ""
            challenge = ""
            phone = ""
            retry = .distantPast
            session.notice = ""
          }
        }
        if !session.notice.isEmpty {
          Text(session.notice).font(.callout).foregroundStyle(.secondary)
          Button("调试面板") { showDiagnostics = true }
            .sheet(isPresented: $showDiagnostics) {
              NavigationStack {
                CampusDiagnostics(vpn: session.vpn, trace: session.vpn.trace)
                  .toolbar { Button("关闭") { showDiagnostics = false } }
              }
            }
        }
        if saved && challenge.isEmpty {
          HStack {
            Button("重新恢复会话") { Task { await session.restore() } }
            Spacer()
            Button("清除会话", role: .destructive) { Haptics.play(.confirm); session.forget() }
          }.font(.subheadline)
        }
        if challenge.isEmpty {
          Button("离线体验") { Haptics.play(.soft); session.explore() }.frame(maxWidth: .infinity)
          Text("体验数据仅保留到退出。真实登录可能触发学校的短信或设备验证，请仅使用本人账号。")
            .font(.footnote).foregroundStyle(.secondary)
        }
      }.disabled(busy).frame(maxWidth: 470).padding(26).frame(maxWidth: .infinity)
    }
    .onAppear {
      do {
        guard account.isEmpty, let item = try Vault.load(SavedCredentials.self, from: .credentials)
        else { return }
        account = item.student
        filledAccount = item.student
        password = item.password
        hasPassword = true
        rememberPassword = true
      } catch { session.notice = error.localizedDescription }
    }
    .onChange(of: account) { _, newAccount in
      if let filledAccount, newAccount != filledAccount {
        password = ""
        self.filledAccount = nil
        rememberPassword = false
        consent = false
      }
    }
    .scrollDismissesKeyboard(.interactively)
    .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
  }
  private func clearForm() {
    account = ""
    password = ""
    filledAccount = nil
    fields = [:]
    consent = false
    rememberPassword = false
  }
  private func sendCode() {
    guard !busy, Date() >= retry else { return }
    busy = true
    Task {
      defer { busy = false }
      do {
        try await session.sms(phone, challenge)
        Haptics.play(.crisp, .simple)
        retry = Date().addingTimeInterval(60)
        session.notice = "已请求发送验证码，请查看手机短信。"
      } catch {
        if !(error is CancellationError) { Haptics.play(.error) }
        session.notice = error.localizedDescription
      }
    }
  }
  private var canSubmit: Bool {
    if !challenge.isEmpty { return !code.isEmpty }
    return consent && !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
  }

  private func submit() {
    guard !busy, canSubmit else { return }
    Haptics.play(.soft)
    busy = true
    session.notice = ""
    Task {
      defer { busy = false }
      do {
        if challenge.isEmpty {
          fields = [
            "userKey": account.trimmingCharacters(in: .whitespacesAndNewlines),
            "password": try Vault.encrypt(password), "clientId": session.client, "mobileV": "223",
          ]
        }
        var request = fields
        if !challenge.isEmpty {
          request["uuid"] = challenge
          request["code"] = code
        }
        switch try await session.login(
          fields: request, remember: remember, savePassword: rememberPassword ? password : nil
        ) {
        case .session:
          Haptics.play(.success)
          password = ""
          fields = [:]
        case .sms(let number, let uuid):
          Haptics.play(.warning)
          phone = number
          challenge = uuid
          code = ""
          session.notice = "学校要求验证身份，请点击发送验证码。"
        case .changePassword:
          Haptics.play(.warning)
          fields = [:]
          password = ""
          challenge = ""
          session.notice = "请先在学校统一身份认证网站修改密码。"
        }
      } catch {
        if !(error is CancellationError) { Haptics.play(.error) }
        session.vpn.trace.fail(.classify(error, fallback: .restore), stage: "业务登录", error: error)
        session.notice = error.localizedDescription
      }
    }
  }
}

struct CampusTabs: View {
  @State private var selectedTab = 0
  @Environment(\.campusTheme) private var theme
  @EnvironmentObject private var session: Session
  var body: some View {
    VStack(spacing: 0) {
      if !session.taskWarning.isEmpty {
        Button {
          session.acknowledge()
        } label: {
          Label(session.taskWarning + "  知道了", systemImage: "exclamationmark.triangle").font(
            .footnote
          ).padding(10)
        }.background(.regularMaterial)
      } else if session.isDemo {
        HStack {
          Label("离线体验 · 示例数据", systemImage: "leaf.fill").font(.caption.weight(.medium))
          Spacer()
          Button("退出体验") { Haptics.play(.confirm); session.signOut() }.font(.footnote.bold())
        }.padding(.horizontal, 20).frame(minHeight: 44).background(theme.color.opacity(0.1))
      }
      TabView(selection: $selectedTab) {
        Group {
          NavigationStack { TodayView() }.tabItem { Label("今天", image: "TodayGDAG") }.tag(0)
          NavigationStack { Directory() }.tabItem { Label("服务", systemImage: "square.grid.2x2.fill") }.tag(1)
          NavigationStack { Messages() }.tabItem {
            Label("消息", systemImage: "bubble.left.and.bubble.right.fill")
          }.tag(2)
          NavigationStack { Profile() }.tabItem { Label("我的", systemImage: "person.crop.circle.fill") }.tag(3)
        }
        .overlay { TabGlassBackground() }
      }
      .onChange(of: selectedTab) { _, _ in Haptics.play(.tick) }
    }
  }
}

struct TabGlassSettings: DynamicProperty {
  enum Tone: String {
    case tea, smoke

    func color(in scheme: ColorScheme) -> Color {
      switch self {
      case .tea:
        return Color(red: 0.78, green: 0.65, blue: 0.46).opacity(scheme == .dark ? 0.18 : 0.22)
      case .smoke:
        return Color.black.opacity(scheme == .dark ? 0.24 : 0.12)
      }
    }
  }

  @AppStorage("tabGlassEnabled") var enabled = false
  @AppStorage("tabGlassTone") var tone = Tone.tea
}

private struct TabGlassBackground: View {
  private var glass = TabGlassSettings()
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    if glass.enabled {
      let color = glass.tone.color(in: scheme)
      if #available(iOS 26.0, *) {
        FloatingTabTint(color: UIColor(color))
          .ignoresSafeArea(.container, edges: .bottom)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      } else {
        Color.clear
          .toolbarBackground(color, for: .tabBar)
          .toolbarBackground(.visible, for: .tabBar)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
  }
}

// 仅在系统浮动栏下方衬色。通过公开的 UITabBar 坐标定位，不修改系统子视图。
@available(iOS 26.0, *)
private struct FloatingTabTint: UIViewControllerRepresentable {
  let color: UIColor

  func makeUIViewController(context: Context) -> Controller { Controller() }

  func updateUIViewController(_ controller: Controller, context: Context) {
    controller.tint.backgroundColor = color
    controller.view.setNeedsLayout()
  }

  final class Controller: UIViewController {
    let tint = UIView()

    override func viewDidLoad() {
      super.viewDidLoad()
      view.isUserInteractionEnabled = false
      view.backgroundColor = .clear
      view.addSubview(tint)
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      guard let bar = tabBarController?.tabBar, !bar.isHidden, bar.window != nil else {
        tint.isHidden = true
        return
      }
      var footprint = Footprint(bar: bar.bounds)
      func measure(_ parent: UIView) {
        for child in parent.subviews where !child.isHidden && child.alpha > 0 {
          let box = child.convert(child.bounds, to: bar)
          let glass = (child as? UIVisualEffectView)?.effect is UIGlassEffect
          footprint.consider(box, glass: glass, rounded: child.layer.cornerRadius >= box.height * 0.45)
          measure(child)
        }
      }
      measure(bar)
      guard let rect = footprint.rect else {
        tint.isHidden = true
        return
      }
      tint.frame = bar.convert(rect, to: view)
      tint.layer.cornerRadius = tint.bounds.height / 2
      tint.isHidden = false
    }

    // 系统没有公开胶囊的轮廓。只读视图布局，优先选择玻璃和圆角容器，排除单个标签与整行背景。
    private struct Footprint {
      let bar: CGRect
      private(set) var rect: CGRect?
      private var rank = 0

      init(bar: CGRect) { self.bar = bar }

      mutating func consider(_ box: CGRect, glass: Bool, rounded: Bool) {
        guard box.height >= 30, box.width >= 3 * box.height,
              box.width <= bar.width + 1, abs(box.midX - bar.midX) <= 2,
              box.intersects(bar) else { return }
        guard box.width < bar.width - 2 || (glass && rounded) else { return }
        let score = glass || rounded ? 2 : 1
        guard score > rank || (score == rank && box.width > (rect?.width ?? 0)) else { return }
        rank = score
        rect = box
      }
    }
  }
}
