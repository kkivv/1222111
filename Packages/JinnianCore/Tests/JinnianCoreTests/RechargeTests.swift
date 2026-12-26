import XCTest
import Foundation
@testable import JinnianCore

final class RechargeTests: XCTestCase {
    func testAmountAndOrder() throws {
        for invalid in ["", "0", "-1", "1.5", "+1", "1001"] {
            XCTAssertNil(CardRecharge.amount(invalid))
        }
        XCTAssertEqual(CardRecharge.amount("1"), 1)
        XCTAssertEqual(CardRecharge.amount("1000"), 1000)
        let account: Value = ["ewalletId":"001", "perCode":"test", "accStatusNum":"1"]
        let endpoint = try XCTUnwrap(RechargeChannel.alipay.endpoint)
        XCTAssertTrue(endpoint.changesRecords)
        let body = try CardRecharge.body(account: account, yuan: 1)
        let request = try endpoint.request(token: "test", body: body)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/dc/mobile/alipay/fillingMoney")
        let decoded = try JSONDecoder().decode(Value.self, from: XCTUnwrap(request.httpBody))
        XCTAssertEqual(decoded, ["ewalletNum":"001", "perCode":"test", "money":.number(100)])
        XCTAssertThrowsError(try CardRecharge.body(account: account, yuan: 1001))
        XCTAssertThrowsError(try CardRecharge.body(account: ["accStatusNum":"1"], yuan: 1))
        XCTAssertNil(RechargeChannel.wechat.endpoint)
    }

    func testOrderAndResult() throws {
        let order = "app_id=test&sign=a%2Bb%3D&biz_content=%7B%7D"
        let raw = Value.string(order)
        let samples: [Value] = [raw, ["orderInfo":raw], ["data":["orderStr":raw]]]
        for sample in samples {
            XCTAssertEqual(try CardRecharge.alipayOrder(sample), order)
        }
        XCTAssertThrowsError(try CardRecharge.alipayOrder("error"))
        XCTAssertEqual(RechargeResult(alipayStatus: "9000"), .reportedPaid)
        XCTAssertEqual(RechargeResult(alipayStatus: "6001"), .cancelled)
        XCTAssertEqual(RechargeResult(alipayStatus: "4000"), .failed)
        XCTAssertEqual(RechargeResult(alipayStatus: "8000"), .pending)
        XCTAssertEqual(RechargeResult(alipayStatus: "6002"), .pending)
    }
}
