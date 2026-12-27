import Foundation
import XCTest
@testable import JinnianCore

final class NetworkDiagnosisTests: XCTestCase {
    func testDistinctNetworkAndTLSFailures() {
        let cases: [Int: CampusIssue] = [-1009:.offline,-1003:.dns,-1006:.dns,-1001:.timeout,
            -1005:.interrupted,-1004:.unreachable,-1200:.tls,-1201:.badDate,
            -1202:.untrusted,-1203:.root,-1204:.future,-1022:.transport]
        for (code, issue) in cases {
            XCTAssertEqual(CampusIssue.classify(NSError(domain: NSURLErrorDomain,code:code)),issue)
        }
        XCTAssertEqual(CampusIssue.classify(CampusError.expired),.expired)
        XCTAssertEqual(CampusIssue.classify(CampusError.malformed,fallback:.vpnTicket),.vpnTicket)
        XCTAssertEqual(Set(CampusIssue.allCases.map(\.localizedDescription)).count,CampusIssue.allCases.count)
    }

    func testUnderlyingCodesDoNotCopyURLsOrCustomDomains() {
        let cause = NSError(domain: NSOSStatusErrorDomain, code: -9806,
                            userInfo: [NSLocalizedDescriptionKey: "https://example.org/?ticket=private"])
        let hidden = NSError(domain: "private", code: 42, userInfo: [NSUnderlyingErrorKey: cause])
        let failure = NSError(domain: NSURLErrorDomain, code: -1200, userInfo: [NSUnderlyingErrorKey: hidden])
        XCTAssertEqual(CampusReport.underlyingCodes(failure), "\(NSOSStatusErrorDomain) -9806")
        XCTAssertEqual(CampusReport.underlyingCodes(cause), "")
    }

    func testATSFailureNeverTriggersNodeRetry() {
        let cause = NSError(domain: NSOSStatusErrorDomain, code: -9880)
        let nested = NSError(domain: "kCFErrorDomainCFNetwork", code: -1200, userInfo: [NSUnderlyingErrorKey: cause])
        let error = NSError(domain: NSURLErrorDomain, code: -1200, userInfo: [NSUnderlyingErrorKey: nested])
        let issue = CampusIssue.classify(error)
        XCTAssertEqual(issue, .ats)
        var state = WebRecovery()
        let target = URL(string: "https://lc.jhc.cn/")!
        XCTAssertNil(state.consume(issue, target: target, proxyExclusions: []))
        XCTAssertEqual(state.consume(.tls, target: target, proxyExclusions: []), .refreshNodes)
        XCTAssertTrue(CampusReport.underlyingCodes(error).contains("-9880"))
    }

    func testHTTPAndGatewayStages() {
        XCTAssertNil(CampusIssue.response(200))
        XCTAssertNil(CampusIssue.response(302))
        XCTAssertEqual(CampusIssue.response(401), .challenge)
        XCTAssertEqual(CampusIssue.response(403), .forbidden)
        XCTAssertEqual(CampusIssue.response(502), .upstream)
        XCTAssertEqual(CampusIssue.response(503), .http)
        for (stage, issue) in ["LOGIN": CampusIssue.auth, "NODES": .nodes, "TUNNEL": .gateway,
                               "PROXY_START_FAILED": .proxy, "ADDITIONAL_AUTH": .additional,
                               "RESOURCE_PARSE": .resource,"CANCELED": .lost] {
            XCTAssertEqual(CampusIssue.stage(stage),issue)
        }
    }

    func testNeverReplayFormsOrFinishedPages() {
        for method in ["POST","DELETE","PUT","PATCH"] {
            var state = WebRecovery()
            state.observe(method)
            state.observe("GET")
            XCTAssertNil(state.consume(.timeout, target: SchoolWeb.leaveRecords, proxyExclusions: []))
            XCTAssertNil(state.consume(.unreachable, target: SchoolWeb.leaveRecords, proxyExclusions: nil))
        }
        var state = WebRecovery()
        state.finish()
        XCTAssertNil(state.consume(.tls, target: SchoolWeb.leaveRecords, proxyExclusions: []))
        XCTAssertNil(state.consume(.unreachable, target: SchoolWeb.leaveRecords, proxyExclusions: []))
        for endpoint in [Endpoint.alipayRecharge,.signCourse,.scanIn,.scanOut,.finishLeave,.apply,.withdrawLeave] {
            XCTAssertTrue(endpoint.changesRecords)
        }
    }

    func testSingleRecoveryOnlyForTransientIssue() {
        var state = WebRecovery()
        state.observe("GET")
        let target = SchoolWeb.leaveRecords
        XCTAssertNil(state.consume(.untrusted, target: target, proxyExclusions: []))
        XCTAssertNil(state.consume(.forbidden, target: target, proxyExclusions: []))
        XCTAssertNil(state.consume(.timeout, target: URL(string:"https://example.org")!, proxyExclusions: []))
        XCTAssertEqual(state.consume(.upstream, target: target, proxyExclusions: []), .refreshNodes)
        XCTAssertNil(state.consume(.timeout, target: target, proxyExclusions: []))
    }

    func testUnreachableRebuildsProxyOnlyForTheFailedHop() {
        let target = URL(string: "https://lc.jhc.cn/")!
        let cases: [(String?, [String]?, WebRecovery.Action)] = [
            (nil, [], .rebuildProxy), (nil, nil, .reopen), (nil, ["lc.jhc.cn"], .reopen),
            ("rz.jhc.cn", ["rz.jhc.cn"], .reopen), ("ai.jhc.cn", ["lc.jhc.cn"], .rebuildProxy),
            ("other.example", [], .reopen)
        ]
        for (host, exclusions, expected) in cases {
            var state = WebRecovery()
            state.observe("GET")
            XCTAssertEqual(state.consume(.unreachable, target: target, failedHost: host,
                                         proxyExclusions: exclusions), expected)
            XCTAssertNil(state.consume(.unreachable, target: target, proxyExclusions: []))
        }
    }

    func testExternalPageCanReopenWithoutCampusProxy() {
        var state = WebRecovery()
        state.observe("GET")
        let target = URL(string: "https://example.org/")!
        XCTAssertNil(state.consume(.tls, target: target, proxyExclusions: nil))
        XCTAssertEqual(state.consume(.unreachable, target: target, proxyExclusions: []), .reopen)
        XCTAssertNil(state.consume(.unreachable, target: target, proxyExclusions: nil))
    }

    func testATSHostsDoNotExpandGatewayRouting() {
        XCTAssertEqual(Set(CampusGateway.httpsOnlyHosts), ["xgxt.jhc.cn", "jwglxt.jhc.cn",
            "lc.jhc.cn", "ai.jhc.cn", "cgyy.jhc.cn", "bpm.jhc.cn", "dgxt.jhc.cn", "yx.jhc.cn"])
        XCTAssertEqual(CampusGateway.hosts, ["xgxt.jhc.cn", "jwglxt.jhc.cn"])
    }

    func testReportNeverContainsIdentifiersOrQuery() throws {
        let privateURL = try XCTUnwrap(SchoolWeb.leaveDetail(id:"privateId"))
        XCTAssertEqual(CampusReport.service(privateURL),"官方审批详情")
        XCTAssertEqual(CampusReport.host(privateURL),"xuegong.jhc.cn")
        let external = URL(string:"https://user:password@other.example/abc?token=secret")!
        XCTAssertEqual(CampusReport.host(external),"外部网站")
    }

    func testExpiredSSOAndRedirectLoop() {
        let target = SchoolWeb.leaveRecords
        var flow = SchoolWebFlow(destination:target)
        XCTAssertEqual(flow.start(newProfile:false),.load(target))
        XCTAssertEqual(flow.finished(target,challenged:true),.authenticate)
        XCTAssertEqual(flow.finished(URL(string:"https://xuegong.jhc.cn/")!),.load(target))
        XCTAssertEqual(flow.finished(target,challenged:true),.show)
        var portal = SchoolWebFlow(destination:URL(string:"https://service.jhc.cn/")!)
        XCTAssertEqual(portal.finished(URL(string:"https://rz.jhc.cn/zfca/login/")!),.authenticate)
    }

    func testOfficialTokenDelivery() {
        let raw = "https://xuegong.jhc.cn/webapp/index.html#/beCurrent/approval/index?configId=1&key=30&token="
        XCTAssertEqual(SchoolWeb.menuDestination(URL(string:raw)!, token:"a+b").absoluteString,raw+"a%2Bb")
        let other = URL(string:raw.replacingOccurrences(of:"xuegong.jhc.cn",with:"other.jhc.cn"))!
        XCTAssertEqual(SchoolWeb.menuDestination(other, token:"a+b"),other)
    }
}
