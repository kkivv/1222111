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

    // Only the hostname is probed. Never send an OAuth callback, code or login URL.
    private static let services = ["lc.jhc.cn", "ai.jhc.cn", "cgyy.jhc.cn",
                                   "bpm.jhc.cn", "dgxt.jhc.cn", "yx.jhc.cn"]

    public static let httpsOnlyHosts = hosts + services

    public static func probeHosts(for url: URL, wifi: Bool) -> [String] {
        guard url.scheme?.lowercased() == "https", (url.port ?? 443) == 443,
              let host = url.host?.lowercased() else { return [] }
        if services.contains(host) { return [host] }
        if host == "rz.jhc.cn" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            for item in items where item.name == "redirect_uri" || item.name == "service" {
                guard let value = item.value, let target = URL(string: value),
                      target.scheme?.lowercased() == "https", (target.port ?? 443) == 443,
                      let destination = target.host?.lowercased() else { continue }
                if services.contains(destination) { return [destination] }
            }
        }
        return wifi ? destinations(url) : []
    }

    public static func directlyReachable(host: String, status: Int, redirect: URL?) -> Bool {
        // The HTTPS response proves reachability of this origin only. Never add
        // the Location host to proxy exclusions on the strength of this response.
        if status == 302 && services.contains(host.lowercased()) { return true }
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
