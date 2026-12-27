import Foundation

public struct MealLink: Hashable, Sendable {
  public let room: String
  public let table: String
  public let order: String

  public init?(_ raw: String) {
    let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      .split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0].contains("/dining/"),
          let items = URLComponents(string: "?" + parts[1])?.queryItems else { return nil }
    var fields = [String: String]()
    for item in items {
      let key = item.name.lowercased().replacingOccurrences(of: "_", with: "")
      guard ["roomid", "departmentid", "tableid", "orderid"].contains(key) else { continue }
      let name = key == "departmentid" ? "roomid" : key
      guard fields[name] == nil else { return nil }
      fields[name] = item.value?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard let id = fields["roomid"], !id.isEmpty else { return nil }
    room = id
    table = fields["tableid"] ?? ""
    order = fields["orderid"] ?? ""
  }
}

public enum Meals {
  public static func rows(_ value: Value) throws -> [Value] {
    if value == .null { return [] }
    if let list = value.array ?? value["records"].array ?? value["list"].array ?? value["data"].array {
      return list
    }
    throw CampusError.malformed
  }

  public static func options(_ value: Value) throws -> [String] {
    let choices = try rows(value["categorys"] == .null ? value : value["categorys"])
    var result = [String]()
    for item in choices {
      let name = item.field("category", item.text)
      if !name.isEmpty && !result.contains(name) { result.append(name) }
    }
    return result
  }

  public static func image(_ raw: String) -> URL? {
    guard !raw.isEmpty else { return nil }
    let address = raw.contains("://") ? raw : "https://xuegong.jhc.cn/dc" + (raw.hasPrefix("/") ? "" : "/") + raw
    guard var url = URLComponents(string: address), let host = url.host,
          host == "jhc.cn" || host.hasSuffix(".jhc.cn"), url.user == nil, url.password == nil,
          ["http", "https"].contains(url.scheme), url.port == nil || url.port == 443 else { return nil }
    url.scheme = "https"
    return url.url
  }

  public static func amount(_ raw: String) throws -> Decimal {
    guard raw.range(of: #"^[0-9]{1,12}(?:\.[0-9]{1,2}0*)?$"#, options: .regularExpression) != nil,
          let number = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX"))
    else { throw CampusError.malformed }
    return number
  }

  public static func price(_ value: Decimal) -> String {
    let parts = value.description.split(separator: ".")
    let cents = parts.count == 2 ? String(parts[1]) : ""
    return "¥" + String(parts[0]) + "." + (cents + "00").prefix(2)
  }

  public static func createdID(_ value: Value) throws -> String {
    let id = value.text
    guard !["0","true","false","null","ok","success"].contains(id.lowercased()),
          id.range(of: #"^[a-zA-Z0-9_-]{1,128}$"#, options: .regularExpression) != nil
    else { throw CampusError.unknownResult }
    return id
  }
}

public struct Dish: Identifiable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let image: URL?
  public let price: Decimal
  public let stock: Int
  public let sold: String
  public let needsOption: Bool

  public init(_ row: Value) throws {
    guard case let .map(map) = row else { throw CampusError.malformed }
    id = try row.require("id")
    name = try row.require("name")
    price = try Meals.amount(row.field("price"))
    image = Meals.image(row.field("image"))
    sold = row.field("hasSale")
    needsOption = row["isSku"].yes
    // 学校未提供库存时不限量，明确返回 null 或 0 时售罄。
    if let count = map["nums"] {
      guard let n = count == .null ? 0 : Int(count.text) else { throw CampusError.malformed }
      stock = max(n, 0)
    } else {
      stock = .max
    }
  }
}

public struct MealCart: Sendable {
  public struct Line: Identifiable, Sendable {
    public var id: [String] { [dish.id, option] }
    public let dish: Dish
    public let option: String
    public fileprivate(set) var count: Int
    public var subtotal: Decimal { dish.price * Decimal(count) }
  }

  public private(set) var lines = [Line]()
  public init() {}
  public var count: Int { lines.reduce(0) { $0 + $1.count } }
  public var total: Decimal { lines.reduce(0) { $0 + $1.subtotal } }
  public func count(of dish: Dish) -> Int {
    lines.lazy.filter { $0.dish.id == dish.id }.reduce(0) { $0 + $1.count }
  }

  @discardableResult
  public mutating func change(_ dish: Dish, option: String = "", by delta: Int) -> Bool {
    let index = lines.firstIndex { $0.dish.id == dish.id && $0.option == option }
    let old = index.map { lines[$0].count } ?? 0
    guard dish.needsOption == !option.isEmpty, delta != 0, delta >= -old,
          delta <= dish.stock - count(of: dish), delta <= Int.max - count else { return false }
    if let index {
      if old + delta == 0 { lines.remove(at: index) }
      else { lines[index].count += delta }
    } else {
      lines.append(Line(dish: dish, option: option, count: delta))
    }
    return true
  }

  public func request(people: Int, time: String, remark: String, table: String) throws -> Value {
    guard !lines.isEmpty, (1...7).contains(people), !time.isEmpty else { throw CampusError.malformed }
    let items = lines.map { line -> Value in
      var item: [String: Value] = ["id": .string(line.dish.id), "nums": .number(Decimal(line.count))]
      if !line.option.isEmpty { item["likenessSku"] = .string(line.option) }
      return .map(item)
    }
    var body: [String: Value] = [
      "foodsList": .list(items), "peopleNums": .number(Decimal(people)),
      "expectTime": .string(time), "remark": .string(remark)
    ]
    if !table.isEmpty { body["tableId"] = .string(table) }
    return .map(body)
  }
}

public struct MealOrder: Sendable {
  public let id: String
  public let paid: Bool
  public let total: Decimal
  public let balance: Decimal?
  public let room: String
  public let table: String
  public let time: String
  public let people: String
  public let items: [Value]
  public let pickups: [Value]
  private let wallet: String
  private let code: String
  public var insufficient: Bool { balance.map { $0 < total } ?? false }
  public var payment: [String: String]? {
    guard !paid, !insufficient, !wallet.isEmpty, !code.isEmpty else { return nil }
    return ["id": id, "ewalletNum": wallet, "perCode": code]
  }

  public init(_ value: Value, expected: String) throws {
    id = try value.require("id")
    guard id == expected, ["0","1","true","false"].contains(value.field("isPay").lowercased())
    else { throw CampusError.malformed }
    paid = value["isPay"].yes
    total = try Meals.amount(value.field("totalPrice"))
    let raw = value.field("balance")
    balance = raw.isEmpty || paid ? nil : try Meals.amount(raw)
    room = value.field("departmentName")
    table = value.field("tableName")
    time = value.field("createTime")
    people = value.field("peopleNums")
    items = try Meals.rows(value["foodsList"])
    pickups = try Meals.rows(value["vcodeList"])
    wallet = value.field("ewalletNum")
    code = value.field("perCode")
  }

  public static func status(_ value: String) -> String {
    switch value {
    case "10": return "制作中"
    case "20": return "待取餐"
    case "30": return "已取餐"
    default: return value.isEmpty ? "状态待更新" : value
    }
  }
}
