import XCTest
import Foundation
@testable import JinnianCore

final class CampusTests: XCTestCase {
    let monday = Date(timeIntervalSince1970: 1609718400) // 2021-01-04 UTC

    func testWeekAndMissingDay() throws {
        let item: Value = ["courseName":"设计","startTime":"8:00","endTime":"09:35:00"]
        let explicit: Value = ["courseName":"开发","startTime":"12:00","endTime":"14:00","skrq":"2021-01-04 08:00:00"]
        let outside: Value = ["courseName":"下周","startTime":"08:00","endTime":"09:00","courseDate":"2021-01-11"]
        let rows = try Lesson.week(["data":[["itemList":[explicit,item]],.null,["itemList":[item,outside]]]],monday:monday)
        XCTAssertEqual(rows.map(\.day),["2021-01-04","2021-01-04","2021-01-06"])
        XCTAssertEqual(rows.map(\.start),["08:00","12:00","08:00"])
        XCTAssertTrue(try Lesson.week([],monday:monday).isEmpty)
    }
    func testMalformedIsNotEmpty() {
        for bad: Value in [.null,["itemList":"?"],["itemList":[["courseName":"课","startTime":"26:00","endTime":"01:00"]]]] {
            let payload: Value = bad == .null ? .null : [bad]
            XCTAssertThrowsError(try Lesson.week(payload,monday:monday))
        }
        XCTAssertFalse(CampusTime.validDay("2025-02-29"))
        XCTAssertTrue(CampusTime.validDay("2024-02-29"))
    }
    func testSchoolCalendar() {
        let calendar: Value = [["startDate":"2021-01-04","endDate":"2021-01-10","zc":"17"]]
        XCTAssertEqual(Lesson.label(calendar,monday:monday),"17")
        XCTAssertNil(Lesson.label(calendar,monday:monday.addingTimeInterval(604800)))
    }
    func testScores() throws {
        for (value, expected) in [(Value.number(0),"0分"),(.number(88.5),"88.5分"),("合格","合格"),(.null,"—")] {
            XCTAssertEqual(try Grade(["courseName":"A","cj":value]).result,expected)
        }
        XCTAssertThrowsError(try Grade(["cj":"90"]))
    }
    func testLoginBranches() throws {
        XCTAssertEqual(try LoginResult(["token":["token":"demo"]]),.session("demo"))
        XCTAssertEqual(try LoginResult(["uuid":"u","mobile":"x"]),.sms(phone:"x",challenge:"u"))
        XCTAssertEqual(try LoginResult(["isSimplePwd":.flag(true)]),.changePassword)
        XCTAssertThrowsError(try LoginResult(["token":"bad"]))
        XCTAssertThrowsError(try LoginResult(["mobile":"x"]))
        XCTAssertEqual(LoginResult.passwordBytes("中a"),Data("中a".utf8))
        XCTAssertEqual(LoginResult.passwordBytes("😀"),Data([237,160,189,237,184,128]))
    }
    func testEnvelope() throws {
        func read(_ raw: String) throws -> Value { try .response(Data(raw.utf8),status:200) }
        XCTAssertEqual(try read(#"{"code":1,"data":{"id":987654321012345678}}"#).field("id"),"987654321012345678")
        XCTAssertEqual(try read(#"{"code":1,"data":null}"#),.null)
        XCTAssertThrowsError(try read(#"{"code":true}"#))
        XCTAssertThrowsError(try read(#"{"code":401}"#)) { XCTAssertEqual($0 as? CampusError,.expired) }
        XCTAssertThrowsError(try read(#"{"code":0}"#)) { XCTAssertEqual($0 as? CampusError,.refused) }
        XCTAssertThrowsError(try Value.response(Data(),status:401))
    }
    func testCampusVPN() throws {
        let request = try Endpoint.vpnTicket.request(token: "test", fields: ["clientId":"abc"])
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.absoluteString, "https://xuegong.jhc.cn/cloud/permission/password-gesture/iptoken?clientId=abc")
        let secret = String(repeating: "x", count: 43)
        XCTAssertEqual(CampusProxy("12345\nlocal\n" + secret + "\nGoldenAge-test")?.port, 12345)
        XCTAssertNil(CampusProxy("0\nlocal\n" + secret + "\nGoldenAge-test"))
        XCTAssertNil(CampusProxy("8080\nlocal\nshort\nGoldenAge-test"))
    }

    func testGatewayConsentIsScopedToFreshMatchingTunnel() {
        func eligible(_ host: String = "xgxt.jhc.cn", port: Int = 443, code: Int? = -67843,
                      pinned: Bool = true, dial: Int64 = 2) -> Bool {
            CampusGateway.canAsk(host: host, port: port, trustCode: code, pinned: pinned, baseline: 1, tunnel: dial)
        }
        XCTAssertTrue(eligible())
        XCTAssertTrue(eligible("jwglxt.jhc.cn"))
        for host in ["xgxt.jhc.cn.example", "a.xgxt.jhc.cn", "rz.jhc.cn", "xuegong.jhc.cn", "ev.nap.com"] {
            XCTAssertFalse(eligible(host))
        }
        XCTAssertFalse(eligible(port: 8443))
        XCTAssertFalse(eligible(code: nil))
        XCTAssertFalse(eligible(code: -67818))
        XCTAssertFalse(eligible(pinned: false))
        XCTAssertFalse(eligible(dial: 1))
        XCTAssertFalse(eligible(dial: 0))
    }

    func testServiceDirectProbesOnBothNetworks() {
        for wifi in [false, true] {
            for host in ["lc.jhc.cn", "ai.jhc.cn", "cgyy.jhc.cn", "bpm.jhc.cn", "dgxt.jhc.cn", "yx.jhc.cn"] {
                let url = URL(string: "https://\(host)/index?ticket=private")!
                XCTAssertEqual(CampusGateway.probeHosts(for: url, wifi: wifi), [host])
            }
            let login = URL(string: "https://rz.jhc.cn/login?redirect_uri=https%3A%2F%2Fdgxt.jhc.cn%2Fcas%2Flogin")!
            XCTAssertEqual(CampusGateway.probeHosts(for: login, wifi: wifi), ["dgxt.jhc.cn"])
            for other in ["https://lc.jhc.cn.example/", "http://lc.jhc.cn/", "https://lc.jhc.cn:8443/"] {
                XCTAssertTrue(CampusGateway.probeHosts(for: URL(string: other)!, wifi: wifi).isEmpty)
            }
        }
        let login = URL(string: "https://rz.jhc.cn/login?service=https://lc.jhc.cn.example/")!
        XCTAssertTrue(CampusGateway.probeHosts(for: login, wifi: false).isEmpty)
        XCTAssertEqual(CampusGateway.probeHosts(for: login, wifi: true), CampusGateway.hosts)
    }

    func testRedirectConfirmsOnlyProbedService() {
        for host in ["lc", "ai", "bpm", "cgyy", "dgxt", "yx"].map({ $0 + ".jhc.cn" }) {
            for target in [nil, URL(string:"https://rz.jhc.cn/login"), URL(string:"https://example.org/"), URL(string:"http://lc.jhc.cn/")] {
                XCTAssertTrue(CampusGateway.directlyReachable(host: host, status: 302, redirect: target))
            }
            XCTAssertFalse(CampusGateway.directlyReachable(host: host, status: 503, redirect: nil))
        }
        XCTAssertFalse(CampusGateway.directlyReachable(host: "lc.jhc.cn.example", status: 302, redirect: nil))
    }

    func testGatewayDirectProbe() {
        XCTAssertEqual(CampusGateway.destinations(URL(string:"https://rz.jhc.cn/login")!), CampusGateway.hosts)
        XCTAssertEqual(CampusGateway.destinations(URL(string:"https://xgxt.jhc.cn/")!), ["xgxt.jhc.cn"])
        XCTAssertTrue(CampusGateway.destinations(URL(string:"http://jwglxt.jhc.cn/")!).isEmpty)
        XCTAssertTrue(CampusGateway.destinations(URL(string:"https://other.jhc.cn/")!).isEmpty)
        XCTAssertTrue(CampusGateway.directlyReachable(host: "xgxt.jhc.cn", status: 200, redirect: nil))
        XCTAssertTrue(CampusGateway.directlyReachable(host: "xgxt.jhc.cn", status: 302, redirect: URL(string:"https://rz.jhc.cn/login")))
        XCTAssertFalse(CampusGateway.directlyReachable(host: "xgxt.jhc.cn", status: 302, redirect: URL(string:"https://portal.invalid/")))
        XCTAssertFalse(CampusGateway.directlyReachable(host: "xgxt.jhc.cn", status: 502, redirect: nil))
    }

    func testAutomaticSplitExcludesPublicServices() {
        XCTAssertEqual(CampusVPNMode.automatic.directDomains, ["xuegong.jhc.cn", "rz.jhc.cn", "www.jhc.cn"])
        XCTAssertFalse(CampusVPNMode.automatic.directDomains.contains("xgxt.jhc.cn"))
        XCTAssertTrue(CampusVPNMode.always.directDomains.isEmpty)
        XCTAssertTrue(CampusVPNMode.off.directDomains.isEmpty)
        XCTAssertTrue(CampusVPNMode.automatic.prepareBeforeOpening(SchoolWeb.leaveRecords))
    }

    func testPublicHomepageSkipsAutomaticVPNPreparation() {
        let site = URL(string: "https://WWW.jhc.cn/news")!
        XCTAssertFalse(CampusVPNMode.automatic.prepareBeforeOpening(site))
        XCTAssertTrue(CampusVPNMode.always.prepareBeforeOpening(site))
        XCTAssertFalse(CampusVPNMode.off.prepareBeforeOpening(site))
        for host in ["jhc.cn", "xgxt.jhc.cn", "rz.jhc.cn", "other.jhc.cn"] {
            XCTAssertTrue(CampusVPNMode.automatic.prepareBeforeOpening(URL(string: "https://\(host)/")!))
        }
    }

    func testVPNBeforeOpening() {
        XCTAssertTrue(CampusVPNMode.automatic.prepareBeforeOpening(SchoolWeb.leaveRecords))
        XCTAssertTrue(CampusVPNMode.always.prepareBeforeOpening(URL(string: "https://webauth.jhc.cn/")!))
        XCTAssertFalse(CampusVPNMode.off.prepareBeforeOpening(SchoolWeb.leaveRecords))
        XCTAssertFalse(CampusVPNMode.automatic.prepareBeforeOpening(URL(string: "https://jhc.cn.example/")!))
    }

    func testRouting() throws {
        for e in Endpoint.allCases where e != .login && e != .sms {
            XCTAssertThrowsError(try e.request(token:nil))
            let r = try e.request(token:"sample",image:Data([1]))
            XCTAssertEqual(r.url?.host,"xuegong.jhc.cn")
            XCTAssertEqual(r.url?.scheme,"https")
            XCTAssertEqual(r.value(forHTTPHeaderField:"Authorization"),"sample")
            XCTAssertFalse(r.url!.absoluteString.contains("sample"))
            if e.changesRecords { XCTAssertNotEqual(e.method,"GET") }
        }
        let req = try Endpoint.scores.request(token:"test",fields:["xn":"A+B & C"])
        XCTAssertTrue(req.url!.absoluteString.contains("A%2BB%20%26%20C"))
        XCTAssertNil(try Endpoint.login.request(token:"wrong").value(forHTTPHeaderField:"Authorization"))
        XCTAssertThrowsError(try Endpoint.upload.request(token:"demo"))
    }
    func testWebAddresses() {
        for link in ["http://jhc.cn","https://other.example:8123/path","https://a.jhc.cn/?token=x"] {
            XCTAssertEqual(SchoolWeb.address(link)?.absoluteString, link)
        }
        for invalid in ["file:///foo", "javascript:alert(1)", "/pages/detail", "http://"] {
            XCTAssertNil(SchoolWeb.address(invalid))
        }
    }
    func testMenuAndLeaveRoutes() throws {
        let link = "https://xuegong.jhc.cn/webapp/index.html#/?url=beCurrent/leaveRecord/index&token="
        let url = try XCTUnwrap(SchoolWeb.address(link))
        XCTAssertEqual(SchoolWeb.menuDestination(url, token: "a+b&").absoluteString, link + "a%2Bb%26")
        for other in [link + "existing", link.replacingOccurrences(of: "jhc.cn", with: "other.example"),
                      link.replacingOccurrences(of: "leaveRecord", with: "a&url=other")] {
            let plain = try XCTUnwrap(SchoolWeb.address(other))
            XCTAssertEqual(SchoolWeb.menuDestination(plain, token: "test"), plain)
        }
        XCTAssertEqual(SchoolWeb.leaveRecords.fragment, "/beCurrent/approval/index?configId=1&key=30")
        XCTAssertEqual(SchoolWeb.leaveDetail(id: "002135212483748519938")?.fragment,
                       "/beCurrent/leaveRecord/detail?id=002135212483748519938")
        XCTAssertNil(SchoolWeb.leaveDetail(id: ""))
        XCTAssertTrue(SchoolWeb.leaveDetail(id: "a&b")!.absoluteString.hasSuffix("id=a%26b"))
    }
    func testWebSignIn() throws {
        let request = try XCTUnwrap(SchoolWeb.signIn(ticket: "A+B&="))
        XCTAssertEqual(request.url?.host, "rz.jhc.cn")
        XCTAssertTrue(request.url!.absoluteString.contains("A%2BB%26%3D"))
        XCTAssertNil(SchoolWeb.signIn(ticket: ""))
        XCTAssertTrue(SchoolWeb.gateway(URL(string: "https://cgyy.webauth.jhc.cn/")!))
        XCTAssertFalse(SchoolWeb.gateway(URL(string: "https://webauth.jhc.cn.example/")!))
        XCTAssertTrue(SchoolWeb.requiresLogin(URL(string: "https://webauth.jhc.cn/login?fromUrl=")!))
        XCTAssertFalse(SchoolWeb.requiresLogin(SchoolWeb.leaveRecords))
    }
    func testWebProfileAndRecovery() {
        let records = SchoolWeb.leaveRecords
        let cas = URL(string: "https://rz.jhc.cn/zfca/login")!
        let landing = URL(string: "https://xuegong.jhc.cn/")!
        var fresh = SchoolWebFlow(destination: records)
        XCTAssertEqual(fresh.start(newProfile: true), .authenticate)
        XCTAssertEqual(fresh.finished(cas), .show)
        XCTAssertFalse(fresh.authenticated)
        XCTAssertEqual(fresh.finished(landing), .load(records))
        XCTAssertTrue(fresh.authenticated)
        XCTAssertEqual(fresh.finished(cas), .show)
        var saved = SchoolWebFlow(destination: records)
        XCTAssertEqual(saved.start(newProfile: false), .load(records))
        XCTAssertEqual(saved.finished(cas), .authenticate)
        XCTAssertEqual(saved.unavailable(), .show)
        XCTAssertEqual(saved.finished(cas), .show)
        var external = SchoolWebFlow(destination: URL(string:"https://other.example/")!)
        XCTAssertEqual(external.start(newProfile: true), .load(URL(string:"https://other.example/")!))
        XCTAssertEqual(external.finished(cas), .show)
    }
    func testWebSessionRenewsAgainOnlyAfterBusinessPage() {
        let target = SchoolWeb.leaveRecords
        let cas = URL(string: "https://rz.jhc.cn/zfca/login")!
        let landing = URL(string: "https://xuegong.jhc.cn/")!
        var flow = SchoolWebFlow(destination: target)
        XCTAssertEqual(flow.finished(target, challenged: true, mayRenew: false), .show)
        XCTAssertEqual(flow.finished(cas), .authenticate)
        XCTAssertEqual(flow.finished(landing, challenged: true), .show)
        XCTAssertFalse(flow.authenticated)
        XCTAssertEqual(flow.finished(landing), .load(target))
        XCTAssertEqual(flow.finished(cas), .show)
        XCTAssertEqual(flow.finished(target, challenged: true), .show)
        XCTAssertEqual(flow.finished(target), .show)
        XCTAssertEqual(flow.finished(target, challenged: true), .authenticate)
        XCTAssertFalse(flow.authenticated)
        XCTAssertEqual(flow.finished(landing), .load(target))
        XCTAssertTrue(flow.authenticated)
    }

    func testWaitingPageDoesNotRepeatSharedLogin() {
        var flow = SchoolWebFlow(destination: SchoolWeb.leaveRecords)
        flow.waitedForLogin()
        XCTAssertEqual(flow.finished(SchoolWeb.leaveRecords, challenged: true), .show)
        XCTAssertEqual(flow.finished(SchoolWeb.leaveRecords), .show)
        XCTAssertEqual(flow.finished(SchoolWeb.leaveRecords, challenged: true), .authenticate)
    }

    func testGatewayOnlyWhenRequested() {
        let target = URL(string:"https://cgyy.webauth.jhc.cn/path")!
        let gateway = URL(string:"https://webauth.jhc.cn/")!
        var flow = SchoolWebFlow(destination: target)
        XCTAssertEqual(flow.start(newProfile: true), .authenticate)
        XCTAssertEqual(flow.finished(URL(string:"https://xuegong.jhc.cn/")!), .load(gateway))
        XCTAssertEqual(flow.finished(URL(string:"https://webauth.jhc.cn/login")!), .show)
        XCTAssertEqual(flow.finished(gateway), .load(target))
        XCTAssertEqual(flow.finished(gateway), .show)
    }
    func testLeave() throws {
        var leave = Leave()
        XCTAssertNotNil(leave.issue(hasAttachment:true))
        leave.destination = "金华"; leave.remark = "测试"; leave.dorm = "否"; leave.reason = "有课（病假）"
        XCTAssertNotNil(leave.issue(hasAttachment:false))
        XCTAssertNil(leave.issue(hasAttachment:true))
        let r = try Endpoint.apply.request(token:"demo",body:leave.body(files:["proof.jpg"]))
        let sent = try JSONDecoder().decode(Value.self,from:XCTUnwrap(r.httpBody))
        XCTAssertEqual(sent["flowTaskId"],.number(1))
        XCTAssertEqual(sent["params"]["files"],["proof.jpg"])
        leave.end = leave.start.addingTimeInterval(-5)
        XCTAssertNotNil(leave.issue(hasAttachment:true))
    }
    func testPreviewIsolation() async throws {
        let a = PreviewCampus(), b = PreviewCampus()
        _ = try await a.response(.join,fields:["id":"a"])
        let rows = try await a.response(.mine), other = try await b.response(.mine)
        XCTAssertEqual(rows.array?.count,1)
        XCTAssertEqual(other.array?.count,0)
        _ = try await a.response(.reserve,fields:["seatId":"A1"])
        let seats = try await a.response(.library)
        XCTAssertEqual(seats.array?.first?.field("position"),"A1")
        _ = try await a.response(.apply,body:Leave().body(files:[]))
        let tasks = try await a.response(.submitted)
        XCTAssertEqual(tasks.array?.count,2)
        do { _ = try await a.response(.payment); XCTFail() } catch { XCTAssertEqual(error as? CampusError,.refused) }
    }
}
