import UIKit

// Program guide data, time and style definitions ported from the Web
// GuidePage / GuideDomRenderer / core/storage/guide / core/guide/time.

struct NeoGuideSchedule: Decodable, Equatable {
  let channel: NeoLiveChannel
  let programs: [NeoScheduledProgram]
}

/// JST helpers matching core/guide/time.ts (fixed +09:00, no DST).
enum NeoGuideTime {
  static let hour: Double = 3_600_000
  static let day: Double = 24 * hour
  private static let offset: Double = 9 * hour
  private static let weekdays = ["日", "月", "火", "水", "木", "金", "土"]

  static func startOfHour(_ value: Double) -> Double { floor((value + offset) / hour) * hour - offset }
  static func startOfDay(_ value: Double) -> Double { floor((value + offset) / day) * day - offset }
  static func hourOfDay(_ value: Double) -> Int {
    let local = (value + offset).truncatingRemainder(dividingBy: day)
    return Int(floor((local < 0 ? local + day : local) / hour)) % 24
  }
  static func dateAndHour(_ date: Double, _ hourValue: Int) -> Double { startOfDay(date) + Double(hourValue) * hour }
  private static func utcParts(_ value: Double) -> DateComponents {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar.dateComponents([.month, .day, .hour, .minute, .weekday], from: Date(timeIntervalSince1970: (value + offset) / 1000))
  }
  /// MM/DD(曜)
  static func dateLabel(_ value: Double) -> String {
    let parts = utcParts(value)
    return String(format: "%02d/%02d(%@)", parts.month ?? 0, parts.day ?? 0, weekdays[((parts.weekday ?? 1) - 1) % 7])
  }
  /// HH:mm
  static func time(_ value: Double) -> String {
    let parts = utcParts(value)
    return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
  }
  static var now: Double { Date().timeIntervalSince1970 * 1000 }
}

/// core/storage/guide.ts GuideSizeValue. Font sizes keep the Web units:
/// channel/timescale in CSS px, programs in CSS pt.
struct NeoGuideSize: Codable, Equatable {
  var channelHeight: Double, channelWidth: Double, channelFontsize: Double
  var timescaleHeight: Double, timescaleWidth: Double, timescaleFontsize: Double
  var programFontSize: Double

  static let tablet = NeoGuideSize(channelHeight: 54, channelWidth: 140, channelFontsize: 14,
    timescaleHeight: 180, timescaleWidth: 30, timescaleFontsize: 16, programFontSize: 10)
  static let mobile = NeoGuideSize(channelHeight: 50, channelWidth: 100, channelFontsize: 12,
    timescaleHeight: 120, timescaleWidth: 20, timescaleFontsize: 12, programFontSize: 7.5)

  /// Web: useMediaQuery(theme.breakpoints.down('sm')) selects the mobile size.
  static func effective(mobile: Bool, base: URL?) -> NeoGuideSize {
    var value = stored(mobile: mobile, base: base)
    value.channelHeight = max(value.channelHeight, mobile ? 50 : 54)
    return value
  }
  static func stored(mobile: Bool, base: URL?) -> NeoGuideSize {
    let fallback = mobile ? Self.mobile : tablet
    guard let base, let data = UserDefaults.standard.data(forKey: key(mobile: mobile, base: base)),
      let value = try? JSONDecoder().decode(NeoGuideSize.self, from: data) else { return fallback }
    return value
  }
  static func save(_ value: NeoGuideSize, mobile: Bool, base: URL) {
    if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key(mobile: mobile, base: base)) }
  }
  private static func key(mobile: Bool, base: URL) -> String { "guide.size.\(mobile ? "mobile" : "tablet")." + base.absoluteString }

  var programFont: CGFloat { CGFloat(programFontSize * 4 / 3) }
}

enum NeoGuidePreferences {
  /// GuideGenreSetting: a genre is shown unless explicitly false.
  static func hiddenGenres(base: URL?) -> Set<Int> {
    guard let base else { return [] }
    return Set(UserDefaults.standard.array(forKey: "guide.hiddenGenres." + base.absoluteString) as? [Int] ?? [])
  }
  static func saveHiddenGenres(_ value: Set<Int>, base: URL) {
    UserDefaults.standard.set(value.sorted(), forKey: "guide.hiddenGenres." + base.absoluteString)
  }
}

extension Notification.Name {
  /// object: the NeoAPI whose guide display preferences changed.
  static let neoGuidePreferencesChanged = Notification.Name("NeoGuidePreferencesChanged")
}

/// SettingsPage 表示設定: the guide entries of AppSettings, per server.
extension NeoAPI {
  private func guideKey(_ name: String) -> String { "guide.\(name)." + base.absoluteString }
  private func guideChanged() { NotificationCenter.default.post(name: .neoGuidePreferencesChanged, object: self) }
  /// guideLength (default 24, at least 1 hour).
  var guideLength: Int {
    get { max(1, UserDefaults.standard.object(forKey: guideKey("length")) as? Int ?? 24) }
    set { UserDefaults.standard.set(max(1, newValue), forKey: guideKey("length")); guideChanged() }
  }
  /// isForceDisableDarkThemeForGuide.
  var guideForceDisableDark: Bool {
    get { UserDefaults.standard.bool(forKey: guideKey("forceDisableDark")) }
    set { UserDefaults.standard.set(newValue, forKey: guideKey("forceDisableDark")); guideChanged() }
  }
  /// isShowOnlyFreePrograms.
  var guideOnlyFreePrograms: Bool {
    get { UserDefaults.standard.bool(forKey: guideKey("onlyFree")) }
    set { UserDefaults.standard.set(newValue, forKey: guideKey("onlyFree")); guideChanged() }
  }
  /// isShowInformationalChannels: the guide, on air and the live player's channel list.
  static func showsInformationalChannels(base: URL) -> Bool {
    UserDefaults.standard.bool(forKey: "display.informationalChannels." + base.absoluteString)
  }
  var showInformationalChannels: Bool {
    get { Self.showsInformationalChannels(base: base) }
    set { UserDefaults.standard.set(newValue, forKey: "display.informationalChannels." + base.absoluteString); guideChanged() }
  }
  /// GuidePage: theme.palette.mode === 'dark' && !isForceDisableDarkThemeForGuide.
  var guideUsesDarkColors: Bool { NeoGuideStyle.appUsesDarkTheme && !guideForceDisableDark }
}

extension NeoLiveChannel {
  /// Web visibleOnAirSchedules / GuidePage: informational channels only when enabled.
  func isVisible(showInformational: Bool) -> Bool { showInformational || defaultVisible }
}

/// core/storage/guide.ts GuideColorSettings (17 colors each: genres 0-15, then no genre).
struct NeoGuideColors: Codable, Equatable {
  var light: [String], dark: [String]

  static let `default` = NeoGuideColors(
    light: ["#abe6f6", "#f3f8c3", "#afd3f6", "#f8c6cb", "#d9efa8", "#ebccf0", "#fbe0b9", "#fcd1df",
      "#aeb9f9", "#eaffd1", "#b7e3b8", "#c3f0ec", "#ffffff", "#ffffff", "#ffffff", "#ffffff", "#ffffff"],
    dark: ["#40b6bd", "#97a039", "#59b1c7", "#d88686", "#7fa534", "#cf56a1", "#d85b2a", "#eb8242",
      "#515585", "#83a993", "#2c7873", "#46b3e6", "#445165", "#445165", "#445165", "#445165", "#445165"])

  /// loadGuideColorSettings: invalid or missing entries fall back per color.
  static func stored(base: URL?) -> NeoGuideColors {
    guard let base, let data = UserDefaults.standard.data(forKey: "guide.colors." + base.absoluteString),
      let value = try? JSONDecoder().decode(NeoGuideColors.self, from: data) else { return .default }
    func palette(_ values: [String], _ fallback: [String]) -> [String] {
      fallback.indices.map { index in values.indices.contains(index) && NeoGuideStyle.rgb(values[index]) != nil ? values[index].lowercased() : fallback[index] }
    }
    return NeoGuideColors(light: palette(value.light, Self.default.light), dark: palette(value.dark, Self.default.dark))
  }
  static func save(_ value: NeoGuideColors, base: URL) {
    if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: "guide.colors." + base.absoluteString) }
  }
}

/// Every color of one guide rendering (GuidePage, GuideDomRenderer and styles.css).
struct NeoGuidePalette {
  let dark: Bool
  let genres: [UIColor]
  static func current(_ api: NeoAPI?) -> NeoGuidePalette {
    let dark = api?.guideUsesDarkColors ?? NeoGuideStyle.appUsesDarkTheme
    let colors = NeoGuideColors.stored(base: api?.base)
    let values = dark ? colors.dark : colors.light
    return NeoGuidePalette(dark: dark, genres: values.map { NeoGuideStyle.rgb($0).map { NeoGuideStyle.hex($0) } ?? .white })
  }
  /// genreColor(): genres 0-15, index 16 when the genre is missing or out of range.
  func genreColor(_ genre: Int?) -> UIColor {
    let index = genre.flatMap { (0..<16).contains($0) ? $0 : nil } ?? 16
    return genres.indices.contains(index) ? genres[index] : NeoGuideStyle.hex(dark ? 0x445165 : 0xffffff)
  }
  /// Scroller: background.default, or #fff when the dark colors are disabled.
  var background: UIColor { dark ? NeoStyle.background : .white }
  var programText: UIColor { dark ? .white : NeoGuideStyle.hex(0x202124) }
  var programBorder: UIColor { NeoGuideStyle.hex(dark ? 0x443737 : 0xcccccc) }
  var hiddenBackground: UIColor { NeoGuideStyle.hex(dark ? 0x272121 : 0xf8f8f8) }
  var hiddenText: UIColor { NeoGuideStyle.hex(0x888888) }
  var conflictBackground: UIColor { NeoGuideStyle.hex(dark ? 0xf6c90e : 0xfffd6b) }
  var conflictText: UIColor { NeoGuideStyle.hex(0x202124) }
  var skipBackground: UIColor { NeoGuideStyle.hex(dark ? 0x717171 : 0xaaaaaa) }
  var skipText: UIColor { dark ? .white : NeoGuideStyle.hex(0x202124) }
  var headerBackground: UIColor { NeoGuideStyle.hex(dark ? 0x393e46 : 0x999999) }
  var headerText: UIColor { dark ? .white : NeoGuideStyle.hex(0x202124) }
  var headerBorder: UIColor { NeoGuideStyle.hex(dark ? 0x888888 : 0xcccccc) }
  var cornerBackground: UIColor { NeoGuideStyle.hex(dark ? 0x282d34 : 0x999999) }
  var cornerBorder: UIColor { dark ? UIColor.white.withAlphaComponent(0.18) : NeoGuideStyle.hex(0xcccccc) }
}

enum NeoGuideStyle {
  /// The app has only the dark theme today; a light theme would switch this.
  static var appUsesDarkTheme: Bool { true }
  static func hex(_ value: UInt32, alpha: CGFloat = 1) -> UIColor {
    UIColor(red: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255,
      blue: CGFloat(value & 0xff) / 255, alpha: alpha)
  }
  /// "#rrggbb" (the stored palette format) to 0xrrggbb.
  static func rgb(_ text: String) -> UInt32? {
    let value = text.trimmingCharacters(in: .whitespaces)
    guard value.count == 7, value.hasPrefix("#") else { return nil }
    return UInt32(value.dropFirst(), radix: 16)
  }
  static let hourColors: [UInt32] = [0x652ffc, 0x3f2cf3, 0x2923d5, 0x2520c0, 0x98c32f, 0xb4c831, 0xd1cc34, 0xefcc35,
    0xffcd3e, 0xffc636, 0xfeaf33, 0xfe9c30, 0xfe882f, 0xfe7b2d, 0xfe712c, 0xfd692b, 0xfd5f25, 0xfd572b,
    0xf44c3c, 0xe33f6e, 0xce35a2, 0xb630d9, 0x9e2ffc, 0x852ffc]
  /// MUI getContrastRatio(background, '#fff') >= 4.5 ? '#fff' : '#000'.
  static let hourTextColors: [UIColor] = hourColors.map { contrastWithWhite($0) >= 4.5 ? .white : .black }
  private static func contrastWithWhite(_ value: UInt32) -> Double {
    func channel(_ shift: UInt32) -> Double {
      let c = Double((value >> shift) & 0xff) / 255
      return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    // MUI rounds the relative luminance to three decimals.
    let luminance = ((0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)) * 1000).rounded() / 1000
    return (1 + 0.05) / (luminance + 0.05)
  }
  // Values shared by both guide color modes.
  static let hourBorder = UIColor.white.withAlphaComponent(0.4)
  static let rowLine = UIColor(red: 128 / 255, green: 128 / 255, blue: 128 / 255, alpha: 0.28)
  static let columnLine = UIColor(red: 128 / 255, green: 128 / 255, blue: 128 / 255, alpha: 0.2)
  static let reserveRed = hex(0xff0000)
}

/// The Web's per-program reserve state: highest-priority kind plus the
/// secondary "〜あり" note.
struct NeoGuideReserveState: Equatable {
  let kind: NeoProgramReserveKind
  let note: String?
  init(_ status: NeoProgramReserveStatus) {
    kind = status.primary
    let secondary = NeoProgramReserveKind.allCases.filter { value in value != status.primary && status.entries.contains { $0.kind == value } }
    note = secondary.isEmpty ? nil : secondary.map { $0.label + "あり" }.joined(separator: "・")
  }
}

/// One placed program. Positions are computed once per fetched data set,
/// never while scrolling.
struct NeoGuidePlacement {
  let column: Int
  let program: Int
  let frame: CGRect
}

struct NeoGuideLayoutData {
  let placements: [NeoGuidePlacement]
  /// Placement index ranges per column, each sorted by minY.
  let columns: [Range<Int>]
  let columnTallest: [CGFloat]
  let contentSize: CGSize

  static let empty = NeoGuideLayoutData(placements: [], columns: [], columnTallest: [], contentSize: .zero)

  /// GuideDomRenderer.render() position rules.
  static func build(_ schedules: [NeoGuideSchedule], size: NeoGuideSize, startAt: Double, endAt: Double,
    columnStartAts: [Double]?, columnDuration: Double?) -> NeoGuideLayoutData {
    var placements: [NeoGuidePlacement] = []
    var columns: [Range<Int>] = []
    var tallest: [CGFloat] = []
    let hourHeight = size.timescaleHeight, width = CGFloat(size.channelWidth)
    let defaultDuration = endAt - startAt
    for (columnIndex, schedule) in schedules.enumerated() {
      let columnStart = columnStartAts?[safe: columnIndex] ?? startAt
      let columnEnd = columnStart + (columnDuration ?? defaultDuration)
      var column: [NeoGuidePlacement] = []
      for (programIndex, program) in schedule.programs.enumerated() {
        let start = max(columnStart, program.startAt), end = min(columnEnd, program.endAt)
        guard end > start else { continue }
        let topMinutes = start == columnStart ? 0 : ceil(floor((start - columnStart) / 1000) / 60)
        let heightMinutes = ceil((end - start) / 60_000)
        let frame = CGRect(x: CGFloat(columnIndex) * width, y: CGFloat(topMinutes * hourHeight / 60),
          width: width, height: CGFloat(heightMinutes * hourHeight / 60))
        column.append(NeoGuidePlacement(column: columnIndex, program: programIndex, frame: frame))
      }
      column.sort { $0.frame.minY < $1.frame.minY }
      columns.append(placements.count..<(placements.count + column.count))
      tallest.append(column.map(\.frame.height).max() ?? 0)
      placements += column
    }
    let hours = (columnDuration ?? defaultDuration) / NeoGuideTime.hour
    return NeoGuideLayoutData(placements: placements, columns: columns, columnTallest: tallest,
      contentSize: CGSize(width: CGFloat(schedules.count) * width, height: CGFloat(hours * hourHeight)))
  }

  /// Placement indices intersecting rect, found by binary search per column.
  func indices(in rect: CGRect, columnWidth: CGFloat) -> [Int] {
    guard !columns.isEmpty, columnWidth > 0 else { return [] }
    let first = max(0, Int(floor(rect.minX / columnWidth))), last = min(columns.count - 1, Int(floor(rect.maxX / columnWidth)))
    guard first <= last else { return [] }
    var result: [Int] = []
    for column in first...last {
      let range = columns[column]
      guard !range.isEmpty else { continue }
      let lowerY = rect.minY - columnTallest[column]
      var low = range.lowerBound, high = range.upperBound
      while low < high {
        let mid = (low + high) / 2
        if placements[mid].frame.minY < lowerY { low = mid + 1 } else { high = mid }
      }
      var index = low
      while index < range.upperBound, placements[index].frame.minY < rect.maxY {
        if placements[index].frame.maxY > rect.minY { result.append(index) }
        index += 1
      }
    }
    return result
  }
}

private extension Array {
  subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

extension NeoAPI {
  /// GET /schedules, the Web GuidePage ScheduleOption for the selected wave.
  func guideSchedules(startAt: Double, endAt: Double, wave: String?, availableTypes: [String], halfWidth: Bool, onlyFree: Bool,
    user: String, headers: [String: String]) async throws -> [NeoGuideSchedule] {
    let basic = ["GR", "BS", "CS", "SKY", "BS4K"]
    var parts = URLComponents(url: url("/schedules"), resolvingAgainstBaseURL: false)!
    var items: [URLQueryItem] = [.init(name: "startAt", value: String(Int64(startAt))), .init(name: "endAt", value: String(Int64(endAt))),
      .init(name: "isHalfWidth", value: String(halfWidth))]
    // isFree: settings.isShowOnlyFreePrograms || undefined
    if onlyFree { items.append(.init(name: "isFree", value: "true")) }
    for type in ["GR", "BS", "CS", "SKY"] { items.append(.init(name: type, value: String(wave == nil || wave == type))) }
    items.append(.init(name: "BS4K", value: String(wave == "BS4K" || (wave == nil && availableTypes.contains("BS4K")))))
    let extra = wave == nil ? availableTypes.filter { !basic.contains($0) } : wave.map { basic.contains($0) ? [] : [$0] } ?? []
    for type in extra { items.append(.init(name: "channelTypes[]", value: type)) }
    parts.queryItems = items
    return try await request(parts.url!, user: user, headers: headers)
  }

  /// GET /schedules/{channelId}: one station, one schedule per day.
  func guideChannelSchedules(channelID: Int, startAt: Double, days: Int, halfWidth: Bool, onlyFree: Bool,
    user: String, headers: [String: String]) async throws -> [NeoGuideSchedule] {
    var parts = URLComponents(url: url("/schedules/\(channelID)"), resolvingAgainstBaseURL: false)!
    parts.queryItems = [.init(name: "startAt", value: String(Int64(startAt))), .init(name: "days", value: String(days)),
      .init(name: "isHalfWidth", value: String(halfWidth))]
    if onlyFree { parts.queryItems?.append(.init(name: "isFree", value: "true")) }
    return try await request(parts.url!, user: user, headers: headers)
  }
}
