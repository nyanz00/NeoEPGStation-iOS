import UIKit

/// Web GuideSizeSettingPage (/guide/setting, "番組表設定"): guide sizes for the
/// normal and mobile layouts and the genre colors of both palettes.
final class NeoGuideSettingsPage: NeoPage, UIColorPickerViewControllerDelegate {
  private enum Tab { case size, color }

  private static let channelHeights = Array(Set((1...10).map { Double($0 * 10) } + [54])).sorted()
  private static let channelWidths = (0...60).map { Double($0 * 10) }
  private static let timeHeights = (1...40).map { Double($0 * 10) }
  private static let fontSizes = (1...80).map { Double($0) / 2 }
  private static let rows: [(key: WritableKeyPath<NeoGuideSize, Double>, label: String, values: [Double])] = [
    (\.channelHeight, "チャンネル高さ", channelHeights),
    (\.channelWidth, "チャンネル横幅", channelWidths),
    (\.channelFontsize, "チャンネルフォント", fontSizes),
    (\.timescaleHeight, "時刻高さ", timeHeights),
    (\.timescaleWidth, "時刻横幅", channelHeights),
    (\.timescaleFontsize, "時刻フォント", fontSizes),
    (\.programFontSize, "番組フォント", fontSizes),
  ]
  /// guideColorLabels: genres (予備1/予備2 for 12 and 13) and the missing genre.
  private static let colorLabels = NeoProgramSearchMetadata.genreNames.enumerated().map { index, name in
    index == 12 || index == 13 ? "\(name)\(index - 11)" : name
  } + ["ジャンル情報なし"]
  static let presets = ["#ffffff", "#eceff1", "#cfd8dc", "#90a4ae", "#607d8b", "#455a64", "#ffcdd2", "#ef9a9a", "#e57373",
    "#ef5350", "#f8bbd0", "#f48fb1", "#f06292", "#ec407a", "#e1bee7", "#ce93d8", "#ba68c8", "#ab47bc", "#c5cae9", "#9fa8da",
    "#7986cb", "#5c6bc0", "#bbdefb", "#90caf9", "#64b5f6", "#42a5f5", "#b2ebf2", "#80deea", "#4dd0e1", "#26c6da", "#b2dfdb",
    "#80cbc4", "#4db6ac", "#26a69a", "#c8e6c9", "#a5d6a7", "#81c784", "#66bb6a", "#dcedc8", "#c5e1a5", "#aed581", "#9ccc65",
    "#fff9c4", "#fff59d", "#fff176", "#ffee58", "#ffe0b2", "#ffcc80", "#ffb74d", "#ffa726", "#ffccbc", "#ffab91", "#ff8a65",
    "#ff7043"]

  private var activeTab = Tab.size
  private var tablet = NeoGuideSize.tablet, mobile = NeoGuideSize.mobile
  private var colors = NeoGuideColors.default
  private let scroll = UIScrollView()
  private let stack = UIStackView()
  private let tabsCard = UIView(), sizeTab = UIButton(type: .system), colorTab = UIButton(type: .system), indicator = UIView()
  /// Two-column groups that stack below the Web breakpoint (sm for sizes, md for colors).
  private var columnGroups: [(stack: UIStackView, breakpoint: CGFloat)] = []
  private var cards: [UIView] = []
  private weak var panel: NeoGuidePanel?
  private var pickerChange: ((String) -> Void)?

  init(shell: NeoShell) { super.init(title: "番組表設定", shell: shell) }
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = NeoStyle.background
    let base = shell?.api?.base
    tablet = NeoGuideSize.stored(mobile: false, base: base)
    mobile = NeoGuideSize.stored(mobile: true, base: base)
    colors = NeoGuideColors.stored(base: base)
    scroll.alwaysBounceVertical = true; scroll.keyboardDismissMode = .onDrag
    body.addSubview(scroll)
    stack.axis = .vertical; stack.spacing = 16; stack.alignment = .center
    stack.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
      stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -16),
    ])
    // MUI Tabs variant="fullWidth" in an outlined Card.
    Self.styleCard(tabsCard)
    for (button, title) in [(sizeTab, "サイズ"), (colorTab, "色")] {
      button.accessibilityLabel = title
      tabsCard.addSubview(button)
    }
    sizeTab.accessibilityIdentifier = "guideSettings.tab.size"; colorTab.accessibilityIdentifier = "guideSettings.tab.color"
    sizeTab.addAction(UIAction { [weak self] _ in self?.select(.size) }, for: .touchUpInside)
    colorTab.addAction(UIAction { [weak self] _ in self?.select(.color) }, for: .touchUpInside)
    indicator.backgroundColor = NeoStyle.accent
    tabsCard.addSubview(indicator)
    tabsCard.heightAnchor.constraint(equalToConstant: 48).isActive = true
    rebuild()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    panel?.dismiss()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    scroll.frame = body.bounds
    let width = body.bounds.width
    for group in columnGroups {
      let axis: NSLayoutConstraint.Axis = width >= group.breakpoint ? .horizontal : .vertical
      if group.stack.axis != axis { group.stack.axis = axis }
    }
    let tabWidth = tabsCard.bounds.width / 2
    sizeTab.frame = CGRect(x: 0, y: 0, width: tabWidth, height: 48)
    colorTab.frame = CGRect(x: tabWidth, y: 0, width: tabWidth, height: 48)
    indicator.frame = CGRect(x: activeTab == .size ? 0 : tabWidth, y: 46, width: tabWidth, height: 2)
  }

  // MARK: Building

  private static func styleCard(_ card: UIView) {
    card.backgroundColor = NeoStyle.paper
    card.layer.cornerRadius = 4; card.layer.borderWidth = 1; card.layer.borderColor = NeoStyle.border.cgColor
    card.clipsToBounds = true
  }

  private func card(content: UIView) -> UIView {
    let card = UIView(); Self.styleCard(card)
    content.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(content)
    NSLayoutConstraint.activate([
      content.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
      content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
      content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
      content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
    ])
    return card
  }

  private func addCard(_ card: UIView, maxWidth: CGFloat) {
    stack.addArrangedSubview(card)
    let full = card.widthAnchor.constraint(equalTo: stack.widthAnchor); full.priority = .defaultHigh
    NSLayoutConstraint.activate([full, card.widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth)])
    cards.append(card)
  }

  private func select(_ next: Tab) {
    guard next != activeTab else { return }
    panel?.dismiss()
    activeTab = next
    rebuild()
  }

  private func styleTabs() {
    for (button, title, selected) in [(sizeTab, "サイズ", activeTab == .size), (colorTab, "色", activeTab == .color)] {
      var configuration = UIButton.Configuration.plain()
      configuration.title = title
      configuration.baseForegroundColor = selected ? NeoStyle.accent : NeoStyle.muted
      configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
        var attributes = attributes; attributes.font = .systemFont(ofSize: 14, weight: .medium); return attributes
      }
      button.configuration = configuration
      button.accessibilityTraits = selected ? [.button, .selected] : [.button]
    }
  }

  private func rebuild() {
    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    cards = []; columnGroups = []
    addCard(tabsCard, maxWidth: 1000)
    styleTabs()
    switch activeTab {
    case .size: buildSize()
    case .color: buildColors()
    }
    view.setNeedsLayout()
  }

  private func columns(_ left: UIView, _ right: UIView, breakpoint: CGFloat) -> UIStackView {
    let group = UIStackView(arrangedSubviews: [left, right])
    group.spacing = 32; group.alignment = .top; group.distribution = .fillEqually
    group.axis = body.bounds.width >= breakpoint ? .horizontal : .vertical
    columnGroups.append((group, breakpoint))
    return group
  }

  private func footer(reset: String, onReset: @escaping () -> Void, onSave: @escaping () -> Void) -> UIView {
    let resetButton = NeoStyle.button(reset, action: onReset)
    resetButton.tintColor = .white
    let save = NeoStyle.button("保存", action: onSave)
    for button in [resetButton, save] {
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
      button.widthAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
    }
    let row = UIStackView(arrangedSubviews: [UIView(), resetButton, save])
    row.spacing = 8; row.alignment = .center
    return row
  }

  private static func columnTitle(_ text: String) -> UILabel {
    let label = NeoStyle.label(text, size: 20); label.font = .systemFont(ofSize: 20, weight: .medium)
    return label
  }

  // MARK: Size

  private func buildSize() {
    let content = UIStackView(); content.axis = .vertical; content.spacing = 16
    content.addArrangedSubview(columns(sizeColumn("通常表示", mobileLayout: false), sizeColumn("モバイル表示", mobileLayout: true), breakpoint: 600))
    content.addArrangedSubview(footer(reset: "リセット", onReset: { [weak self] in
      self?.tablet = .tablet; self?.mobile = .mobile; self?.rebuild()
    }, onSave: { [weak self] in self?.saveSize() }))
    addCard(card(content: content), maxWidth: 800)
  }

  private func sizeColumn(_ title: String, mobileLayout: Bool) -> UIView {
    let column = UIStackView(); column.axis = .vertical; column.spacing = 10
    column.addArrangedSubview(Self.columnTitle(title))
    column.setCustomSpacing(16, after: column.arrangedSubviews[0])
    let value = mobileLayout ? mobile : tablet
    for row in Self.rows {
      let label = NeoStyle.label(row.label, size: 16)
      let select = NeoSelectButton()
      // FormControl variant="standard": an underline instead of the outline.
      select.layer.borderWidth = 0
      let underline = UIView(); underline.backgroundColor = UIColor.white.withAlphaComponent(0.7)
      underline.isUserInteractionEnabled = false; underline.translatesAutoresizingMaskIntoConstraints = false
      select.addSubview(underline)
      NSLayoutConstraint.activate([
        underline.leadingAnchor.constraint(equalTo: select.leadingAnchor), underline.trailingAnchor.constraint(equalTo: select.trailingAnchor),
        underline.bottomAnchor.constraint(equalTo: select.bottomAnchor), underline.heightAnchor.constraint(equalToConstant: 1),
        select.widthAnchor.constraint(equalToConstant: 108),
      ])
      select.accessibilityLabel = "\(title)の\(row.label)"
      select.setTitle(Self.format(value[keyPath: row.key]), for: .normal)
      select.dropdownRows = row.values.map { item in
        .init(title: Self.format(item), selected: item == value[keyPath: row.key]) { [weak self] in
          guard let self else { return }
          if mobileLayout { mobile[keyPath: row.key] = item } else { tablet[keyPath: row.key] = item }
          rebuild()
        }
      }
      let line = UIStackView(arrangedSubviews: [label, select]); line.alignment = .center; line.spacing = 16
      column.addArrangedSubview(line)
    }
    return column
  }

  private static func format(_ value: Double) -> String {
    value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
  }

  private func saveSize() {
    guard let api = shell?.api else { return }
    NeoGuideSize.save(tablet, mobile: false, base: api.base)
    NeoGuideSize.save(mobile, mobile: true, base: api.base)
    NotificationCenter.default.post(name: .neoGuidePreferencesChanged, object: api)
    shell?.recordingNotice("保存されました")
  }

  // MARK: Color

  private func buildColors() {
    let content = UIStackView(); content.axis = .vertical; content.spacing = 16
    let note = NeoStyle.label("番組のジャンルごとの背景色を設定します。「ダークテーマの配色を無効化する」が有効な場合は、通常配色が使用されます。", size: 16, muted: true)
    note.numberOfLines = 0
    content.addArrangedSubview(note)
    content.addArrangedSubview(columns(colorColumn("通常配色", dark: false), colorColumn("ダーク配色", dark: true), breakpoint: 900))
    content.addArrangedSubview(footer(reset: "既定色に戻す", onReset: { [weak self] in
      self?.colors = .default; self?.rebuild()
    }, onSave: { [weak self] in self?.saveColors() }))
    addCard(card(content: content), maxWidth: 1000)
  }

  private func colorColumn(_ title: String, dark: Bool) -> UIView {
    let column = UIStackView(); column.axis = .vertical; column.spacing = 6
    column.addArrangedSubview(Self.columnTitle(title))
    column.setCustomSpacing(16, after: column.arrangedSubviews[0])
    let values = dark ? colors.dark : colors.light
    for (index, label) in Self.colorLabels.enumerated() {
      let value = values[index]
      let name = NeoStyle.label(label, size: 16)
      name.setContentHuggingPriority(.defaultLow, for: .horizontal)
      let code = NeoGuideHexLabel(value)
      let swatch = NeoGuideSwatchButton(color: value)
      swatch.accessibilityLabel = "\(title)の\(label)の色"
      swatch.addAction(UIAction { [weak self, weak swatch] _ in
        guard let self, let swatch else { return }
        let current = dark ? colors.dark[index] : colors.light[index]
        openPicker(anchor: swatch, value: current, label: swatch.accessibilityLabel ?? label) { [weak self] next in
          guard let self else { return }
          if dark { colors.dark[index] = next } else { colors.light[index] = next }
          swatch.color = next; code.value = next
        }
      }, for: .touchUpInside)
      let line = UIStackView(arrangedSubviews: [name, code, swatch]); line.alignment = .center; line.spacing = 12
      line.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
      column.addArrangedSubview(line)
    }
    return column
  }

  private func saveColors() {
    guard let api = shell?.api else { return }
    NeoGuideColors.save(colors, base: api.base)
    NotificationCenter.default.post(name: .neoGuidePreferencesChanged, object: api)
    shell?.recordingNotice("番組表の色を保存しました")
  }

  /// ColorPicker popover: presets, the sRGB HEX value and the detailed picker.
  private func openPicker(anchor: NeoGuideSwatchButton, value: String, label: String, onChange: @escaping (String) -> Void) {
    panel?.dismiss()
    let content = NeoGuideColorPopover(value: value, label: label, onChange: onChange)
    let popover = NeoGuidePanel(content: content, placement: .anchored(anchor), dimmed: false) { _ in content.preferredSize }
    content.onPreset = { [weak popover] in popover?.dismiss() }
    content.onDetail = { [weak self, weak content] current in
      guard let self, let content else { return }
      let picker = UIColorPickerViewController()
      picker.supportsAlpha = false
      picker.title = label
      if let rgb = NeoGuideStyle.rgb(current) { picker.selectedColor = NeoGuideStyle.hex(rgb) }
      picker.delegate = self
      pickerChange = { [weak content] in content?.apply($0) }
      present(picker, animated: true)
    }
    popover.onDismiss = { [weak self] in self?.pickerChange = nil }
    panel = popover; popover.show(in: view)
  }

  func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
    pickerChange?(Self.srgbHex(color))
  }

  /// The system picker can return Display P3 colors; the stored value is sRGB like the Web.
  static func srgbHex(_ color: UIColor) -> String {
    var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
    color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
    return String(format: "#%02x%02x%02x", byte(red), byte(green), byte(blue))
  }
}

/// The color code caption (monospace, upper case, text.secondary).
private final class NeoGuideHexLabel: UILabel {
  var value: String { didSet { text = value.uppercased() } }
  init(_ value: String) {
    self.value = value
    super.init(frame: .zero)
    text = value.uppercased(); font = .monospacedSystemFont(ofSize: 12, weight: .regular); textColor = NeoStyle.muted
    widthAnchor.constraint(equalToConstant: 58).isActive = true
  }
  required init?(coder: NSCoder) { fatalError() }
}

/// The ColorPicker trigger (44×32 with an inset swatch) or a 28px preset.
final class NeoGuideSwatchButton: UIControl {
  private let fill = UIView()
  private let preset: Bool
  var color: String { didSet { updateColor() } }
  var isChosen = false { didSet { updateBorder() } }

  init(color: String, preset: Bool = false) {
    self.color = color; self.preset = preset
    super.init(frame: .zero)
    fill.isUserInteractionEnabled = false
    addSubview(fill)
    if preset {
      layer.cornerRadius = 6
    } else {
      backgroundColor = NeoStyle.paper; layer.cornerRadius = 4
      fill.layer.cornerRadius = 2
      widthAnchor.constraint(equalToConstant: 44).isActive = true
      heightAnchor.constraint(equalToConstant: 32).isActive = true
    }
    accessibilityTraits = .button
    updateColor(); updateBorder()
  }
  required init?(coder: NSCoder) { fatalError() }

  private func updateColor() {
    let value = NeoGuideStyle.rgb(color).map { NeoGuideStyle.hex($0) } ?? .black
    if preset { backgroundColor = value } else { fill.backgroundColor = value }
    accessibilityValue = color.uppercased()
  }
  private func updateBorder() {
    // Presets: a 2px primary border (with an inner paper outline) on the chosen color.
    layer.borderWidth = preset && isChosen ? 2 : 1
    layer.borderColor = (preset && isChosen ? NeoStyle.accent : NeoStyle.border).cgColor
    fill.isHidden = preset && !isChosen
    if preset { fill.backgroundColor = .clear; fill.layer.borderWidth = isChosen ? 1 : 0; fill.layer.borderColor = NeoStyle.paper.cgColor }
  }
  override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.8 : 1 } }
  override func layoutSubviews() {
    super.layoutSubviews()
    fill.frame = preset ? bounds.insetBy(dx: 2, dy: 2) : bounds.insetBy(dx: 3, dy: 3)
    fill.layer.cornerRadius = preset ? 4 : 2
  }
}

/// The ColorPicker popover content (presets grid, 任意の色 with HEX and the detailed picker).
private final class NeoGuideColorPopover: UIView {
  private static let columns = 7, cell: CGFloat = 28, gap: CGFloat = 6, padding: CGFloat = 12
  private static var gridWidth: CGFloat { CGFloat(columns) * cell + CGFloat(columns - 1) * gap }
  private static var gridHeight: CGFloat {
    let rows = (NeoGuideSettingsPage.presets.count + columns - 1) / columns
    return CGFloat(rows) * cell + CGFloat(rows - 1) * gap
  }
  var preferredSize: CGSize {
    CGSize(width: Self.gridWidth + Self.padding * 2, height: Self.padding + 22 + 8 + Self.gridHeight + 12 + 1 + 10 + 32 + Self.padding)
  }
  private let heading = NeoStyle.label("プリセット", size: 14)
  private let divider = UIView()
  private let custom = NeoStyle.label("任意の色", size: 14, muted: true)
  private let hex = UITextField()
  private let detail: NeoGuideSwatchButton
  private var presets: [(String, NeoGuideSwatchButton)] = []
  private var current: String
  private let onChange: (String) -> Void
  var onPreset: (() -> Void)?
  var onDetail: ((String) -> Void)?

  init(value: String, label: String, onChange: @escaping (String) -> Void) {
    current = value.lowercased(); self.onChange = onChange
    detail = NeoGuideSwatchButton(color: value)
    super.init(frame: .zero)
    heading.font = .systemFont(ofSize: 14, weight: .medium)
    divider.backgroundColor = NeoStyle.border
    [heading, divider, custom].forEach(addSubview)
    for color in NeoGuideSettingsPage.presets {
      let button = NeoGuideSwatchButton(color: color, preset: true)
      button.isChosen = color == current
      button.accessibilityLabel = "\(color)を選択"
      button.addAction(UIAction { [weak self] _ in self?.apply(color); self?.onPreset?() }, for: .touchUpInside)
      addSubview(button); presets.append((color, button))
    }
    hex.font = .monospacedSystemFont(ofSize: 14, weight: .regular); hex.textColor = .white; hex.tintColor = NeoStyle.accent
    hex.autocapitalizationType = .allCharacters; hex.autocorrectionType = .no; hex.spellCheckingType = .no
    hex.returnKeyType = .done; hex.textAlignment = .center; hex.layer.cornerRadius = 4; hex.layer.borderWidth = 1
    hex.accessibilityLabel = "\(label)のHEX"
    hex.text = current.uppercased(); resetBorder()
    hex.addAction(UIAction { [weak self] _ in self?.hexChanged() }, for: .editingChanged)
    hex.addAction(UIAction { [weak self] _ in self?.hex.text = self?.current.uppercased(); self?.resetBorder() }, for: .editingDidEnd)
    hex.addAction(UIAction { [weak self] _ in self?.hex.resignFirstResponder() }, for: .editingDidEndOnExit)
    detail.accessibilityLabel = "\(label)を詳細に選択"
    detail.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      hex.resignFirstResponder(); onDetail?(current)
    }, for: .touchUpInside)
    addSubview(hex); addSubview(detail)
  }
  required init?(coder: NSCoder) { fatalError() }

  private func resetBorder() { hex.layer.borderColor = UIColor.white.withAlphaComponent(0.23).cgColor }

  /// ThemedColorPicker HEX input: applied once it is a valid #RRGGBB value.
  private func hexChanged() {
    let text = (hex.text ?? "").trimmingCharacters(in: .whitespaces)
    let normalized = text.hasPrefix("#") ? text : "#" + text
    if NeoGuideStyle.rgb(normalized) != nil { apply(normalized, updateField: false) }
    else { hex.layer.borderColor = NeoStyle.error.cgColor }
  }

  func apply(_ value: String, updateField: Bool = true) {
    current = value.lowercased()
    onChange(current)
    detail.color = current
    if updateField { hex.text = current.uppercased() }
    resetBorder()
    for (color, button) in presets { button.isChosen = color == current }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let padding = Self.padding, gridWidth = Self.gridWidth
    heading.frame = CGRect(x: padding, y: padding, width: gridWidth, height: 22)
    for (index, item) in presets.enumerated() {
      item.1.frame = CGRect(x: padding + CGFloat(index % Self.columns) * (Self.cell + Self.gap),
        y: heading.frame.maxY + 8 + CGFloat(index / Self.columns) * (Self.cell + Self.gap), width: Self.cell, height: Self.cell)
    }
    divider.frame = CGRect(x: padding, y: heading.frame.maxY + 8 + Self.gridHeight + 12, width: gridWidth, height: 1)
    let rowY = divider.frame.maxY + 10
    detail.frame = CGRect(x: padding + gridWidth - 44, y: rowY, width: 44, height: 32)
    hex.frame = CGRect(x: detail.frame.minX - 10 - 92, y: rowY, width: 92, height: 32)
    custom.frame = CGRect(x: padding, y: rowY, width: max(0, hex.frame.minX - 10 - padding), height: 32)
  }
}
