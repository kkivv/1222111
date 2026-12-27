import JinnianCore
import SwiftUI
import UIKit

struct MealCheckout: View {
  let room: String
  let table: String
  @Binding var cart: MealCart
  let remember: (String) -> Void
  @EnvironmentObject private var session: Session
  @Environment(\.dismiss) private var dismiss
  @State private var reviewing: Bool
  @State private var people = 1
  @State private var slot = 0
  @State private var start = Date()
  @State private var note = ""
  @State private var confirming = false
  @State private var clearing = false
  @State private var busy = false
  @State private var pending = false
  @State private var failure = ""
  @State private var orderID = ""

  init(room: String, table: String, cart: Binding<MealCart>, review: Bool, remember: @escaping (String) -> Void) {
    self.room = room
    self.table = table
    self._cart = cart
    self._reviewing = State(initialValue: review)
    self.remember = remember
  }

  private var pendingKey: String { "dining.submitting." + session.avatarOwner }

  var body: some View {
    NavigationStack {
      Group {
        if orderID.isEmpty { form }
        else { MealReceipt(id: orderID) }
      }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(orderID.isEmpty ? "返回菜单" : "完成") { dismiss() }
            .disabled(busy || session.writing)
        }
      }
    }
    .interactiveDismissDisabled(busy || session.writing)
    .onAppear {
      if !session.isDemo { pending = UserDefaults.standard.bool(forKey: pendingKey) }
    }
  }

  private var form: some View {
    List {
      Section {
        ForEach(cart.lines) { line in
          HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
              Text(line.dish.name).font(.headline)
              if !line.option.isEmpty { Text(line.option).font(.subheadline).foregroundStyle(.secondary) }
              Text(Meals.price(line.subtotal)).font(.subheadline).monospacedDigit()
            }
            Spacer()
            if reviewing {
              Text("× \(line.count)").monospacedDigit()
            } else {
              MealQuantity(name: line.dish.name + line.option, count: line.count,
                           available: cart.count(of: line.dish) < line.dish.stock) { delta in
                _ = cart.change(line.dish, option: line.option, by: delta)
                if cart.count == 0 { dismiss() }
              }
            }
          }.padding(.vertical, 4)
        }
        LabeledContent("共 \(cart.count) 件", value: Meals.price(cart.total)).font(.headline)
      } header: {
        HStack {
          Text(room)
          Spacer()
          if reviewing {
            Button("修改菜品") { reviewing = false }
          } else {
            Button("清空", role: .destructive) { clearing = true }
          }
        }
      }
      if reviewing {
        Section("用餐信息") {
          if !table.isEmpty { LabeledContent("桌位", value: table) }
          Stepper("用餐人数  \(people) 人", value: $people, in: 1...7)
          Picker("预计用餐", selection: $slot) {
            ForEach(0...12, id: \.self) { index in Text(time(index)).tag(index) }
          }
          TextField("备注，如少辣、不要葱", text: $note, axis: .vertical).lineLimit(1...4)
        }
        if pending && !busy {
          Section {
            Text("上一次提交尚未确认。请先到学校官方端查看订单，避免重复下单。")
            Button("已核对，未生成订单") { setPending(false); failure = "" }
          }
        }
      }
      if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
      Section {
        if reviewing {
          Button {
            confirming = true
          } label: {
            HStack {
              if busy { ProgressView() }
              Text(busy ? "正在提交" : (session.isDemo ? "模拟下单" : "提交订单"))
            }.frame(maxWidth: .infinity)
          }.disabled(pending || session.writing || cart.count == 0)
        } else {
          Button("去结算") { reviewing = true }.frame(maxWidth: .infinity)
        }
      } footer: {
        if reviewing { Text(session.isDemo ? "体验模式不会向学校提交订单或扣款。" : "提交后再确认一卡通支付，金额以学校订单为准。") }
      }
    }
    .disabled(busy)
    .navigationTitle(reviewing ? "确认订单" : "购物车").navigationBarTitleDisplayMode(.inline)
    .alert("清空购物车？", isPresented: $clearing) {
      Button("取消", role: .cancel) {}
      Button("清空", role: .destructive) { cart = MealCart(); dismiss() }
    }
    .alert(session.isDemo ? "模拟提交订单？" : "确认提交订单？", isPresented: $confirming) {
      Button("取消", role: .cancel) {}
      Button("提交") { Task { await submit() } }
    } message: {
      Text("\(room) · \(time(slot))\n\(cart.count) 件，合计 \(Meals.price(cart.total))")
    }
  }

  private func time(_ index: Int) -> String {
    index == 0 ? "立即用餐" : CampusTime.format(start.addingTimeInterval(Double(index) * 1800), "H:mm")
  }

  private func setPending(_ flag: Bool) {
    pending = flag
    if !session.isDemo { UserDefaults.standard.set(flag, forKey: pendingKey) }
  }

  private func submit() async {
    guard !busy, !pending, orderID.isEmpty else { return }
    if slot > 0, start.addingTimeInterval(Double(slot) * 1800) <= Date() {
      start = Date()
      slot = 0
      failure = "所选时间已过，请重新选择用餐时间。"
      return
    }
    busy = true
    failure = ""
    defer { busy = false }
    do {
      let body = try cart.request(people: people, time: time(slot), remark: note, table: table)
      setPending(true)
      let response = try await session.load(.mealCreate, body: body)
      let id = try Meals.createdID(response)
      remember(id)
      setPending(false)
      orderID = id
      cart = MealCart()
      Haptics.play(.confirm)
    } catch {
      if error as? CampusError != .unknownResult && !(error is CancellationError) { setPending(false) }
      failure = error.localizedDescription
      Haptics.play(.warning)
    }
  }
}

struct MealReceipt: View {
  let id: String
  @EnvironmentObject private var session: Session
  @Environment(\.campusTheme) private var theme
  @State private var order: MealOrder?
  @State private var loading = false
  @State private var paying = false
  @State private var confirming = false
  @State private var pending = false
  @State private var failure = ""
  @State private var payError = ""

  private var pendingKey: String { "dining.paying." + session.avatarOwner + "." + id }

  var body: some View {
    List {
      if let order {
        Section {
          VStack(alignment: .leading, spacing: 8) {
            Label(order.paid ? "已支付" : (pending ? "待核实扣款" : "待支付"),
                  systemImage: order.paid ? "checkmark.circle.fill" : "clock")
              .font(.headline).foregroundStyle(theme.color)
            Text(Meals.price(order.total)).font(.largeTitle.bold()).monospacedDigit()
            if session.isDemo { Text("体验订单 · 不会实际扣款或出餐").font(.caption).foregroundStyle(.secondary) }
          }.padding(.vertical, 6)
          if !order.room.isEmpty { LabeledContent("餐厅", value: order.room) }
          if !order.table.isEmpty { LabeledContent("桌位", value: order.table) }
          if !order.people.isEmpty { LabeledContent("用餐人数", value: order.people) }
          if !order.time.isEmpty { LabeledContent("下单时间", value: order.time) }
        }
        if order.paid { pickup(order) }
        else { payment(order) }
        if !order.items.isEmpty {
          Section("菜品明细") {
            ForEach(order.items.indices, id: \.self) { index in
              let item = order.items[index]
              HStack {
                VStack(alignment: .leading) {
                  Text(item.field("name"))
                  if !item.field("likenessSku").isEmpty {
                    Text(item.field("likenessSku")).font(.caption).foregroundStyle(.secondary)
                  }
                }
                Spacer()
                Text("× \(item.field("nums"))").foregroundStyle(.secondary)
                Text("¥" + item.field("price")).monospacedDigit()
              }
            }
          }
        }
      }
      Section {
        LabeledContent("订单号") { Text(id).textSelection(.enabled) }
        if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
        if loading { ProgressView("正在核对订单") }
        else { Button("刷新订单") { Task { await reload() } }.disabled(paying) }
      }
    }
    .navigationTitle("订单详情").navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(paying)
    .interactiveDismissDisabled(paying)
    .privacySensitive()
    .task(id: id) {
      if !session.isDemo { pending = UserDefaults.standard.bool(forKey: pendingKey) }
      await reload()
    }
    .refreshable { if !paying { await reload() } }
    .alert(session.isDemo ? "确认模拟支付？" : "确认一卡通支付？", isPresented: $confirming) {
      Button("取消", role: .cancel) {}
      if let order {
        Button("支付 " + Meals.price(order.total)) { Task { await pay(order) } }
      }
    } message: {
      if let order {
        Text(session.isDemo ? "仅更新体验订单。" : "\(order.room)\n将从一卡通余额扣除 \(Meals.price(order.total))。")
      }
    }
  }

  private func payment(_ detail: MealOrder) -> some View {
    Section("一卡通支付") {
      LabeledContent("可用余额", value: detail.balance.map(Meals.price) ?? "暂未返回")
      if !payError.isEmpty { Text(payError).foregroundStyle(.red) }
      if paying {
        ProgressView("正在核对支付结果")
      } else if pending {
        Text("尚未确认扣款结果，请刷新订单并核对一卡通流水，避免重复支付。")
        if !loading && failure.isEmpty {
          Button("已核对，未扣款") { setPending(false); payError = "" }
        }
      } else if detail.insufficient {
        Text("余额不足，请充值后刷新订单。").foregroundStyle(.secondary)
        if !session.isDemo { NavigationLink("前往一卡通") { Wallet() } }
      } else if detail.payment == nil {
        Text("学校未返回完整支付信息，请刷新订单。")
      } else {
        Button((session.isDemo ? "模拟支付 " : "确认支付 ") + Meals.price(detail.total)) {
          confirming = true
        }.disabled(loading || session.writing || !failure.isEmpty)
      }
    }
  }

  private func pickup(_ detail: MealOrder) -> some View {
    Section("取餐码") {
      if detail.pickups.isEmpty { Text("餐厅接单后，请刷新订单查看取餐码。").foregroundStyle(.secondary) }
      ForEach(detail.pickups.indices, id: \.self) { index in
        let value = detail.pickups[index]
        VStack(spacing: 10) {
          Text(MealOrder.status(value.field("status"))).font(.subheadline).foregroundStyle(theme.color)
          Text(value.field("vcode")).font(.largeTitle.bold()).monospacedDigit().textSelection(.enabled)
          if let image = decode(value.field("image")) {
            Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
              .frame(maxWidth: 210, maxHeight: 210).padding(8).background(.white)
              .accessibilityLabel("取餐二维码")
          } else if value.field("vcode").isEmpty {
            Text("取餐码暂不可用，请刷新订单。")
          }
        }.frame(maxWidth: .infinity).padding(.vertical, 12)
      }
    }
  }

  private func decode(_ value: String) -> UIImage? {
    guard !value.isEmpty, let encoded = value.split(separator: ",").last,
          let data = Data(base64Encoded: String(encoded), options: .ignoreUnknownCharacters) else { return nil }
    return UIImage(data: data)
  }

  private func setPending(_ flag: Bool) {
    pending = flag
    if !session.isDemo { UserDefaults.standard.set(flag, forKey: pendingKey) }
  }

  private func reload() async {
    guard !loading else { return }
    loading = true
    defer { loading = false }
    do {
      let value = try await session.load(.mealDetails, ["orderId": id])
      let fresh = try MealOrder(value, expected: id)
      order = fresh
      failure = ""
      if fresh.paid {
        if pending { Haptics.play(.success) }
        setPending(false)
        payError = ""
      }
    } catch {
      if !Task.isCancelled { failure = error.localizedDescription }
    }
  }

  private func pay(_ detail: MealOrder) async {
    guard !paying, !loading, !pending, let fields = detail.payment,
          order?.payment == fields, order?.total == detail.total else { return }
    paying = true
    setPending(true)
    payError = ""
    defer { paying = false }
    do {
      _ = try await session.load(.mealPay, fields)
    } catch {
      payError = error.localizedDescription
      if error as? CampusError == .busy || error as? CampusError == .refused { setPending(false) }
    }
    // 支付响应本身不代表到账。只由学校订单详情中的 isPay 解锁取餐码。
    await reload()
  }
}
