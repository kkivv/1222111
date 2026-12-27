import Foundation
import XCTest
@testable import JinnianCore

final class MealTests: XCTestCase {
  func testQR() throws {
    let link = try XCTUnwrap(MealLink("https://xuegong.jhc.cn/pages/subPackages2/pages/dining/food/food?roomid=12&tableid=A-3&orderid=99"))
    XCTAssertEqual(link.room, "12")
    XCTAssertEqual(link.table, "A-3")
    XCTAssertEqual(link.order, "99")
    XCTAssertEqual(MealLink("pages/dining/food/food?department_id=7&tableId=A%2BB")?.table, "A+B")
    XCTAssertNil(MealLink("pages/dining/food/food?tableid=A"))
    XCTAssertNil(MealLink("pages/class?roomid=A"))
    XCTAssertNil(MealLink("pages/dining/food?roomid=1&roomId=2"))
  }

  func testSchoolPayloads() throws {
    XCTAssertEqual(try Meals.options(["categorys":[["category":"粗面"],"宽面","宽面"]]), ["粗面","宽面"])
    XCTAssertEqual(try Meals.rows(["list":[["id":"1"]]]).count, 1)
    XCTAssertEqual(try Meals.rows(["data":["a"]]), ["a"])
    XCTAssertEqual(Meals.image("/public/1.png")?.absoluteString, "https://xuegong.jhc.cn/dc/public/1.png")
    XCTAssertNil(Meals.image("https://notjhc.cn/file"))
    XCTAssertEqual(try Dish(["id":"1","name":"汤","price":"2","nums":.null]).stock, 0)
    XCTAssertThrowsError(try Dish(["id":"1","name":"汤","price":"2元"]))
    XCTAssertThrowsError(try Meals.amount("5.555"))
    XCTAssertThrowsError(try Meals.createdID(.flag(true)))
    XCTAssertThrowsError(try Meals.createdID(.null))
    XCTAssertEqual(try Meals.createdID(.number(123)), "123")
  }

  func testCartMatchesScreenshot() throws {
    let jiao = try Dish(["id":"1","name":"煎饺","price":"1.50"])
    let soup = try Dish(["id":"2","name":"江西小馄饨","price":"5"])
    var cart = MealCart()
    XCTAssertThrowsError(try cart.request(people: 1, time: "立即用餐", remark: "", table: ""))
    XCTAssertTrue(cart.change(jiao, by: 1))
    XCTAssertTrue(cart.change(soup, by: 2))
    XCTAssertEqual(cart.count, 3)
    XCTAssertEqual(Meals.price(cart.total), "¥11.50")
    let body = try cart.request(people: 2, time: "立即用餐", remark: "少辣", table: "")
    XCTAssertEqual(body, ["foodsList":[["id":"1","nums":.number(1)],["id":"2","nums":.number(2)]],
                          "expectTime":"立即用餐","peopleNums":.number(2),"remark":"少辣"])
    XCTAssertTrue(cart.change(jiao, by: -1))
    XCTAssertEqual(cart.lines.count, 1)
  }

  func testVariantsShareStock() throws {
    let dish = try Dish(["id":"3","name":"牛杂面","price":"15","nums":"3","isSku":.flag(true)])
    var cart = MealCart()
    XCTAssertFalse(cart.change(dish, by: 1))
    XCTAssertTrue(cart.change(dish, option: "宽面", by: 1))
    XCTAssertTrue(cart.change(dish, option: "细面", by: 1))
    XCTAssertTrue(cart.change(dish, option: "宽面", by: 1))
    XCTAssertFalse(cart.change(dish, option: "粉干", by: 1))
    XCTAssertEqual(cart.lines.map(\.count), [2, 1])
    let body = try cart.request(people: 3, time: "12:30", remark: "", table: "A-3")
    XCTAssertEqual(body["tableId"], "A-3")
    XCTAssertEqual(body["foodsList"].array?.first?["likenessSku"], "宽面")
    let req = try Endpoint.mealCreate.request(token: "sample", body: body)
    XCTAssertEqual(try JSONDecoder().decode(Value.self, from: XCTUnwrap(req.httpBody)), body)
    XCTAssertEqual(req.url?.path, "/dc/mobile/order")
    XCTAssertTrue(Endpoint.mealCreate.changesRecords)
    XCTAssertTrue(Endpoint.mealPay.changesRecords)
    XCTAssertEqual(Endpoint.mealPay.method, "POST")
    XCTAssertFalse(Endpoint.mealDetails.changesRecords)
  }

  func testPaymentRequiresMatchingOrder() throws {
    let value: Value = ["id":"22","isPay":"0","balance":"9.99","totalPrice":"10","ewalletNum":"w","perCode":"p"]
    XCTAssertThrowsError(try MealOrder(value, expected: "23"))
    XCTAssertThrowsError(try MealOrder(["id":"22","totalPrice":"10"], expected: "22"))
    let order = try MealOrder(value, expected: "22")
    XCTAssertTrue(order.insufficient)
    XCTAssertNil(order.payment)
    XCTAssertNil(try MealOrder(["id":"22","totalPrice":"10","isPay":"0"], expected: "22").payment)
    XCTAssertEqual(MealOrder.status("10"), "制作中")
    XCTAssertEqual(MealOrder.status("30"), "已取餐")
  }

  func testDemoCheckout() async throws {
    let campus = PreviewCampus()
    let menu = try await campus.response(.foods, fields: ["categoryId":"1"])
    let dishes = try Meals.rows(menu).map(Dish.init)
    var cart = MealCart()
    XCTAssertTrue(cart.change(try XCTUnwrap(dishes.first(where: { $0.needsOption })), option: "宽面", by: 2))
    let body = try cart.request(people: 2, time: "立即用餐", remark: "", table: "A-3")
    let id = try Meals.createdID(await campus.response(.mealCreate, body: body))
    let args = ["orderId": id]
    let order = try MealOrder(await campus.response(.mealDetails, fields: args), expected: id)
    XCTAssertFalse(order.paid)
    XCTAssertEqual(order.total, 30)
    XCTAssertEqual(order.table, "A-3")
    XCTAssertEqual(order.items.first?["likenessSku"], "宽面")
    let pay = try XCTUnwrap(order.payment)
    XCTAssertEqual(pay, ["id":id,"ewalletNum":"demo","perCode":"demo"])
    _ = try await campus.response(.mealPay, fields: pay)
    let paid = try MealOrder(await campus.response(.mealDetails, fields: args), expected: id)
    XCTAssertTrue(paid.paid)
    XCTAssertNil(paid.payment)
    XCTAssertEqual(paid.pickups.first?["vcode"], "体验 026")
    do {
      _ = try await campus.response(.mealPay, fields: pay)
      XCTFail("重复支付未被拒绝")
    } catch CampusError.refused {}
  }
}
