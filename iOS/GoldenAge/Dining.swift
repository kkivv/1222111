import JinnianCore
import SwiftUI

private struct DiningRoom: Identifiable, Hashable {
  let id: String
  let name: String
  let address: String
  let open: Bool?
  let image: URL?
  var table = ""
  var previous = ""

  init(_ row: Value) throws {
    id = try row.require("id")
    name = try row.require("name")
    address = row.field("address")
    open = row.field("isRunning").isEmpty ? nil : row["isRunning"].yes
    image = Meals.image(row.field("image"))
  }
}

struct Dining: View {
  var initial: MealLink? = nil
  @EnvironmentObject private var session: Session
  @Environment(\.campusTheme) private var theme
  @State private var rooms = [DiningRoom]()
  @State private var recent = [String]()
  @State private var scanning = false
  @State private var scanned: MealLink?
  @State private var destination: DiningRoom?
  @State private var loading = true
  @State private var errorText = ""
  @State private var scanError = ""
  @State private var opened = false

  private var historyKey: String { "dining.orders." + session.avatarOwner }

  var body: some View {
    List {
      Section {
        Button { scanning = true } label: {
          HStack(spacing: 14) {
            Image(systemName: "qrcode.viewfinder").font(.title)
            VStack(alignment: .leading, spacing: 4) {
              Text("扫码点餐").font(.headline)
              Text("已落座？扫描桌角二维码").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption.bold())
          }.padding(.vertical, 9)
        }.disabled(loading)
        if !scanError.isEmpty { Text(scanError).foregroundStyle(.secondary) }
      }
      if !recent.isEmpty {
        Section("本机最近订单") {
          ForEach(recent, id: \.self) { id in
            NavigationLink { MealReceipt(id: id) } label: {
              Label("订单 " + id, systemImage: "receipt").lineLimit(1).truncationMode(.middle)
            }
          }
        }
      }
      Section("提前点餐") {
        if loading {
          ProgressView("正在获取餐厅")
        } else if !errorText.isEmpty {
          RetryView(text: errorText) { Task { await load() } }
        } else if rooms.isEmpty {
          Text("暂无可点餐的餐厅").foregroundStyle(.secondary)
        }
        ForEach(rooms) { room in
          Button { destination = room } label: {
            HStack(spacing: 12) {
              MealPhoto(url: room.image, symbol: "storefront.fill").frame(width: 58, height: 58)
              VStack(alignment: .leading, spacing: 5) {
                Text(room.name).font(.headline)
                if !room.address.isEmpty { Text(room.address).font(.caption).foregroundStyle(.secondary) }
              }
              Spacer()
              if let open = room.open {
                Text(open ? "营业中" : "休息中").font(.caption.weight(.medium))
                  .foregroundStyle(open ? theme.color : Color.secondary)
              }
              Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }.padding(.vertical, 4).contentShape(Rectangle())
          }.buttonStyle(.plain)
        }
      }
    }
    .navigationTitle("堂食点餐")
    .navigationDestination(item: $destination) { room in
      DiningMenu(room: room, remember: remember)
    }
    .fullScreenCover(isPresented: $scanning, onDismiss: {
      if let link = scanned { route(link); scanned = nil }
    }) {
      ScannerView(tableCode: { link in scanned = link; scanning = false })
    }
    .task {
      if !session.isDemo { recent = UserDefaults.standard.stringArray(forKey: historyKey) ?? [] }
      if rooms.isEmpty { await load() }
    }
    .refreshable { await load() }
  }

  private func remember(_ id: String) {
    recent = Array(([id] + recent.filter { $0 != id }).prefix(5))
    if !session.isDemo { UserDefaults.standard.set(recent, forKey: historyKey) }
  }

  private func route(_ link: MealLink) {
    guard var room = rooms.first(where: { $0.id == link.room }) else {
      scanError = "未匹配到餐厅，请刷新餐厅列表后重新扫码。"
      return
    }
    scanError = ""
    room.table = link.table
    room.previous = link.order
    destination = room
  }

  private func load() async {
    loading = true
    defer { loading = false }
    do {
      let value = try await session.load(.dining)
      rooms = try Meals.rows(value).map(DiningRoom.init)
      errorText = ""
      if let initial, !opened { opened = true; route(initial) }
    } catch {
      if !Task.isCancelled { errorText = error.localizedDescription }
    }
  }
}

struct MealPhoto: View {
  let url: URL?
  var symbol = "fork.knife"
  @Environment(\.campusTheme) private var theme

  var body: some View {
    GeometryReader { proxy in
      AsyncImage(url: url) { phase in
        if let photo = phase.image {
          photo.resizable().scaledToFill()
        } else {
          ZStack {
            theme.color.opacity(0.08)
            if url != nil, case .empty = phase { ProgressView() }
            else { Image(systemName: symbol).font(.title2).foregroundStyle(theme.color.opacity(0.65)) }
          }
        }
      }.frame(width: proxy.size.width, height: proxy.size.height)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }.accessibilityHidden(true)
  }
}

private struct MealCategory: Identifiable {
  let id: String
  let name: String
}

private struct BannerBottom: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct DiningMenu: View {
  let room: DiningRoom
  let remember: (String) -> Void
  @EnvironmentObject private var session: Session
  @Environment(\.campusTheme) private var theme
  @State private var categories = [MealCategory]()
  @State private var selected = ""
  @State private var categoryError = false
  @State private var dishes = [Dish]()
  @State private var page = 1
  @State private var more = true
  @State private var failure = ""
  @State private var banner: CGFloat = 0
  @State private var cart = MealCart()
  @State private var choosing: Dish?
  @State private var bag = false
  @State private var review = false
  @State private var latest = ""
  @State private var refresh = 0
  @ScaledMetric(relativeTo: .subheadline) private var rail: CGFloat = 78

  private var width: CGFloat { min(rail, 106) }
  private var orderID: String { latest.isEmpty ? room.previous : latest }

  var body: some View {
    ScrollView {
      VStack(spacing: 0) {
        VStack(spacing: 0) { header }.background {
          GeometryReader { proxy in
            Color.clear.preference(key: BannerBottom.self, value: proxy.frame(in: .named("mealList")).maxY)
          }
        }
        LazyVStack(spacing: 0) {
          ForEach(dishes) { dish in
            DishRow(dish: dish, cart: $cart, closed: room.open == false) { choosing = dish }
            Divider()
          }
          if !failure.isEmpty {
            RetryView(text: failure) { failure = ""; refresh += 1 }
          } else if more {
            ProgressView().padding().id(page)
              .task(id: "\(selected)/\(page)/\(refresh)") { await fetchPage() }
          } else if dishes.isEmpty {
            Text("此分类暂无菜品").foregroundStyle(.secondary).padding(.vertical, 32)
          }
        }
        .padding(.leading, width + 12).padding(.trailing, 14)
      }
    }
    .id(selected)
    .coordinateSpace(name: "mealList")
    .onPreferenceChange(BannerBottom.self) { banner = max(0, $0) }
    .overlay(alignment: .leading) { sidebar.padding(.top, banner) }
    .safeAreaInset(edge: .bottom, spacing: 0) { bar }
    .navigationTitle(room.name).navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if !orderID.isEmpty {
        ToolbarItem(placement: .topBarTrailing) {
          NavigationLink { MealReceipt(id: orderID) } label: { Label("订单", systemImage: "receipt") }
        }
      }
    }
    .task { if categories.isEmpty { await loadCategories() } }
    .sheet(item: $choosing) { dish in
      OptionSheet(dish: dish, cart: $cart)
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
    .sheet(isPresented: $bag) {
      MealCheckout(room: room.name, table: room.table, cart: $cart, review: review) { id in
        latest = id
        remember(id)
      }
    }
  }

  @ViewBuilder private var header: some View {
    if let image = room.image {
      MealPhoto(url: image, symbol: "storefront.fill").frame(height: 134).padding(.horizontal, 12).padding(.bottom, 8)
    }
    if !room.table.isEmpty || room.open == false || session.isDemo {
      HStack {
        if session.isDemo { Text("体验菜单 · 模拟下单") }
        if !room.table.isEmpty { Label("桌位 " + room.table, systemImage: "table.furniture") }
        if room.open == false { Text("餐厅休息中") }
      }.font(.footnote).foregroundStyle(.secondary).padding(.bottom, 10)
        .frame(maxWidth: .infinity)
    }
  }

  private var sidebar: some View {
    ScrollView {
      VStack(spacing: 0) {
        ForEach([MealCategory(id: "", name: "全部")] + categories) { item in
          let active = selected == item.id
          Button {
            guard !active else { return }
            Haptics.play(.tick)
            selected = item.id
            dishes = []
            page = 1
            more = true
            failure = ""
            refresh += 1
          } label: {
            Text(item.name).font(.subheadline.weight(active ? .semibold : .regular))
              .foregroundStyle(active ? theme.color : Color.secondary)
              .multilineTextAlignment(.center).padding(.horizontal, 6)
              .frame(maxWidth: .infinity, minHeight: 56)
              .background(active ? Color(uiColor: .systemBackground) : .clear)
              .overlay(alignment: .leading) {
                if active { Capsule().fill(theme.color).frame(width: 3, height: 22) }
              }.contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
        }
        if categoryError {
          Button("重试分类") { Task { await loadCategories() } }.font(.caption).padding(.vertical)
        }
      }
    }.scrollIndicators(.hidden).frame(width: width).background(Color(uiColor: .secondarySystemBackground))
  }

  private var bar: some View {
    HStack(spacing: 12) {
      Button { review = false; bag = true } label: {
        HStack(spacing: 10) {
          Image(systemName: "bag.fill").font(.title2).foregroundStyle(theme.color)
          VStack(alignment: .leading, spacing: 1) {
            Text(Meals.price(cart.total)).font(.headline).monospacedDigit().minimumScaleFactor(0.7)
            Text(cart.count == 0 ? "购物车为空" : "已选 \(cart.count) 件")
              .font(.caption).foregroundStyle(.secondary).contentTransition(.numericText())
          }
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }.buttonStyle(.plain)
      Button(room.open == false ? "休息中" : "点好了") { review = true; bag = true }
        .buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
    }
    .disabled(cart.count == 0 || room.open == false)
    .padding(.leading, 20).padding(.trailing, 7).padding(.vertical, 7)
    .mealGlass().padding(.horizontal, 14).padding(.vertical, 8)
  }

  private func loadCategories() async {
    do {
      let value = try await session.load(.foodCategories, ["departmentId":room.id])
      categories = try Meals.rows(value).compactMap { item in
        if item.field("name") == "全部" { return nil }
        return MealCategory(id: try item.require("id"), name: try item.require("name"))
      }
      categoryError = false
    } catch { if !Task.isCancelled { categoryError = true } }
  }

  private func fetchPage() async {
    guard more else { return }
    let current = selected
    var query = pageFields(page)
    query["departmentId"] = room.id
    if !current.isEmpty { query["categoryId"] = current }
    do {
      let value = try await session.load(.foods, query)
      guard !Task.isCancelled, selected == current else { return }
      let rows = try Meals.rows(value)
      var seen = Set(dishes.map(\.id))
      let batch = try rows.map(Dish.init).filter { seen.insert($0.id).inserted }
      dishes.append(contentsOf: batch)
      more = rows.count == 20 && !batch.isEmpty
      page += 1
    } catch {
      if !Task.isCancelled, selected == current { failure = error.localizedDescription }
    }
  }
}

private extension View {
  @ViewBuilder func mealGlass() -> some View {
    if #available(iOS 26.0, *) {
      self.glassEffect(.regular, in: Capsule())
    } else {
      self.background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.13), radius: 12, y: 4)
    }
  }
}

private struct DishRow: View {
  let dish: Dish
  @Binding var cart: MealCart
  let closed: Bool
  let choose: () -> Void
  @Environment(\.dynamicTypeSize) private var size
  @Environment(\.campusTheme) private var theme
  private var number: Int { cart.count(of: dish) }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .top, spacing: 11) {
        MealPhoto(url: dish.image).frame(width: 92, height: 96)
        details.frame(minWidth: size.isAccessibilitySize ? 300 : 122)
      }
      VStack(alignment: .leading, spacing: 10) {
        MealPhoto(url: dish.image).frame(height: 132)
        details
      }
    }.padding(.vertical, 14)
  }

  private var details: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(dish.name).font(.headline).fixedSize(horizontal: false, vertical: true)
      if !dish.sold.isEmpty {
        Text("已点 \(dish.sold) 人次").font(.caption).foregroundStyle(.secondary)
      }
      Text(Meals.price(dish.price)).font(.subheadline.bold()).monospacedDigit().foregroundStyle(theme.color)
      HStack {
        Spacer(minLength: 0)
        if dish.stock == 0 {
          Text("已售罄").font(.subheadline).foregroundStyle(.secondary).frame(minHeight: 44)
        } else if dish.needsOption {
          Button(number == 0 ? "选规格" : "选规格 · \(number)", action: choose)
            .buttonStyle(.bordered).buttonBorderShape(.capsule).font(.subheadline.bold())
            .frame(minHeight: 44).disabled(number >= dish.stock)
            .accessibilityLabel(dish.name + "选规格")
        } else {
          MealQuantity(name: dish.name, count: number, available: number < dish.stock) { delta in
            withAnimation(.snappy) { _ = cart.change(dish, by: delta) }
          }
        }
      }.disabled(closed)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct MealQuantity: View {
  let name: String
  let count: Int
  let available: Bool
  let change: (Int) -> Void
  @Environment(\.campusTheme) private var theme
  var body: some View {
    HStack(spacing: 0) {
      if count > 0 {
        control(-1)
        Text("\(count)").font(.body.weight(.medium)).monospacedDigit()
          .frame(minWidth: 22).contentTransition(.numericText())
      }
      control(1).disabled(!available)
    }.buttonStyle(.plain)
  }

  private func control(_ delta: Int) -> some View {
    Button {
      Haptics.play(.tick)
      change(delta)
    } label: {
      Image(systemName: delta == 1 ? "plus.circle.fill" : "minus.circle")
        .font(.system(size: 27, weight: .medium)).foregroundStyle(theme.color)
        .frame(width: 44, height: 44).contentShape(Rectangle())
    }.accessibilityLabel((delta == 1 ? "增加" : "减少") + name)
  }
}

private struct OptionSheet: View {
  let dish: Dish
  @Binding var cart: MealCart
  @EnvironmentObject private var session: Session
  @Environment(\.dismiss) private var dismiss
  @Environment(\.campusTheme) private var theme
  @State private var choices = [String]()
  @State private var selected = ""
  @State private var quantity = 1
  @State private var failure = ""
  @State private var loading = true

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          if loading {
            ProgressView("正在获取规格")
          } else if !failure.isEmpty {
            RetryView(text: failure) { Task { await load() } }
          } else {
            Text("选择规格").font(.subheadline).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 86), spacing: 10)], spacing: 10) {
              ForEach(choices, id: \.self) { item in
                let active = selected == item
                Button {
                  Haptics.play(.tick)
                  selected = item
                } label: {
                  HStack(spacing: 4) {
                    if active { Image(systemName: "checkmark").font(.caption.bold()) }
                    Text(item)
                  }.font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(active ? theme.color : Color.primary)
                    .background(active ? theme.color.opacity(0.12) : Color(uiColor: .secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
              }
            }
            Stepper("数量   \(quantity)", value: $quantity, in: 1...max(1, dish.stock - cart.count(of: dish)))
          }
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
      }
      .safeAreaInset(edge: .bottom) {
        HStack {
          Text(Meals.price(dish.price * Decimal(quantity))).font(.title3.bold()).monospacedDigit()
          Spacer()
          Button("加入购物车") {
            if cart.change(dish, option: selected, by: quantity) {
              Haptics.play(.confirm)
              dismiss()
            }
          }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
            .disabled(selected.isEmpty)
        }.padding(.horizontal, 20).padding(.vertical, 10)
      }
      .navigationTitle(dish.name).navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
      .task { await load() }
    }
  }

  private func load() async {
    loading = true
    defer { loading = false }
    do {
      let value = try await session.load(.foodOptions, ["id": dish.id])
      choices = try Meals.options(value)
      failure = choices.isEmpty ? "暂无可选规格" : ""
    } catch { failure = error.localizedDescription }
  }
}
