import Foundation

public enum CampusIssue: String, Error, LocalizedError, Sendable, CaseIterable {
    case offline = "NET-01", dns = "NET-02", timeout = "NET-03", interrupted = "NET-04"
    case unreachable = "NET-05", unknown = "NET-00"
    case expired = "AUTH-01", webTicket = "AUTH-02", challenge = "AUTH-03", restore = "AUTH-04"
    case vpnTicket = "VPN-01", gateway = "VPN-02", auth = "VPN-03", nodes = "VPN-04"
    case proxy = "VPN-05", lost = "VPN-06", additional = "VPN-07", resource = "VPN-08"
    case ats = "WEB-ATS"
    case tls = "WEB-1200", badDate = "WEB-1201", untrusted = "WEB-1202"
    case root = "WEB-1203", future = "WEB-1204", forbidden = "WEB-403", upstream = "WEB-502"
    case http = "WEB-HTTP", transport = "WEB-1022", webProcess = "WEB-PROC"

    public var errorDescription: String? {
        switch self {
        case .offline: return "设备没有网络连接"
        case .dns: return "无法解析服务器地址"
        case .timeout: return "服务器响应超时"
        case .interrupted: return "网络连接已中断"
        case .unreachable: return "无法连接目标服务器"
        case .unknown: return "网页未能加载，请查看调试面板中的系统错误码"
        case .expired: return "学校登录已失效，请重新登录"
        case .webTicket: return "无法获取网页登录凭证"
        case .challenge: return "学校要求验证身份，请在官方页面继续"
        case .restore: return "未能恢复网页登录状态"
        case .vpnTicket: return "无法获取校园网络凭证"
        case .gateway: return "校园网关连接未完成"
        case .auth: return "校园网络认证未完成"
        case .nodes: return "未能选出可用的校园网络节点"
        case .proxy: return "校园网页代理未能启动"
        case .lost: return "校园代理会话已中断"
        case .additional: return "校园网络要求额外验证，请通过学校官方渠道完成"
        case .resource: return "无法读取校园网络资源配置"
        case .ats: return "连接未通过系统传输安全检查，已停止自动重试"
        case .tls: return "与目标网站的 TLS 握手失败"
        case .badDate: return "网站证书日期无效，请检查设备时间"
        case .untrusted: return "网站证书未通过信任验证"
        case .root: return "网站证书的签发机构不受信任"
        case .future: return "网站证书尚未生效，请检查设备时间"
        case .forbidden: return "服务器拒绝访问，请核对账号权限和网络环境"
        case .upstream: return "网关未能连接目标服务"
        case .http: return "服务器返回异常状态"
        case .transport: return "系统要求此页面使用安全连接"
        case .webProcess: return "网页进程已结束，请重新打开"
        }
    }

    public static func classify(_ error: Error, fallback: Self = .unknown) -> Self {
        if let known = error as? Self { return known }
        if let campus = error as? CampusError {
            switch campus {
            case .dns: return .dns
            case .timeout: return .timeout
            case .expired: return .expired
            case .disconnected: return .unreachable
            default: return fallback
            }
        }
        let e = error as NSError
        guard e.domain == NSURLErrorDomain else { return fallback }
        switch e.code {
        case -1009: return .offline
        case -1003, -1006: return .dns
        case -1001: return .timeout
        case -1005: return .interrupted
        case -1004: return .unreachable
        case -1022: return .transport
        case -1200:
            let ats = CampusReport.causes(e).contains { $0.domain == NSOSStatusErrorDomain && $0.code == -9880 }
            return ats ? .ats : .tls
        case -1201: return .badDate
        case -1202: return .untrusted
        case -1203: return .root
        case -1204: return .future
        default: return fallback
        }
    }

    public static func response(_ status: Int) -> Self? {
        switch status {
        case 401: return .challenge
        case 403: return .forbidden
        case 502: return .upstream
        case 400...599: return .http
        default: return nil
        }
    }

    public static func stage(_ name: String) -> Self {
        switch name {
        case "LOGIN": return .auth
        case "ADDITIONAL_AUTH": return .additional
        case "NODES": return .nodes
        case "RESOURCE", "RESOURCE_PARSE": return .resource
        case "PROXY_RANDOM_FAILED", "PROXY_START_FAILED": return .proxy
        case "CANCELED": return .lost
        default: return .gateway
        }
    }
}

// Only a browser's original read may be replayed. Never repeat form navigation or a payment.
public struct WebRecovery: Sendable {
    public enum Action: Sendable, Equatable { case reopen, refreshNodes, rebuildProxy }
    private var eligible = true
    public init() {}
    public mutating func observe(_ method: String?) {
        if method != "GET" { eligible = false }
    }
    public mutating func finish() { eligible = false }
    public mutating func consume(_ issue: CampusIssue, target: URL, failedHost: String? = nil,
                                 proxyExclusions: [String]?) -> Action? {
        guard eligible, let scheme = target.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = (failedHost ?? target.host)?.lowercased() else { return nil }
        // Redirects can cross the proxy boundary. Classify the failing hop, not the entry.
        let campus = host == "jhc.cn" || host.hasSuffix(".jhc.cn")
        let proxied = campus && proxyExclusions?.contains(host) == false
        let action: Action
        if issue == .unreachable {
            action = proxied ? .rebuildProxy : .reopen
        } else {
            guard proxied, SchoolWeb.campusHost(target),
                  [.timeout, .interrupted, .dns, .upstream, .tls].contains(issue) else { return nil }
            action = .refreshNodes
        }
        eligible = false
        return action
    }
}

public enum CampusReport {
    // Only report numeric codes from known system domains. Never export userInfo or URLs.
    fileprivate static func causes(_ error: NSError) -> [NSError] {
        var current = error
        var causes: [NSError] = []
        for _ in 0..<4 {
            guard let next = current.userInfo[NSUnderlyingErrorKey] as? NSError, next !== current else { break }
            causes.append(next)
            current = next
        }
        return causes
    }

    public static func underlyingCodes(_ error: Error) -> String {
        var codes: [String] = []
        for next in causes(error as NSError) {
            if [NSURLErrorDomain, NSOSStatusErrorDomain, NSPOSIXErrorDomain, "kCFErrorDomainCFNetwork"].contains(next.domain) {
                codes.append("\(next.domain) \(next.code)")
            }
        }
        return codes.joined(separator: " → ")
    }

    public static func host(_ url: URL?) -> String {
        guard let url else { return "—" }
        return SchoolWeb.campusHost(url) ? (url.host ?? "—") : "外部网站"
    }

    public static func service(_ url: URL) -> String {
        if url == SchoolWeb.leaveRecords { return "官方请假记录" }
        if url.fragment?.hasPrefix("/beCurrent/leaveRecord/detail?") == true { return "官方审批详情" }
        if SchoolWeb.gateway(url) { return "WebVPN" }
        return SchoolWeb.campusHost(url) ? "学校网页" : "外部网页"
    }
}
