import JinnianCore
import PhotosUI
import SwiftUI

struct WeekContent<Content: View>: View {
  @EnvironmentObject private var alerts: CourseAlerts
  let week: TimetableWeek
  let refresh: Int
  let content: ([Lesson]) -> Content
  init(_ week: TimetableWeek, refresh: Int, @ViewBuilder content: @escaping ([Lesson]) -> Content) {
    self.week = week
    self.refresh = refresh
    self.content = content
  }
  var body: some View {
    Query(
      .week,
      ["startDate": CampusTime.format(week.monday), "endDate": CampusTime.format(week.sunday)],
      refresh: refresh
    ) { value in
      if let lessons = try? Lesson.week(value, monday: week.monday) {
        content(lessons).onAppear { alerts.received(lessons, starting: week.monday) }
      } else {
        Label("课表数据不完整，下拉可重新加载。", systemImage: "exclamationmark.circle")
      }
    }
  }
}

private struct CampusRoof: Shape {
  func path(in rect: CGRect) -> Path {
    let w = rect.width
    let h = rect.height
    var p = Path()
    p.move(to: CGPoint(x: 0, y: h))
    let points: [(CGFloat, CGFloat)] = [
      (0, 0.89), (0.33, 0.73), (0.51, 0.79), (0.81, 0.51), (1, 0.62), (1, 1),
    ]
    for (x, y) in points {
      p.addLine(to: CGPoint(x: w * x, y: h * y))
    }
    p.closeSubpath()
    for i in 0..<6 {
      p.addRect(
        CGRect(x: w * (0.62 + CGFloat(i) * 0.066), y: h * 0.8, width: w * 0.029, height: h * 0.2))
    }
    return p
  }
}

struct TodayView: View {
  @Environment(\.campusTheme) private var theme
  @EnvironmentObject private var session: Session
  private struct ScanSource: Identifiable {
    let id = UUID()
    let photo: PhotosPickerItem?
  }
  @State private var scanSource: ScanSource?
  @State private var choosingPhoto = false
  @State private var selectedPhoto: PhotosPickerItem?
  @State private var topBlurOpacity: Double = 0
  @State private var showEmergency = false
  @State private var refresh = 0
  @AppStorage("richHome") private var rich = false
  @Environment(\.scenePhase) private var phase
  @AppStorage("courseAdvance") private var advance = 15

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 24) {
        HStack(spacing: 12) {
          CampusHeader(refresh: refresh)
          HStack(alignment: .bottom, spacing: 10) {
            Button {
              showEmergency = true
            } label: {
              Image(systemName: "light.beacon.max.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.red)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .campusGlass(.red)
            .accessibilityLabel("CALL！")

            Menu {
              Button("选取图片", systemImage: "photo") { choosingPhoto = true }
            } label: {
              GinkgoScanIcon()
            } primaryAction: {
              scanSource = ScanSource(photo: nil)
            }
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel("扫一扫")
            .accessibilityHint("轻点扫码，长按可选取图片")
          }
          .offset(y: -12)
          .fullScreenCover(isPresented: $showEmergency) {
            EmergencyAlert()
              .presentationBackground(.clear)
          } message: {
            Text("""
            校园报警电话
            
            固定电话
            0579-82232110
            手机短号（移动、联通）
            666110


            附属医院急诊电话

            固定电话
            0579-89163755
            手机短号（移动、联通）
            666120
            """)
          }
        }.padding(.top, 8)
        TimelineView(.everyMinute) { time in
          if let week = TimetableWeek(containing: time.date, timeZone: CampusTime.zone) {
            WeekContent(week, refresh: refresh) { lessons in
              let daily = lessons.filter { $0.day == CampusTime.format(time.date) }
              let next = daily.first { (CourseWindow($0)?.end ?? .distantPast) > time.date }
              NavigationLink {
                Timetable()
              } label: {
                hero(next, at: time.date, count: daily.count)
              }.buttonStyle(.plain)
            }
          }
        }
        HomeLinks(rich: rich)
        if rich { HomeBalances(refresh: refresh) }
        VStack(alignment: .leading, spacing: 10) {
          Query(.channels, refresh: refresh) { data in
            if let channels = try? data.rows() {
              if let channel = channels.first(where: {
                $0.field("appName").trimmingCharacters(in: .whitespacesAndNewlines) == "系统消息"
                  && !$0.field("id").isEmpty && $0.field("id") != "2"
              }) ?? (session.isDemo ? channels.first : nil) {
                section("最新消息") { Inbox(channel: channel) }
                Query(.inbox, ["appId": channel.field("id"), "currentPage": "1",
                               "pageSize": rich ? "4" : "1"], refresh: refresh) { list in
                  Rows(list, empty: "暂无新消息") { item in
                    NavigationLink { MessageDetail(item: item) } label: {
                      Line(item.field("msgOverview", "查看通知"), item.joined("appName", "createTime"))
                    }.buttonStyle(.plain)
                    Divider()
                  }
                }
              } else {
                Text("暂无系统消息").foregroundStyle(.secondary)
              }
            } else {
              Text("无法读取消息分类").foregroundStyle(.secondary)
            }
          }
        }
        if rich {
          VStack(alignment: .leading, spacing: 10) {
            section("校园活动") { Events() }
            Query(.events, ["currentPage": "1", "pageSize": "5"], refresh: refresh) { data in
              Rows(data, empty: "最近还没有活动") { event in
                EventLink(row: event).buttonStyle(.plain)
                Divider()
              }
            }
          }
        }
      }.padding(.horizontal, 20).padding(.bottom, 22).frame(maxWidth: 680)
        .onGeometryChange(for: Double.self) { proxy in
          let y = proxy.frame(in: .named("todayScroll")).minY
          return Double(min(max(-y / 45, 0), 1))
        } action: { opacity in
          topBlurOpacity = opacity
        }
    }
    .coordinateSpace(name: "todayScroll")
    .overlay(alignment: .top) {
      GeometryReader { geometry in
        let inset = geometry.safeAreaInsets.top
        Rectangle()
          .fill(.ultraThinMaterial)
          .frame(height: inset + 80)
          .mask(
            LinearGradient(
              colors: [.black, .black.opacity(0.85), .clear],
              startPoint: .top, endPoint: .bottom
            )
          )
          .offset(y: -inset)
          .opacity(topBlurOpacity)
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
    .navigationBarTitleDisplayMode(.inline)
    .onChange(of: phase) { _, value in
      if value == .active { refresh += 1 }
    }
    .toolbar(.hidden, for: .navigationBar)
    .photosPicker(isPresented: $choosingPhoto, selection: $selectedPhoto, matching: .images)
    .onChange(of: choosingPhoto || selectedPhoto == nil) { _, waiting in
      guard !waiting, let selectedPhoto else { return }
      scanSource = ScanSource(photo: selectedPhoto)
      self.selectedPhoto = nil
    }
    .fullScreenCover(item: $scanSource) { source in
      ScannerView(initialPhoto: source.photo)
    }
    .refreshable { refresh += 1 }
  }
  private func section<Destination: View>(
    _ title: String, @ViewBuilder destination: () -> Destination
  ) -> some View {
    NavigationLink(destination: destination()) {
      HStack {
        HStack(spacing: 6) {
          Text(title).font(.title3.bold())
          Image(systemName: "chevron.right").font(.caption.bold())
        }
        .foregroundStyle(theme.color)
        .shadow(color: theme.color.opacity(0.22), radius: 3, y: 2)
        Spacer()
      }
    }.buttonStyle(.plain)
  }
  private func hero(_ lesson: Lesson?, at date: Date, count: Int) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label("今日课表", systemImage: "calendar")
        Spacer()
        Text("共 \(count) 节")
      }.font(.subheadline.weight(.medium)).opacity(0.94)
      Spacer(minLength: 6)
      if let lesson {
        let window = CourseWindow(lesson)
        let current = window?.isCurrent(date) == true
        let soon = (window?.reminder(minutes: advance) ?? .distantFuture) <= date
        Label(current ? "正在上课" : soon ? "即将上课" : "下一节",
              systemImage: current ? "waveform" : "clock")
          .font(.subheadline.bold()).foregroundStyle(current ? Color.white : Color(red: 1, green: 0.88, blue: 0.60))
        Text(lesson.title).font(.title.bold())
        Label("\(lesson.start) – \(lesson.end)　\(lesson.room)", systemImage: "clock").font(
          .callout.monospacedDigit())
      } else {
        Text(count == 0 ? "今天没有课" : "今天的课都结束了").font(.title.bold())
        Label("查看整周课表", systemImage: "calendar")
      }
    }
    .padding(22).frame(maxWidth: .infinity, minHeight: 184, alignment: .leading).foregroundStyle(
      .white
    )
    .background {
      ScheduleSurface(date: date, current: lesson.flatMap { CourseWindow($0) }?.isCurrent(date) == true)
    }.clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
  }
}

private struct ScheduleSurface: View {
  let date: Date
  let current: Bool
  @AppStorage("glassSchedule") private var glass = true
  @AppStorage("scheduleTint") private var automatic = true
  @Environment(\.campusTheme) private var theme
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var opaque

  private var night: Bool {
    let calendar = CampusTime.calendar
    let minutes = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
    return automatic && (minutes >= 1110 || minutes < 300)
  }

  private var colors: [Color] {
    if night {
      return [Color(red: 0.08, green: 0.11, blue: 0.18), Color(red: 0.23, green: 0.29, blue: 0.41)]
    }
    if automatic && current {
      return [Color(red: 0.32, green: 0.25, blue: 0.16), Color(red: 0.63, green: 0.49, blue: 0.29)]
    }
    return theme.cardColors
  }

  var body: some View {
    let gold = Color(red: 1, green: 0.86, blue: 0.61)
    let warm = automatic && current
    let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
    ZStack(alignment: .topTrailing) {
      if glass {
        shape.fill(.ultraThinMaterial)
        Color.black.opacity(scheme == .light ? 0.64 : 0.12)
      }
      LinearGradient(colors: colors, startPoint: .bottomLeading, endPoint: .topTrailing)
        .saturation(glass ? 0.72 : 1)
        .opacity(glass && !opaque ? (night ? 0.78 : 0.62) : 1)
      if warm {
        RadialGradient(colors: [gold.opacity(night ? 0.26 : 0.18), .clear],
                       center: night ? .bottomTrailing : .topTrailing, startRadius: 0, endRadius: 175)
      }
      if night {
        Canvas { context, size in
          let stars: [(CGFloat, CGFloat, CGFloat)] = [
            (0.52, 0.17, 1.5), (0.63, 0.32, 2), (0.71, 0.13, 1),
            (0.76, 0.27, 1.5), (0.94, 0.36, 1), (0.69, 0.44, 1)
          ]
          for (x, y, d) in stars {
            let dot = CGRect(x: size.width * x, y: size.height * y, width: d, height: d)
            context.fill(Path(ellipseIn: dot), with: .color(.white.opacity(0.42)))
          }
        }
        Image(systemName: "moon.fill").font(.system(size: 29, weight: .light))
          .foregroundStyle(.white.opacity(0.30)).padding(.top, 58).padding(.trailing, 34)
      } else {
        Circle().fill(gold).frame(width: 47, height: 47)
          .padding(.top, 58).padding(.trailing, 28).opacity(glass ? 0.14 : 0.23)
      }
      CampusRoof().fill(.white.opacity(glass ? 0.045 : 0.075), style: FillStyle(eoFill: true))
      if glass {
        shape.strokeBorder(
          LinearGradient(colors: [.white.opacity(0.36), .white.opacity(0.04),
                                  (warm ? gold : Color.white).opacity(0.19)],
                         startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.75)
      }
    }
    .animation(reduceMotion ? nil : .easeInOut(duration: 1.2), value: [night, warm])
    .accessibilityHidden(true)
  }
}

struct Timetable: View {
  @EnvironmentObject private var session: Session
  @State private var signingLesson: Lesson?
  @State private var quickSubmitted = false
  @Environment(\.campusTheme) private var theme
  @State private var day = Date()
  @State private var refresh = 0
  @Environment(\.dynamicTypeSize) private var type
  private let cal = CampusTime.calendar
  var body: some View {
    List {
      if let week = TimetableWeek(containing: day, timeZone: CampusTime.zone) {
        Section {
          HStack {
            Button {
              move(-7)
            } label: {
              Image(systemName: "chevron.left").frame(width: 44, height: 44)
            }.accessibilityLabel("上一周")
            Spacer()
            VStack(spacing: 4) {
              Text(CampusTime.format(day, "yyyy年 M月")).font(.headline)
              Query(.calendar, refresh: refresh) { value in
                if let zc = Lesson.label(value, monday: week.monday) {
                  Text("第 \(zc) 教学周").font(.caption).foregroundStyle(.secondary)
                }
              }
            }
            Spacer()
            Button {
              move(7)
            } label: {
              Image(systemName: "chevron.right").frame(width: 44, height: 44)
            }.accessibilityLabel("下一周")
          }.buttonStyle(.borderless)
          let cols = type.isAccessibilitySize ? 3 : 7
          LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: cols), spacing: 8
          ) {
            ForEach(1...7, id: \.self) { i in
              if let date = week.day(at: i) {
                let chosen = cal.isDate(day, inSameDayAs: date)
                Button {
                  day = date
                } label: {
                  VStack(spacing: 8) {
                    Text(["一", "二", "三", "四", "五", "六", "日"][i - 1]).font(.caption)
                    Text(cal.isDateInToday(date) ? "今" : CampusTime.format(date, "d"))
                      .font(.body.monospacedDigit().bold())
                       .foregroundStyle(cal.isDateInToday(date) ? Color.pink : (chosen ? Color(uiColor: .systemBackground) : Color.primary))
                  }.frame(maxWidth: .infinity).padding(.vertical, 10)
                    .foregroundStyle(chosen ? Color(uiColor: .systemBackground) : Color.primary)
                    .background(chosen ? theme.color : Color.clear, in: Capsule())
                }.buttonStyle(.plain).accessibilityLabel(CampusTime.format(date, "M月d日 EEEE"))
                  .accessibilityAddTraits(chosen ? .isSelected : [])
              }
            }
          }.listRowInsets(EdgeInsets(top: 8, leading: 6, bottom: 8, trailing: 6))
        }
        Section(CampusTime.format(day, "M月d日 EEEE")) {
          WeekContent(week, refresh: refresh) { all in
            let daily = all.filter { $0.day == CampusTime.format(day) }
            if daily.isEmpty { ContentUnavailableView("这一天没有课", systemImage: "cup.and.saucer") }
            ForEach(daily) { item in
              NavigationLink { LessonDetail(item: item) } label: {
                CourseLine(item: item)
              }
              .accessibilityIdentifier("timetable.lesson")
              .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if item.canSign && !session.writing {
                  Button {
                    quickSubmitted = false
                    signingLesson = item
                  } label: {
                    Label("签到", systemImage: "checkmark.circle.fill")
                  }
                  .tint(.green)
                }
              }
            }
          }
        }
      }
    }.navigationTitle("课表").refreshable { refresh += 1 }
      .modifier(SignWindow(lesson: $signingLesson, submitted: $quickSubmitted))
      .toolbar {
      if !cal.isDateInToday(day) {
        ToolbarItem(placement: .topBarTrailing) {
          Button("今天") { day = Date() }
        }

        if #available(iOS 26.0, *) {
          ToolbarSpacer(.fixed, placement: .topBarTrailing)
        }
      }

      ToolbarItem(placement: .topBarTrailing) {
        NavigationLink { Records(.attendance) } label: {
          Label("考勤历史", systemImage: "clock.arrow.circlepath")
        }.accessibilityIdentifier("timetable.history")
      }
      }
  }
  private func move(_ n: Int) { if let d = cal.date(byAdding: .day, value: n, to: day) { day = d } }
}

struct LessonDetail: View {
  let item: Lesson
  var body: some View {
    List {
      Section(item.title) {
        LabeledContent("日期", value: item.day)
        LabeledContent("时间", value: "\(item.start) – \(item.end)")
        LabeledContent("教室", value: item.room)
        if !item.teacher.isEmpty { LabeledContent("老师", value: item.teacher) }
        if !item.group.isEmpty { LabeledContent("班级", value: item.group) }
        if !item.periods.isEmpty { LabeledContent("节次", value: item.periods) }
      }
      CourseSign(lesson: item)
      NavigationLink("考勤历史") { FeaturePage(feature: .attendance) }
    }.navigationTitle("课程详情")
  }
}

private struct CourseLine: View {
  let item: Lesson
  var body: some View {
    TimelineView(.everyMinute) { time in
      let current = CourseWindow(item)?.isCurrent(time.date) == true
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 5) {
          Text(item.start).bold()
          Text(item.end).foregroundStyle(.secondary)
        }.monospacedDigit().fixedSize()
        Capsule().fill(current ? Color.blue : Color.secondary.opacity(0.3)).frame(width: 3, height: 44)
        VStack(alignment: .leading, spacing: 0) {
          if current {
            Label("正在上课", systemImage: "waveform")
              .font(.caption.bold()).foregroundStyle(Color.blue)
          }
          Line(item.title, [item.room, item.teacher].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        Spacer(minLength: 0)
      }
      .padding(.vertical, 4)
      .background(Color.blue.opacity(current ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 12))
    }
  }
}

struct Grades: View {
  @State private var term = 0
  @State private var refresh = 0
  var body: some View {
    List {
      Query(.terms, refresh: refresh) { data in
        if let terms = data.array, !terms.isEmpty {
          if terms.allSatisfy({
            !$0.field("academicYear").isEmpty && !$0.field("academicTerm").isEmpty
          }) {
            Picker("学期", selection: $term) {
              ForEach(terms.indices, id: \.self) { i in
                Text("\(terms[i].field("academicYear")) 第 \(terms[i].field("academicTerm")) 学期")
                  .tag(i)
              }
            }
            if terms.indices.contains(term) {
              let selected = terms[term]
              Section("课程成绩") {
                Query(
                  .scores,
                  ["xn": selected.field("academicYear"), "xq": selected.field("academicTerm")],
                  refresh: refresh
                ) { scores in
                  Rows(scores, empty: "本学期暂无成绩") { item in
                    if let grade = try? Grade(item) {
                      Line(grade.course, "", grade.result)
                    } else {
                      Text("有一条成绩无法识别")
                    }
                  }
                }
              }
            }
          } else {
            Text("学期信息不完整，请下拉刷新。")
          }
        } else if data == .null || data.array != nil {
          Text("学校暂未提供学期")
        } else {
          Text("学期格式异常")
        }
      }
    }.navigationTitle("成绩").refreshable {
      term = 0
      refresh += 1
    }
  }
}
private struct GinkgoScanIcon: View {
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    ZStack {
      if #available(iOS 26.0, *) {
        Circle().fill(.clear).glassEffect(.clear.interactive(), in: Circle())
      } else {
        Circle().fill(.ultraThinMaterial)
          .overlay(Circle().stroke(.white.opacity(0.48), lineWidth: 0.8))
          .shadow(color: .black.opacity(0.09), radius: 3, y: 2)
      }
      ForEach(0..<4, id: \.self) { corner in
        Path { p in
          p.move(to: CGPoint(x: 0, y: 6.5))
          p.addLine(to: CGPoint(x: 0, y: 3))
          p.addQuadCurve(to: CGPoint(x: 3, y: 0), control: .zero)
          p.addLine(to: CGPoint(x: 6.5, y: 0))
        }
        .stroke(scheme == .dark ? Color.white : .black,
                style: StrokeStyle(lineWidth: 1.55, lineCap: .round))
        .frame(width: 32, height: 32)
        .rotationEffect(.degrees(Double(corner) * 90))
      }
      leaf
    }
    .frame(width: 58, height: 58)
    .contentShape(Circle())
  }

  private var leaf: some View {
    Canvas { context, _ in
      // 叶柄朝左下，沿左下至右上的轴线直接绘制叶面。
      var blade = Path()
      blade.move(to: CGPoint(x: 2, y: 24))
      func curve(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ x: CGFloat, _ y: CGFloat) {
        blade.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: a, y: b), control2: CGPoint(x: c, y: d))
      }
      curve(9, 18, 6, 11, 1, 7)
      curve(-1, 5.4, 2, 4, 3.5, 3.6)
      curve(5, 1.2, 6, 3, 7.5, 1.6)
      curve(9, 0, 10, 1.6, 12, 1.2)
      curve(14, 1, 14, 2, 16, 2.3)
      curve(20, 3, 17, 7, 13.5, 12.5)
      curve(19, 8, 21, 5, 23, 8)
      curve(23.5, 10, 26, 10, 25, 13)
      curve(24.8, 15, 27, 15, 25.5, 18)
      curve(24, 20, 26, 20, 24, 23)
      curve(23, 25, 22, 24, 20, 22.5)
      curve(14, 18, 9, 18, 3.5, 25.5)
      curve(2.5, 27, 0.5, 25.5, 2, 24)
      blade.closeSubpath()
      let gold = Gradient(colors: [
        Color(red: 1, green: 0.90, blue: 0.60),
        Color(red: 0.88, green: 0.68, blue: 0.32),
        Color(red: 1, green: 0.85, blue: 0.51),
        Color(red: 0.71, green: 0.46, blue: 0.15)
      ])
      context.fill(blade, with: .linearGradient(gold, startPoint: CGPoint(x: 10, y: 0),
                                               endPoint: CGPoint(x: 17, y: 26)))
      var veins = Path()
      for (control, tip) in [(10, 7), (12, 12), (16, 20), (18, 22)] {
        veins.move(to: CGPoint(x: 8, y: 18))
        veins.addQuadCurve(to: CGPoint(x: tip, y: 5 + max(0, tip - 12)),
                           control: CGPoint(x: control, y: control - 2))
      }
      context.stroke(veins, with: .color(.brown.opacity(0.65)), lineWidth: 0.5)
    }
    .frame(width: 27, height: 27)
  }
}

private extension View {
  @ViewBuilder
  func campusGlass(_ color: Color) -> some View {
    if #available(iOS 26.0, *) {
      self.glassEffect(
        .regular.tint(color.opacity(0.16)).interactive(),
        in: Circle()
      )
    } else {
      self
        .background(.ultraThinMaterial, in: Circle())
        .background(color.opacity(0.12), in: Circle())
        .overlay {
          Circle()
            .stroke(.white.opacity(0.35), lineWidth: 0.8)
        }
    }
  }
}
private struct EmergencyAlert: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    ZStack {
      Color.black.opacity(0.28)
        .ignoresSafeArea()
        .onTapGesture { dismiss() }

      VStack(spacing: 0) {
        VStack(spacing: 16) {
          Text("校园报警电话")
            .font(.headline)

          phone("固定电话", "0579-82232110", .red)
          phone("手机短号（移动、联通）", "666110", .red)

          Divider()

          Text("附属医院急诊电话")
            .font(.headline)

          phone("固定电话", "0579-89163755", .green)
          phone("手机短号（移动、联通）", "666120", .green)
        }
        .padding(24)

        Divider()

        Button("我知道了") {
          dismiss()
        }
        .font(.headline)
        .frame(maxWidth: .infinity)
        .frame(height: 52)
      }
      .frame(width: 300)
      .background(.regularMaterial, in:
        RoundedRectangle(cornerRadius: 28, style: .continuous)
      )
      .shadow(color: .black.opacity(0.12), radius: 24)
    }
  }

  private func phone(
    _ title: String,
    _ number: String,
    _ color: Color
  ) -> some View {
    VStack(spacing: 4) {
      Text(title)
        .font(.subheadline)
        .foregroundStyle(.secondary)

      Link(number, destination: URL(string: "tel:\(number)")!)
        .font(.system(size: 22, weight: .semibold, design: .rounded))
        .foregroundStyle(color)
    }
  }
}
