import Foundation

public enum CampusGateway {
    public static let hosts = ["xgxt.jhc.cn", "jwglxt.jhc.cn"]

    // The university login entry may forward to either service after authentication.
    public static func destinations(_ url: URL) -> [String] {
        guard url.scheme?.lowercased() == "https", (url.port ?? 443) == 443,
              let host = url.host?.lowercased() else { return [] }
        if host == "rz.jhc.cn" { return hosts }
        return hosts.contains(host) ? [host] : []
    }

    public static func directlyReachable(status: Int, redirect: URL?) -> Bool {
        if (200...299).contains(status) || status == 401 || status == 405 { return true }
        guard [301, 302, 303, 307, 308].contains(status), let redirect else { return false }
        return redirect.scheme == "https" && SchoolWeb.campusHost(redirect)
    }

    // Eligibility only. The caller must still get explicit consent in the current web view.
    public static func canAsk(host: String, port: Int, trustCode: Int?, pinned: Bool,
                              baseline: Int64, tunnel: Int64) -> Bool {
        hosts.contains(host) && port == 443 && trustCode == -67843 && pinned && tunnel > baseline
    }
}
