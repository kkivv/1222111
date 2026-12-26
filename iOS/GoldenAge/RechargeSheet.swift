import JinnianCore
import SwiftUI

struct RechargeSheet: View {
  let account: Value
  @EnvironmentObject private var session: Session
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var phase
  @State private var input = ""
  @State private var confirming = false
  @State private var stage: Stage = .editing
  @State private var refresh = 0
  @FocusState private var typing: Bool

  private enum Stage: Equatable {
    case editing, creating, waiting, result(RechargeResult), error(String)
  }

  private var amount: Int? { CardRecharge.amount(input) }

  var body: some View {
    NavigationStack {
      Form {
        switch stage {
        case .editing:
          amountForm
        case .creating:
          ProgressView("正在向学校申请充值订单…")
        case .waiting:
          Section {
            Text("等待支付宝返回")
            Button("我已返回，核对余额") { stage = .result(.pending) }
          } footer: {
            Text("如果支付宝没有打开，请先核对账单，避免重复付款。")
          }
        case .result(let result):
          receipt(result)
        case .error(let message):
          Text(message)
        }
      }
      .navigationTitle("校园卡充值")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button(stage == .editing ? "取消" : "完成") { dismiss() }
            .disabled(stage == .creating)
        }
        ToolbarItemGroup(placement: .keyboard) {
          Spacer()
          Button("收起") { typing = false }
        }
      }
      .interactiveDismissDisabled(stage == .creating)
      .alert("确认充值 \(amount ?? 0) 元？", isPresented: $confirming) {
        Button("取消", role: .cancel) {}
        Button("前往支付宝") { submit() }
      } message: {
        Text("将为当前登录账号的校园卡充值。付款前请在支付宝核对收款方和金额。")
      }
      .onChange(of: stage) { _, next in
        switch next {
        case .error, .result(.failed): Haptics.play(.error)
        case .result(.pending): Haptics.play(.warning)
        default: break
        }
      }
      .onChange(of: phase) { _, next in
        if next == .active && stage == .waiting { stage = .result(.pending) }
      }
    }
  }

  @ViewBuilder private var amountForm: some View {
    Section {
      LabeledContent("校园卡余额", value: CardHistory.balance(account.field("balance")))
        .privacySensitive()
      LabeledContent("支付方式", value: "支付宝")
    }
    Section("充值金额") {
      HStack {
        Text("¥")
        TextField("输入整数金额", text: $input)
          .accessibilityLabel("充值金额，单位元")
          .keyboardType(.numberPad).focused($typing)
      }.font(.title2.weight(.semibold)).monospacedDigit()
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 82))], spacing: 10) {
        ForEach([10, 20, 30, 50, 100, 200], id: \.self) { yuan in
          Button {
            typing = false
            if amount != yuan { Haptics.play(.tick) }
            input = String(yuan)
          } label: {
            Text("\(yuan) 元").font(.headline)
              .frame(maxWidth: .infinity, minHeight: 44)
              .foregroundStyle(amount == yuan ? Color.accentColor : Color.primary)
              .background(amount == yuan ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.09),
                          in: RoundedRectangle(cornerRadius: 12))
              .overlay {
                if amount == yuan {
                  RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor, lineWidth: 1.5)
                }
              }
          }.buttonStyle(.plain).accessibilityAddTraits(amount == yuan ? .isSelected : [])
        }
      }.padding(.vertical, 4)
      if !input.isEmpty && amount == nil {
        Text("请输入 1 至 1000 的整数").foregroundStyle(.red).font(.footnote)
      }
    }
    Section {
      Button {
        typing = false
        confirming = true
      } label: {
        Text(amount.map { "充值 \($0) 元" } ?? "确认充值")
          .frame(maxWidth: .infinity, minHeight: 36).font(.headline)
      }
      .buttonStyle(.borderedProminent).disabled(amount == nil)
      .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
    } footer: {
      Text("单次可充 1–1000 元。付款会真实扣款，到账以学校交易记录为准。")
    }
  }

  private func submit() {
    guard stage == .editing, let amount, !session.isDemo,
          let endpoint = RechargeChannel.alipay.endpoint else { return }
    guard let url = URL(string: "alipays://"), UIApplication.shared.canOpenURL(url) else {
      stage = .error("没有检测到支付宝，请安装支付宝后再充值。尚未下单。")
      return
    }
    Haptics.play(.confirm)
    stage = .creating
    Task { @MainActor in
      do {
        let body = try CardRecharge.body(account: account, yuan: amount)
        let response = try await session.load(endpoint, body: body)
        let order = try CardRecharge.alipayOrder(response)
        guard phase == .active else { stage = .result(.pending); return }
        stage = .waiting
        GDAGPay(order) { status in
          Task { @MainActor in
            stage = .result(RechargeResult(alipayStatus: status))
          }
        }
      } catch CampusError.unknownResult {
        stage = .result(.pending)
      } catch {
        stage = .error(error.localizedDescription)
      }
    }
  }

  @ViewBuilder private func receipt(_ result: RechargeResult) -> some View {
    Section {
      switch result {
      case .reportedPaid: Label("支付宝返回支付成功", systemImage: "checkmark.circle")
      case .cancelled: Label("已取消支付", systemImage: "xmark.circle")
      case .failed: Label("支付宝返回支付失败", systemImage: "exclamationmark.circle")
      case .pending: Label("支付结果待确认", systemImage: "clock")
      }
      LabeledContent("本次申请充值", value: "\(amount ?? 0) 元")
    } footer: {
      Text("到账以学校交易记录为准。如已扣款但未到账，请勿重复支付。")
    }
    Section {
      Query(.wallet, refresh: refresh) { latest in
        LabeledContent("当前校园卡余额", value: CardHistory.balance(latest.field("balance")))
          .privacySensitive()
      }
      Button("刷新余额", systemImage: "arrow.clockwise") { refresh += 1 }
      NavigationLink("交易记录") { Transactions(account: account.field("accNum")) }
    }
  }
}
