import UIKit

// Collection view pieces of the program guide. Program frames come from
// NeoGuideLayoutData (computed once per data set); only cells near the
// viewport exist and are reused while scrolling.

final class NeoGuideGridAttributes: UICollectionViewLayoutAttributes {
  var hourHeight: CGFloat = 0
  override func copy(with zone: NSZone? = nil) -> Any {
    let value = super.copy(with: zone) as! NeoGuideGridAttributes
    value.hourHeight = hourHeight
    return value
  }
  override func isEqual(_ object: Any?) -> Bool {
    guard let other = object as? NeoGuideGridAttributes, other.hourHeight == hourHeight else { return false }
    return super.isEqual(object)
  }
}

/// GuidePage's repeating-linear-gradient grid for one column: an hour line
/// at the bottom of every hour and a column line on the right edge.
final class NeoGuideGridView: UICollectionReusableView {
  static let kind = "guide-grid"
  private let rows = CAReplicatorLayer(), row = CALayer(), column = CALayer()
  private var hourHeight: CGFloat = 0
  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    row.backgroundColor = NeoGuideStyle.rowLine.cgColor
    column.backgroundColor = NeoGuideStyle.columnLine.cgColor
    rows.addSublayer(row); layer.addSublayer(rows); layer.addSublayer(column)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func apply(_ attributes: UICollectionViewLayoutAttributes) {
    super.apply(attributes)
    hourHeight = (attributes as? NeoGuideGridAttributes)?.hourHeight ?? 0
    setNeedsLayout()
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin(); CATransaction.setDisableActions(true)
    rows.frame = bounds
    row.frame = CGRect(x: 0, y: hourHeight - 1, width: bounds.width, height: 1)
    rows.instanceCount = hourHeight > 0 ? Int(ceil(bounds.height / hourHeight)) : 0
    rows.instanceTransform = CATransform3DMakeTranslation(0, hourHeight, 0)
    column.frame = CGRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height)
    CATransaction.commit()
  }
}

final class NeoGuideLayout: UICollectionViewLayout {
  private(set) var data = NeoGuideLayoutData.empty
  private(set) var columnWidth: CGFloat = 1
  private var hourHeight: CGFloat = 1
  private var items: [UICollectionViewLayoutAttributes?] = []
  private var grids: [Int: NeoGuideGridAttributes] = [:]

  override init() {
    super.init()
    register(NeoGuideGridView.self, forDecorationViewOfKind: NeoGuideGridView.kind)
  }
  required init?(coder: NSCoder) { fatalError() }

  func update(_ value: NeoGuideLayoutData, columnWidth: CGFloat, hourHeight: CGFloat) {
    data = value; self.columnWidth = max(1, columnWidth); self.hourHeight = max(1, hourHeight)
    items = Array(repeating: nil, count: value.placements.count); grids = [:]
    invalidateLayout()
  }

  override var collectionViewContentSize: CGSize { data.contentSize }

  private func item(_ index: Int) -> UICollectionViewLayoutAttributes {
    if let cached = items[index] { return cached }
    let value = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
    value.frame = data.placements[index].frame; value.zIndex = 1
    items[index] = value
    return value
  }

  private func grid(_ column: Int) -> NeoGuideGridAttributes {
    if let cached = grids[column] { return cached }
    let value = NeoGuideGridAttributes(forDecorationViewOfKind: NeoGuideGridView.kind, with: IndexPath(item: column, section: 0))
    value.frame = CGRect(x: CGFloat(column) * columnWidth, y: 0, width: columnWidth, height: data.contentSize.height)
    value.zIndex = -1; value.hourHeight = hourHeight
    grids[column] = value
    return value
  }

  override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
    var result: [UICollectionViewLayoutAttributes] = data.indices(in: rect, columnWidth: columnWidth).map(item)
    let first = max(0, Int(floor(rect.minX / columnWidth))), last = min(data.columns.count - 1, Int(floor(rect.maxX / columnWidth)))
    if first <= last { for column in first...last { result.append(grid(column)) } }
    return result
  }

  override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
    items.indices.contains(indexPath.item) ? item(indexPath.item) : nil
  }

  override func layoutAttributesForDecorationView(ofKind elementKind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
    elementKind == NeoGuideGridView.kind && data.columns.indices.contains(indexPath.item) ? grid(indexPath.item) : nil
  }

  override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { false }
}

/// The guide's scroller. The fixed station header row, the time column and
/// their corner live inside it and are re-pinned to the visible origin in
/// layoutSubviews, which UIKit runs for every content offset change.
final class NeoGuideCollectionView: UICollectionView, NeoShellSwipePassing {
  static let edgeWidth: CGFloat = 24
  let corner = UIView(), channelStrip = UIView(), timescale = UIView(), nowLine = UIView()
  var menuSwipeAvailable: () -> Bool = { false }

  // Only a fresh drag can grant bounce. Moving away from the starting edge
  // revokes it for the rest of this drag and its deceleration.
  private enum BounceEdge {
    case start, end

    static func at(_ offset: CGFloat, from lower: CGFloat, to upper: CGFloat) -> BounceEdge? {
      guard upper > lower else { return nil }
      if offset <= lower { return .start }
      if offset >= upper { return .end }
      return nil
    }
  }
  private var horizontalEdge: BounceEdge?
  private var verticalEdge: BounceEdge?

  func updateBounce(beginningDrag: Bool) {
    guard beginningDrag || horizontalEdge != nil || verticalEdge != nil else { return }
    let inset = adjustedContentInset
    let x = BounceEdge.at(contentOffset.x, from: -inset.left,
      to: contentSize.width + inset.right - bounds.width)
    let y = BounceEdge.at(contentOffset.y, from: -inset.top,
      to: contentSize.height + inset.bottom - bounds.height)
    if beginningDrag {
      horizontalEdge = x
      verticalEdge = y
    } else {
      if x != horizontalEdge { horizontalEdge = nil }
      if y != verticalEdge { verticalEdge = nil }
    }
    let horizontal = horizontalEdge != nil, vertical = verticalEdge != nil
    if bouncesHorizontally != horizontal { bouncesHorizontally = horizontal }
    if bouncesVertically != vertical { bouncesVertically = vertical }
  }

#if targetEnvironment(simulator)
  static func smokeEdgeBounce() -> Bool {
    let layout = NeoGuideLayout()
    let grid = NeoGuideCollectionView(layout: layout)
    grid.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
    grid.contentInset = UIEdgeInsets(top: 48, left: 40, bottom: 0, right: 0)
    layout.update(NeoGuideLayoutData(placements: [], columns: [], columnTallest: [],
      contentSize: CGSize(width: 920, height: 1440)), columnWidth: 100, hourHeight: 120)
    grid.layoutIfNeeded()
    grid.contentSize = layout.collectionViewContentSize
    func check(_ x: CGFloat, _ y: CGFloat, begin: Bool, horizontal: Bool, vertical: Bool) -> Bool {
      grid.contentOffset = CGPoint(x: x, y: y)
      grid.updateBounce(beginningDrag: begin)
      return grid.bouncesHorizontally == horizontal && grid.bouncesVertically == vertical
    }
    return check(100, 100, begin: true, horizontal: false, vertical: false)
      && check(600, 200, begin: false, horizontal: false, vertical: false)
      && check(600, 200, begin: true, horizontal: true, vertical: false)
      && check(600, 960, begin: false, horizontal: true, vertical: false)
      && check(600, 960, begin: true, horizontal: true, vertical: true)
      && check(500, 960, begin: false, horizontal: false, vertical: true)
      && check(-40, -48, begin: false, horizontal: false, vertical: false)
      && check(-40, -48, begin: true, horizontal: true, vertical: true)
  }
#endif

  init(layout: NeoGuideLayout) {
    super.init(frame: .zero, collectionViewLayout: layout)
    contentInsetAdjustmentBehavior = .never
    isDirectionalLockEnabled = false
    nowLine.backgroundColor = NeoGuideStyle.reserveRed
    nowLine.isUserInteractionEnabled = false
    nowLine.layer.zPosition = 4
    timescale.layer.zPosition = 15; channelStrip.layer.zPosition = 20; corner.layer.zPosition = 25
    timescale.isUserInteractionEnabled = false
    corner.isUserInteractionEnabled = false
    [nowLine, timescale, channelStrip, corner].forEach(addSubview)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func layoutSubviews() {
    super.layoutSubviews()
    pinOverlays()
  }

  func pinOverlays() {
    corner.frame.origin = bounds.origin
    channelStrip.frame.origin = CGPoint(x: 0, y: bounds.minY)
    timescale.frame.origin = CGPoint(x: bounds.minX, y: 0)
  }

  /// Spec: the drawer swipe starts only from the narrow left screen edge,
  /// whatever the scroll position; elsewhere the guide scrolls (and bounces).
  func acceptsShellSwipe(at point: CGPoint) -> Bool {
    point.x - bounds.minX <= Self.edgeWidth
  }

  override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
    if recognizer === panGestureRecognizer, menuSwipeAvailable() {
      let velocity = panGestureRecognizer.velocity(in: self)
      if velocity.x > 0, abs(velocity.x) >= abs(velocity.y) {
        let location = panGestureRecognizer.location(in: self), translation = panGestureRecognizer.translation(in: self)
        if acceptsShellSwipe(at: CGPoint(x: location.x - translation.x, y: location.y - translation.y)) { return false }
      }
    }
    return super.gestureRecognizerShouldBegin(recognizer)
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    // Cells can sit after the fixed headers in subview order; the headers win.
    for overlay in [corner, channelStrip, timescale] where !overlay.isHidden && overlay.frame.contains(point) {
      return overlay.hitTest(convert(point, to: overlay), with: event) ?? self
    }
    return super.hitTest(point, with: event)
  }
}

private final class NeoGuideProgramContent: UIView {
  var text: NSAttributedString?
  var inset: CGFloat = 1
  var note: String?
  override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = false; backgroundColor = .clear; contentMode = .redraw; isUserInteractionEnabled = false
  }
  required init?(coder: NSCoder) { fatalError() }
  override func draw(_ rect: CGRect) {
    let width = max(0, bounds.width - inset * 2)
    text?.draw(with: CGRect(x: inset, y: inset, width: width, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin], context: nil)
    guard let note else { return }
    // styles.css .guide-program[data-reserve-note]::after
    let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingTail
    paragraph.minimumLineHeight = 9.6; paragraph.maximumLineHeight = 9.6
    let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 8, weight: .semibold),
      .foregroundColor: UIColor.white, .paragraphStyle: paragraph]
    let textWidth = ceil((note as NSString).size(withAttributes: attributes).width)
    let badgeWidth = min(textWidth + 6, max(0, width - 4))
    let badge = CGRect(x: bounds.width - inset - 1 - badgeWidth, y: inset + 1, width: badgeWidth, height: 11.6)
    UIColor.black.withAlphaComponent(0.72).setFill()
    UIBezierPath(roundedRect: badge, cornerRadius: 2).fill()
    (note as NSString).draw(with: CGRect(x: badge.minX + 3, y: badge.minY + 1, width: max(0, badgeWidth - 6), height: 9.6),
      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes, context: nil)
  }
}

final class NeoGuideProgramCell: UICollectionViewCell {
  private let content = NeoGuideProgramContent()
  private let dashed = CAShapeLayer()

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = true
    contentView.addSubview(content)
    dashed.fillColor = UIColor.clear.cgColor
    dashed.strokeColor = NeoGuideStyle.reserveRed.cgColor
    dashed.lineWidth = 4; dashed.lineDashPattern = [7, 4]
    dashed.isHidden = true
    layer.addSublayer(dashed)
    isAccessibilityElement = true; accessibilityTraits = .button
  }
  required init?(coder: NSCoder) { fatalError() }

  /// GuideDomRenderer element + styles.css dark guide rules.
  func configure(_ program: NeoScheduledProgram, palette: NeoGuidePalette, reserve: NeoGuideReserveState?, genreHidden: Bool,
    fontSize: CGFloat, showNote: Bool) {
    let genre = program.genre1 ?? program.genre2 ?? program.genre3
    var background = palette.genreColor(genre), foreground = palette.programText
    var borderColor = palette.programBorder, borderWidth: CGFloat = 1, isDashed = false
    if genreHidden { background = palette.hiddenBackground; foreground = palette.hiddenText }
    switch reserve?.kind {
    case .normal?: borderColor = NeoGuideStyle.reserveRed; borderWidth = 4
    case .conflict?:
      background = palette.conflictBackground; foreground = palette.conflictText; borderWidth = 4; isDashed = true
    case .skip?, .overlap?: background = palette.skipBackground; foreground = palette.skipText
    case nil: break
    }
    backgroundColor = background
    layer.borderColor = borderColor.cgColor
    layer.borderWidth = isDashed ? 0 : borderWidth
    dashed.isHidden = !isDashed
    let time = NeoGuideTime.time(program.startAt)
    content.text = Self.text(program, time: time, color: foreground, fontSize: fontSize,
      strike: reserve?.kind == .overlap, capacity: bounds.size)
    content.inset = borderWidth
    content.note = showNote ? reserve?.note : nil
    content.setNeedsDisplay()
    accessibilityLabel = "\(time) \(program.name)"
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    content.frame = contentView.bounds
    if !dashed.isHidden {
      CATransaction.begin(); CATransaction.setDisableActions(true)
      dashed.frame = bounds
      dashed.path = UIBezierPath(rect: bounds.insetBy(dx: 2, dy: 2)).cgPath
      CATransaction.commit()
    }
  }

  private static func text(_ program: NeoScheduledProgram, time: String, color: UIColor, fontSize: CGFloat,
    strike: Bool, capacity: CGSize) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byWordWrapping
    var bold: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: fontSize, weight: .bold),
      .foregroundColor: color, .paragraphStyle: paragraph]
    if strike { bold[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
    var regular = bold; regular[.font] = UIFont.systemFont(ofSize: fontSize)
    let value = NSMutableAttributedString(string: program.name + "\n" + time, attributes: bold)
    if let description = program.description {
      // Only the part that can be visible needs text layout.
      let limit = max(40, Int((capacity.width / max(1, fontSize)) * (capacity.height / max(1, fontSize)) * 1.3) + 20)
      value.append(NSAttributedString(string: "\n" + String(description.prefix(limit)), attributes: regular))
    }
    return value
  }
}

/// GuideChannelHeader: logo, wave label and the full-width station name.
final class NeoGuideChannelHeader: UIControl {
  private let logo = NeoThumbnail()
  private let type = UILabel()
  private let name = NeoMarqueeTitle()
  private let left = CALayer(), right = CALayer()
  private let size: NeoGuideSize

  init(channel: NeoLiveChannel, size: NeoGuideSize, palette: NeoGuidePalette, logoURL: URL?) {
    self.size = size
    super.init(frame: .zero)
    backgroundColor = palette.headerBackground
    logo.backgroundColor = .clear; logo.contentMode = .scaleAspectFit; logo.isUserInteractionEnabled = false
    logo.load(logoURL)
    type.text = channel.waveLabel
    type.font = .systemFont(ofSize: 12, weight: .bold); type.textColor = palette.headerText; type.textAlignment = .right
    name.text = Self.fullWidth(channel.name)
    name.font = .systemFont(ofSize: CGFloat(size.channelFontsize), weight: .bold); name.textColor = palette.headerText
    name.fixedTravelDuration = 4
    name.allowsAnimation = false
    name.isAccessibilityElement = false
    [logo, type, name].forEach { $0.isUserInteractionEnabled = false; addSubview($0) }
    left.backgroundColor = palette.headerBorder.cgColor; right.backgroundColor = palette.headerBorder.cgColor
    layer.addSublayer(left); layer.addSublayer(right)
    accessibilityLabel = "\(channel.name)の視聴設定を開く"; accessibilityTraits = .button
  }
  required init?(coder: NSCoder) { fatalError() }

  /// core/guide/channels guideChannelDisplayName: ASCII letters/digits to full width.
  static func fullWidth(_ text: String) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
      let value = scalar.value
      let alnum = (0x30...0x39).contains(value) || (0x41...0x5a).contains(value) || (0x61...0x7a).contains(value)
      return alnum ? Unicode.Scalar(value + 0xfee0) ?? scalar : scalar
    }))
  }

  override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.8 : 1 } }

  override func layoutSubviews() {
    super.layoutSubviews()
    let width = bounds.width
    logo.frame = CGRect(x: 6, y: 2, width: 40, height: 30)
    type.frame = CGRect(x: 50, y: 2, width: max(0, width - 56), height: 30)
    let lineHeight = ceil(CGFloat(size.channelFontsize) * 1.15)
    name.frame = CGRect(x: 6, y: 35, width: max(0, width - 12), height: lineHeight)
    left.frame = CGRect(x: 0, y: 0, width: 1, height: bounds.height)
    right.frame = CGRect(x: width - 1, y: 0, width: 1, height: bounds.height)
  }

  var allowsNameAnimation: Bool {
    get { name.allowsAnimation }
    set { name.allowsAnimation = newValue }
  }
}

/// GuideDateHeader (1局表示).
final class NeoGuideDateHeader: UIView {
  private let label = UILabel()
  private let left = CALayer(), right = CALayer()
  init(text: String, size: NeoGuideSize, palette: NeoGuidePalette) {
    super.init(frame: .zero)
    backgroundColor = palette.headerBackground
    label.text = text; label.textAlignment = .center; label.textColor = palette.headerText
    label.font = .systemFont(ofSize: CGFloat(size.channelFontsize), weight: .bold)
    addSubview(label)
    left.backgroundColor = palette.headerBorder.cgColor; right.backgroundColor = palette.headerBorder.cgColor
    layer.addSublayer(left); layer.addSublayer(right)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() {
    super.layoutSubviews()
    label.frame = bounds
    left.frame = CGRect(x: 0, y: 0, width: 1, height: bounds.height)
    right.frame = CGRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height)
  }
}

/// One hour of the time column.
final class NeoGuideHourView: UIView {
  private let label = UILabel(), line = CALayer()
  init(hour: Int, size: NeoGuideSize) {
    super.init(frame: .zero)
    backgroundColor = NeoGuideStyle.hex(NeoGuideStyle.hourColors[hour])
    label.text = String(hour); label.textAlignment = .center
    label.textColor = NeoGuideStyle.hourTextColors[hour]
    label.font = .systemFont(ofSize: CGFloat(size.timescaleFontsize), weight: .bold)
    addSubview(label)
    line.backgroundColor = NeoGuideStyle.hourBorder.cgColor
    layer.addSublayer(line)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() {
    super.layoutSubviews()
    label.frame = CGRect(x: 0, y: 8, width: bounds.width, height: ceil(label.font.pointSize * 1.1))
    line.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
  }
}

/// MUI small outlined TextField with a search adornment and clear button
/// (GuideChannelFilterInput).
final class NeoGuideFilterField: UIView, UITextFieldDelegate {
  let field = UITextField()
  private let icon = UIImageView(image: NeoIcon.image("SearchOutlined"))
  private lazy var clear = NeoStyle.iconButton("Close", label: "放送局の絞り込みをクリア") { [weak self] in
    self?.field.text = ""; self?.changed()
  }
  var onChange: ((String) -> Void)?
  var onClose: (() -> Void)?

  init() {
    super.init(frame: .zero)
    layer.cornerRadius = 4; layer.borderWidth = 1; layer.borderColor = UIColor.white.withAlphaComponent(0.23).cgColor
    icon.tintColor = NeoStyle.muted; icon.contentMode = .scaleAspectFit
    field.textColor = .white; field.font = .systemFont(ofSize: 16); field.tintColor = NeoStyle.accent
    field.attributedPlaceholder = NSAttributedString(string: "放送局を絞り込み",
      attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.5)])
    field.accessibilityLabel = "放送局を絞り込み"
    field.autocorrectionType = .no; field.autocapitalizationType = .none; field.returnKeyType = .done
    field.delegate = self
    field.addAction(UIAction { [weak self] _ in self?.changed() }, for: .editingChanged)
    field.addAction(UIAction { [weak self] _ in self?.layer.borderColor = NeoStyle.accent.cgColor; self?.layer.borderWidth = 2 }, for: .editingDidBegin)
    field.addAction(UIAction { [weak self] _ in
      self?.layer.borderColor = UIColor.white.withAlphaComponent(0.23).cgColor; self?.layer.borderWidth = 1
    }, for: .editingDidEnd)
    clear.tintColor = NeoStyle.muted
    [icon, field, clear].forEach(addSubview)
    updateClear()
  }
  required init?(coder: NSCoder) { fatalError() }

  var text: String {
    get { field.text ?? "" }
    set { field.text = newValue; updateClear() }
  }
  private func changed() { updateClear(); onChange?(text) }
  private func updateClear() { clear.isHidden = text.isEmpty }
  func textFieldShouldReturn(_ textField: UITextField) -> Bool { textField.resignFirstResponder(); onClose?(); return true }

  override func layoutSubviews() {
    super.layoutSubviews()
    icon.frame = CGRect(x: 12, y: (bounds.height - 20) / 2, width: 20, height: 20)
    clear.frame = CGRect(x: bounds.width - 38, y: (bounds.height - 34) / 2, width: 34, height: 34)
    field.frame = CGRect(x: 40, y: 0, width: max(0, bounds.width - 40 - (clear.isHidden ? 12 : 40)), height: bounds.height)
  }
}

/// A lightweight anchored (Popover/Menu) or centered (Dialog) surface.
final class NeoGuidePanel: UIView {
  enum Placement { case anchored(UIView), centered }
  private let backdrop = UIControl()
  let surface = UIView()
  private let placement: Placement
  private let contentSize: (CGFloat) -> CGSize
  var onDismiss: (() -> Void)?
  /// Lays out the content after the surface is sized.
  var layoutContent: ((CGRect) -> Void)?

  init(content: UIView, placement: Placement, dimmed: Bool, size: @escaping (CGFloat) -> CGSize) {
    self.placement = placement; contentSize = size
    super.init(frame: .zero)
    backdrop.backgroundColor = dimmed ? UIColor.black.withAlphaComponent(0.5) : .clear
    backdrop.addAction(UIAction { [weak self] _ in self?.dismiss() }, for: .touchUpInside)
    surface.layer.cornerRadius = 4
    surface.layer.shadowColor = UIColor.black.cgColor
    if case .centered = placement {
      // GuidePage day Dialog: programDialogPaper (dialogSurfacePaper) with a 4px radius.
      surface.backgroundColor = NeoStyle.paper
      surface.layer.borderWidth = 1; surface.layer.borderColor = NeoStyle.border.cgColor
      surface.layer.shadowOpacity = 0.35; surface.layer.shadowRadius = 28; surface.layer.shadowOffset = CGSize(width: 0, height: 16)
    } else {
      // MUI Menu / Popover paper (elevation 8 overlay).
      surface.backgroundColor = NeoStyle.popupPaper
      surface.layer.shadowOpacity = 0.3; surface.layer.shadowRadius = 8; surface.layer.shadowOffset = CGSize(width: 0, height: 4)
    }
    addSubview(backdrop); addSubview(surface); surface.addSubview(content)
    accessibilityViewIsModal = true
    keyboardObserver = NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification,
      object: nil, queue: .main) { [weak self] note in
      guard let self, let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
      keyboardFrame = frame
      UIView.animate(withDuration: 0.25) { self.setNeedsLayout(); self.layoutIfNeeded() }
    }
  }
  deinit { if let keyboardObserver { NotificationCenter.default.removeObserver(keyboardObserver) } }
  private var keyboardObserver: NSObjectProtocol?
  private var keyboardFrame: CGRect = .null
  required init?(coder: NSCoder) { fatalError() }

  func show(in host: UIView) {
    frame = host.bounds; autoresizingMask = [.flexibleWidth, .flexibleHeight]
    host.addSubview(self); setNeedsLayout(); layoutIfNeeded()
    alpha = 0
    // MUI Fade: 225ms enter, 195ms leave.
    UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.225) { self.alpha = 1 }
  }

  func dismiss() {
    guard superview != nil else { return }
    endEditing(true)
    let done = onDismiss; onDismiss = nil
    UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.195, animations: { self.alpha = 0 }) { _ in
      self.removeFromSuperview(); done?()
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    backdrop.frame = bounds
    let size = contentSize(bounds.width)
    switch placement {
    case .anchored(let anchor):
      // MUI Popover: below the anchor, moved to stay on screen and above the keyboard.
      let rect = anchor.convert(anchor.bounds, to: self)
      let keyboardTop = keyboardFrame.isNull ? bounds.height : min(bounds.height, convert(keyboardFrame, from: nil).minY)
      let limit = max(size.height + 12, keyboardTop - 12)
      let x = min(max(12, rect.maxX - size.width), bounds.width - 12 - size.width)
      var y = rect.maxY
      if y + size.height > limit { y = rect.minY - size.height >= 12 ? rect.minY - size.height : limit - size.height }
      surface.frame = CGRect(x: x, y: max(12, y), width: size.width, height: size.height)
    case .centered:
      surface.frame = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }
    surface.subviews.first?.frame = surface.bounds
    layoutContent?(surface.bounds)
  }
}
