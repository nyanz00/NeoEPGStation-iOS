import UIKit

/// EncodeDetailDialog.tsx. The presenter owns the queue, clock and requests.
@MainActor final class NeoEncodeDetailView: UIView, UIScrollViewDelegate {
  var onAction: ((String) -> Void)?
  private let backdrop = UIControl(), paper = UIView(), heading = NeoStyle.label(size: 20, bold: true)
  private let indicator = UIView(), tabLine = UIView(), footerLine = UIView()
  private let status = NeoStyle.label(size: 13), mode = UIButton(), encoder = UIButton()
  private let hint = NeoStyle.label(size: 11)
  private let elapsed = NeoStyle.label(size: 12, muted: true), remaining = NeoStyle.label(size: 12, muted: true)
  private let percent = NeoStyle.label(size: 12, bold: true), track = UIView(), fill = UIView()
  private let body = UIScrollView(), content = UIView(), console = UIScrollView()
  private let count = NeoStyle.label(size: 12, muted: true), copied = NeoStyle.label(size: 12)
  private let empty = NeoStyle.label("ログはまだありません", muted: true)
  private let loading = UIActivityIndicatorView(style: .medium)
  private lazy var close = action("閉じる", "close", .white)
  private lazy var cross = action("", "dismiss", NeoStyle.muted)
  private lazy var recorded = action("録画詳細", "recorded")
  private lazy var copyButton = action("全行コピー", "copy")
  private lazy var followButton = action("末尾へ", "follow")
  private lazy var tabs = ["基本情報", "プリセット", "ログ"].enumerated().map { action($0.element, "tab.\($0.offset)") }
  private var tab = 0, following = true, closing = false
  private var detail: NeoEncodeDetail?, channel: String?, detailFailed = false
  private var profile: NeoEncodeProfile?, profileFailed = false
  private var logs: NeoEncodeLogs?, logsFailed = false
  private var rows: [Int: UILabel] = [:], lineWidths: [CGFloat] = []
  private let logFont = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
  private let lineHeight: CGFloat = 21.45
  private var layoutBlocks: [(_ width: CGFloat, _ y: CGFloat) -> CGFloat] = []
  private var contentDirty = true, contentWidth: CGFloat = 0, contentHeight: CGFloat = 0
  private var showTrack = false, fraction: Double?
  private let hover = UIColor.white.withAlphaComponent(0.08)
  private let orange = UIColor(red: 1, green: 167/255, blue: 38/255, alpha: 1)
  private let grow = CGAffineTransform(scaleX: 0.75, y: 0.5625)

  override init(frame: CGRect) {
    super.init(frame: frame)
    accessibilityIdentifier = "encode.detail"; accessibilityViewIsModal = true
    backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.5)
    backdrop.addAction(UIAction { [weak self] _ in self?.finish("close") }, for: .touchUpInside)
    addSubview(backdrop); addSubview(paper)
    paper.backgroundColor = NeoStyle.paper; paper.layer.cornerRadius = 12
    paper.layer.borderWidth = 1; paper.layer.borderColor = NeoStyle.border.cgColor
    paper.layer.shadowOpacity = 0.35; paper.layer.shadowRadius = 28
    paper.layer.shadowOffset = CGSize(width: 0, height: 16)
    cross.setImage(NeoIcon.image("Close"), for: .normal); cross.accessibilityLabel = "閉じる"
    cross.layer.cornerRadius = 18; cross.backgroundColor = hover
    status.layer.cornerRadius = 12; status.clipsToBounds = true; status.textAlignment = .center
    for chip in [mode, encoder] {
      chip.layer.cornerRadius = 12; chip.layer.borderWidth = 1
      chip.layer.borderColor = UIColor(white: 97/255, alpha: 1).cgColor
      chip.titleLabel?.font = .systemFont(ofSize: 13); chip.titleLabel?.lineBreakMode = .byTruncatingTail
      chip.contentEdgeInsets = UIEdgeInsets(top: 0, left: 7, bottom: 0, right: 7)
      chip.addAction(UIAction { [weak self, weak chip] _ in
        guard let self, let chip, chip.intrinsicContentSize.width > chip.bounds.width else { return }
        self.hint.text = chip.currentTitle; self.hint.isHidden = false; self.setNeedsLayout()
      }, for: .touchUpInside)
    }
    hint.isHidden = true; hint.numberOfLines = 0; hint.layer.cornerRadius = 6; hint.clipsToBounds = true
    hint.textAlignment = .center; hint.backgroundColor = UIColor(white: 97/255, alpha: 0.92)
    let away = UITapGestureRecognizer(target: self, action: #selector(hideHint))
    away.cancelsTouchesInView = false; addGestureRecognizer(away)
    for label in [elapsed, remaining] { label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular) }
    track.backgroundColor = UIColor(red: 16/255, green: 84/255, blue: 77/255, alpha: 1)
    track.clipsToBounds = true; track.layer.cornerRadius = 3; track.addSubview(fill)
    track.accessibilityLabel = "エンコード進捗"; track.isAccessibilityElement = true
    fill.backgroundColor = NeoStyle.accent; indicator.backgroundColor = NeoStyle.accent
    tabLine.backgroundColor = NeoStyle.border; footerLine.backgroundColor = NeoStyle.border
    for scroll in [body, console] { scroll.contentInsetAdjustmentBehavior = .never; scroll.scrollsToTop = false }
    body.addSubview(content); content.addSubview(console)
    console.delegate = self; console.backgroundColor = hover; console.layer.cornerRadius = 6
    console.accessibilityIdentifier = "encode.detail.lines"; console.accessibilityLabel = "コンソールログ"
    loading.color = NeoStyle.accent; console.addSubview(loading); console.addSubview(empty)
    for button in [copyButton, followButton] { button.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium) }
    let icon = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 18)).image { _ in
      let path = UIBezierPath(roundedRect: CGRect(x: 6, y: 4, width: 10, height: 13), cornerRadius: 1)
      path.move(to: CGPoint(x: 12, y: 1)); path.addLine(to: CGPoint(x: 2, y: 1))
      path.addLine(to: CGPoint(x: 2, y: 14)); path.lineWidth = 1.5; path.stroke()
    }
    copyButton.setImage(icon.withRenderingMode(.alwaysTemplate), for: .normal)
    [heading, cross, status, mode, encoder, elapsed, remaining, percent, track, tabLine,
     indicator, body, footerLine, recorded, close].forEach(paper.addSubview)
    tabs.forEach(paper.addSubview); paper.addSubview(hint)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard window != nil, !closing, !UIAccessibility.isReduceMotionEnabled else { return }
    alpha = 0; paper.transform = grow
    UIView.animate(withDuration: 0.225) { self.alpha = 1 }
    UIView.animate(withDuration: 0.15) { self.paper.transform = .identity }
  }

  private func finish(_ command: String) {
    guard !closing else { return }
    closing = true; isUserInteractionEnabled = false
    UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.15,
                   delay: 0, options: .beginFromCurrentState) {
      self.alpha = 0; self.paper.transform = self.grow
    } completion: { _ in self.onAction?(command) }
  }

  override func accessibilityPerformEscape() -> Bool { finish("close"); return true }
  @objc private func hideHint() { hint.isHidden = true }

  private func action(_ text: String, _ key: String, _ color: UIColor = NeoStyle.accent) -> UIButton {
    let button = NeoStyle.button(text) { [weak self] in self?.handle(key) }
    button.tintColor = color; button.accessibilityIdentifier = "encode.detail." + key
    return button
  }

  private func handle(_ key: String) {
    switch key {
    case "close", "dismiss": finish("close")
    case "recorded": finish("recorded")
    case "follow": following = true; setNeedsLayout()
    case "copy":
      guard let lines = logs?.lines, !lines.isEmpty else { return }
      let clipboard = UIPasteboard.general, before = UIPasteboard.general.changeCount
      clipboard.string = lines.map(\.text).joined(separator: "\n")
      copied.text = clipboard.changeCount != before ? "コピーしました" : "コピーできませんでした"
      UIAccessibility.post(notification: .announcement, argument: copied.text); setNeedsLayout()
    case "tab.0", "tab.1", "tab.2":
      guard let index = Int(key.suffix(1)), index != tab else { return }
      tab = index; copied.text = nil; following = true
      profile = nil; profileFailed = false; logs = nil; logsFailed = false
      rows.values.forEach { $0.removeFromSuperview() }; rows.removeAll(); lineWidths.removeAll()
      console.contentOffset = .zero; body.contentOffset = .zero
      contentDirty = true; setNeedsLayout()
      UIView.animate(withDuration: 0.3, delay: 0, options: .beginFromCurrentState) {
        self.indicator.frame.origin.x = CGFloat(index) * self.indicator.bounds.width + 1
      }
      onAction?("tab:\(index)")
    default: onAction?(key)
    }
  }

  func showDetail(_ detail: NeoEncodeDetail?, title: String, channel: String?, hasRecording: Bool, failed: Bool) {
    self.detail = detail; self.channel = channel; detailFailed = failed
    heading.text = title; recorded.isHidden = !hasRecording
    if let detail { updateProgress(detail) }
    contentDirty = true; setNeedsLayout()
  }

  func showProfile(_ profile: NeoEncodeProfile?, failed: Bool) {
    self.profile = profile; profileFailed = failed
    if tab == 1 { contentDirty = true; setNeedsLayout() }
  }

  func showLogs(_ logs: NeoEncodeLogs?, failed: Bool) {
    guard tab == 2 else { return }
    let previous = self.logs?.lines ?? []
    let widths = lineWidths
    lineWidths = (logs?.lines ?? []).enumerated().map { index, line in
      if previous.indices.contains(index), previous[index].text == line.text { return widths[index] }
      return ceil((line.text as NSString).size(withAttributes: [.font: logFont]).width) + 2
    }
    self.logs = logs; logsFailed = failed
    contentDirty = true; setNeedsLayout()
  }

  private func duration(_ ms: Double) -> String {
    let seconds = Int(min(max(0, ms / 1000), 1e15))
    return String(format: "%02ld:%02ld:%02ld", seconds / 3600, seconds / 60 % 60, seconds % 60)
  }

  func updateProgress(_ value: NeoEncodeDetail) {
    let state = value.status, running = state == "running" || state == "finishing"
    status.text = ["running": "エンコード中", "waiting": "待機中", "scheduled": "開始予約", "paused": "一時停止中",
                   "needs_attention": "要確認", "completed": "完了", "failed": "失敗", "canceled": "キャンセル済み",
                   "finishing": "終了処理中"][state] ?? state
    status.textColor = NeoStyle.successText
    switch state {
    case "failed": status.backgroundColor = NeoStyle.error; status.textColor = .white
    case "completed": status.backgroundColor = NeoStyle.success
    case "needs_attention": status.backgroundColor = orange
    case "running", "finishing": status.backgroundColor = NeoStyle.accent
    default: status.backgroundColor = NeoStyle.border; status.textColor = .white
    }
    mode.setTitle(value.mode, for: .normal); encoder.setTitle(value.encoder, for: .normal)
    fraction = state == "completed" ? 1 : value.percent.map { min(1, max(0, $0)) }
    showTrack = running || fraction != nil
    remaining.text = nil; elapsed.text = nil
    if let start = value.startedAt, running || value.finishedAt != nil {
      let time = max(0, (value.finishedAt ?? Date().timeIntervalSince1970 * 1000) - start)
      elapsed.text = "経過 " + duration(time)
      if state == "running", time > 0, let f = fraction, f > 0, f < 1 {
        remaining.text = "残り約 " + duration(time * (1 - f) / f)
      }
    }
    percent.text = fraction.map { "\(Int($0 * 100))%" }
    track.accessibilityValue = percent.text; setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    backdrop.frame = bounds
    let area = safeAreaLayoutGuide.layoutFrame
    let wide = bounds.width >= 600, compact = bounds.height <= 460
    let w = min(758, area.width - (wide ? 66 : 26)), h = min(668, area.height - 26)
    guard w > 100, h > 0 else { return }
    paper.bounds.size = CGSize(width: w + 2, height: h + 2)
    paper.center = CGPoint(x: area.midX, y: area.midY)
    let pad: CGFloat = wide ? 24 : 16, edge: CGFloat = wide ? 16 : 12
    let top: CGFloat = compact ? 8 : edge, titleWidth = w - pad * 2 - 40
    heading.numberOfLines = compact ? 1 : 2
    let titleHeight: CGFloat = !compact && heading.sizeThatFits(CGSize(width: titleWidth, height: 100)).height > 30 ? 60 : 30
    heading.frame = CGRect(x: pad + 1, y: top + 1, width: titleWidth, height: titleHeight)
    cross.frame = CGRect(x: w - edge - 35, y: compact ? 6 : edge + 1, width: 36, height: 36)
    var y = 1 + 2 * top + titleHeight
    status.isHidden = detail == nil; mode.isHidden = true; encoder.isHidden = true
    track.isHidden = detail == nil || !showTrack
    for label in [elapsed, remaining, percent] { label.isHidden = detail == nil || label.text == nil }
    let width = w - pad * 2
    if detail != nil {
      y += layoutProgress(x: pad + 1, y: y, width: width, sideBySide: compact && bounds.width >= 640)
    }
    y += compact ? 2 : 8
    let tabHeight: CGFloat = compact ? 36 : 48
    for (index, button) in tabs.enumerated() {
      button.frame = CGRect(x: 1 + w / 3 * CGFloat(index), y: y, width: w / 3, height: tabHeight)
      button.tintColor = index == tab ? NeoStyle.accent : NeoStyle.muted
      button.accessibilityTraits = index == tab ? [.selected, .button] : [.button]
    }
    y += tabHeight
    indicator.frame = CGRect(x: 1 + w / 3 * CGFloat(tab), y: y - 2, width: w / 3, height: 2)
    tabLine.frame = CGRect(x: 1, y: y, width: w, height: 1)
    let footPad: CGFloat = compact ? 4 : edge, footer = 1 + h - 42 - footPad * 2 - 1
    footerLine.frame = CGRect(x: 1, y: footer, width: w, height: 1)
    recorded.frame = CGRect(x: edge + 1, y: footer + footPad + 1, width: 72, height: 42)
    close.frame = CGRect(x: w - edge - 63, y: recorded.frame.minY, width: 64, height: 42)
    body.frame = CGRect(x: 1, y: y + 1, width: w, height: max(0, footer - y - 1))
    if contentDirty || contentWidth != width {
      buildBody(wide: wide)
      contentWidth = width; contentDirty = false
      contentHeight = layoutBlocks.reduce(CGFloat(0)) { result, block in result + block(width, result) }
    }
    var height = contentHeight
    if tab == 2 && detail != nil { height += layoutLogs(width, height) }
    content.frame = CGRect(x: pad, y: 8, width: width, height: height)
    body.contentSize = CGSize(width: w, height: height + 16)
  }

  private func layoutProgress(x: CGFloat, y: CGFloat, width: CGFloat, sideBySide: Bool) -> CGFloat {
    let chipWidth = sideBySide ? width - 276 : width
    let wantsTime = elapsed.text != nil || percent.text != nil
    let barHeight: CGFloat = (wantsTime ? 20 : 0) + (showTrack ? 10 : 0)
    let chipY = y + (sideBySide ? max(0, (barHeight - 24) / 2) : 0)
    status.frame = CGRect(x: x, y: chipY, width: status.intrinsicContentSize.width + 16, height: 24)
    var left = status.frame.maxX + 6
    let chips = [mode, encoder].filter { !($0.currentTitle ?? "").isEmpty }
    let sizes = chips.map { button -> CGFloat in
      let limit = button === mode ? min(chipWidth * 0.42, 260) : min(chipWidth * 0.4, 180)
      return min(button.intrinsicContentSize.width, limit)
    }
    let space = x + chipWidth - left - (chips.count > 1 ? 6 : 0)
    let scale = max(0, min(1, space / max(1, sizes.reduce(0, +))))
    for (chip, size) in zip(chips, sizes) {
      chip.isHidden = false; chip.frame = CGRect(x: left, y: chipY, width: size * scale, height: 24)
      left = chip.frame.maxX + 6
      if !hint.isHidden, hint.text == chip.currentTitle {
        let limit = min(width, 300), fit = hint.sizeThatFits(CGSize(width: limit - 16, height: 200))
        let hintWidth = min(limit, fit.width + 16)
        hint.frame = CGRect(x: max(x, min(x + width - hintWidth, chip.center.x - hintWidth / 2)),
                            y: chip.frame.maxY + 8, width: hintWidth, height: fit.height + 8)
      }
    }
    let barWidth = sideBySide ? 260 : width, barX = x + width - barWidth
    let barY = sideBySide ? y : y + 32
    elapsed.frame = CGRect(x: barX, y: barY, width: max(0, elapsed.intrinsicContentSize.width), height: 20)
    let remainingX = elapsed.frame.maxX + 12
    let wrap = remaining.text != nil && remainingX + remaining.intrinsicContentSize.width + 12 + percent.intrinsicContentSize.width > barX + barWidth
    let lastY = barY + (wrap ? 32 : 0)
    remaining.frame = CGRect(x: wrap ? barX : remainingX, y: lastY, width: max(0, remaining.intrinsicContentSize.width), height: 20)
    percent.textAlignment = .right
    percent.frame = CGRect(x: barX + barWidth - 45, y: lastY, width: 45, height: 20)
    track.frame = CGRect(x: barX, y: lastY + (wantsTime ? 24 : 4), width: barWidth, height: 6)
    if let fraction {
      fill.layer.removeAnimation(forKey: "running")
      let target = CGRect(x: 0, y: 0, width: barWidth * CGFloat(fraction), height: 6)
      if fill.frame != target {
        UIView.animate(withDuration: 0.4, delay: 0, options: [.curveLinear, .beginFromCurrentState]) { self.fill.frame = target }
      }
    } else if showTrack {
      let size = barWidth * 0.45
      if fill.frame.width != size || fill.layer.animation(forKey: "running") == nil {
        fill.frame = CGRect(x: -size, y: 0, width: size, height: 6)
        let motion = CABasicAnimation(keyPath: "transform.translation.x")
        motion.fromValue = 0; motion.toValue = barWidth + size; motion.duration = 2.1; motion.repeatCount = .infinity
        fill.layer.add(motion, forKey: "running")
      }
    }
    return barHeight == 0 ? 24 : lastY - y + barHeight
  }

  // Rebuild only the requested tab. The progress clock never replaces body views.
  private func buildBody(wide: Bool) {
    layoutBlocks.removeAll()
    for view in content.subviews where view !== console { view.removeFromSuperview() }
    console.isHidden = tab != 2 || detail == nil
    if detailFailed { alert("エンコード情報を取得できませんでした", "failed", retry: "retryDetail") }
    guard let detail else { if !detailFailed { spinner() }; return }
    switch tab {
    case 0: basic(detail, wide: wide)
    case 1: preset(detail, wide: wide)
    default:
      [count, copied, followButton, copyButton].forEach(content.addSubview)
      let total = logs?.lines.count ?? 0
      count.text = (logs?.truncated == true ? "直近の" : "") + "\(total)行"
      copyButton.isEnabled = total > 0
      copyButton.tintColor = total == 0 ? UIColor.white.withAlphaComponent(0.3) : NeoStyle.accent
      if logs == nil && !logsFailed { loading.startAnimating() } else { loading.stopAnimating() }
      empty.isHidden = logs == nil || total > 0 || logsFailed
      logAlert = nil
      if logsFailed || !(logs?.warning ?? "").isEmpty {
        alert(logsFailed ? "ログを取得できませんでした" : (logs?.warning ?? ""), "needs_attention", retry: "retryLogs")
        logAlert = layoutBlocks.removeLast()
      }
    }
  }

  private func spinner() {
    let spinner = UIActivityIndicatorView(style: .medium); spinner.color = NeoStyle.accent
    content.addSubview(spinner); spinner.startAnimating()
    layoutBlocks.append { _, y in spinner.frame = CGRect(x: 0, y: y, width: 26, height: 26); return 26 }
  }

  private func table(_ data: [(String, String?)], wide: Bool) {
    var first = true
    for (name, value) in data {
      guard let value, !value.isEmpty else { continue }
      let rule = UIView(), key = NeoStyle.label(name, muted: true), text = NeoStyle.label(value)
      if name == "オプション" { text.font = .monospacedSystemFont(ofSize: 14, weight: .regular) }
      rule.backgroundColor = NeoStyle.border; rule.isHidden = first; first = false
      [rule, key, text].forEach(content.addSubview)
      for label in [key, text] { label.numberOfLines = 0; label.lineBreakMode = .byWordWrapping }
      layoutBlocks.append { width, y in
        rule.frame = CGRect(x: 0, y: y, width: width, height: 1)
        let column = wide ? 175 : width * 0.35, top = y + 6.4 + (rule.isHidden ? 0 : 1)
        func place(_ label: UILabel, x: CGFloat, width: CGFloat) -> CGFloat {
          let size = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
          let height = max(20, ceil(size.height))
          label.frame = CGRect(x: x, y: top, width: width, height: height); return height
        }
        let left = place(key, x: 0, width: column)
        let right = place(text, x: column + 12, width: width - column - 12)
        return top - y + max(left, right) + 6.4
      }
    }
  }

  private func basic(_ d: NeoEncodeDetail, wide: Bool) {
    if let message = d.message, !message.isEmpty { alert(message, d.status) }
    let format = DateFormatter(); format.locale = Locale(identifier: "ja_JP")
    format.timeZone = TimeZone(identifier: "Asia/Tokyo")
    func date(_ ms: Double, timeOnly: Bool = false) -> String {
      format.dateFormat = timeOnly ? "HH:mm" : "yyyy/MM/dd(EEE) HH:mm"
      return format.string(from: Date(timeIntervalSince1970: ms / 1000))
    }
    var broadcast: String?
    if let start = d.startAt, let end = d.endAt {
      let minutes = max(0, ((end - start) / 60000).rounded())
      broadcast = "\(date(start)) – \(date(end, timeOnly: true))（\(String(format: "%.0f", minutes))分）"
    }
    let size = d.sourceSize.map { bytes -> String in
      var value = Double(max(0, bytes)), unit = 0
      while value >= 1000 && unit < 5 { value /= 1024; unit += 1 }
      return String(format: "%.1f", value) + ["B", "KB", "MB", "GB", "TB", "PB"][unit]
    }
    let source = [d.sourceType, size].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " / ")
    let directory = (d.directory ?? "").isEmpty ? ((d.parentDir ?? "").isEmpty ? nil : "なし") : d.directory
    table([("放送局", channel ?? d.channelId.map(String.init)), ("放送日時", broadcast), ("追加日時", date(d.createdAt)),
           ("開始予定", d.scheduledAt.map { date($0) }), ("開始日時", d.startedAt.map { date($0) }),
           ("終了日時", d.finishedAt.map { date($0) }), ("元ファイル", d.sourceName), ("形式・容量", source),
           ("保存先", d.parentDir), ("サブディレクトリ", directory), ("出力ファイル", d.outputName)], wide: wide)
    let rule = UIView(); rule.backgroundColor = NeoStyle.border; content.addSubview(rule)
    let options = [("元ファイルと同じ場所に保存", d.isSaveSameDirectory), ("元ファイル削除", d.removeOriginal),
                   ("サムネイル再生成", d.updateThumbnail)]
    let views = options.map { text, value -> (UIImageView, UILabel) in
      let icon = UIImageView(image: NeoIcon.image(value == true ? "CheckBoxOutlined" : "CheckBoxOutlineBlank"))
      icon.isHidden = value == nil; icon.tintColor = value == true ? NeoStyle.accent : .white
      let label = NeoStyle.label(text + (value == nil ? "（不明）" : "")); label.numberOfLines = 0
      label.accessibilityValue = value.map { $0 ? "有効" : "無効" }
      content.addSubview(icon); content.addSubview(label); return (icon, label)
    }
    layoutBlocks.append { width, y in
      rule.frame = CGRect(x: 0, y: y, width: width, height: 1)
      var x: CGFloat = 0, top = y + 13, height: CGFloat = 0
      for (icon, label) in views {
        let offset: CGFloat = icon.isHidden ? 0 : 25.2
        let size = label.sizeThatFits(CGSize(width: width - offset, height: .greatestFiniteMagnitude))
        if x > 0 && x + offset + size.width > width { x = 0; top += height + 8; height = 0 }
        height = max(height, max(20, size.height))
        icon.frame = CGRect(x: x, y: top, width: 20, height: 20)
        label.frame = CGRect(x: x + offset, y: top, width: size.width, height: height)
        x = label.frame.maxX + 20
      }
      return top + height + 4 - y
    }
  }

  private func preset(_ d: NeoEncodeDetail, wide: Bool) {
    if profile == nil && !profileFailed { spinner() }
    if profileFailed || !(profile?.warning ?? "").isEmpty {
      alert(profile?.warning ?? "プリセットを取得できませんでした", "needs_attention", retry: "retryProfile")
    }
    table([("プリセット", profile?.mode ?? d.mode ?? "不明"), ("エンコーダー", profile?.encoder ?? d.encoder ?? "不明"),
           ("出力形式", profile?.format), ("プロファイル", profile?.profileName), ("オプション", profile?.options)], wide: wide)
    if let settings = profile?.settings, !settings.isEmpty {
      let title = NeoStyle.label("Amatsukaze の現在の設定", bold: true); content.addSubview(title)
      layoutBlocks.append { width, y in title.frame = CGRect(x: 0, y: y + 16, width: width, height: 22); return 38 }
      table(settings.map { ($0.label, $0.value) }, wide: wide)
    }
  }

  private func alert(_ message: String, _ state: String, retry: String? = nil) {
    let box = UIView(), text = NeoStyle.label(message), icon = UIImageView()
    box.layer.cornerRadius = 6; text.numberOfLines = 0; icon.alpha = 0.9
    // MUI standard Alert: lighten(light, .6) on darken(light, .9).
    switch state {
    case "failed":
      box.backgroundColor = UIColor(red: 22/255, green: 11/255, blue: 11/255, alpha: 1)
      text.textColor = UIColor(red: 244/255, green: 199/255, blue: 199/255, alpha: 1)
      icon.tintColor = NeoStyle.error; icon.image = UIImage(systemName: "exclamationmark.circle")
    case "needs_attention":
      box.backgroundColor = UIColor(red: 25/255, green: 18/255, blue: 7/255, alpha: 1)
      text.textColor = NeoStyle.warning; icon.tintColor = orange; icon.image = UIImage(systemName: "exclamationmark.triangle")
    default:
      box.backgroundColor = UIColor(red: 7/255, green: 19/255, blue: 24/255, alpha: 1)
      text.textColor = UIColor(red: 184/255, green: 231/255, blue: 251/255, alpha: 1)
      icon.tintColor = UIColor(red: 41/255, green: 182/255, blue: 246/255, alpha: 1)
      icon.image = NeoIcon.image("InfoOutlined")
    }
    content.addSubview(box); box.addSubview(icon); box.addSubview(text)
    let button = retry.map { action("再試行", $0, text.textColor) }
    if let button { box.addSubview(button) }
    layoutBlocks.append { width, y in
      let messageWidth = max(20, width - (button == nil ? 66 : 138))
      let height = max(20, text.sizeThatFits(CGSize(width: messageWidth, height: .greatestFiniteMagnitude)).height)
      box.frame = CGRect(x: 0, y: y, width: width, height: height + 28)
      icon.frame = CGRect(x: 16, y: 13, width: 22, height: 22)
      text.frame = CGRect(x: 50, y: 14, width: messageWidth, height: height)
      button?.frame = CGRect(x: width - 72, y: 6, width: 64, height: 36)
      return height + 28
    }
  }

  private var logAlert: ((CGFloat, CGFloat) -> CGFloat)?
  private var positioningConsole = false

  private func layoutLogs(_ width: CGFloat, _ start: CGFloat) -> CGFloat {
    var y = start
    followButton.isHidden = following
    let buttons: CGFloat = following ? 99 : 171
    let caption = max(0, copied.intrinsicContentSize.width)
    let length = count.intrinsicContentSize.width
    count.frame = CGRect(x: 0, y: y, width: length, height: 31)
    if length + 16 + caption + buttons > width { y += 39 }
    if caption + 8 + buttons > width {
      copied.frame = CGRect(x: 0, y: y, width: caption, height: 20); y += 28
    } else {
      copied.frame = CGRect(x: width - buttons - 8 - caption, y: y, width: caption, height: 31)
    }
    followButton.frame = CGRect(x: width - buttons, y: y, width: 64, height: 31)
    copyButton.frame = CGRect(x: width - 99, y: y, width: 99, height: 31)
    y += 37
    y += logAlert?(width, y) ?? 0
    let height = max(60, body.bounds.height - 16 - y)
    positioningConsole = true
    console.frame = CGRect(x: 0, y: y, width: width, height: height)
    console.contentSize = CGSize(width: max(width, (lineWidths.max() ?? 0) + 24),
                                 height: max(height, CGFloat(lineWidths.count) * lineHeight + 24))
    if following { console.contentOffset.y = console.contentSize.height - height }
    positioningConsole = false
    empty.frame = CGRect(x: 12, y: 12, width: width - 24, height: 20)
    loading.frame = CGRect(x: 12, y: 12, width: 22, height: 22)
    drawLogLines()
    return y + height - start
  }

  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    guard !positioningConsole, tab == 2 else { return }
    if scrollView.isDragging || scrollView.isDecelerating || scrollView.isTracking {
      let atEnd = scrollView.contentSize.height - scrollView.bounds.maxY < 4
      if following != atEnd { following = atEnd; setNeedsLayout() }
    }
    drawLogLines()
  }

  // A single log can be 1 MB and individual lines can exceed the screen width.
  // Render only visible rows, preserving horizontal scrolling and the raw copy text.
  private func drawLogLines() {
    let lines = logs?.lines ?? []
    let first = max(0, Int((console.bounds.minY - 12) / lineHeight))
    let end = max(first, min(lines.count, Int(ceil(console.bounds.maxY / lineHeight))))
    for index in Array(rows.keys) where !(first..<end).contains(index) {
      rows.removeValue(forKey: index)?.removeFromSuperview()
    }
    for index in first..<end {
      let line = lines[index], label = rows[index] ?? UILabel()
      if rows[index] == nil { rows[index] = label; console.addSubview(label); label.font = logFont }
      label.text = line.text.isEmpty ? " " : line.text
      switch line.level {
      case "error": label.textColor = UIColor(red: 229/255, green: 115/255, blue: 115/255, alpha: 1)
      case "warning": label.textColor = UIColor(red: 1, green: 183/255, blue: 77/255, alpha: 1)
      default: label.textColor = .white
      }
      label.frame = CGRect(x: 12, y: 12 + CGFloat(index) * lineHeight, width: lineWidths[index], height: lineHeight)
    }
  }
}
