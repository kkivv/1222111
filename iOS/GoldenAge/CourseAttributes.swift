import ActivityKit
import Foundation
import SwiftUI

struct CourseAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    let course: String
    let room: String
    let start: Date
    let end: Date
    let during: Bool
    let inClass: Bool
    var theme: CampusTheme?

    var range: String {
      let f = DateFormatter()
      f.locale = Locale(identifier: "zh_CN")
      f.timeZone = TimeZone(identifier: "Asia/Shanghai")
      f.dateFormat = "HH:mm"
      return f.string(from: start) + " – " + f.string(from: end)
    }
    var link: URL? { URL(string: "goldenage://course/\(Int(start.timeIntervalSince1970))") }
  }
  let planned: Date
}

enum CampusTheme: String, Codable, CaseIterable, EnvironmentKey {
  case pine, ocean, lavender, rose, sunset, graphite
  static let defaultValue = CampusTheme.pine

  private var palette: (name: String, light: Int, dark: Int, shade: Int) {
    switch self {
    case .pine:     return ("松石绿", 0x056155, 0x73E0C7, 0x04403D)
    case .ocean:    return ("深海蓝", 0x165DAA, 0x80C4FF, 0x102F64)
    case .lavender: return ("薰衣紫", 0x7145AE, 0xCEAEFF, 0x412567)
    case .rose:     return ("樱花粉", 0xB13768, 0xFFACCA, 0x711F46)
    case .sunset:   return ("落日橙", 0xAE480E, 0xFFB377, 0x742F0A)
    case .graphite: return ("石墨黑", 0x383B43, 0xD2D5DE, 0x16171C)
    }
  }

  private func rgb(_ hex: Int) -> UIColor {
    UIColor(red: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
  }
  var name: String { palette.name }
  var islandColor: Color { Color(uiColor: rgb(palette.dark)) }
  var color: Color {
    Color(uiColor: UIColor { traits in
      rgb(traits.userInterfaceStyle == .dark ? palette.dark : palette.light)
    })
  }
  // 卡片上使用白字，深色模式也保留深底。
  var cardColors: [Color] {
    [Color(uiColor: rgb(palette.shade)), Color(uiColor: rgb(palette.light))]
  }
}
