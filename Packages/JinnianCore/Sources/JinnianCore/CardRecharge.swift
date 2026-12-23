import Foundation

public enum RechargeChannel: Sendable {
    case alipay, wechat

    // 微信需要独立的应用授权和订单处理，尚未开放。
    public var endpoint: Endpoint? {
        switch self {
        case .alipay: return .alipayRecharge
        case .wechat: return nil
        }
    }
}

public enum CardRecharge {
    public static func amount(_ text: String) -> Int? {
        guard text.utf8.allSatisfy({ (48...57).contains($0) }),
              let yuan = Int(text), (1...1000).contains(yuan) else { return nil }
        return yuan
    }

    public static func body(account: Value, yuan: Int) throws -> Value {
        guard account.field("accStatusNum") == "1", (1...1000).contains(yuan) else {
            throw CampusError.refused
        }
        return [
            "ewalletNum": .string(try account.require("ewalletId")),
            "money": .number(Decimal(yuan * 100)),
            "perCode": .string(try account.require("perCode"))
        ]
    }

    public static func alipayOrder(_ response: Value) throws -> String {
        var payload = response
        for _ in 0..<3 {
            let candidates = [payload, payload["orderInfo"], payload["orderString"],
                              payload["orderStr"], payload["order"]]
            for case let .string(order) in candidates {
                // 已签名的原串交给 SDK，不能重新编码或拼接。
                if order.split(separator: "&").contains(where: { $0.hasPrefix("sign=") && $0.count > 5 }) {
                    return order
                }
            }
            payload = payload["data"]
        }
        throw CampusError.unknownResult
    }
}

public enum RechargeResult: Equatable, Sendable {
    case reportedPaid, cancelled, failed, pending

    public init(alipayStatus: String) {
        switch alipayStatus {
        case "9000": self = .reportedPaid
        case "6001": self = .cancelled
        case "4000": self = .failed
        default: self = .pending
        }
    }
}
