import UIKit
import CoreHaptics

// A short impact followed by a quiet, decaying tail; never fired on release.
private final class NeoZoomHaptics {
  static let expansionStyle: UIImpactFeedbackGenerator.FeedbackStyle = .light
  static let originalStyle: UIImpactFeedbackGenerator.FeedbackStyle = .medium
  static let expansionTail = 0.028, originalTail = 0.055
  private var engine: CHHapticEngine?
  private let fallbackLight = UIImpactFeedbackGenerator(style: NeoZoomHaptics.expansionStyle)
  private let fallbackReturn = UIImpactFeedbackGenerator(style: NeoZoomHaptics.originalStyle)
  private(set) var expansionCount = 0, returnCount = 0
  func prepare() {
    fallbackLight.prepare(); fallbackReturn.prepare()
    guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
    do {
      if engine == nil {
        let created = try CHHapticEngine()
        created.playsHapticsOnly = true
        created.isAutoShutdownEnabled = true
        engine = created
      }
      try engine?.start()
    } catch { engine = nil }
  }
  func play(returning: Bool) {
    // Keep the standard UIKit impact strength; Core Haptics adds only the tail.
    if returning { returnCount += 1; fallbackReturn.impactOccurred() }
    else { expansionCount += 1; fallbackLight.impactOccurred() }
    if let engine {
      do {
        let tail = CHHapticEvent(eventType: .hapticContinuous, parameters: [
          CHHapticEventParameter(parameterID: .hapticIntensity, value: returning ? 0.16 : 0.07),
          CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.2),
          CHHapticEventParameter(parameterID: .decayTime, value: returning ? 0.045 : 0.02),
          CHHapticEventParameter(parameterID: .sustained, value: 0)
        ], relativeTime: 0, duration: returning ? Self.originalTail : Self.expansionTail)
        let player = try engine.makePlayer(with: CHHapticPattern(events: [tail], parameters: []))
        try player.start(atTime: CHHapticTimeImmediate)
        return
      } catch { self.engine = nil }
    }
  }
}

private final class NeoPlayerCommentButton: UIButton {
  var onActivate: (() -> Bool)?
  var onSingle: (() -> Void)?, onDouble: (() -> Void)?, onHold: (() -> Void)?
  private var pendingTap: DispatchWorkItem?, holdWork: DispatchWorkItem?
  private var firstUp: TimeInterval?
  private var secondTap = false, didTriggerLongPress = false
  private let doubleInterval: TimeInterval = 0.18

  override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
    guard super.beginTracking(touch, with: event) else { return false }
    beginPress(at: touch.timestamp)
    return true
  }
  private func beginPress(at now: TimeInterval) {
    secondTap = firstUp.map { now - $0 <= doubleInterval } ?? false
    if secondTap { clearPendingTap() }
    else if pendingTap != nil {
      clearPendingTap(); onSingle?()
    }
    didTriggerLongPress = false
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.didTriggerLongPress = true; self.onHold?()
    }
    holdWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
  }
  override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
    defer { super.endTracking(touch, with: event) }
    endPress(inside: touch.map { bounds.contains($0.location(in: self)) } ?? false, at: touch?.timestamp ?? 0)
  }
  private func endPress(inside: Bool, at now: TimeInterval) {
    holdWork?.cancel(); holdWork = nil
    guard inside, !didTriggerLongPress else { secondTap = false; return }
    if secondTap { secondTap = false; onDouble?(); return }
    firstUp = now
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.pendingTap = nil; self.firstUp = nil
      if self.isEnabled { self.onSingle?() }
    }
    pendingTap = work
    DispatchQueue.main.asyncAfter(deadline: .now() + doubleInterval, execute: work)
  }
#if targetEnvironment(simulator)
  static func smokeTapTiming() -> Bool {
    let button = NeoPlayerCommentButton(type: .system)
    var singles = 0, doubles = 0
    button.onSingle = { singles += 1 }; button.onDouble = { doubles += 1 }
    button.beginPress(at: 10); button.endPress(inside: true, at: 10.05)
    let deferred = singles == 0 && button.pendingTap != nil
    // A second press inside the window remains a double tap even when released later.
    button.beginPress(at: 10.20); button.endPress(inside: true, at: 10.40)
    let doubled = singles == 0 && doubles == 1 && button.pendingTap == nil
    button.beginPress(at: 20); button.endPress(inside: true, at: 20.05)
    let work = button.pendingTap
    work?.perform(); work?.cancel()
    return deferred && doubled && singles == 1 && doubles == 1
  }
#endif
  override func cancelTracking(with event: UIEvent?) {
    holdWork?.cancel(); holdWork = nil; secondTap = false; didTriggerLongPress = false
    super.cancelTracking(with: event)
  }
  private func clearPendingTap() {
    pendingTap?.cancel(); pendingTap = nil; firstUp = nil
  }
  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil { clearPendingTap(); holdWork?.cancel(); holdWork = nil }
  }

  override func accessibilityActivate() -> Bool {
    onActivate?() ?? false
  }
}

// UIKit controls stay independent of VLC's drawable and native playback clock.
@objc(NeoPlayerChrome)
final class NeoPlayerChrome: UIView, UITableViewDataSource, UITableViewDelegate, UIGestureRecognizerDelegate {
  @objc let videoView = UIView()
  @objc let header = UIView(), controls = UIView(), centerControls = UIView()
  @objc let statusLabel = NeoStyle.label(size: 12), commentLabel = NeoStyle.label(size: 12)
  @objc let timeLabel = NeoStyle.label(size: 13)
  private let displayedStatus = NeoStyle.label(size: 12)
  private let transientNotice = NeoStyle.label(size: 12)
  private var noticeExpiry: DispatchWorkItem?
  private var activeIssues = Set<String>()
  private var pendingNotices: [(source: String, message: String)] = []
  private var playbackFailure: String?
  private var recoveryMessage: String?
  private var bufferProgress: Float?
  private var loadingMessage: String?
  private let loadingButton = UIButton(type: .custom)
  private let loadingSpinner = UIActivityIndicatorView(style: .large)
  private var pipShowing = false
  private var previewTime: Int64?
  private var downloadedRanges: [[NSNumber]] = []
  @objc let timeline: UISlider = NeoPlayerSeekSlider()
  @objc let playButton = UIButton(type: .system), pipButton = UIButton(type: .system)
  @objc let subtitleButton = UIButton(type: .system)
  private let commentControl = NeoPlayerCommentButton(type: .system)
  @objc var commentButton: UIButton { commentControl }
  @objc var onAction: ((String) -> Void)?
  @objc private(set) var commentVersion = -1
  @objc private(set) var panelOpen = false
  @objc var autoHide = true
  private let logo = UIImageView(), channel = NeoStyle.label(size: 11), title = NeoStyle.label(size: 15, bold: true)
  @objc var channelArtwork: UIImage? { logo.image }
  private let leftHeader = UIView(), rightHeader = UIView(), videoDim = UIView()
  private let videoTap = UITapGestureRecognizer()
  private let videoDoubleTap = UITapGestureRecognizer()
  private let navigationPan = UIPanGestureRecognizer()
  private let orientationPan = UIPanGestureRecognizer()
  private let minimizePan = UIPanGestureRecognizer()
  private let minimizeButton = UIButton(type: .system)
  @objc var canMinimize = false { didSet { minimizePan.isEnabled = canMinimize; setNeedsLayout() } }
  @objc var miniature = false {
    didSet {
      if miniature {
        finishOrientationTransition()
        if drawerOpen { setDrawer(false) }
        if videoZoom > 1 { videoZoom = 1; videoOffset = .zero; onZoom?(1) }
        [videoView, commentViewport, pipCover].forEach(bringSubviewToFront)
      } else {
        for (index, item) in [videoView, commentViewport, pipCover].enumerated() {
          insertSubview(item, at: index)
        }
      }
      setNeedsLayout()
    }
  }
  private let zoomPinch = UIPinchGestureRecognizer()
  private let zoomPan = UIPanGestureRecognizer()
  private let zoomBadge = NeoStyle.label(size: 15)
  private var zoomExpiry: DispatchWorkItem?
  @objc private(set) var videoZoom: CGFloat = 1
  @objc private(set) var videoOffset = CGPoint.zero
  @objc private(set) var normalVideoFrame = CGRect.zero
  @objc let commentViewport = UIView()
  private var playbackFrame: CGRect {
    isWide ? CGRect(x: 0, y: 0, width: panelOpen ? panel.frame.minX : bounds.width, height: bounds.height) : normalVideoFrame
  }
  @objc var videoAspectRatio: CGFloat = 16/9
  private var zoomDragging = false, zoomPanStart = CGPoint.zero
  @objc var onZoom: ((CGFloat) -> Void)?
  @objc var onVideoLayout: (() -> Void)?
  private var pinchDistance: CGFloat = 0, pinchGain: CGFloat = 0, pinching = false
  private var pinchExpanded = false, pinchOriginal = false
  private let zoomHaptics = NeoZoomHaptics()
  private var orientationProgress: CGFloat = 0
  private var orientationDragging = false, orientationPending = false, orientationWasWide = false
  private var orientationDistance: CGFloat = 1, orientationScale: CGFloat = 1, orientationTranslation: CGFloat = 0
  private var orientationPreviewRaised = false
  private var orientationCompletion: DispatchWorkItem?
  private var navigationStart = CGPoint.zero, navigationAction: NeoSwipeAction?
  private weak var navigationScroll: UIScrollView?
  private var navigationScrollEnabled = false
  private var settingsCategory = "general"
  private weak var commentOverlay: NeoCommentOverlay?
  private var subtitleTracks: [[String: Any]] = []
  private var audioLabels: [String] = [], selectedAudio = -1, audioBusy = false
  private let commentToggle = UISwitch(), commentSize = UISlider(), commentOpacity = UISlider()
  private let commentSizeLabel = NeoStyle.label(), commentOpacityLabel = NeoStyle.label()
  private let commentStatus = NeoStyle.label(size: 12, muted: true), commentStats = NeoStyle.label(size: 12, muted: true)
  private let commentTracks = UIStackView()
  private var commentTrackKey = "", subtitleKey = ""
  private var hudVisible = true
  private let pipCover = UIView(), pipMessage = NeoStyle.label("ピクチャインピクチャで視聴中", size: 16)
  private var isWide: Bool { bounds.width > bounds.height }
  private var panelVisible: Bool { !isWide || panelOpen }
  private let menuButton = UIButton(type: .system), backButton = UIButton(type: .system)
  private let infoButton = UIButton(type: .system), settingsButton = UIButton(type: .system)
  private let rotationButton = UIButton(type: .system), reloadButton = UIButton(type: .system), ruleButton = UIButton(type: .system)
  private let timeButton = UIButton(type: .custom)
  private var jumps: [UIButton] = []
  private let panel = UIView(), panelHeader = UIView(), panelTitle = NeoStyle.label(size: 16, bold: true)
  private let panelClose = UIButton(type: .system), panelTabs = UIView(), panelTabDivider = UIView()
  private let settingsTabs = UIView(), settingsTabDivider = UIView()
  private var categoryButtons: [UIButton] = [], categoryDividers: [UIView] = []
  private let scroll = UIScrollView(), stack = UIStackView()
  private let commentList = UITableView(frame: .zero, style: .plain), followButton = UIButton(type: .system)
  private var tabButtons: [NeoPlayerPanelTab] = [], tab = "program", followsComments = true, lastCommentIndex = -1
  private var comments: [(id: Int, time: Double, text: String, postedAt: Double?)] = []
  private var commentPosition = 0.0
  private var usesARIBToggle: Bool { isLive || context["videoFileType"] as? String == "ts" }
  private let liveCommentDate = { let value = DateFormatter(); value.locale = Locale(identifier:"ja_JP"); value.timeZone = .autoupdatingCurrent; value.dateFormat = "HH:mm:ss"; return value }()
  private var context: [String: Any] = [:], api: NeoAPI?, recording: NeoRecording?
  private var isLive: Bool { context["live"] as? Bool == true }
  private var records: [NeoRecording] = [], rulesLoaded = false, ruleHeading = "関連する録画", ruleError: String?
  private var task: Task<Void, Never>?, relatedTask: Task<Void, Never>?, logoTask: URLSessionDataTask?
  private var popup: NeoAnchoredMenu?, remainingTime = false, current: Int64 = 0, duration: Int64 = 0
  private var cacheSeconds: Int { get { NeoViewingPreferences.networkSeconds } set { NeoViewingPreferences.networkSeconds = newValue } }
  private var speed: Float = 1
  private let drawer = NeoSidebar(), drawerDim = UIButton(type: .custom)
  private var drawerOpen = false, drawerDragging = false, drawerStart: CGFloat = 0
  private var diagnostic = "", commentDiagnostic = ""
  private var comparisonMode = false
#if targetEnvironment(simulator)
  func comparisonControlsSealed() -> Bool {
    comparisonMode && [menuButton, pipButton, subtitleButton, commentButton, ruleButton, reloadButton].allSatisfy { !$0.isEnabled }
      && playButton.isEnabled && backButton.isEnabled && rotationButton.isEnabled
      && !zoomPinch.isEnabled && !orientationPan.isEnabled && !navigationPan.isEnabled
  }
  @objc func connectedControlsAvailable() -> Bool {
    !comparisonMode && [menuButton,subtitleButton,commentButton,ruleButton,reloadButton].allSatisfy(\.isEnabled)
      && zoomPinch.isEnabled && orientationPan.isEnabled && navigationPan.isEnabled
  }
#endif
  // Keep the production chrome; only connections outside the engine experiment
  // are disabled. Ordinary VLC playback never enables this mode.
  func configureEngineComparison() {
    comparisonMode = true
    for button in [menuButton, pipButton, subtitleButton, commentButton, ruleButton, reloadButton] {
      button.isEnabled = false; button.alpha = 0.35
    }
    for button in tabButtons.dropFirst().dropLast() { button.isEnabled = false; button.alpha = 0.35 }
    for button in categoryButtons.dropFirst() { button.isEnabled = false; button.alpha = 0.35 }
    navigationPan.isEnabled = false; orientationPan.isEnabled = false
    zoomPinch.isEnabled = false; zoomPan.isEnabled = false
    renderPanel()
  }
#if targetEnvironment(simulator)
  @objc var transientNoticeVisible: Bool { !transientNotice.isHidden }
  @objc func smokePressRotation() { rotationButton.sendActions(for: .touchUpInside) }
  @objc func smokeOrientationSwipe() {
    updateOrientation(state: .began, translation: 0)
    let translation = (orientationWasWide ? 1 : -1) * orientationDistance * 1.2
    updateOrientation(state: .changed, translation: translation)
    updateOrientation(state: .ended, translation: translation)
  }
  private var smokeSafeArea: UIEdgeInsets?
#endif
  override var safeAreaInsets: UIEdgeInsets {
#if targetEnvironment(simulator)
    if let smokeSafeArea { return smokeSafeArea }
#endif
    if let rotationInsets { return rotationInsets }
    return super.safeAreaInsets
  }
  private var rotationInsets: UIEdgeInsets?
  @objc func holdRotationInsets(_ insets: UIEdgeInsets) { rotationInsets = insets }
  @objc func releaseRotationInsets() { rotationInsets = nil }

  @objc(initWithTitle:)
  init(title: String) {
    super.init(frame: .zero); backgroundColor = .black; videoView.backgroundColor = .black
    videoView.clipsToBounds = true
    self.title.text = title; self.title.lineBreakMode = .byTruncatingTail
    channel.textColor = NeoStyle.muted; logo.contentMode = .scaleAspectFit
    commentViewport.isUserInteractionEnabled = false
    [videoView, commentViewport, pipCover, videoDim, header, controls, centerControls, panel, loadingButton, displayedStatus, transientNotice, zoomBadge, drawerDim, drawer].forEach(addSubview)
    zoomBadge.backgroundColor = UIColor.black.withAlphaComponent(0.6)
    zoomBadge.textColor = .white; zoomBadge.textAlignment = .center
    zoomBadge.clipsToBounds = true
    zoomBadge.layer.borderColor = UIColor.white.withAlphaComponent(0.8).cgColor; zoomBadge.layer.borderWidth = 1
    zoomBadge.adjustsFontSizeToFitWidth = true; zoomBadge.minimumScaleFactor = 0.65
    zoomBadge.isHidden = true; zoomBadge.isUserInteractionEnabled = false
    zoomBadge.accessibilityIdentifier = "player-zoom-badge"
    header.addSubview(leftHeader); header.addSubview(rightHeader)
    [menuButton, backButton, logo, channel, self.title].forEach(leftHeader.addSubview)
    [infoButton, pipButton, commentButton, settingsButton].forEach(rightHeader.addSubview)
    [timeButton, timeline, rotationButton, reloadButton, ruleButton, subtitleButton].forEach(controls.addSubview)
    timeButton.addSubview(timeLabel); timeButton.accessibilityLabel = "再生時間表示を切り替える"
    timeButton.addAction(UIAction { [weak self] _ in
      guard let self else { return }; self.onAction?("interaction")
      if self.isLive { self.onAction?("live-edge") } else { self.remainingTime.toggle(); self.updateTime() }
    }, for: .touchUpInside)
    leftHeader.addSubview(minimizeButton)
    configure(minimizeButton, symbol: "chevron.down", label: "ミニプレイヤーに縮小", action: "minimize")
    minimizeButton.setImage(fittedSymbol("chevron.down"), for: .normal)
    minimizePan.addTarget(self, action: #selector(dragToMinimize))
    minimizePan.delegate = self; minimizePan.maximumNumberOfTouches = 1; minimizePan.isEnabled = false
    addGestureRecognizer(minimizePan)
    configure(menuButton, icon: "Menu", label: "サイドメニュー", action: "menu")
    configure(backButton, icon: "ArrowBack", label: "録画詳細へ戻る", action: "back")
    configure(infoButton, icon: "InfoOutlined", label: "番組情報", action: "program")
    configure(pipButton, symbol: "pip.enter", label: "コメント付きPiP", action: "pip")
    pipButton.setImage(fittedSymbol("pip.enter"), for: .normal)
    configureCommentButton()
    configure(settingsButton, icon: "SettingsOutlined", label: "プレイヤー設定", action: "settings")
    configure(rotationButton, icon: "ScreenRotationRounded", label: "画面の向きを切り替えて固定", action: "rotate")
    rotationButton.setImage(playerIcon("ScreenRotationRounded", side: 32), for: .normal)
    configure(reloadButton, icon: "Refresh", label: "再読み込み", action: "reload")
    configure(ruleButton, icon: "RuleOutlined", label: "ルール・関連録画", action: "rules")
    configure(subtitleButton, icon: "SubtitlesOutlined", label: "字幕", action: "subtitles")
    for offset in [-30, -10, 10, 30] {
      let button = UIButton(type: .system)
      configure(button, symbol: "\(offset < 0 ? "gobackward" : "goforward").\(abs(offset))",
        label: "\(abs(offset))秒\(offset < 0 ? "戻す" : "送る")", action: "jump:\(offset)")
      jumps.append(button); centerControls.addSubview(button)
    }
    configure(playButton, icon: "Pause", label: "再生・一時停止", action: "play")
    playButton.setImage(playerIcon("Pause", side: 60), for: .normal)
    ([playButton, menuButton, backButton, infoButton, pipButton, commentButton, settingsButton,
      rotationButton, reloadButton, ruleButton, subtitleButton] + jumps).forEach { button in
      button.backgroundColor = .clear
      button.layer.shadowColor = UIColor.black.cgColor; button.layer.shadowOpacity = 0.7
      button.layer.shadowRadius = 2; button.layer.shadowOffset = .zero
    }
    timeLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
    timeLabel.textAlignment = .center; timeButton.backgroundColor = UIColor(white: 0.32, alpha: 0.8)
    timeButton.layer.cornerRadius = 12
    videoDim.backgroundColor = .black.withAlphaComponent(0.18); videoDim.isUserInteractionEnabled = false
    pipCover.backgroundColor = .black; pipCover.isHidden = true; pipCover.isUserInteractionEnabled = false
    pipMessage.textAlignment = .center; pipMessage.numberOfLines = 0; pipCover.addSubview(pipMessage)
    commentTracks.axis = .vertical; commentTracks.spacing = 6
    commentSize.minimumValue = 0.5; commentSize.maximumValue = 2
    commentOpacity.minimumValue = 0; commentOpacity.maximumValue = 1
    commentToggle.onTintColor = NeoStyle.accent
    [commentSize, commentOpacity].forEach { $0.tintColor = NeoStyle.accent }
    commentToggle.addAction(UIAction { [weak self] _ in guard let self else { return }; self.onAction?("interaction"); self.commentOverlay?.enabled = self.commentToggle.isOn }, for: .valueChanged)
    commentSize.addAction(UIAction { [weak self] _ in guard let self else { return }; self.onAction?("interaction"); self.commentOverlay?.setSize(Double(self.commentSize.value)) }, for: .valueChanged)
    commentOpacity.addAction(UIAction { [weak self] _ in guard let self else { return }; self.onAction?("interaction"); self.commentOverlay?.setOpacity(self.commentOpacity.value) }, for: .valueChanged)
    centerControls.addSubview(playButton)
    timeline.minimumTrackTintColor = NeoStyle.accent; timeline.maximumTrackTintColor = .clear
    timeline.accessibilityLabel = "再生位置"
    timeline.addAction(UIAction { [weak self] _ in
      guard let self else { return }; self.previewTime = self.current
      self.onAction?("scrub-begin")
    }, for: .touchDown)
    timeline.addAction(UIAction { [weak self] _ in
      guard let self else { return }; self.previewTime = Int64(Double(self.timeline.value) * Double(self.duration)); self.updateTime()
    }, for: .valueChanged)
    timeline.addAction(UIAction { [weak self] _ in self?.onAction?("scrub-end") }, for: [.touchUpInside, .touchUpOutside])
    timeline.addAction(UIAction { [weak self] _ in self?.onAction?("scrub-cancel") }, for: .touchCancel)
    panel.backgroundColor = NeoStyle.paper; panel.clipsToBounds = true; panel.isHidden = true
    [panelHeader, settingsTabs, scroll, commentList, panelTabs, followButton].forEach(panel.addSubview)
    panelTabDivider.backgroundColor = NeoStyle.border; panelTabs.addSubview(panelTabDivider)
    panelHeader.addSubview(panelTitle); panelHeader.addSubview(panelClose)
    configure(panelClose, icon: "Close", label: "パネルを閉じる", action: "panel-close")
    settingsTabDivider.backgroundColor = NeoStyle.border; settingsTabs.addSubview(settingsTabDivider)
    for (id, label) in [("general", "全般"), ("comments", "コメント"), ("subtitles", "字幕/音声")] {
      let button = NeoStyle.button(label) { [weak self] in self?.showSettings(id) }
      button.titleLabel?.adjustsFontSizeToFitWidth = true
      button.titleLabel?.minimumScaleFactor = 0.8
      button.accessibilityIdentifier = "player-settings-" + id
      settingsTabs.addSubview(button); categoryButtons.append(button)
    }
    for _ in 0..<2 { let divider = UIView(); divider.backgroundColor = NeoStyle.border; settingsTabs.addSubview(divider); categoryDividers.append(divider) }
    stack.axis = .vertical; stack.spacing = 12; stack.translatesAutoresizingMaskIntoConstraints = false; scroll.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -14),
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 14),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -14),
      stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -28)])
    commentList.backgroundColor = NeoStyle.paper; commentList.separatorColor = NeoStyle.border
    commentList.dataSource = self; commentList.delegate = self; commentList.rowHeight = UITableView.automaticDimension
    commentList.estimatedRowHeight = 52; commentList.register(UITableViewCell.self, forCellReuseIdentifier: "comment")
    followButton.setTitle("現在のコメントへ戻る", for: .normal); followButton.tintColor = NeoStyle.accent
    followButton.addAction(UIAction { [weak self] _ in self?.setCommentFollowing(true) }, for: .touchUpInside)
    for (id, label, icon) in [("program", "番組情報", "InfoOutlined"), ("rules", "ルール", "RuleOutlined"),
      ("comments", "コメント", "ChatBubbleOutlineOutlined"), ("settings", "設定", "SettingsOutlined")] {
      let b = NeoPlayerPanelTab(label: label, icon: icon)
      b.addAction(UIAction { [weak self] _ in
        if id == "settings" { self?.showSettings("general") } else { self?.selectPanel(id, toggle: false) }
      }, for: .touchUpInside)
      panelTabs.addSubview(b); tabButtons.append(b)
    }
    drawer.backgroundColor = NeoStyle.paper; drawerDim.backgroundColor = .black.withAlphaComponent(0.5)
    drawerDim.addAction(UIAction { [weak self] _ in self?.setDrawer(false) }, for: .touchUpInside)
    drawer.onSelect = { [weak self] in self?.onAction?("navigate:\($0)") }
    drawer.isHidden = true; drawerDim.isHidden = true
    let pan = UIPanGestureRecognizer(target: self, action: #selector(dragDrawer)); pan.delegate = self
    drawer.addGestureRecognizer(pan)
    // The HUD and VLC drawable are siblings. Observe their common ancestor so
    // empty HUD regions and VLC/Metal subviews receive the same background tap.
    videoTap.addTarget(self, action: #selector(tapVideo)); videoTap.delegate = self
    videoTap.cancelsTouchesInView = true; addGestureRecognizer(videoTap)
    videoDoubleTap.numberOfTapsRequired = 2
    videoDoubleTap.addTarget(self, action: #selector(doubleTapVideo)); videoDoubleTap.delegate = self
    videoDoubleTap.cancelsTouchesInView = true; addGestureRecognizer(videoDoubleTap)
    videoTap.require(toFail: videoDoubleTap)
    navigationPan.addTarget(self, action: #selector(dragNavigation)); navigationPan.delegate = self
    navigationPan.maximumNumberOfTouches = 1
    addGestureRecognizer(navigationPan); videoTap.require(toFail: navigationPan)
    orientationPan.addTarget(self, action: #selector(dragOrientation)); orientationPan.delegate = self
    orientationPan.maximumNumberOfTouches = 1
    addGestureRecognizer(orientationPan); videoTap.require(toFail: orientationPan)
    videoDoubleTap.require(toFail: navigationPan); videoDoubleTap.require(toFail: orientationPan)
    zoomPinch.addTarget(self, action: #selector(pinchVideo)); zoomPinch.delegate = self
    addGestureRecognizer(zoomPinch)
    zoomPan.addTarget(self, action: #selector(panZoomedVideo)); zoomPan.delegate = self
    zoomPan.maximumNumberOfTouches = 1; addGestureRecognizer(zoomPan)
    videoTap.require(toFail: zoomPan); videoDoubleTap.require(toFail: zoomPan)
    videoTap.require(toFail: zoomPinch); videoDoubleTap.require(toFail: zoomPinch)
    header.backgroundColor = .clear; controls.backgroundColor = .clear
    renderPanel()
    statusLabel.backgroundColor = .clear; statusLabel.numberOfLines = 2; statusLabel.isHidden = true
    statusLabel.layer.shadowColor = UIColor.black.cgColor; statusLabel.layer.shadowOpacity = 1
    statusLabel.layer.shadowRadius = 2; statusLabel.layer.shadowOffset = .zero
    loadingButton.addSubview(loadingSpinner); loadingSpinner.color = .white
    loadingButton.addAction(UIAction { [weak self] _ in self?.perform("play") }, for: .touchUpInside)
    loadingButton.accessibilityIdentifier = "player-loading"
    loadingButton.isHidden = true
    displayedStatus.textAlignment = .center
    displayedStatus.font = .systemFont(ofSize: 14, weight: .medium)
    displayedStatus.numberOfLines = 3; displayedStatus.isHidden = true
    displayedStatus.layer.shadowColor = UIColor.black.cgColor; displayedStatus.layer.shadowOpacity = 1
    displayedStatus.layer.shadowRadius = 2; displayedStatus.layer.shadowOffset = .zero
    transientNotice.textAlignment = .center; transientNotice.numberOfLines = 3; transientNotice.isHidden = true
    transientNotice.layer.shadowColor = UIColor.black.cgColor; transientNotice.layer.shadowOpacity = 1
    transientNotice.layer.shadowRadius = 2; transientNotice.layer.shadowOffset = .zero
  }
  required init?(coder: NSCoder) { fatalError() }
  private func configure(_ button: UIButton, icon: String? = nil, symbol: String? = nil, label: String, action: String) {
    button.setImage(icon.map { NeoIcon.image($0) } ?? symbol.flatMap { UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .bold)) }, for: .normal)
    button.tintColor = .white; button.accessibilityLabel = label; button.accessibilityIdentifier = "player-\(action)"
    button.addAction(UIAction { [weak self] _ in self?.perform(action) }, for: .touchUpInside)
  }
  private func configureCommentButton() {
    commentControl.tintColor = .white
    commentControl.accessibilityLabel = "コメント"
    commentControl.accessibilityIdentifier = "player-comments"
    commentControl.onActivate = { [weak self] in self?.openCommentPanel() ?? false }
    commentControl.accessibilityCustomActions = [
      UIAccessibilityCustomAction(name: "コメントの表示を切り替え") { [weak self] _ in
        self?.toggleCommentDisplay() ?? false
      },
      UIAccessibilityCustomAction(name: "コメント設定を開く") { [weak self] _ in
        self?.openCommentSettings() ?? false
      }
    ]
    updateCommentButton(enabled: NeoViewingPreferences.commentsEnabled)

    commentControl.onSingle = { [weak self] in self?.tapCommentButton() }
    commentControl.onDouble = { [weak self] in self?.doubleTapCommentButton() }
    commentControl.onHold = { [weak self] in self?.openCommentSettings() }
  }
  private func updateCommentButton(enabled: Bool) {
    let value = enabled ? "表示中" : "非表示"
    guard value != commentControl.accessibilityValue else { return }
    commentControl.accessibilityValue = value
    commentControl.setImage(NeoIcon.image(enabled ? "ChatBubbleSymbol" : "ChatBubbleOffSymbol"), for: .normal)
  }
  @discardableResult private func openCommentPanel() -> Bool {
    guard commentControl.isEnabled else { return false }
    onAction?("interaction")
    if !wantsCommentRows { selectPanel("comments", toggle: false) }
    return true
  }
  @discardableResult private func toggleCommentDisplay() -> Bool {
    guard commentControl.isEnabled, let overlay = commentOverlay else { return false }
    onAction?("interaction")
    overlay.enabled.toggle()
    updateCommentButton(enabled: overlay.enabled)
    return true
  }
  @objc private func tapCommentButton() { openCommentPanel() }
  @objc private func doubleTapCommentButton() { toggleCommentDisplay() }
  @discardableResult private func openCommentSettings() -> Bool {
    guard commentControl.isEnabled else { return false }
    perform("comments-settings")
    return true
  }
  private func playerIcon(_ name: String, side: CGFloat) -> UIImage {
    UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
      NeoIcon.image(name).draw(in: CGRect(x: 0, y: 0, width: side, height: side))
    }.withRenderingMode(.alwaysTemplate)
  }
  private func fittedSymbol(_ name: String) -> UIImage? {
    guard let symbol = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)) else { return nil }
    let scale = 24 / max(symbol.size.width, symbol.size.height)
    let size = CGSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
    return UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { _ in
      symbol.withTintColor(.white, renderingMode: .alwaysOriginal).draw(in:
        CGRect(x: (24 - size.width) / 2, y: (24 - size.height) / 2, width: size.width, height: size.height))
    }.withRenderingMode(.alwaysTemplate)
  }
  private func perform(_ action: String) {
    if comparisonMode && ["menu", "pip", "subtitles", "comments-settings", "rules", "reload"].contains(action) { return }
    onAction?("interaction")
    switch action {
    case "program", "rules": selectPanel(action, toggle: true)
    case "settings": showSettings("general")
    case "panel-close": setPanel(false)
    case "menu": setDrawer(!drawerOpen)
    default: onAction?(action)
    }
  }
  @objc func updateStreamQuality(_ mode: Int) { context["streamMode"] = mode; if tab == "settings" { renderPanel() } }
  @objc func configure(_ context: [String: Any]) {
    self.context = context; channel.text = context["channelName"] as? String; updateSubtitleButton(); renderPanel()
    if isLive {
      categoryButtons[2].setTitle("字幕", for:.normal)
      title.text = context["name"] as? String; tabButtons[1].caption.text = "放送局"; tabButtons[1].accessibilityLabel = "放送局"
      tabButtons[1].glyph.image = NeoIcon.image("LiveTvOutlined"); ruleButton.accessibilityLabel = "放送局"
      timeButton.accessibilityLabel = "ライブへ戻る"; updateTime(); setNeedsLayout()
    }
    guard let base = (context["baseURL"] as? String).flatMap(URL.init(string:)) else { return }
    let api = NeoAPI(base: base); self.api = api
    loadLogo(context["channelId"] as? Int ?? 0, api: api)
    guard !isLive, let id = context["id"] as? Int else { return }
    task = Task { [weak self] in
      do {
        let recording = try await api.recording(id); try Task.checkCancellation()
        guard let self else { return }; self.recording = recording
        if self.tab == "program" { self.renderPanel() }
      } catch { /* The detail context is still available if metadata refresh fails. */ }
    }
  }
  private func loadLogo(_ id: Int, api: NeoAPI) {
    guard id > 0 else { return }; logoTask?.cancel()
    logoTask = api.session.dataTask(with: api.url("/channels/\(id)/logo")) { [weak self] data, response, _ in
      guard let data, (response as? HTTPURLResponse)?.statusCode == 200, let image = UIImage(data: data) else { return }
      DispatchQueue.main.async { guard self?.context["channelId"] as? Int == id else { return }; self?.logo.image = image; self?.setNeedsLayout(); if self?.tab == "program" { self?.renderPanel() } }
    }; logoTask?.resume()
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    if miniature {
      videoView.frame = bounds; normalVideoFrame = bounds
      commentViewport.frame = bounds; pipCover.frame = bounds
      onVideoLayout?()
      return
    }
    // Layout uses untransformed geometry; the finger preview is reapplied below.
    orientationViews.forEach { $0.transform = .identity }
    let wide = isWide, safe = safeAreaInsets
    let panelWidth: CGFloat = wide && panelOpen ? min(420, max(230, bounds.width / 3)) : 0
    let videoWidth = bounds.width - panelWidth
    // Keep HUD hit targets inside the safe area, but let the video continue
    // underneath the home indicator instead of reserving a black bottom strip.
    videoView.frame = wide ? CGRect(x: safe.left, y: safe.top, width: max(0, videoWidth - safe.left - (panelOpen ? 0 : safe.right)), height: max(0, bounds.height - safe.top))
      : CGRect(x: 0, y: safe.top, width: videoWidth, height: videoWidth * 9 / 16)
    normalVideoFrame = videoView.frame
    commentViewport.frame = wide ? CGRect(x: 0, y: 0, width: videoWidth, height: bounds.height) : normalVideoFrame
    if videoZoom > 1 { videoView.frame = bounds }
    videoDim.frame = commentViewport.frame; pipCover.frame = videoView.frame
    pipMessage.frame = pipCover.bounds.insetBy(dx: 20, dy: 20)
    let rightInset = panelOpen && wide ? 8 : safe.right + 8
    header.frame = CGRect(x: safe.left + 8, y: wide ? safe.top + 4 : videoView.frame.minY + 2,
      width: max(0, videoWidth - safe.left - rightInset - 8), height: 44)
    let rightWidth: CGFloat = 160
    rightHeader.frame = CGRect(x: max(0, header.bounds.width - rightWidth), y: 0, width: rightWidth, height: 44)
    leftHeader.frame = CGRect(x: 0, y: 0, width: wide ? max(0, header.bounds.width - rightWidth - 4) : min(canMinimize ? 120 : 80, max(80, header.bounds.width - rightWidth)), height: 44)
    menuButton.frame = CGRect(x: 0, y: 0, width: 40, height: 44); backButton.frame = CGRect(x: 40, y: 0, width: 40, height: 44)
    let showMini = canMinimize && leftHeader.bounds.width >= 120
    minimizeButton.isHidden = !showMini
    minimizeButton.frame = CGRect(x: 80, y: 0, width: 40, height: 44)
    let leading: CGFloat = showMini ? 124 : 84
    [logo, channel, title].forEach { $0.isHidden = !wide || leftHeader.bounds.width < leading + 48 }
    logo.frame = CGRect(x: leading, y: 6, width: 42, height: 32)
    let labelX: CGFloat = logo.image == nil ? leading : leading + 48
    channel.frame = CGRect(x: labelX, y: 5, width: max(0, leftHeader.bounds.width - labelX - 4), height: 14)
    title.frame = CGRect(x: labelX, y: 19, width: channel.bounds.width, height: 22)
    for (index, button) in [infoButton, pipButton, commentButton, settingsButton].enumerated() {
      button.frame = CGRect(x: CGFloat(index) * 40, y: 0, width: 40, height: 44)
    }
    let controlsHeight: CGFloat = wide ? 80 : 50
    let bottom = wide ? bounds.height - safe.bottom : videoView.frame.maxY
    let controlsOffset: CGFloat = wide ? min(10, max(0, safe.bottom - 4)) : 2
    controls.frame = CGRect(x: safe.left + 8, y: bottom - controlsHeight + controlsOffset, width: header.bounds.width, height: controlsHeight)
    let timeWidth = min(controls.bounds.width - 48, max(90, timeLabel.intrinsicContentSize.width + 16))
    timeButton.frame = CGRect(x: 4, y: 0, width: max(0, timeWidth), height: 26); timeLabel.frame = timeButton.bounds
    rotationButton.frame = CGRect(x: controls.bounds.width - 44, y: -6, width: 44, height: 40)
    // A small visual thumb with a generous 32pt tracking area, independent of iOS's glass slider styling.
    timeline.frame = CGRect(x: 0, y: 26, width: controls.bounds.width, height: 32)
    timeline.isHidden = isLive
    for (index, button) in [reloadButton, ruleButton, subtitleButton].enumerated() {
      button.isHidden = !wide
      button.frame = CGRect(x: controls.bounds.width - CGFloat(3 - index) * 44, y: 44, width: 44, height: 36)
    }
    let centerWidth = min(wide ? 400 : 340, max(0, videoWidth - safe.left - rightInset - 16))
    let centerHeight: CGFloat = 64
    let centerY = wide ? (safe.top + bounds.height - safe.bottom) / 2 + 11 : videoView.frame.midY + 5
    centerControls.frame = CGRect(x: videoView.frame.midX - centerWidth / 2, y: centerY - centerHeight / 2, width: centerWidth, height: centerHeight)
    for (index, button) in [jumps[0], jumps[1], playButton, jumps[2], jumps[3]].enumerated() {
      let side: CGFloat = button === playButton ? 64 : 46
      button.frame = CGRect(x: (CGFloat(index) + 0.5) * centerWidth / 5 - side / 2, y: (centerHeight - side) / 2, width: side, height: side)
      button.layer.cornerRadius = side / 2
      button.isHidden = isLive && button !== playButton
    }
    panel.frame = wide ? CGRect(x: videoWidth, y: 0, width: panelWidth, height: bounds.height)
      : CGRect(x: 0, y: videoView.frame.maxY, width: bounds.width, height: max(0, bounds.height - videoView.frame.maxY))
    panel.isHidden = !panelVisible || videoZoom > 1; panel.alpha = panelVisible && videoZoom == 1 ? 1 : 0
    let panelTop: CGFloat = wide ? safe.top : 0, panelBottom = safe.bottom
    let panelHeaderHeight: CGFloat = wide || tab == "settings" ? 44 : 0
    panelHeader.isHidden = panelHeaderHeight == 0
    panelHeader.frame = CGRect(x: 0, y: panelTop, width: panel.bounds.width, height: panelHeaderHeight)
    // Align the close glyph with the subtitle tab, rather than subtracting
    // landscape safe-area insets twice inside the already separate panel.
    let closeX = traitCollection.userInterfaceIdiom == .pad ? panel.bounds.width - max(8,panel.safeAreaInsets.right) - 44 : panel.bounds.width * 5 / 6 - 22
    panelClose.frame = CGRect(x: closeX, y: 0, width: 44, height: 44)
    panelClose.isHidden = !wide
    panelTitle.frame = CGRect(x: 14, y: 0, width: max(0, (wide ? panelClose.frame.minX : panel.bounds.width) - 18), height: 44)
    let tabsHeight: CGFloat = 72
    panelTabs.isHidden = false
    panelTabs.frame = CGRect(x: 0, y: panel.bounds.height - panelBottom - tabsHeight, width: panel.bounds.width, height: tabsHeight)
    panelTabDivider.frame = CGRect(x: 0, y: 0, width: panel.bounds.width, height: 1)
    for (i, b) in tabButtons.enumerated() { b.frame = CGRect(x: CGFloat(i) * panel.bounds.width / 4, y: 0, width: panel.bounds.width / 4, height: tabsHeight) }
    settingsTabs.isHidden = tab != "settings"
    settingsTabs.frame = CGRect(x: 0, y: panelHeader.frame.maxY, width: panel.bounds.width, height: tab == "settings" ? 44 : 0)
    for (i, button) in categoryButtons.enumerated() { button.frame = CGRect(x: CGFloat(i) * settingsTabs.bounds.width / 3, y: 0, width: settingsTabs.bounds.width / 3, height: 44) }
    for (i, divider) in categoryDividers.enumerated() { divider.frame = CGRect(x: CGFloat(i + 1) * settingsTabs.bounds.width / 3, y: 8, width: 1, height: 28) }
    settingsTabDivider.frame = CGRect(x: 0, y: settingsTabs.bounds.height - 1, width: settingsTabs.bounds.width, height: 1)
    let contentTop = settingsTabs.frame.maxY
    let contentFrame = CGRect(x: 0, y: contentTop, width: panel.bounds.width, height: max(0, panelTabs.frame.minY - contentTop))
    scroll.frame = contentFrame; commentList.frame = contentFrame
    if tab == "comments" { commentList.frame.size.height = max(0, contentFrame.height - 36) }
    followButton.frame = CGRect(x: 0, y: commentList.frame.maxY, width: panel.bounds.width, height: 36)
    loadingButton.frame = playButton.frame.offsetBy(dx: centerControls.frame.minX, dy: centerControls.frame.minY)
    loadingSpinner.frame = loadingButton.bounds.insetBy(dx: 8, dy: 8)
    let messageWidth = min(320, max(0, videoWidth-safe.left-rightInset-24))
    displayedStatus.frame = CGRect(x: videoView.frame.midX-messageWidth/2,
      y: loadingButton.frame.maxY+4, width: messageWidth, height: 54)
    transientNotice.frame = CGRect(x: videoView.frame.midX-messageWidth/2, y: centerControls.frame.maxY+4, width: messageWidth, height: 54)
    let originalZoom = videoZoom == 1
    let badgeText = zoomBadge.sizeThatFits(CGSize(width: 200, height: 40))
    let badgeHeight = originalZoom ? ceil(zoomBadge.font.lineHeight)+12 : max(32, ceil(badgeText.width)+10)
    let badgeWidth = originalZoom ? ceil(badgeText.width)+20 : badgeHeight
    zoomBadge.frame = CGRect(x: videoView.frame.midX-badgeWidth/2, y: videoView.frame.minY+8, width: badgeWidth, height: badgeHeight)
    zoomBadge.layer.cornerRadius = originalZoom ? 5 : badgeHeight/2
    zoomBadge.layer.borderWidth = originalZoom ? 0 : 1
    drawerDim.frame = bounds
    let drawerWidth = min(240 + safe.left, bounds.width * 0.8)
    drawer.frame = CGRect(x: drawerDragging ? drawer.frame.minX : drawerOpen ? 0 : -drawerWidth, y: 0, width: drawerWidth, height: bounds.height)
    drawer.contentSafeArea = safe
    clampVideoOffset(); onVideoLayout?()
    applyOrientationPreview()
  }
  @objc func showControls(_ visible: Bool) {
    guard hudVisible != visible else { return }; hudVisible = visible
    [header, controls, centerControls].forEach { $0.isUserInteractionEnabled = visible }
    UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.12, delay: 0,
      options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut]) {
      [self.videoDim, self.header, self.controls, self.centerControls].forEach { $0.alpha = visible ? 1 : 0 }
    }
  }
  @objc var controlsVisible: Bool { hudVisible }
  @objc var loadingVisible: Bool { !loadingButton.isHidden }
  @objc func updatePiP(_ active: Bool) {
    // Cover the drawable rather than hiding it: VLC must keep supplying frames
    // for the PiP compositor, including while the app remains in foreground.
    pipShowing = active; updateDiagnostics()
    pipCover.isHidden = !active
    centerControls.isHidden = active
  }
  // Sources signal recovery explicitly. Expiry only dismisses the UI.
  @objc(updateIssue:message:) func updateIssue(_ source: String, message: String?) {
    guard let message, !message.isEmpty else {
      if activeIssues.remove(source) != nil { pendingNotices.removeAll { $0.source == source } }
      return
    }
    guard activeIssues.insert(source).inserted else { return }
    pendingNotices.append((source, message))
    presentNextNotice()
  }
  private func presentNextNotice() {
    guard noticeExpiry == nil, !pendingNotices.isEmpty, displayedStatus.isHidden,
          !pipShowing, !orientationDragging, !orientationPending else { return }
    showTransientNotice(pendingNotices.removeFirst().message)
  }
  @objc func showTransientNotice(_ text: String) {
    guard playbackFailure == nil else { return }
    clearTransientNotice(); transientNotice.text = text
    transientNotice.isHidden = pipShowing || !displayedStatus.isHidden
    setNeedsLayout()
    let expiry = DispatchWorkItem { [weak self] in
      self?.clearTransientNotice()
      self?.presentNextNotice()
    }
    noticeExpiry = expiry; DispatchQueue.main.asyncAfter(deadline: .now()+3, execute: expiry)
  }
  @objc func clearTransientNotice() { noticeExpiry?.cancel(); noticeExpiry = nil; transientNotice.isHidden = true; transientNotice.text = nil }
  @objc var interactionOpen: Bool { drawerOpen || drawerDragging || navigationAction != nil || popup != nil || orientationDragging || orientationPending || pinching || zoomDragging }
  @objc var controlTracking: Bool {
    func tracking(_ view: UIView) -> Bool {
      (view as? UIControl)?.isTracking == true || view.subviews.contains(where: tracking)
    }
    return tracking(self)
  }
  @objc private func tapVideo() { onAction?("toggle-controls") }
  @objc private func doubleTapVideo(_ gesture: UITapGestureRecognizer) {
    jumpAt(gesture.location(in: self))
  }
  private func jumpAt(_ point: CGPoint) {
    guard !isLive else { return }
    onAction?(point.x < playbackFrame.midX ? "jump:-10" : "jump:10")
  }
  private func acceptsVideoTap(_ point: CGPoint, target: UIView?, includeLetterbox: Bool = false) -> Bool {
    guard (includeLetterbox ? playbackFrame : videoView.frame).contains(point), !interactionOpen, let target else { return false }
    var ancestor: UIView? = target
    while let view = ancestor, view !== self {
      if view is UIControl || view === panel || view === drawer { return false }
      ancestor = view.superview
    }
    return ancestor === self
  }
  func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    if gesture === zoomPan { return videoZoom > 1 && !pipShowing && acceptsVideoTap(touch.location(in: self), target: touch.view) }
    if gesture === zoomPinch { return !pipShowing && acceptsVideoTap(touch.location(in: self), target: touch.view) }
    if gesture === videoTap || gesture === videoDoubleTap {
      return !pipShowing && acceptsVideoTap(touch.location(in: self), target: touch.view, includeLetterbox: true)
    }
    if gesture === orientationPan || gesture === minimizePan { return !pipShowing && acceptsVideoTap(touch.location(in: self), target: touch.view) }
    guard gesture === navigationPan else { return true }
    navigationStart = touch.location(in: self); navigationScroll = nil
    var candidate = touch.view
    while let current = candidate, current !== self {
      if current === drawer || current === drawerDim || current is UISlider || current is UISwitch || current is UITextField || current is UITextView { return false }
      if let scroll = current as? UIScrollView {
        if scroll.contentSize.width > scroll.bounds.width + 1 { return false }
        if navigationScroll == nil { navigationScroll = scroll }
      }
      candidate = current.superview
    }
    return true
  }
  @objc func updatePlayback(_ running: Bool, current: Int64, duration: Int64) {
    self.current = current; self.duration = duration; if !isLive { commentPosition = Double(current) }
    (timeline as? NeoPlayerSeekSlider)?.updateDownloadedRanges(downloadedRanges, duration: Double(duration))
    playButton.setImage(loadingMessage != nil || bufferProgress != nil ? nil : playerIcon(running ? "Pause" : "PlayArrow", side: 60), for: .normal)
    playButton.accessibilityLabel = running ? "一時停止" : "再生"
    updateTime(); followCurrentComment(); setNeedsLayout()
  }
  @objc func updateDownloadedRanges(_ ranges: [[NSNumber]]) {
    guard downloadedRanges != ranges else { return }; downloadedRanges = ranges
    (timeline as? NeoPlayerSeekSlider)?.updateDownloadedRanges(ranges, duration: Double(duration))
  }
  @objc func previewSeek(_ seconds: Int64) { previewTime = max(0, seconds); updateTime() }
  @objc func finishSeekPreview() { previewTime = nil; updateTime() }
  private func updateTime() {
    if isLive { timeLabel.text = "LIVE · ライブへ戻る"; return }
    let current = previewTime ?? self.current
    func format(_ seconds: Int64) -> String { seconds >= 3600 ? String(format: "%lld:%02lld:%02lld", seconds/3600, seconds/60%60, seconds%60) : String(format: "%lld:%02lld", seconds/60, seconds%60) }
    timeLabel.text = remainingTime ? "−\(format(max(0, duration - current))) / \(format(duration))" : "\(format(current)) / \(format(duration))"
  }
  @objc func updateLoading(_ message: String?) {
    loadingMessage = message?.isEmpty == false ? message : nil
    updateDiagnostics()
  }
  @objc func updatePlaybackFailure(_ message: String?) {
    guard playbackFailure != message else { return }
    playbackFailure = message
    if message != nil { clearTransientNotice() }
    updateDiagnostics()
  }
  @objc func updateRecoveryMessage(_ message: String?) {
    guard recoveryMessage != message else { return }
    recoveryMessage = message; updateDiagnostics()
  }
  @objc func updateDiagnostics() {
    let status = statusLabel.text ?? ""
    let busy = playbackFailure == nil && (loadingMessage != nil || bufferProgress != nil)
    let progress = bufferProgress.map { String(format: "バッファリング %.0f%%", $0*100) }
    let processing = [loadingMessage, progress].compactMap { $0 }.joined(separator: "\n")
    if let playbackFailure { displayedStatus.text = playbackFailure }
    else { displayedStatus.text = busy ? processing : recoveryMessage }
    let obscured = pipShowing || orientationDragging || orientationPending
    displayedStatus.isHidden = obscured || displayedStatus.text?.isEmpty != false
    transientNotice.isHidden = obscured || !displayedStatus.isHidden || noticeExpiry == nil
    presentNextNotice()
    loadingButton.isHidden = pipShowing || orientationDragging || orientationPending || !busy
    if busy { loadingSpinner.startAnimating() } else { loadingSpinner.stopAnimating() }
    playButton.setImage(busy ? nil : playerIcon(playButton.accessibilityLabel == "一時停止" ? "Pause" : "PlayArrow", side: 60), for: .normal)
    loadingButton.accessibilityLabel = "\(displayedStatus.text ?? "読み込み中")、\(playButton.accessibilityLabel ?? "再生・一時停止")"
    // Keep the old label only as an internal diagnostic source.
    statusLabel.isHidden = true
    diagnostic = playbackFailure ?? status; commentDiagnostic = commentLabel.text ?? ""
  }
  @objc func updateBuffering(_ active: Bool, progress: Float) {
    bufferProgress = active ? min(1, max(0, progress)) : nil
    updateDiagnostics()
  }
  @objc var wantsCommentRows: Bool { panelVisible && tab == "comments" }
  @objc var subtitlePickerVisible: Bool { panelVisible && tab == "settings" && settingsCategory == "subtitles" }
  @objc func updateCommentPosition(_ seconds: Double) {
    guard seconds.isFinite else { return }; commentPosition = max(0,seconds); followCurrentComment()
  }
  @objc func setCommentRows(_ rows: [[String: Any]], version: Int) {
    let anchor = commentList.indexPathsForVisibleRows?.first
    let anchorID = anchor.flatMap { comments.indices.contains($0.row) ? comments[$0.row].id : nil }
    let delta = anchor.map { commentList.rectForRow(at:$0).minY-commentList.contentOffset.y } ?? 0
    let previous = comments.indices.contains(lastCommentIndex) ? comments[lastCommentIndex] : nil
    commentVersion = version; comments = rows.enumerated().compactMap { index,row in
      guard let time = row["time"] as? Double, let text = row["text"] as? String else { return nil }
      return (row["id"] as? Int ?? index,time,text,row["postedAt"] as? Double)
    }
    if tab == "comments" { panelTitle.text = commentPanelTitle }
    if !comments.indices.contains(lastCommentIndex) || previous?.id != comments[lastCommentIndex].id || previous?.time != comments[lastCommentIndex].time || previous?.text != comments[lastCommentIndex].text { lastCommentIndex = -1 }
    commentList.reloadData(); commentList.layoutIfNeeded()
    if !followsComments, let anchorID, let index = comments.firstIndex(where: { $0.id == anchorID }) {
      let y = commentList.rectForRow(at:IndexPath(row:index,section:0)).minY-delta
      commentList.setContentOffset(CGPoint(x:0,y:max(-commentList.adjustedContentInset.top,min(max(0,commentList.contentSize.height-commentList.bounds.height),y))),animated:false)
    }
    followCurrentComment()
  }
  @objc func updateCommentMessage(_ message: String) {
    guard comments.isEmpty else { commentList.backgroundView = nil; return }
    let label = (commentList.backgroundView as? UILabel) ?? NeoStyle.label(message, size: 14, muted: true)
    label.text = message
    label.textAlignment = .center; label.numberOfLines = 0
    commentList.backgroundView = label
  }
  private func selectPanel(_ id: String, toggle: Bool) {
    if videoZoom > 1 {
      videoZoom = 1; videoOffset = .zero; setNeedsLayout(); layoutIfNeeded(); onZoom?(1)
    }
    if toggle && isWide && panelOpen && tab == id { setPanel(false); return }
    tab = id; renderPanel(); setPanel(true)
    if id == "comments" { onAction?("comment-list") }
    if id == "rules" && !isLive { loadRelated() }
  }
  private func setPanel(_ open: Bool) {
    let changesVideoWidth = isWide && panelOpen != open
    popup?.dismiss(); panelOpen = open; panel.isHidden = false
    if !open && !isWide { tab = "program"; renderPanel() }
    infoButton.tintColor = open && tab == "program" ? NeoStyle.accent : .white
    ruleButton.tintColor = open && tab == "rules" ? NeoStyle.accent : .white
    settingsButton.tintColor = open && tab == "settings" ? NeoStyle.accent : .white
    setNeedsLayout()
    if changesVideoWidth {
      UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.16, animations: { self.layoutIfNeeded(); self.panel.alpha = self.panelVisible ? 1 : 0 }) { _ in self.panel.isHidden = !self.panelVisible }
    } else {
      // Switching tabs replaces content immediately; only opening/closing the
      // landscape panel changes the video layout with an animation.
      UIView.performWithoutAnimation { self.layoutIfNeeded() }
    }
  }
  private func append(_ text: String, size: CGFloat = 14, bold: Bool = false, muted: Bool = false, lineHeight: CGFloat = 1) {
    let label = NeoStyle.label(text, size: size, bold: bold, muted: muted); label.numberOfLines = 0; label.lineBreakMode = .byWordWrapping
    if lineHeight != 1 {
      let paragraph = NSMutableParagraphStyle(); paragraph.minimumLineHeight = size * lineHeight; paragraph.maximumLineHeight = size * lineHeight
      label.attributedText = NSAttributedString(string: text, attributes: [.paragraphStyle: paragraph])
    }
    stack.addArrangedSubview(label)
  }
  private func programDate(_ start: Double, _ end: Double) -> String {
    let formatter = DateFormatter(); formatter.locale = Locale(identifier: "ja_JP"); formatter.timeZone = TimeZone(identifier: "Asia/Tokyo")
    formatter.dateFormat = "yyyy/MM/dd(E) HH:mm"; let first = formatter.string(from: Date(timeIntervalSince1970: start / 1000))
    formatter.dateFormat = "HH:mm"
    return "\(first) - \(formatter.string(from: Date(timeIntervalSince1970: end / 1000)))（\(Int((end - start) / 60000))分）"
  }
  private func renderPanel() {
    UIView.performWithoutAnimation {
      self.buildPanelContents(); self.setNeedsLayout(); self.layoutIfNeeded()
    }
  }
  private var commentPanelTitle: String {
    if isLive { return "コメント" }
    let count = comments.count.formatted(.number.locale(Locale(identifier: "ja_JP")))
    return "コメント (\(count))"
  }
  private func buildPanelContents() {
    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }; scroll.setContentOffset(.zero, animated: false)
    scroll.isHidden = tab == "comments"; commentList.isHidden = tab != "comments"; followButton.isHidden = tab != "comments"
    panelTitle.text = ["program":"番組情報", "rules":"ルール", "comments":commentPanelTitle, "settings":"プレイヤー設定"][tab]
    if isLive && tab == "rules" { panelTitle.text = "放送局" }
    for (i, button) in categoryButtons.enumerated() {
      let selected = ["general", "comments", "subtitles"][i] == settingsCategory
      button.tintColor = selected ? NeoStyle.accent : NeoStyle.muted
      button.accessibilityTraits = selected ? [.button, .selected] : .button
    }
    for (i, b) in tabButtons.enumerated() {
      let selected = ["program", "rules", "comments", "settings"][i] == tab
      b.setActive(selected)
    }
    switch tab {
    case "program":
      let identity = UIStackView(); identity.spacing = 10; identity.alignment = .center
      if let image = logo.image { let icon = UIImageView(image: image); icon.contentMode = .scaleAspectFit; icon.widthAnchor.constraint(equalToConstant: 62).isActive = true; icon.heightAnchor.constraint(equalToConstant: 38).isActive = true; identity.addArrangedSubview(icon) }
      let captions = UIStackView(arrangedSubviews: [NeoStyle.label(channel.text ?? "", size: 16, bold: true), NeoStyle.label(isLive ? "放映中" : "録画済み", size: 12, muted: true)])
      captions.axis = .vertical; captions.spacing = 3; identity.addArrangedSubview(captions); stack.addArrangedSubview(identity)
      append(title.text ?? "", size: 20, bold: true, lineHeight: 1.45)
      let start = recording?.startAt ?? (context["startAt"] as? Double) ?? 0, end = recording?.endAt ?? (context["endAt"] as? Double) ?? 0
      if start > 0 { append(programDate(start, end), muted: true) }
      append(recording?.description ?? (context["description"] as? String) ?? "", lineHeight: 1.75)
      if let recording {
        let genres = NeoPlayerGenres.labels(recording)
        if !genres.isEmpty { stack.addArrangedSubview(NeoPlayerGenreBadges(genres)) }
      }
      let extended = recording?.extended ?? context["extended"] as? String ?? ""
      if !extended.isEmpty { append("番組内容", size: 16, bold: true); append(extended, muted: true, lineHeight: 1.75) }
    case "rules":
      if isLive {
        for item in context["liveChannels"] as? [[String:Any]] ?? [] {
          guard let id = item["channelId"] as? Int else { continue }
          let row = NeoStyle.button((item["channelName"] as? String ?? "")+"\n"+(item["name"] as? String ?? "")) { [weak self] in self?.onAction?("live-channel:\(id)") }
          row.titleLabel?.numberOfLines = 2; row.contentHorizontalAlignment = .left
          row.tintColor = id == context["channelId"] as? Int ? NeoStyle.accent : .white
          row.heightAnchor.constraint(greaterThanOrEqualToConstant:58).isActive = true; stack.addArrangedSubview(row)
        }
        break
      }
      append(ruleHeading, size: 16, bold: true)
      if let ruleError { append(ruleError, muted: true) }
      else if !rulesLoaded { append("関連する録画を取得中…", muted: true) }
      else if records.isEmpty { append("searchと同じ条件に一致する録画は見つかりませんでした。", muted: true) }
      else {
        append("\(records.count) 件", size: 12, muted: true)
        for item in records {
          let row = NeoPlayerRecordRow(item: item, date: programDate(item.startAt, item.endAt), current: item.id == context["id"] as? Int, api: api)
          row.addAction(UIAction { [weak self] _ in self?.onAction?("recording:\(item.id)") }, for: .touchUpInside)
          stack.addArrangedSubview(row)
        }
      }
    case "settings":
      if settingsCategory == "comments" { buildCommentSettings(); break }
      if settingsCategory == "subtitles" { buildSubtitleSettings(); break }
      if isLive { buildLiveSettings() } else {
      append("再生速度", bold: true)
      let speeds = UIStackView(); speeds.spacing = 4; speeds.distribution = .fillEqually
      for rate in [Float(0.5), 0.75, 1, 1.25, 1.5, 2] {
        let b = NeoStyle.button("\(rate)×") { [weak self] in self?.speed = rate; self?.onAction?("rate:\(rate)"); self?.renderPanel() }
        b.tintColor = rate == speed ? NeoStyle.accent : .white; b.titleLabel?.font = .systemFont(ofSize: 11); speeds.addArrangedSubview(b)
      }; speeds.heightAnchor.constraint(equalToConstant: 40).isActive = true; stack.addArrangedSubview(speeds)
      if context["streaming"] as? Bool == true {
        let ts = context["videoFileType"] as? String == "ts"
        func selection(_ label: String, values: [Int], current: Int, text: (Int) -> String, action: @escaping (Int) -> Void) {
          let button = NeoSelectButton(frame:.zero); button.setTitle(text(current), for: .normal)
          button.tintColor = NeoStyle.accent
          button.heightAnchor.constraint(equalToConstant: 44).isActive = true
          button.dropdownRows = values.map { value in
            .init(title: text(value), selected: value == current) { action(value) }
          }
          let caption = NeoStyle.label(label,bold:true); caption.numberOfLines = 0; caption.lineBreakMode = .byWordWrapping
          caption.setContentCompressionResistancePriority(.defaultLow,for:.horizontal); button.setContentCompressionResistancePriority(.required,for:.horizontal)
          let row = UIStackView(arrangedSubviews: [caption, button])
          row.alignment = .center; row.spacing = 12; stack.addArrangedSubview(row)
        }
        let qualities = context["streamQualities"] as? [String] ?? []
        selection("画質", values: qualities.indices.filter { !qualities[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }, current: context["streamMode"] as? Int ?? 0,
          text: { qualities.indices.contains($0) ? qualities[$0] : "" }) { [weak self] value in
            self?.context["streamMode"] = value; self?.onAction?("quality:\(value)"); self?.renderPanel()
          }
        for rewind in [false, true] {
          selection(rewind ? "巻き戻し用キャッシュ" : "先読み", values: rewind ? NeoStreamBuffer.rewindChoices : NeoStreamBuffer.aheadChoices,
            current: NeoStreamBuffer.count(ts: ts, rewind: rewind), text: { NeoStreamBuffer.label($0, ts: ts) }) { [weak self] value in
              NeoStreamBuffer.save(value, ts: ts, rewind: rewind)
              self?.onAction?("streambuffer"); self?.renderPanel()
            }
        }
      } else {
      append("PLAYのネットワークキャッシュ：\(cacheSeconds) 秒", bold: true)
      let cache = UIStepper(); cache.minimumValue = 1; cache.maximumValue = 30; cache.value = Double(cacheSeconds)
      cache.addAction(UIAction { [weak self, weak cache] _ in guard let self, let cache else { return }; self.cacheSeconds = Int(cache.value); self.onAction?("cache:\(self.cacheSeconds)"); self.renderPanel() }, for: .valueChanged)
      stack.addArrangedSubview(cache); append("次のリロードから適用します。", size: 12, muted: true)
      let retained = NeoPlaybackCache.savedSeconds
      func retentionLabel(_ value: Int) -> String { value == 0 ? "オフ" : value == 30 ? "30秒" : "\(value/60)分" }
      let retention = NeoSelectButton(frame:.zero); retention.setTitle(retentionLabel(retained), for: .normal)
      retention.tintColor = NeoStyle.accent; retention.contentHorizontalAlignment = .left
      retention.accessibilityIdentifier = "player-retention-dropdown"; retention.accessibilityLabel = "巻き戻し用キャッシュ"
      retention.heightAnchor.constraint(equalToConstant: 44).isActive = true
      retention.dropdownRows = NeoPlaybackCache.presets.map { value in
        .init(title: retentionLabel(value), selected: value == retained) { [weak self] in
          self?.onAction?("retention:\(value)"); self?.renderPanel()
        }
      }
      let retentionCaption = NeoStyle.label("巻き戻し用キャッシュ",bold:true); retentionCaption.numberOfLines = 0; retentionCaption.lineBreakMode = .byWordWrapping
      retentionCaption.setContentCompressionResistancePriority(.defaultLow,for:.horizontal); retention.setContentCompressionResistancePriority(.required,for:.horizontal)
      let retentionRow = UIStackView(arrangedSubviews: [retentionCaption, retention])
      retentionRow.alignment = .center; retentionRow.spacing = 12
      stack.addArrangedSubview(retentionRow)
      }
      }
      let row = UIStackView(); row.addArrangedSubview(NeoStyle.label("操作ボタンを自動で隠す")); let toggle = UISwitch(); toggle.isOn = autoHide; toggle.onTintColor = NeoStyle.accent
      toggle.addAction(UIAction { [weak self, weak toggle] _ in self?.autoHide = toggle?.isOn == true; self?.onAction?("interaction") }, for: .valueChanged); row.addArrangedSubview(toggle); stack.addArrangedSubview(row)
      let waitRow = UIStackView(arrangedSubviews: [NeoStyle.label("コメントの準備を待って再生"), UISwitch()]); waitRow.distribution = .equalSpacing
      if let toggle = waitRow.arrangedSubviews.last as? UISwitch {
        toggle.accessibilityIdentifier = "player-wait-for-comments"; toggle.isOn = NeoCommentOverlay.waitBeforePlayback; toggle.onTintColor = NeoStyle.accent
        toggle.addAction(UIAction { [weak toggle] _ in NeoCommentOverlay.waitBeforePlayback = toggle?.isOn == true }, for: .valueChanged)
      }
      if !isLive { stack.addArrangedSubview(waitRow) }
      append("画面の向き", bold: true)
      for (id, text) in [("auto", "端末の向きに合わせる"), ("portrait", "縦に固定"), ("landscape", "横に固定")] {
        stack.addArrangedSubview(NeoStyle.button(text) { [weak self] in self?.onAction?("orientation:\(id)") })
      }
      append(diagnostic, size: 12, muted: true); append(commentDiagnostic, size: 12, muted: true)
      let export = NeoStyle.button("再生診断ログを共有") { [weak self] in self?.onAction?("export-diagnostics") }
      export.accessibilityIdentifier = "player-export-diagnostics"; stack.addArrangedSubview(export)
      let reload = NeoStyle.button("再読み込み") { [weak self] in self?.onAction?("reload") }
      reload.accessibilityIdentifier = "player-settings-reload"; stack.addArrangedSubview(reload)
    default: break
    }
    if comparisonMode && tab == "settings" {
      func disableExperimentalConnections(_ view: UIView) {
        if view.accessibilityIdentifier == "player-export-diagnostics" { return }
        if let control = view as? UIControl { control.isEnabled = false; control.alpha = 0.35 }
        view.subviews.forEach(disableExperimentalConnections)
      }
      stack.arrangedSubviews.forEach(disableExperimentalConnections)
    }
    setNeedsLayout()
  }
  private func buildLiveSettings() {
    let options = context["liveOptions"] as? [[String:Any]] ?? []
    let selectedType = context["liveType"] as? String ?? "m2ts", selectedMode = context["liveMode"] as? Int ?? 0
    func choice(_ label: String, value: String, rows: [NeoDropdownList.Row]) {
      let button = NeoSelectButton(frame:.zero); button.setTitle(value,for:.normal)
      button.dropdownRows = rows
      button.heightAnchor.constraint(equalToConstant:44).isActive = true
      let caption = NeoStyle.label(label,bold:true); caption.numberOfLines = 0; caption.lineBreakMode = .byWordWrapping
      caption.setContentCompressionResistancePriority(.defaultLow,for:.horizontal); button.setContentCompressionResistancePriority(.required,for:.horizontal)
      let row = UIStackView(arrangedSubviews:[caption,button]); row.alignment = .center; row.spacing = 12
      stack.addArrangedSubview(row)
    }
    let types = ["m2ts","m2tsll"].filter { type in options.contains { $0["type"] as? String == type } }
    choice("ストリーム", value: selectedType == "m2tsll" ? "M2TS-LL" : "M2TS", rows: types.map { type in
      .init(title: type == "m2tsll" ? "M2TS-LL" : "M2TS", selected: type == selectedType) { [weak self] in
        if let index = options.firstIndex(where: { $0["type"] as? String == type }) { self?.onAction?("live-option:\(index)") }
      }
    })
    choice("画質", value: context["liveQuality"] as? String ?? "", rows: options.indices.filter { options[$0]["type"] as? String == selectedType }.map { index in
      .init(title: options[index]["quality"] as? String ?? "", selected: options[index]["mode"] as? Int == selectedMode) { [weak self] in
        self?.onAction?("live-option:\(index)")
      }
    })
    let saved = UserDefaults.standard.integer(forKey:"live.bufferMs"), current = saved > 0 ? saved : selectedType == "m2tsll" ? 300 : 1500
    choice("バッファ", value: "\(Double(current)/1000) 秒", rows: [300,500,1000,1500,3000,5000].map { value in
      .init(title: "\(Double(value)/1000) 秒", selected: value == current) { [weak self] in self?.onAction?("live-buffer:\(value)") }
    })
    append("一時停止後の再生とライブへ戻る操作では、最新の放送へ接続します。",size:12,muted:true)
  }
  private func loadRelated() {
    guard !rulesLoaded, relatedTask == nil, let api else { return }
    let ruleId = recording?.ruleId ?? (context["ruleId"] as? Int).flatMap { $0 > 0 ? $0 : nil }
    let keyword = NeoRelatedSearch.keyword(title.text ?? "")
    relatedTask = Task { [weak self] in
      guard let self else { return }
      do {
        if let ruleId {
          // Related recordings remain usable if only the rule metadata is unavailable.
          let rule = try? await api.rule(ruleId)
          let name = rule?.searchOption.keyword?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
          self.ruleHeading = name.isEmpty ? "ルール #\(ruleId)" : name
        }
        else { self.ruleHeading = keyword.isEmpty ? "関連する録画" : "検索ワード「\(keyword)」" }
        let result = try await api.relatedRecordings(ruleId: ruleId, keyword: keyword); try Task.checkCancellation()
        self.records = result.records; self.rulesLoaded = true
      } catch { if !Task.isCancelled { self.ruleError = error.localizedDescription } }
      self.relatedTask = nil; if self.tab == "rules" { self.renderPanel() }
    }
  }
  private func followCurrentComment() {
    guard panelVisible, tab == "comments", followsComments, !comments.isEmpty else { return }
    var low = 0, high = comments.count
    if !isLive {
      while low < high { let mid = (low + high) / 2; if comments[mid].time <= commentPosition { low = mid + 1 } else { high = mid } }
    }
    let index = isLive ? comments.count-1 : max(0,low-1)
    guard index != lastCommentIndex else { return }; lastCommentIndex = index
    commentList.scrollToRow(at:IndexPath(row:index,section:0),at:isLive ? .bottom : .middle,animated:false)
  }
  @objc func showSettings(_ category: String) {
    onAction?("interaction"); settingsCategory = category; selectPanel("settings", toggle: false)
  }
  private func setCommentFollowing(_ value: Bool) {
    followsComments = value; lastCommentIndex = -1
    if isLive { commentOverlay?.followLiveLog(value) }
    followCurrentComment(); setNeedsLayout()
  }
  @objc func bindCommentSettings(_ overlay: NeoCommentOverlay) { commentOverlay = overlay; if isLive { overlay.followLiveLog(followsComments) }; refreshCommentSettings() }
  @objc func refreshCommentSettings() {
    guard let overlay = commentOverlay else { return }
    updateCommentButton(enabled: overlay.enabled)
    if !commentToggle.isTracking { commentToggle.isOn = overlay.enabled }
    if !commentSize.isTracking { commentSize.value = Float(overlay.sizeMultiplier) }
    if !commentOpacity.isTracking { commentOpacity.value = overlay.opacity }
    commentSizeLabel.text = String(format: "文字サイズ %.2f倍", overlay.sizeMultiplier)
    commentOpacityLabel.text = overlay.usesSourceOpacity && overlay.mixedOpacity ? "不透明度：ASS準拠（混在）" : "不透明度 \(Int((overlay.opacity * 100).rounded()))%"
    commentStatus.text = overlay.status; commentStats.text = overlay.diagnostics
    let key = overlay.tracks.map { "\($0.subtitleIndex):\($0.displayName)" }.joined(separator: "|") + "#\(overlay.selectedIndex ?? -1)"
    guard key != commentTrackKey else { return }; commentTrackKey = key
    commentTracks.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for track in overlay.tracks {
      commentTracks.addArrangedSubview(settingChoice(track.displayName, selected: track.subtitleIndex == overlay.selectedIndex) { [weak self, weak overlay] in
        self?.onAction?("interaction"); overlay?.select(track)
      })
    }
  }
  private func buildCommentSettings() {
    stack.addArrangedSubview(commentTracks)
    append("コメント", size: 16, bold: true)
    commentStatus.numberOfLines = 0; commentStats.numberOfLines = 0
    stack.addArrangedSubview(commentStatus)
    let row = UIStackView(arrangedSubviews: [NeoStyle.label("コメントを表示"), commentToggle]); row.distribution = .equalSpacing
    [row, commentSizeLabel, commentSize, commentOpacityLabel, commentOpacity, commentStats].forEach(stack.addArrangedSubview)
    stack.addArrangedSubview(NeoStyle.button("コメントを再読み込み") { [weak self] in self?.onAction?("interaction"); self?.commentOverlay?.reloadTracks() })
    append("表示・文字サイズ・不透明度の設定はPiPにも反映します。", size: 12, muted: true)
    refreshCommentSettings()
  }
  static func ordinarySubtitles(_ tracks: [[String: Any]]) -> [[String: Any]] {
    tracks.filter { !NeoCommentOverlay.isCommentName($0["name"] as? String ?? "") && !NeoCommentOverlay.isCommentName($0["detail"] as? String ?? "") }
  }
  @objc func updateSubtitleTracks(_ tracks: [[String: Any]]) {
    subtitleTracks = Self.ordinarySubtitles(tracks); updateSubtitleButton()
    let key = subtitleTracks.map { "\($0["index"] ?? ""): \($0["name"] ?? ""): \($0["selected"] ?? false)" }.joined(separator: "|")
    guard key != subtitleKey else { return }; subtitleKey = key
    if tab == "settings" && settingsCategory == "subtitles" { renderPanel() }
  }
  @objc(updateAudioTracks:selected:busy:)
  func updateAudioTracks(_ labels: [String], selected: Int, busy: Bool) {
    guard audioLabels != labels || selectedAudio != selected || audioBusy != busy else { return }
    audioLabels = labels; selectedAudio = selected; audioBusy = busy
    if tab == "settings" && settingsCategory == "subtitles" { renderPanel() }
  }
  private func updateSubtitleButton() {
    let selected = subtitleTracks.contains { $0["selected"] as? Bool == true }
    subtitleButton.setImage(NeoIcon.image(usesARIBToggle && selected ? "Subtitles" : "SubtitlesOutlined"),for:.normal)
    subtitleButton.accessibilityValue = selected ? "有効" : "無効"
    subtitleButton.accessibilityLabel = usesARIBToggle ? "字幕を"+(selected ? "無効" : "有効")+"にする" : "字幕"
    subtitleButton.isEnabled = !comparisonMode && (!usesARIBToggle || !subtitleTracks.isEmpty)
  }
  private func settingChoice(_ name: String, selected: Bool, icon: String? = nil, action: @escaping () -> Void) -> UIButton {
    let button = NeoStyle.button(name, action: action)
    button.contentHorizontalAlignment = .leading
    var config = UIButton.Configuration.plain(); config.title = name
    config.image = selected ? UIImage(systemName: "checkmark.circle") : (icon.flatMap { UIImage(systemName: $0) } ?? NeoIcon.image("SubtitlesOutlined")); config.imagePadding = 10
    config.baseForegroundColor = selected ? NeoStyle.accent : .white
    config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in var a = a; a.font = .systemFont(ofSize: 14); return a }
    config.background.backgroundColor = selected ? NeoStyle.accent.withAlphaComponent(0.16) : NeoStyle.background
    config.background.strokeColor = selected ? NeoStyle.accent : NeoStyle.border; config.background.strokeWidth = 1; config.background.cornerRadius = 6
    button.configuration = config; button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
    button.titleLabel?.numberOfLines = 0; button.titleLabel?.textAlignment = .left
    return button
  }
  private func buildSubtitleSettings() {
    append("字幕", size: 16, bold: true)
    stack.addArrangedSubview(settingChoice("字幕なし", selected: !subtitleTracks.contains { $0["selected"] as? Bool == true }) { [weak self] in self?.onAction?("subtitle:-1") })
    if subtitleTracks.isEmpty { append("この録画ファイルには切り替え可能な字幕がありません。", muted: true) }
    for track in subtitleTracks {
      guard let index = track["index"] as? Int else { continue }
      stack.addArrangedSubview(settingChoice(track["name"] as? String ?? "字幕", selected: track["selected"] as? Bool == true) { [weak self] in self?.onAction?("subtitle:\(index)") })
    }
    if audioLabels.count > 1 {
      let divider = UIView(); divider.backgroundColor = NeoStyle.border
      divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
      stack.addArrangedSubview(divider)
      append("音声", size: 16, bold: true)
      for (index, label) in audioLabels.enumerated() {
        let choice = settingChoice(label, selected: selectedAudio == index, icon: "speaker.wave.2") { [weak self] in
          guard let self, !self.audioBusy, self.selectedAudio != index else { return }
          self.onAction?("interaction"); self.onAction?("audio:\(index)")
        }
        choice.isEnabled = !audioBusy
        choice.accessibilityTraits = selectedAudio == index ? [.button, .selected] : .button
        stack.addArrangedSubview(choice)
      }
    }
  }
  private func setDrawer(_ open: Bool) {
    drawerOpen = open; drawer.isHidden = false; drawerDim.isHidden = false; setNeedsLayout()
    drawer.accessibilityViewIsModal = open
    UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.2, delay: 0,
      options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut], animations: { self.layoutIfNeeded(); self.drawerDim.alpha = open ? 1 : 0 }) { _ in
      self.drawer.isHidden = !self.drawerOpen; self.drawerDim.isHidden = !self.drawerOpen
    }
  }
  @objc private func dragDrawer(_ gesture: UIPanGestureRecognizer) {
    let translation = gesture.translation(in: self).x
    if gesture.state == .began {
      drawerDragging = true; drawerStart = drawer.layer.presentation()?.frame.minX ?? drawer.frame.minX
      drawer.layer.removeAllAnimations(); drawerDim.layer.removeAllAnimations(); drawer.frame.origin.x = drawerStart
    }
    if gesture.state == .changed { drawer.frame.origin.x = min(0, max(-drawer.bounds.width, drawerStart + translation)); drawerDim.alpha = 1 + drawer.frame.minX / drawer.bounds.width }
    if [.ended, .cancelled, .failed].contains(gesture.state) {
      drawerDragging = false
      setDrawer(gesture.state != .ended || (translation > -drawer.bounds.width * 0.25 && gesture.velocity(in: self).x > -350))
    }
  }
  private func navigationTarget(start: CGPoint, velocity: CGPoint) -> NeoSwipeAction? {
    guard videoZoom == 1, !drawerOpen, !drawerDragging, !orientationDragging, !orientationPending, !pinching, popup == nil else { return nil }
    let ipad = UIDevice.current.userInterfaceIdiom == .pad
    return NeoNavigationGesture.action(startY: Double(start.y), height: Double(bounds.height),
      canGoBack: ipad || !isWide, tablet: false, horizontal: Double(velocity.x), vertical: Double(velocity.y), persistentMenu: ipad)
  }
  @objc private func pinchVideo(_ gesture: UIPinchGestureRecognizer) {
    let distance: CGFloat
    if gesture.numberOfTouches >= 2 {
      let first = gesture.location(ofTouch: 0, in: self), second = gesture.location(ofTouch: 1, in: self)
      distance = hypot(second.x-first.x, second.y-first.y)
    } else { distance = pinchDistance }
    updateZoom(state: gesture.state, distance: distance)
  }
  private func updateZoom(state: UIGestureRecognizer.State, distance: CGFloat) {
    if state == .began {
      guard distance.isFinite, distance > 0, videoView.bounds.height > 0 else { return }
      pinching = true; pinchDistance = distance; pinchExpanded = false; pinchOriginal = false
      // Center-to-edge travel reaches 8x. Bound sensitivity for widely spaced
      // starting fingers; subsequent deltas are rebased even at either clamp.
      let height = videoView.bounds.height
      pinchGain = 7 / max(height-distance, height*0.25)
      zoomExpiry?.cancel(); onAction?("interaction"); zoomHaptics.prepare()
    }
    guard pinching else { return }
    if state == .began || state == .changed {
      guard distance.isFinite, distance >= 0 else { return }
      let delta = distance-pinchDistance
      pinchDistance = distance
      let requested = max(1, videoZoom + delta*pinchGain)
      let next = requested <= 1.001 ? 1 : min(8, requested)
      if next > videoZoom+0.001 && !pinchExpanded {
        pinchExpanded = true; zoomHaptics.play(returning: false)
      }
      // The lower boundary also acknowledges a shrink attempt starting at 1x.
      if next == 1 && delta < -0.001 && !pinchOriginal {
        pinchOriginal = true; zoomHaptics.play(returning: true)
      }
      videoZoom = next
      if next == 1 { videoOffset = .zero }
      setNeedsLayout(); layoutIfNeeded(); clampVideoOffset(); onZoom?(next)
      zoomBadge.text = next == 1 ? "元のサイズ" : String(format: "%.1f×", Double(next))
      zoomBadge.isHidden = false; setNeedsLayout()
    }
    if [.ended, .cancelled, .failed].contains(state) {
      pinching = false; onAction?("interaction")
      let expiry = DispatchWorkItem { [weak self] in self?.zoomBadge.isHidden = true }
      zoomExpiry = expiry; DispatchQueue.main.asyncAfter(deadline: .now()+0.8, execute: expiry)
    }
  }
  @objc private func dragNavigation(_ gesture: UIPanGestureRecognizer) {
    updateNavigation(state: gesture.state, translation: gesture.translation(in: self).x, velocity: gesture.velocity(in: self).x)
  }
  private func updateNavigation(state: UIGestureRecognizer.State, translation: CGFloat, velocity: CGFloat) {
    guard let action = navigationAction else { return }
    if state == .began {
      onAction?("interaction"); navigationScrollEnabled = navigationScroll?.isScrollEnabled == true
      navigationScroll?.isScrollEnabled = false
      if action == .menu {
        drawerDragging = true; drawerStart = -drawer.bounds.width
        drawer.isHidden = false; drawerDim.isHidden = false; drawer.frame.origin.x = drawerStart
      } else { onAction?("back-begin") }
    }
    if action == .menu && (state == .changed || state == .began) {
      drawer.frame.origin.x = min(0, max(-drawer.bounds.width, drawerStart + translation))
      drawerDim.alpha = 1 + drawer.frame.minX / max(1, drawer.bounds.width)
    }
    if action == .back && (state == .changed || state == .began) {
      onAction?("back-progress:\(min(1, max(0, translation/max(1, bounds.width))))")
    }
    if [.ended, .cancelled, .failed].contains(state) {
      let threshold = action == .menu ? drawer.bounds.width * 0.5 : bounds.width * 0.28
      let finish = state == .ended && (translation > threshold || velocity > 450)
      if navigationScrollEnabled { navigationScroll?.isScrollEnabled = true }
      navigationScroll = nil; navigationAction = nil; drawerDragging = false
      if action == .menu { setDrawer(finish) }
      else { onAction?(finish ? "back-finish" : "back-cancel") }
      onAction?("interaction")
    }
  }
  override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
    if gesture === zoomPan { return videoZoom > 1 && !interactionOpen && !pipShowing }
    guard let pan = gesture as? UIPanGestureRecognizer else { return true }
    let v = pan.velocity(in: self)
    if gesture === minimizePan {
      return canMinimize && !isWide && videoZoom == 1 && !interactionOpen && !pipShowing && v.y > abs(v.x) * 1.2
    }
    if gesture === orientationPan { return orientationDirection(v) }
    if gesture === navigationPan { navigationAction = navigationTarget(start: navigationStart, velocity: v); return navigationAction != nil }
    return v.x < 0 && abs(v.x) >= abs(v.y)
  }
  func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
    gesture === navigationPan && other === navigationScroll?.panGestureRecognizer
  }
  private var orientationViews: [UIView] { [videoView, commentViewport, pipCover, videoDim, header, controls, centerControls, loadingButton, displayedStatus, panel] }
  private func orientationDirection(_ velocity: CGPoint) -> Bool {
    videoZoom == 1 && !interactionOpen && !pipShowing && abs(velocity.y) > abs(velocity.x)*1.2 && (isWide ? velocity.y > 0 : velocity.y < 0)
  }
  private func clampVideoOffset() {
    guard videoZoom > 1 else { videoOffset = .zero; return }
    let ratio = max(0.01, videoAspectRatio)
    let width = min(normalVideoFrame.width, normalVideoFrame.height*ratio)
    let height = width/ratio
    let x = max(0, (width*videoZoom-videoView.bounds.width)/2)
    let y = max(0, (height*videoZoom-videoView.bounds.height)/2)
    videoOffset.x = min(x, max(-x, videoOffset.x)); videoOffset.y = min(y, max(-y, videoOffset.y))
  }
  @objc private func panZoomedVideo(_ gesture: UIPanGestureRecognizer) {
    updateZoomPan(state: gesture.state, translation: gesture.translation(in: self))
  }
  private func updateZoomPan(state: UIGestureRecognizer.State, translation: CGPoint) {
    guard videoZoom > 1 else { return }
    if state == .began { zoomDragging = true; zoomPanStart = videoOffset; onAction?("interaction") }
    if state == .changed {
      videoOffset = CGPoint(x: zoomPanStart.x+translation.x, y: zoomPanStart.y+translation.y)
      clampVideoOffset(); onZoom?(videoZoom)
    }
    if [.ended, .cancelled, .failed].contains(state) { zoomDragging = false; onAction?("interaction") }
  }
  @objc private func dragToMinimize(_ pan: UIPanGestureRecognizer) {
    let distance = max(0, pan.translation(in: self).y)
    let preview = [videoView, commentViewport, videoDim, header, controls, centerControls, loadingButton, displayedStatus]
    if pan.state == .changed || pan.state == .began {
      if pan.state == .began { insertSubview(panel, belowSubview: videoView) }
      let offset = min(distance, max(0, bounds.height - normalVideoFrame.maxY))
      preview.forEach { $0.transform = CGAffineTransform(translationX: 0, y: offset) }
      return
    }
    if pan.state == .ended && (distance > 60 || (distance > 10 && pan.velocity(in: self).y > 500)) {
      onAction?("minimize")
    }
    UIView.animate(withDuration: miniature || UIAccessibility.isReduceMotionEnabled ? 0 : 0.18) {
      preview.forEach { $0.transform = .identity }
    }
    insertSubview(panel, aboveSubview: centerControls)
  }
  @objc private func dragOrientation(_ gesture: UIPanGestureRecognizer) {
    updateOrientation(state: gesture.state, translation: gesture.translation(in: self).y,
      startY: gesture.location(in: self).y-gesture.translation(in: self).y)
  }
  private func updateOrientation(state: UIGestureRecognizer.State, translation: CGFloat, startY: CGFloat? = nil) {
    if state == .began {
      orientationCompletion?.cancel(); orientationWasWide = isWide; orientationDragging = true
      orientationPending = false; orientationProgress = 0; orientationTranslation = 0
      if orientationWasWide {
        // Match the pictured lower position; translation itself has no cap.
        orientationDistance = max(1, bounds.height*0.35-videoView.frame.minY)
        orientationScale = 1
      } else {
        // Only fill the space above the movie, including the status area.
        // The lower edge stays at the information panel throughout the drag.
        orientationDistance = max(1, videoView.frame.minY-bounds.minY)
        orientationScale = max(1, (videoView.frame.maxY-bounds.minY)/max(1, videoView.bounds.height))
      }
      onAction?("orientation-begin"); showControls(false); updateDiagnostics()
    }
    guard orientationDragging else { return }
    let directed = orientationWasWide ? translation : -translation
    orientationTranslation = max(0, directed)
    orientationProgress = max(0, directed/orientationDistance)
    applyOrientationPreview()
    if state == .ended && orientationProgress >= 1 && !orientationPending {
      commitOrientationPreview()
    }
    if [.ended, .cancelled, .failed].contains(state) {
      orientationDragging = false
      if !orientationPending { cancelOrientationPreview() }
    }
  }
  private func commitOrientationPreview() {
    orientationPending = true
    let fallback = DispatchWorkItem { [weak self] in self?.cancelOrientationPreview() }
    orientationCompletion = fallback
    // This is only cleanup for a denied rotation, not a delay before rotation.
    DispatchQueue.main.asyncAfter(deadline: .now()+0.8, execute: fallback)
    onAction?(orientationWasWide ? "orientation:portrait" : "orientation:landscape")
  }
  private func applyOrientationPreview() {
    guard orientationWasWide == isWide else { return }
    if orientationProgress <= 0 {
      [videoView, pipCover, videoDim].forEach { $0.transform = .identity }
      restoreOrientationOrder(); return
    }
    if !orientationPreviewRaised {
      // The fixed information panel must not mask the expanding movie.
      [videoView, commentViewport, pipCover, videoDim].forEach(bringSubviewToFront); orientationPreviewRaised = true
    }
    let scale = 1+min(1, orientationProgress)*(orientationScale-1)
    let transform = orientationWasWide ? CGAffineTransform(translationX: 0, y: orientationTranslation)
      : CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: 0, ty: -(scale-1)*videoView.bounds.height/2)
    [videoView, pipCover, videoDim].forEach { $0.transform = transform }
  }
  private func restoreOrientationOrder() {
    guard orientationPreviewRaised else { return }; orientationPreviewRaised = false
    for (index, view) in [videoView, commentViewport, pipCover, videoDim].enumerated() { insertSubview(view, at: index) }
  }
  // Called inside the system rotation transaction, so the preview morphs into
  // the new fitted frame instead of snapping back before the screen rotates.
  @objc func finishOrientationTransition() {
    orientationCompletion?.cancel(); orientationCompletion = nil
    orientationDragging = false; orientationPending = false; orientationProgress = 0
    orientationViews.forEach { $0.transform = .identity }
    restoreOrientationOrder()
    updateDiagnostics()
  }
  @objc func cancelOrientationPreview() {
    orientationCompletion?.cancel(); orientationCompletion = nil
    orientationDragging = false; orientationPending = false; orientationProgress = 0
    updateDiagnostics()
    UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.22, delay: 0,
      options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
      self.orientationViews.forEach { $0.transform = .identity }
    } completion: { [weak self] _ in
      guard let self, !self.orientationDragging && !self.orientationPending else { return }
      self.restoreOrientationOrder()
    }
  }
  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { comments.count }
  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "comment", for: indexPath), item = comments[indexPath.row]
    var config = cell.defaultContentConfiguration(); config.textProperties.color = .white
    config.text = item.text; config.textProperties.font = .systemFont(ofSize: 13)
    config.secondaryText = isLive ? item.postedAt.map { liveCommentDate.string(from:Date(timeIntervalSince1970:$0)) } ?? "—" : String(format: "%d:%02d", Int(item.time) / 60, Int(item.time) % 60)
    config.secondaryTextProperties.color = NeoStyle.muted
    cell.contentConfiguration = config; cell.backgroundColor = NeoStyle.paper; return cell
  }
  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true); guard !isLive else { return }; onAction?("seekto:\(comments[indexPath.row].time)")
  }
  func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { if scrollView === commentList { setCommentFollowing(false) } }
  @objc func shutdown() { clearTransientNotice(); finishOrientationTransition(); task?.cancel(); relatedTask?.cancel(); logoTask?.cancel(); popup?.dismiss(); onAction = nil }
  deinit { task?.cancel(); relatedTask?.cancel(); logoTask?.cancel() }

#if targetEnvironment(simulator)
  static func checkNoticeExpiry(_ completion: @escaping (Bool) -> Void) {
    let ui = NeoPlayerChrome(title: "Notice expiry fixture")
    ui.updateIssue("annict", message: "Annictへ自動記録できませんでした。")
    DispatchQueue.main.asyncAfter(deadline: .now()+2.7) {
      let stillVisible = ui.transientNoticeVisible
      ui.updateIssue("annict", message: "Annictへ自動記録できませんでした。")
      DispatchQueue.main.asyncAfter(deadline: .now()+0.6) {
        let expired = !ui.transientNoticeVisible
        ui.shutdown()
        completion(stillVisible && expired)
      }
    }
  }
  @objc static func runFeedbackChecks() -> [String:Bool] {
    let host = UIViewController(), child = UIViewController(), chrome = NeoPlayerChrome(title:"Feedback fixture")
    host.addChild(child); host.view.addSubview(child.view); child.didMove(toParent:host); child.view.addSubview(chrome)
    child.view.frame = CGRect(x:0,y:0,width:844,height:390); chrome.frame = child.view.bounds
    chrome.showSettings("comments"); chrome.layoutIfNeeded()
    var checks = ["commentSelectionFirst":chrome.stack.arrangedSubviews.first === chrome.commentTracks,
      "phoneClosePreserved":abs(chrome.panelClose.frame.midX-chrome.panel.bounds.width*5/6)<0.5,
      "remainingSettingsOrder":chrome.stack.arrangedSubviews.firstIndex(of:chrome.commentSize)! < chrome.stack.arrangedSubviews.firstIndex(of:chrome.commentOpacity)!]
    child.view.frame = CGRect(x:0,y:0,width:1366,height:1024); chrome.frame = child.view.bounds; chrome.setNeedsLayout(); chrome.layoutIfNeeded()
    checks["padTraitApplied"] = chrome.traitCollection.userInterfaceIdiom == .pad
    checks["padCloseAtRight"] = abs(chrome.panel.bounds.width-chrome.panelClose.frame.maxX-max(8,chrome.panel.safeAreaInsets.right)) < 0.5
    checks["closeTouchTarget"] = chrome.panelClose.bounds.size == CGSize(width:44,height:44)
    chrome.configure(["live":true,"name":"Synthetic live"]); chrome.selectPanel("comments",toggle:false); chrome.layoutIfNeeded()
    let stamp = 1793404800.0
    let rows: [[String:Any]] = (0..<100).map { ["id":$0,"time":Double($0),"text":"Live row \($0)","postedAt":stamp+Double($0)] }
    chrome.updateCommentPosition(50.5); chrome.setCommentRows(rows,version:1)
    checks["followsLatestLiveComment"] = chrome.lastCommentIndex == 99
    checks["liveCommentHeaderOmitsCount"] = chrome.panelTitle.text == "コメント"
    let cell = chrome.tableView(chrome.commentList,cellForRowAt:IndexPath(row:50,section:0))
    let content = cell.contentConfiguration as? UIListContentConfiguration
    checks["wallClockDisplayed"] = content?.secondaryText == chrome.liveCommentDate.string(from:Date(timeIntervalSince1970:stamp+50)) && content?.secondaryText?.split(separator:":").count == 3
    chrome.scrollViewWillBeginDragging(chrome.commentList); chrome.commentList.setContentOffset(CGPoint(x:0,y:1000),animated:false); chrome.commentList.layoutIfNeeded()
    let anchor = chrome.commentList.indexPathsForVisibleRows?.first
    let anchorID = anchor.map { chrome.comments[$0.row].id }
    let before = anchor.map { chrome.commentList.rectForRow(at:$0).minY-chrome.commentList.contentOffset.y }
    chrome.setCommentRows(Array(rows.dropFirst(10))+[["id":100,"time":100.0,"text":"Next","postedAt":stamp+100]],version:2)
    if let anchorID, let before, let index = chrome.comments.firstIndex(where: { $0.id == anchorID }) {
      checks["pastLogAnchorPreserved"] = abs(chrome.commentList.rectForRow(at:IndexPath(row:index,section:0)).minY-chrome.commentList.contentOffset.y-before) < 1
    } else { checks["pastLogAnchorPreserved"] = false }
    checks["manualReadingStopsFollowing"] = !chrome.followsComments
    chrome.updateCommentPosition(80.5); chrome.followButton.sendActions(for:.touchUpInside)
    checks["returnResumesFollowing"] = chrome.followsComments && chrome.comments[chrome.lastCommentIndex].id == 100
    chrome.updateCommentPosition(90.5)
    checks["continuesFollowing"] = chrome.comments[chrome.lastCommentIndex].id == 100
    let image = UIGraphicsImageRenderer(size:chrome.bounds.size).image { _ in chrome.drawHierarchy(in:chrome.bounds,afterScreenUpdates:true) }
    try? image.pngData()?.write(to:NeoPiPSmoke.directory.appendingPathComponent("feedback-pad-panel.png"))
    let overlay = NeoCommentOverlay(frame:.zero); overlay.configureLive(); chrome.bindCommentSettings(overlay)
    overlay.onChange = { [weak chrome, weak overlay] in
      guard let chrome, let overlay else { return }; chrome.setCommentRows(overlay.panelComments(),version:overlay.panelVersion)
    }
    func liveRows(_ start: Int, _ count: Int) -> [[String:Any]] { (start..<start+count).compactMap { NeoLiveCommentCommand.row(["content":"Browse \($0)"],at:Double($0)) } }
    overlay.appendLiveComments(liveRows(0,600)); chrome.scrollViewWillBeginDragging(chrome.commentList)
    overlay.appendLiveComments(liveRows(600,50))
    checks["manualUIProtectsLog"] = chrome.comments.count == 550 && !chrome.followsComments
    chrome.followButton.sendActions(for:.touchUpInside)
    checks["returnUITrimsLogAndFollowsTail"] = chrome.comments.count == 500 && chrome.comments.last?.id == 649 && chrome.lastCommentIndex == 499
    chrome.setPanel(false)
    let wasEnabled = overlay.enabled
    chrome.doubleTapCommentButton()
    let expectedIcon = wasEnabled ? "ChatBubbleOffSymbol" : "ChatBubbleSymbol"
    checks["commentToggleKeepsPanelClosed"] = overlay.enabled != wasEnabled && !chrome.panelOpen &&
      chrome.commentButton.image(for: .normal)?.pngData() == NeoIcon.image(expectedIcon).pngData()
    chrome.doubleTapCommentButton()
    checks["commentToggleRestoresRendering"] = overlay.enabled == wasEnabled
    overlay.stop()
    chrome.configure(["videoFileType":"ts"])
    chrome.updateSubtitleTracks([["index":0,"name":"ARIB captions","selected":true]])
    let filled = chrome.subtitleButton.image(for:.normal)?.pngData()
    checks["tsSubtitleFilledWhenSelected"] = chrome.subtitleButton.accessibilityValue == "有効" && filled == NeoIcon.image("Subtitles").pngData()
    chrome.updateSubtitleTracks([["index":0,"name":"ARIB captions","selected":false]])
    checks["tsSubtitleOutlinedWhenDisabled"] = chrome.subtitleButton.accessibilityValue == "無効" && chrome.subtitleButton.image(for:.normal)?.pngData() == NeoIcon.image("SubtitlesOutlined").pngData() && filled != chrome.subtitleButton.image(for:.normal)?.pngData()
    chrome.configure(["videoFileType":"encoded"]); chrome.updateSubtitleTracks([["index":0,"name":"ASS","selected":true]])
    checks["encodedSubtitleKeepsPicker"] = chrome.subtitleButton.accessibilityLabel == "字幕" && chrome.subtitleButton.image(for:.normal)?.pngData() == NeoIcon.image("SubtitlesOutlined").pngData()
    chrome.configure([:]); chrome.updatePlayback(false,current:90,duration:120)
    checks["recordedTimeUnchanged"] = chrome.timeLabel.text == "1:30 / 2:00"
    var commentPanelRequests = 0
    chrome.onAction = { action in if action == "comment-list" { commentPanelRequests += 1 } }
    chrome.setCommentRows([], version: 20)
    chrome.tapCommentButton()
    let initialCommentHeader = chrome.panelTitle.text
    chrome.tapCommentButton()
    checks["commentTapKeepsListOpen"] = chrome.wantsCommentRows && commentPanelRequests == 1
    let recordedRows: [[String: Any]] = (0..<1234).map { ["id": $0, "time": Double($0), "text": "Comment"] }
    chrome.setCommentRows(recordedRows, version: 21)
    checks["recordedCommentHeaderGroupsThousands"] = initialCommentHeader == "コメント (0)" &&
      chrome.panelTitle.text == "コメント (1,234)"
    chrome.setCommentRows(Array(recordedRows.prefix(6)), version: 22)
    checks["recordedCommentHeaderRefreshes"] = chrome.panelTitle.text == "コメント (6)"

    let referenceButton = UIButton(type: .system)
    referenceButton.setImage(NeoIcon.image("ChatBubbleOutlineOutlined"), for: .normal)
    let button = chrome.commentButton
    checks["commentIconsKeepPlacement"] = [CGSize(width: 390, height: 844), CGSize(width: 844, height: 390)].allSatisfy { size in
      chrome.frame.size = size
      chrome.setNeedsLayout(); chrome.layoutIfNeeded()
      referenceButton.bounds = button.bounds
      let reference = referenceButton.imageRect(forContentRect: referenceButton.contentRect(forBounds: referenceButton.bounds))
      return [true, false].allSatisfy { enabled in
        chrome.updateCommentButton(enabled: enabled)
        return button.frame == CGRect(x: 80, y: 0, width: 40, height: 44) && reference.size == CGSize(width: 24, height: 24) &&
          button.imageRect(forContentRect: button.contentRect(forBounds: button.bounds)) == reference
      }
    }
    checks.merge(notificationChecks()) { _, new in new }
    chrome.shutdown(); return checks
  }
  private func runDiagnosticsChecks() -> [String: Bool] {
    let handler = onAction; onAction = { _ in }; defer { onAction = handler }
    let oldTime = current, oldDuration = duration, oldRemaining = remainingTime, oldStatus = statusLabel.text
    updatePlayback(true, current: 60, duration: 120)
    timeline.sendActions(for: .touchDown); timeline.value = 0.75; timeline.sendActions(for: .valueChanged)
    updatePlayback(true, current: 61, duration: 120)
    let preview = timeLabel.text == "1:30 / 2:00"
    remainingTime = true; updateTime(); let remaining = timeLabel.text == "−0:30 / 2:00"
    remainingTime = false; previewSeek(95); updatePlayback(true, current: 62, duration: 120)
    let pending = timeLabel.text == "1:35 / 2:00"
    finishSeekPreview(); let restored = timeLabel.text == "1:02 / 2:00"
    var stable = true
    for percent in 1...3 {
      updateBuffering(true, progress: Float(percent) / 100)
      // Other notifications continue updating the diagnostic source label.
      statusLabel.text = "PLAY · Playing"; updateDiagnostics()
      stable = stable && !displayedStatus.isHidden && displayedStatus.text == "バッファリング \(percent)%"
    }
    updateBuffering(false, progress: 1); let cleared = displayedStatus.isHidden
    updateLoading("コメント字幕を抽出・取得中"); showControls(false)
    let loadingCenter = !loadingButton.isHidden && loadingSpinner.isAnimating && statusLabel.isHidden && displayedStatus.text == "コメント字幕を抽出・取得中"
    let aligned = abs(loadingButton.frame.midX-centerControls.frame.midX) < 1
    updateLoading(nil); showControls(true)
    let oldRanges = downloadedRanges
    updateDownloadedRanges([[0, 30], [60, 90]])
    timeline.layoutIfNeeded()
    let painted = (timeline as? NeoPlayerSeekSlider)?.smokeDownloadedTrack() == true
    // Growing the duration changes the mapping without altering the cached intervals.
    updatePlayback(true, current: 62, duration: 240)
    let durationMapped = (timeline as? NeoPlayerSeekSlider)?.smokeDownloadedTrack() == true
    updateDownloadedRanges([])
    let emptied = (timeline as? NeoPlayerSeekSlider)?.smokeDownloadedTrack() == true
    updateDownloadedRanges(oldRanges)
    NeoPlaybackDiagnostics.record("smoke.numeric", fields: ["targetMs": 10000])
    let exported = NeoPlaybackDiagnostics.exportURL().flatMap { try? Data(contentsOf: $0) }
    let logValid = exported.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["events"] != nil
    remainingTime = oldRemaining; updatePlayback(false, current: oldTime, duration: oldDuration)
    statusLabel.text = oldStatus; updateDiagnostics()
    return Self.notificationChecks().merging(["seekDragPreviewsTime": preview, "seekDragPreviewsRemainingTime": remaining,
      "pendingSeekKeepsTargetTime": pending, "seekCancelRestoresActualTime": restored,
      "bufferProgressSurvivesOtherStatusUpdates": stable, "bufferCompletionHidesStatus": cleared,
      "downloadedTrackKeepsGaps": painted, "downloadedTrackRescalesWithDuration": durationMapped,
      "downloadedTrackClearsAfterEviction": emptied,
      "centralLoadingIgnoresHUDVisibility": loadingCenter, "spinnerReplacesCentralPlay": aligned,
      "numericPlaybackLogExportsJSON": logValid]) { _, new in new }
  }
  private func checkAudioChoices(_ routed: () -> Bool) -> Bool {
    updateAudioTracks(["音声 1 / 日本語", "音声 2 / 英語"], selected: 0, busy: false)
    let audioChoices = stack.arrangedSubviews.suffix(2).compactMap { $0 as? UIButton }
    let audioSelection = audioChoices.count == 2 && audioChoices[0].accessibilityTraits.contains(.selected)
      && !audioChoices[1].accessibilityTraits.contains(.selected)
    audioChoices.last?.sendActions(for: .touchUpInside)
    let audioRouted = routed()
    updateAudioTracks(["音声 1 / 日本語", "音声 2 / 英語"], selected: 1, busy: true)
    let audioDisabled = stack.arrangedSubviews.suffix(2).compactMap { $0 as? UIButton }.allSatisfy { !$0.isEnabled }
    updateAudioTracks(["音声 1"], selected: 0, busy: false)
    let singleAudioHidden = !stack.arrangedSubviews.contains { ($0 as? UILabel)?.text == "音声" }
    return audioSelection && audioRouted && audioDisabled && singleAudioHidden && categoryButtons[2].title(for: .normal) == "字幕/音声"
  }
  static func audioPanelChecks() -> [String:Bool] {
    let chrome = NeoPlayerChrome(title:"Audio")
    defer { chrome.shutdown() }
    chrome.frame = CGRect(x:0,y:0,width:390,height:844)
    var actions = [String]()
    chrome.onAction = { actions.append($0) }
    chrome.showSettings("subtitles")
    let choices = chrome.checkAudioChoices { actions.contains("audio:1") }
    return ["commentTapTiming":NeoPlayerCommentButton.smokeTapTiming(), "audioChoices":choices]
  }
  private func runSettingsChecks() -> [String: Bool] {
    let oldTracks = subtitleTracks, oldCategory = settingsCategory, handler = onAction
    let oldAudio = audioLabels, oldSelectedAudio = selectedAudio, oldAudioBusy = audioBusy
    let oldEnabled = commentOverlay?.enabled, oldSize = commentOverlay?.sizeMultiplier, oldOpacity = commentOverlay?.opacity
    var actions: [String] = []; onAction = { actions.append($0) }
    showSettings("comments")
    let before = stack.arrangedSubviews
    commentSize.value = 1.5; commentSize.sendActions(for: .valueChanged)
    commentOpacity.value = 0.4; commentOpacity.sendActions(for: .valueChanged)
    commentToggle.isOn = false; commentToggle.sendActions(for: .valueChanged)
    let applied = commentOverlay?.sizeMultiplier == 1.5 && commentOverlay?.opacity == 0.4 && commentOverlay?.enabled == false
      && commentOverlay?.compositionState.size == 1.5 && commentOverlay?.compositionState.opacity == 0.4 && commentOverlay?.compositionState.enabled == false
    let stable = zip(before, stack.arrangedSubviews).allSatisfy { $0 === $1 } && before.count == stack.arrangedSubviews.count
    let reopenedOverlay = NeoCommentOverlay(frame: .zero)
    let persisted = reopenedOverlay.sizeMultiplier == 1.5 && reopenedOverlay.opacity == 0.4 && !reopenedOverlay.enabled
    reopenedOverlay.stop()
    showSettings("general"); showSettings("comments")
    let panelRetained = commentSize.value == 1.5 && commentOpacity.value == 0.4 && !commentToggle.isOn
    if let oldEnabled, let oldSize, let oldOpacity {
      commentOverlay?.enabled = oldEnabled; commentOverlay?.setSize(oldSize); commentOverlay?.setOpacity(oldOpacity)
    }
    updateSubtitleTracks([["index": 0, "name": "NicoJK ASS", "selected": true],
      ["index": 1, "name": "ASS", "detail": "弾幕"], ["index": 3, "name": "日本語 ASS", "selected": false]])
    showSettings("subtitles")
    let filtered = subtitleTracks.count == 1 && subtitleTracks.first?["index"] as? Int == 3
    (stack.arrangedSubviews.last as? UIButton)?.sendActions(for: .touchUpInside)
    let routed = actions.contains("subtitle:3") && !actions.contains("subtitle:0") && !actions.contains("subtitle:1")
    let audioChoicesOK = checkAudioChoices { actions.contains("audio:1") }
    updateAudioTracks(oldAudio, selected: oldSelectedAudio, busy: oldAudioBusy)
    let categories = categoryButtons.map(\.accessibilityIdentifier) == ["player-settings-general", "player-settings-comments", "player-settings-subtitles"]
      && categoryButtons[2].tintColor == NeoStyle.accent && categoryButtons.prefix(2).allSatisfy { $0.tintColor == NeoStyle.muted }
      && categoryButtons[0].frame.maxX == categoryButtons[1].frame.minX && categoryButtons[1].frame.maxX == categoryButtons[2].frame.minX
    categoryButtons[0].sendActions(for: .touchUpInside)
    let returns = tab == "settings" && settingsCategory == "general" && panelOpen
    let retention = stack.arrangedSubviews.compactMap { $0 as? UIStackView }.flatMap(\.arrangedSubviews)
      .first { $0.accessibilityIdentifier == "player-retention-dropdown" } as? NeoSelectButton
    let retentionActions = retention?.dropdownRows ?? []
    let retentionDropdown = retention?.hasDropdown == true && retention?.menu == nil
      && retentionActions.map(\.title) == ["オフ", "30秒", "1分", "2分", "3分", "4分", "5分"]
      && retentionActions.filter(\.selected).count == 1
    let oldWait = NeoCommentOverlay.waitBeforePlayback
    let waitToggle = stack.arrangedSubviews.compactMap { $0 as? UIStackView }.flatMap(\.arrangedSubviews)
      .first { $0.accessibilityIdentifier == "player-wait-for-comments" } as? UISwitch
    waitToggle?.isOn = !oldWait; waitToggle?.sendActions(for: .valueChanged)
    let waitSaved = waitToggle != nil && NeoCommentOverlay.waitBeforePlayback == !oldWait
    NeoCommentOverlay.waitBeforePlayback = oldWait
    let generalReload = stack.arrangedSubviews.last as? UIButton
    let reloadAtBottom = generalReload?.accessibilityIdentifier == "player-settings-reload"
    generalReload?.sendActions(for: .touchUpInside)
    let reloadRouted = actions.contains("reload")
    showSettings("comments")
    let commentsNoReload = !stack.arrangedSubviews.contains { $0.accessibilityIdentifier == "player-settings-reload" }
    showSettings("subtitles")
    let subtitlesNoReload = !stack.arrangedSubviews.contains { $0.accessibilityIdentifier == "player-settings-reload" }
    showSettings("general")
    tabButtons[0].sendActions(for: .touchUpInside); tabButtons[3].sendActions(for: .touchUpInside)
    let settingsTab = tab == "settings" && settingsCategory == "general" && !panelTabs.isHidden && panelTabs.bounds.height == 72
      && tabButtons[3].accessibilityLabel == "設定" && !settingsTabs.isHidden
    let frameBefore = videoView.frame; updatePiP(true)
    let covered = !pipCover.isHidden && pipCover.frame == videoView.frame && pipCover.backgroundColor == UIColor.black && !videoView.isHidden && videoView.frame == frameBefore && centerControls.isHidden
    updatePiP(false); let restored = pipCover.isHidden && !videoView.isHidden && !centerControls.isHidden
    let cell = drawer.tableView(drawer.list, cellForRowAt: IndexPath(row: 0, section: 0))
    let shared = drawer.brand.frame.minX == drawer.contentSafeArea.left + 16 && drawer.logo.frame.minX - drawer.brand.frame.maxX == 7
      && drawer.rowHasExpectedLayout(cell)
    onAction = handler; subtitleTracks = oldTracks; subtitleKey = ""; settingsCategory = oldCategory
    return runDiagnosticsChecks().merging(["commentTapTiming": NeoPlayerCommentButton.smokeTapTiming(),
      "audioChoices": audioChoicesOK,
      "retentionDropdown": retentionDropdown, "waitForCommentsSettingPersisted": waitSaved, "settingsStayInPanel": returns, "fixedSettingsCategoryTabs": categories, "settingsBottomTab": settingsTab,
      "videoReloadOnlyAtGeneralBottom": reloadAtBottom && reloadRouted && commentsNoReload && subtitlesNoReload,
      "commentPreferencesRestoredInNewPlayer": persisted, "commentPreferencesRetainedAcrossPanels": panelRetained,
      "commentSettingsApplyToComposition": applied, "slidersRetainedDuringUpdates": stable,
      "danmakuExcludedFromSubtitles": filtered, "filteredSubtitleKeepsOriginalIndex": routed,
      "pipCoversVideoWithoutStoppingDrawable": covered, "pipRestoresVideo": restored, "sharedDrawerAlignmentAndIconSize": shared]) { first, _ in first }
  }
  // Exercise the same hit-test/ancestor filter used by the real recognizer.
  @objc func smokeTapVideoBackground() -> Bool {
    layoutIfNeeded()
    let point = CGPoint(x: videoView.frame.midX, y: videoView.frame.minY + 56)
    guard let target = hitTest(point, with: nil), acceptsVideoTap(point, target: target),
      videoTap.view === self else { return false }
    tapVideo(); return true
  }
  @objc func runInteractionChecks() -> [String: Any] {
    layoutIfNeeded()
    let initiallyAligned = panelTabRowsAligned()
    func accepted(_ view: UIView) -> Bool {
      let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: self)
      return acceptsVideoTap(point, target: hitTest(point, with: nil))
    }
    showControls(false)
    let hiddenPlayIsBackground = accepted(playButton)
    showControls(true)
    let buttonsExcluded = !accepted(playButton) && !accepted(timeButton) && !accepted(timeline)
    let blankHeader = CGPoint(x: header.frame.minX + 100, y: header.frame.midY)
    let hudBackground = acceptsVideoTap(blankHeader, target: hitTest(blankHeader, with: nil))
    let panelExcluded = !accepted(panelTabs)
    func animatedGeometry(_ view: UIView) -> Bool {
      let keys = view.layer.animationKeys() ?? []
      return keys.contains { $0.contains("position") || $0.contains("bounds") || $0.contains("transform") } ||
        view.subviews.contains(where: animatedGeometry)
    }
    var immediate = true, tabsAligned = true
    for button in tabButtons {
      button.sendActions(for: .touchUpInside)
      if tab != "comments" {
        immediate = immediate && stack.arrangedSubviews.first.map { $0.bounds.width > 0 && $0.bounds.height > 0 } == true
      }
      immediate = immediate && !animatedGeometry(panel)
      tabsAligned = tabsAligned && panelTabRowsAligned()
    }
    panelOpen = false; tab = "program"; renderPanel()
    let gestures = runNavigationChecks()
    let checks = ["rootTapRecognizer": videoTap.view === self, "hiddenButtonRevealsOnly": hiddenPlayIsBackground,
      "buttonsAndSliderExcluded": buttonsExcluded, "emptyHUDTap": hudBackground,
      "panelTapExcluded": panelExcluded, "tabsImmediateWithoutGeometryAnimation": immediate,
      "panelTabsAlignedInitially": initiallyAligned, "panelTabsStayAlignedAfterSelection": tabsAligned]
    let all = checks.merging(gestures) { _, new in new }.merging(runOrientationChecks()) { _, new in new }
      .merging(runDoubleTapChecks()) { _, new in new }.merging(runZoomChecks()) { _, new in new }
    return all.merging(["success": all.values.allSatisfy { $0 }]) { _, new in new }
  }
  private func runNavigationChecks() -> [String: Bool] {
    let savedFrame = frame, handler = onAction
    var actions: [String] = []; onAction = { actions.append($0) }
    frame = CGRect(x: 0, y: 0, width: 390, height: 844); setNeedsLayout(); layoutIfNeeded()
    let forward = CGPoint(x: 600, y: 400)
    let boundary = UIDevice.current.userInterfaceIdiom == .pad ? 0.3 : 0.4
    let top = navigationTarget(start: CGPoint(x: 200, y: 844 * (boundary-0.01)), velocity: forward) == .menu
    let lower = navigationTarget(start: CGPoint(x: 200, y: 844 * boundary), velocity: forward) == .back
    let vertical = navigationTarget(start: .zero, velocity: CGPoint(x: 100, y: 300)) == nil
    navigationAction = .back; updateNavigation(state: .began, translation: 0, velocity: 0)
    updateNavigation(state: .changed, translation: 156, velocity: 100)
    let following = actions.contains("back-begin") && actions.contains("back-progress:0.4") && !actions.contains("back-finish")
    updateNavigation(state: .cancelled, translation: 300, velocity: 800)
    let cancelled = actions.contains("back-cancel") && !actions.contains("back-finish")
    navigationAction = .back; updateNavigation(state: .began, translation: 0, velocity: 0)
    updateNavigation(state: .ended, translation: 200, velocity: 600)
    let completed = actions.contains("back-finish")
    navigationAction = .menu; updateNavigation(state: .began, translation: 0, velocity: 0)
    updateNavigation(state: .changed, translation: 160, velocity: 600)
    let dragging = drawer.frame.minX > -drawer.bounds.width && drawerDim.alpha > 0
    updateNavigation(state: .ended, translation: 200, velocity: 600)
    let opened = drawerOpen; setDrawer(false)
    frame = CGRect(x: 0, y: 0, width: 844, height: 390); setNeedsLayout(); layoutIfNeeded()
    let wide = navigationTarget(start: CGPoint(x: 300, y: 390 * 0.1), velocity: forward) == .menu &&
      navigationTarget(start: CGPoint(x: 300, y: 390 * 0.8), velocity: forward) == (UIDevice.current.userInterfaceIdiom == .pad ? .back : .menu)
    frame = savedFrame; onAction = handler; setNeedsLayout(); layoutIfNeeded()
    drawer.layer.removeAllAnimations(); drawerDim.layer.removeAllAnimations(); drawer.isHidden = true; drawerDim.isHidden = true
    return ["deviceNavigationBoundary": top && lower, "deviceLandscapeBackPolicy": wide,
      "swipeBackCompletesAndCancels": completed && cancelled, "playerBackReportsFingerProgress": following,
      "swipeDrawerOpens": dragging && opened,
      "verticalSwipeLeavesScrolling": vertical, "rootNavigationGesture": navigationPan.view === self]
  }
  @objc func runZoomChecks() -> [String: Bool] {
    let old = videoZoom, handler = onAction, zoomHandler = onZoom
    onAction = { _ in }
    var applied: CGFloat = 1
    onZoom = { applied = $0 }
    videoZoom = 1
    let height = videoView.bounds.height, start = height*0.2, travel = height-start
    let initialExpansions = zoomHaptics.expansionCount, initialReturns = zoomHaptics.returnCount
    let headerFrame = header.frame, panelFrame = panel.frame
    updateZoom(state: .began, distance: start); updateZoom(state: .changed, distance: start+travel/7)
    layoutIfNeeded()
    let compactCircle = zoomBadge.bounds.width == zoomBadge.bounds.height && zoomBadge.bounds.width <= 44 && zoomBadge.layer.cornerRadius == zoomBadge.bounds.height/2
    let expanding = abs(videoZoom-2) < 0.001 && applied == videoZoom && zoomBadge.text == "2.0×" && pinchExpanded && !pinchOriginal && !zoomBadge.isHidden
    let noNavigation = navigationTarget(start: .zero, velocity: CGPoint(x: 600, y: 0)) == nil && !orientationDirection(CGPoint(x: 0, y: 600))
    updateZoom(state: .changed, distance: height)
    let edgesReachMaximum = abs(videoZoom-8) < 0.001
    updateZoom(state: .changed, distance: height+100)
    let capped = videoZoom == 8
    updateZoom(state: .changed, distance: height+99)
    let upperReversal = videoZoom < 8
    let counts = (zoomHaptics.expansionCount, zoomHaptics.returnCount)
    updateZoom(state: .ended, distance: height+99)
    let noEndImpact = !pinching && zoomHaptics.expansionCount == counts.0 && zoomHaptics.returnCount == counts.1
    let beforeNextGesture = videoZoom
    updateZoom(state: .began, distance: videoView.bounds.height*0.9)
    let noJump = videoZoom == beforeNextGesture && videoZoom == applied
    updateZoom(state: .changed, distance: 0)
    let restored = videoZoom == 1 && zoomBadge.text == "元のサイズ" && pinchOriginal
    layoutIfNeeded()
    let originalRectangle = zoomBadge.bounds.width > zoomBadge.bounds.height && zoomBadge.layer.cornerRadius == 5 && zoomBadge.bounds.height <= 34
    updateZoom(state: .ended, distance: 0)
    updateZoom(state: .began, distance: start); updateZoom(state: .changed, distance: start/2)
    let minimum = videoZoom == 1 && pinchOriginal && !pinchExpanded && zoomBadge.text == "元のサイズ"
    updateZoom(state: .changed, distance: start/4)
    let stable = videoZoom == 1 && header.frame == headerFrame && panel.frame == panelFrame
    let onceAtMinimum = zoomHaptics.returnCount == initialReturns+2
    updateZoom(state: .changed, distance: start/4+1)
    let lowerReversal = videoZoom > 1
    let beforeInvalid = videoZoom
    updateZoom(state: .changed, distance: .nan)
    let invalidIgnored = videoZoom == beforeInvalid
    updateZoom(state: .ended, distance: start/4+1)
    let expansionTriggers = zoomHaptics.expansionCount == initialExpansions+2
    updateZoom(state: .began, distance: 0)
    let zeroStartIgnored = !pinching
    videoZoom = old; onZoom = zoomHandler; onZoom?(old); onAction = handler; zoomExpiry?.cancel(); zoomBadge.isHidden = true
    return ["compactNumericZoomCircle": compactCircle, "originalSizeUsesTextRectangle": originalRectangle,
      "pinchZoomFollowsScale": expanding, "pinchZoomMaximumEight": capped, "pinchZoomMinimumOriginal": minimum,
      "pinchZoomOriginalAcknowledgement": restored, "pinchZoomReleaseHasNoImpact": noEndImpact,
      "centerToEdgesReachesEight": edgesReachMaximum, "limitReversalImmediate": upperReversal && lowerReversal,
      "newGestureKeepsZoom": noJump, "invalidPinchIgnored": invalidIgnored && zeroStartIgnored,
      "hapticsOnlyOncePerBoundary": onceAtMinimum && expansionTriggers,
      "standardLightAndMediumWithTails": NeoZoomHaptics.expansionStyle == .light && NeoZoomHaptics.originalStyle == .medium && NeoZoomHaptics.originalTail > NeoZoomHaptics.expansionTail && NeoZoomHaptics.expansionTail > 0,
      "pinchZoomKeepsUIAndPanel": stable, "pinchExcludesNavigation": noNavigation,
      "singleFingerNavigationOnly": navigationPan.maximumNumberOfTouches == 1 && orientationPan.maximumNumberOfTouches == 1]
  }
  @objc func smokeZoomTo(_ scale: CGFloat) {
    let start = videoView.bounds.height*0.5
    updateZoom(state: .began, distance: start)
    let target = start+(min(8,max(1,scale))-videoZoom)/max(0.001,pinchGain)
    updateZoom(state: .changed, distance: max(0,target))
    updateZoom(state: .ended, distance: max(0,target))
  }
  @objc func runZoomPanChecks() -> [String: Bool] {
    smokeZoomTo(1); setNeedsLayout(); layoutIfNeeded()
    let original = videoView.frame
    smokeZoomTo(8); layoutIfNeeded()
    let fullscreen = videoView.frame == bounds && panel.isHidden
    updateZoomPan(state: .began, translation: .zero)
    updateZoomPan(state: .changed, translation: CGPoint(x: 35, y: 20))
    let follows = videoOffset.x == 35 && videoOffset.y == 20
    updateZoomPan(state: .ended, translation: CGPoint(x: 35, y: 20))
    let kept = videoOffset.x == 35 && videoOffset.y == 20
    updateZoomPan(state: .began, translation: .zero)
    updateZoomPan(state: .changed, translation: CGPoint(x: 100000, y: 100000))
    let bounded = videoOffset.x < 100000 && videoOffset.y < 100000
    updateZoomPan(state: .ended, translation: .zero)
    let exclusive = navigationTarget(start: .zero, velocity: CGPoint(x: 600, y: 0)) == nil && !orientationDirection(CGPoint(x: 0, y: 600))
    smokeZoomTo(1); layoutIfNeeded()
    return ["zoomUsesWholeDisplay": fullscreen, "zoomPanFollowsFinger": follows, "zoomPanRetainsPosition": kept,
      "zoomPanClampedToImage": bounded, "zoomPanExcludesNavigation": exclusive,
      "originalRestoresViewportAndCenter": videoView.frame == original && videoOffset == .zero]
  }
  private static func notificationChecks() -> [String: Bool] {
    let ui = NeoPlayerChrome(title: "Notification fixture")
    defer { ui.shutdown() }
    var checks = [String: Bool]()
    ui.statusLabel.text = "診断エラー・接続できません"; ui.updateDiagnostics()
    checks["diagnosticsNeverPromotedByText"] = ui.displayedStatus.isHidden && !ui.transientNoticeVisible
    ui.updateIssue("annict", message: "記録失敗")
    let first = ui.noticeExpiry
    ui.updateIssue("annict", message: "再試行失敗")
    checks["retryDoesNotExtendNotice"] = ui.transientNoticeVisible && first === ui.noticeExpiry
    ui.clearTransientNotice()
    ui.updateIssue("annict", message: "記録失敗")
    checks["noRepeatAfterExpiry"] = !ui.transientNoticeVisible
    ui.updateIssue("history", message: "履歴送信失敗")
    checks["independentNoticeSources"] = ui.transientNoticeVisible && ui.transientNotice.text == "履歴送信失敗"
    ui.updateIssue("annict", message: nil)
    ui.clearTransientNotice()
    ui.updateIssue("annict", message: "記録失敗")
    checks["noticeAfterRecovery"] = ui.transientNoticeVisible
    ui.updatePlaybackFailure("再試行してください")
    ui.updateIssue("storage", message: "保存失敗")
    ui.updateLoading("読み込み中")
    checks["failureOverridesNoticeAndLoading"] = !ui.transientNoticeVisible && !ui.displayedStatus.isHidden
      && ui.displayedStatus.text == "再試行してください" && !ui.loadingVisible
    ui.updatePlaybackFailure(nil)
    checks["loadingAfterRetry"] = ui.loadingVisible && ui.displayedStatus.text == "読み込み中"
    ui.updateRecoveryMessage("再接続中"); ui.updateLoading(nil)
    checks["connectionRecoveryVisible"] = ui.displayedStatus.text == "再接続中" && !ui.transientNoticeVisible
    ui.updateRecoveryMessage(nil)
    checks["queuedNoticeAfterRecovery"] = ui.displayedStatus.isHidden && ui.transientNoticeVisible
      && ui.transientNotice.text == "保存失敗"
    return checks
  }
  @objc func runIPadGestureChecks() -> [String: Bool] {
    runNavigationChecks().merging(runZoomChecks()) { _, new in new }
      .merging(Self.notificationChecks()) { _, new in new }
  }
  private func runOrientationChecks() -> [String: Bool] {
    let savedFrame = frame, handler = onAction, savedHUD = controlsVisible
    let savedSafeArea = smokeSafeArea; smokeSafeArea = UIEdgeInsets(top: 60, left: 0, bottom: 34, right: 0)
    var actions: [String] = []; onAction = { actions.append($0) }
    frame = CGRect(x: 0, y: 0, width: 390, height: 844); setNeedsLayout(); layoutIfNeeded()
    let portraitDirection = orientationDirection(CGPoint(x: 0, y: -600)) && !orientationDirection(CGPoint(x: 0, y: 600))
    let excluded = !acceptsVideoTap(timeline.convert(CGPoint(x: 10, y: 10), to: self), target: timeline) &&
      !acceptsVideoTap(panel.convert(CGPoint(x: 10, y: 10), to: self), target: panel)
    showControls(true)
    updateOrientation(state: .began, translation: 0)
    let hidden = !controlsVisible
    let upDistance = orientationDistance
    let videoBottom = videoView.frame.maxY, videoTop = videoView.frame.minY
    let fixedViews = [header, controls, centerControls, loadingButton, displayedStatus, panel]
    let fixedFrames = fixedViews.map(\.frame)
    updateOrientation(state: .changed, translation: -upDistance*0.5)
    let expands = videoView.transform.a > 1 && abs(videoView.frame.maxY-videoBottom) < 0.5 &&
      abs(videoView.frame.minY-videoTop/2) < 0.5
    let fixed = zip(fixedViews, fixedFrames).allSatisfy { $0.0.frame == $0.1 && $0.0.transform == .identity }
    setNeedsLayout(); layoutIfNeeded()
    let survivesLayout = videoView.transform.a > 1 && abs(videoView.frame.maxY-videoBottom) < 0.5 &&
      zip(fixedViews, fixedFrames).allSatisfy { $0.0.frame == $0.1 && $0.0.transform == .identity }
    updateOrientation(state: .cancelled, translation: -upDistance*0.5)
    let cancelled = videoView.transform == .identity && !interactionOpen && !actions.contains("orientation:landscape")
    updateOrientation(state: .began, translation: 0)
    updateOrientation(state: .changed, translation: -orientationDistance*0.99)
    let below = !actions.contains("orientation:landscape")
    updateOrientation(state: .changed, translation: -orientationDistance)
    let upperGapFilled = abs(videoView.frame.minY-bounds.minY) < 1 && abs(videoView.frame.maxY-videoBottom) < 0.5 &&
      videoView.frame.minX <= 1 && videoView.frame.maxX >= bounds.maxX-1
    let heldPortrait = !actions.contains("orientation:landscape") && orientationDragging && !orientationPending
    updateOrientation(state: .changed, translation: -orientationDistance*2)
    let upCapped = abs(videoView.frame.minY-bounds.minY) < 1 && abs(videoView.frame.maxY-videoBottom) < 0.5
    updateOrientation(state: .ended, translation: -orientationDistance)
    let landscape = actions.filter { $0 == "orientation:landscape" }.count == 1 && orientationPending
    let once = actions.filter { $0 == "orientation:landscape" }.count == 1
    finishOrientationTransition()
    smokeSafeArea = UIEdgeInsets(top: 0, left: 60, bottom: 21, right: 60)
    frame = CGRect(x: 0, y: 0, width: 844, height: 390); setNeedsLayout(); layoutIfNeeded()
    let landscapeDirection = orientationDirection(CGPoint(x: 0, y: 600)) && !orientationDirection(CGPoint(x: 0, y: -600))
    let wideFrame = videoView.frame
    updateOrientation(state: .began, translation: 0)
    let downDistance = orientationDistance
    updateOrientation(state: .changed, translation: downDistance*0.5)
    let translates = videoView.transform.a == 1 && videoView.frame.size == wideFrame.size &&
      abs(videoView.frame.minY-wideFrame.minY-downDistance*0.5) < 1
    let notEarly = !actions.contains("orientation:portrait")
    updateOrientation(state: .changed, translation: downDistance)
    let heldLandscape = !actions.contains("orientation:portrait") && orientationDragging && !orientationPending
    let triggerPosition = abs(videoView.frame.minY-bounds.height*0.35) < 1
    updateOrientation(state: .changed, translation: downDistance*3)
    let unlimited = abs(videoView.transform.ty-downDistance*3) < 1 && videoView.transform.a == 1
    updateOrientation(state: .ended, translation: downDistance*3)
    let portrait = actions.filter { $0 == "orientation:portrait" }.count == 1 && orientationPending
    finishOrientationTransition()
    smokeSafeArea = savedSafeArea; frame = savedFrame; onAction = handler; showControls(savedHUD); setNeedsLayout(); layoutIfNeeded()
    orientationViews.forEach { $0.layer.removeAllAnimations() }
    return ["movieSwipeDirection": portraitDirection && landscapeDirection,
      "movieSwipeFollowsFinger": expands && translates && survivesLayout,
      "movieSwipeKeepsInformationPanelFixed": expands && survivesLayout,
      "movieSwipeKeepsPortraitVideoBottom": expands && survivesLayout,
      "movieSwipeKeepsHUDFixed": fixed && survivesLayout,
      "movieSwipeCancellationRestoresFrame": cancelled,
      "movieSwipeLocksLandscapeAndPortrait": landscape && portrait,
      "movieSwipeTriggersOnFingerRelease": below && heldPortrait && heldLandscape && landscape && notEarly && portrait && once,
      "movieSwipeUpStopsAtScreenTop": upCapped,
      "movieSwipeTriggerMatchesUpperGap": upperGapFilled && triggerPosition,
      "movieSwipeDownHasNoTranslationCap": unlimited,
      "movieSwipeHidesControls": hidden,
      "movieSwipeExcludesSliderAndPanel": excluded, "movieSwipeRecognizerOnCommonAncestor": orientationPan.view === self]
  }
  private func runDoubleTapChecks() -> [String: Bool] {
    let saved = onAction, savedHUD = controlsVisible
    var actions: [String] = []; onAction = { actions.append($0) }
    for shown in [true, false] {
      showControls(shown)
      jumpAt(CGPoint(x: videoView.frame.minX+videoView.frame.width*0.2, y: videoView.frame.midY))
      jumpAt(CGPoint(x: videoView.frame.minX+videoView.frame.width*0.8, y: videoView.frame.midY))
    }
    let correct = actions == ["jump:-10", "jump:10", "jump:-10", "jump:10"]
    let left = CGPoint(x: playbackFrame.minX+1, y: playbackFrame.midY)
    let right = CGPoint(x: playbackFrame.maxX-1, y: playbackFrame.midY)
    let letterbox = acceptsVideoTap(left, target: self, includeLetterbox: true) && acceptsVideoTap(right, target: self, includeLetterbox: true)
    let excludesControls = !acceptsVideoTap(left, target: playButton, includeLetterbox: true)
    tapVideo(); let single = actions.last == "toggle-controls"
    onAction = saved; showControls(savedHUD)
    return ["doubleTapLetterboxAccepted": letterbox, "doubleTapExcludesControls": excludesControls,
      "doubleTapLeftRightSeekTenSeconds": correct, "doubleTapDoesNotToggleControls": !actions.dropLast().contains("toggle-controls"),
      "singleTapStillTogglesControls": single, "doubleTapRecognizerNeedsTwoTaps": videoDoubleTap.numberOfTapsRequired == 2 && videoDoubleTap.view === self]
  }
  @objc static func runSeekPresentationChecks() -> [String: Bool] {
    let chrome = NeoPlayerChrome(title: "Synthetic player")
    chrome.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
    chrome.holdRotationInsets(UIEdgeInsets(top: 0, left: 47, bottom: 21, right: 47)); chrome.layoutIfNeeded()
    var checks = chrome.runDoubleTapChecks()
    checks["landscapeCommentViewportIncludesBlackMargins"] = chrome.commentViewport.frame == chrome.bounds && chrome.normalVideoFrame.minX == 47
    checks["landscapeDimCoversCommentMargins"] = chrome.videoDim.frame == chrome.commentViewport.frame
    checks["controlsRemainAboveDim"] = chrome.subviews.firstIndex(of:chrome.videoDim)! < chrome.subviews.firstIndex(of:chrome.controls)!
    checks["blackMarginOutsideVideoAcceptsDoubleTap"] = !chrome.videoView.frame.contains(CGPoint(x: 1, y: 195)) &&
      chrome.acceptsVideoTap(CGPoint(x: 1, y: 195), target: chrome, includeLetterbox: true)
    chrome.frame = CGRect(x: 0, y: 0, width: 390, height: 844); chrome.releaseRotationInsets(); chrome.layoutIfNeeded()
    checks["portraitCommentsStayInVideo"] = chrome.commentViewport.frame == chrome.normalVideoFrame
    checks["portraitDimMatchesCommentViewport"] = chrome.videoDim.frame == chrome.commentViewport.frame
    return checks
  }
  private func panelTabRowsAligned() -> Bool {
    tabButtons.forEach { $0.layoutIfNeeded() }
    guard let first = tabButtons.first else { return false }
    return tabButtons.allSatisfy {
      $0.bounds.width > 0 && $0.glyph.frame.size == CGSize(width: 24, height: 24) &&
      $0.glyph.frame.midY == first.glyph.frame.midY && $0.caption.frame.midY == first.caption.frame.midY &&
      $0.caption.frame.width == $0.bounds.width && $0.configuration == nil
    }
  }
  @objc func checkInitialPortrait() -> Bool {
    layoutIfNeeded()
    let buttons = [jumps[0], jumps[1], playButton, jumps[2], jumps[3]]
    let nonOverlapping = zip(buttons, buttons.dropFirst()).allSatisfy { $0.frame.maxX <= $1.frame.minX }
    return !isWide && !panelOpen && !panel.isHidden && !stack.arrangedSubviews.isEmpty && title.isHidden &&
      reloadButton.isHidden && subtitleButton.isHidden && panel.frame.minY == videoView.frame.maxY &&
      videoView.frame.minY == safeAreaInsets.top && nonOverlapping && !interactionOpen
  }
  @objc func runLayoutChecks() -> [String: Any] {
    let original = frame, originalHide = autoHide; autoHide = false; showControls(true)
    frame = CGRect(x: 0, y: 0, width: 844, height: 390); setNeedsLayout(); layoutIfNeeded()
    let full = videoView.frame.minX >= safeAreaInsets.left && videoView.frame.maxX <= bounds.maxX - safeAreaInsets.right && videoView.frame.maxY == bounds.maxY
    let noBands = header.backgroundColor == UIColor.clear && controls.backgroundColor == UIColor.clear && statusLabel.backgroundColor == UIColor.clear
    let smallThumb = timeline.thumbImage(for: .normal)?.size.width == 12
    let filledPlay = playerIcon("PlayArrow", side: 60).size.width == 60
    let centered = centerControls.frame.midX == videoView.frame.midX && centerControls.frame.midY == (safeAreaInsets.top + bounds.height - safeAreaInsets.bottom) / 2 + 11
    let lowerHUD = controls.frame.minY >= bounds.height - safeAreaInsets.bottom - 80 &&
      controls.frame.maxY <= bounds.maxY && videoView.frame.maxY == bounds.maxY
    let hudShadows = [menuButton, backButton, infoButton, pipButton, commentButton, settingsButton, rotationButton, reloadButton, ruleButton, subtitleButton].allSatisfy { $0.layer.shadowOpacity > 0 && $0.backgroundColor == UIColor.clear }

    showSettings("general"); setNeedsLayout(); layoutIfNeeded()
    let side = abs(panel.frame.width / bounds.width - 1/3) < 0.01 && panel.frame.minX == videoView.frame.maxX
    let closeAligned = traitCollection.userInterfaceIdiom == .pad ? abs(panel.bounds.width-panelClose.frame.maxX-max(8,panel.safeAreaInsets.right)) < 0.5 : abs(panelClose.frame.midX - categoryButtons[2].frame.midX) < 0.5
    let landscapeTabs = panelTabRowsAligned()

    frame = CGRect(x: 0, y: 0, width: 390, height: 844); setNeedsLayout(); layoutIfNeeded()
    let below = panel.frame.minY >= videoView.frame.maxY && panel.frame.maxY == bounds.maxY && rightHeader.frame.minY == 0 && title.isHidden && reloadButton.isHidden
    let portraitTabs = panelTabRowsAligned()
    let portraitCloseHidden = panelClose.isHidden
    let portraitThumbFits = controls.frame.minY + timeline.frame.midY + 6 <= videoView.frame.maxY

    tab = "rules"; rulesLoaded = true; ruleHeading = "サンプルルール"
    records = (1...3).map { i in NeoRecording(id: i, name: "サンプル番組 #\(i)", startAt: 1791042600000, endAt: 1791044400000, isRecording: false, description: "関連する番組の説明", extended: nil, channelId: nil, channelName: nil, thumbnails: nil, videoFiles: nil) }
    renderPanel()
    tab = "settings"; renderPanel()
    var actions: [String] = []; let handler = onAction; onAction = { actions.append($0) }
    jumps.forEach { $0.sendActions(for: .touchUpInside) }; playButton.sendActions(for: .touchUpInside)
    reloadButton.sendActions(for: .touchUpInside); rotationButton.sendActions(for: .touchUpInside)
    onAction = handler
    let routing = ["jump:-30", "jump:-10", "jump:10", "jump:30", "play", "reload", "rotate"].allSatisfy { actions.contains($0) }
    let before = remainingTime; timeButton.sendActions(for: .touchUpInside); let time = remainingTime != before; remainingTime = before; updateTime()
    let settings = runSettingsChecks()
    NeoNative.writeSmoke("player-settings-smoke", settings.merging(["success": settings.values.allSatisfy { $0 }]) { _, new in new })
    panelOpen = false; tab = "program"; rulesLoaded = false; records = []; renderPanel()

    frame = original; autoHide = originalHide; setNeedsLayout(); layoutIfNeeded()
    let noCircles = ([playButton] + jumps).allSatisfy { $0.backgroundColor == UIColor.clear && $0.layer.shadowOpacity > 0 }
    return ["success": full && centered && lowerHUD && side && closeAligned && landscapeTabs && portraitTabs && portraitCloseHidden && portraitThumbFits && hudShadows && below && routing && time && noBands && smallThumb && filledPlay && noCircles && settings.values.allSatisfy { $0 }, "portraitSettingsCloseHidden": portraitCloseHidden, "noBands": noBands, "noCentralBackgrounds": noCircles, "hudIconShadows": hudShadows, "panelCloseAlignedWithSubtitle": closeAligned, "panelTabsAlignedAcrossOrientations": landscapeTabs && portraitTabs, "lowerHUDWithoutMovingVideo": lowerHUD, "portraitSeekThumbFits": portraitThumbFits, "smallThumb": smallThumb, "fullVideo": full, "centerControls": centered, "landscapePanel": side, "portraitPanel": below, "buttonRouting": routing, "timeToggle": time]
  }
  @objc func showSmokePanel(_ id: String) {
    if id == "settings" { settingsCategory = "general" }
    tab = id == "controls" ? "program" : id; panelOpen = id != "controls"; panel.isHidden = !panelOpen; panel.alpha = 1
    if id == "rules" {
      rulesLoaded = true; ruleHeading = "サンプルルール"
      records = (1...3).map { i in NeoRecording(id: i, name: "サンプル番組 #\(i)", startAt: 1791042600000, endAt: 1791044400000, isRecording: false, description: "関連する番組の説明", extended: nil, channelId: nil, channelName: nil, thumbnails: nil, videoFiles: nil) }
    }
    renderPanel(); showControls(true); setNeedsLayout(); layoutIfNeeded()
  }
  @objc func smokeSeekThumbSize() -> Bool {
    let image = timeline.currentThumbImage
    let rect = timeline.thumbRect(forBounds: timeline.bounds, trackRect: timeline.trackRect(forBounds: timeline.bounds), value: timeline.value)
    return image?.size.width == 12 && rect.width <= 16 && timeline.bounds.height >= 32
  }
  @objc func smokeSeekThumbMetrics() -> [String: NSNumber] {
    let rect = timeline.thumbRect(forBounds: timeline.bounds, trackRect: timeline.trackRect(forBounds: timeline.bounds), value: timeline.value)
    return ["imageWidth": NSNumber(value: Double(timeline.currentThumbImage?.size.width ?? -1)),
      "thumbWidth": NSNumber(value: Double(rect.width)), "height": NSNumber(value: Double(timeline.bounds.height))]
  }
  @objc func snapshotSettings(_ category: String, name: String) {
    showSettings(category); layoutIfNeeded(); snapshot(name)
  }
  @objc func snapshotDrawer(_ name: String) {
    UIView.performWithoutAnimation { setDrawer(true); layoutIfNeeded() }; snapshot(name)
    UIView.performWithoutAnimation { setDrawer(false); layoutIfNeeded() }
  }
  @objc func snapshotPiPNotice(_ name: String) {
    updatePiP(true); snapshot(name); updatePiP(false)
  }
  @objc func snapshot(_ name: String) {
    // Capture the settled layout, independently of the fade/resize phase.
    // Interaction tests above exercise the actual animated presentation.
    layoutIfNeeded()
    func settle(_ view: UIView) { view.layer.removeAllAnimations(); view.subviews.forEach(settle) }
    settle(self)
    let image = UIGraphicsImageRenderer(size: bounds.size).image { _ in drawHierarchy(in: bounds, afterScreenUpdates: true) }
    if let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first { try? image.pngData()?.write(to: directory.appendingPathComponent(name + ".png")) }
  }
#endif
}

// Fixed icon and caption slots keep the four tabs aligned on their first
// appearance, independent of UIKit's deferred configuration/font updates.
private final class NeoPlayerPanelTab: UIButton {
  let glyph = UIImageView(), caption = NeoStyle.label(size: 12)
  init(label: String, icon: String) {
    super.init(frame: .zero)
    accessibilityLabel = label; caption.text = label; caption.textAlignment = .center
    glyph.image = NeoIcon.image(icon); glyph.contentMode = .scaleAspectFit
    [glyph, caption].forEach { $0.isUserInteractionEnabled = false; $0.isAccessibilityElement = false; addSubview($0) }
  }
  required init?(coder: NSCoder) { fatalError() }
  func setActive(_ active: Bool) {
    tintColor = active ? NeoStyle.accent : NeoStyle.muted
    glyph.tintColor = tintColor; caption.textColor = tintColor
    caption.font = .systemFont(ofSize: active ? 14 : 12)
    accessibilityTraits = active ? [.button, .selected] : .button
    setNeedsLayout()
  }
  override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }
  override func layoutSubviews() {
    super.layoutSubviews()
    glyph.frame = CGRect(x: bounds.midX - 12, y: 8, width: 24, height: 24)
    caption.frame = CGRect(x: 0, y: 36, width: bounds.width, height: 24)
  }
}

private final class NeoPlayerGenreBadges: UIView {
  private var badges: [UILabel] = []
  private var measuredHeight: CGFloat = 24
  init(_ genres: [String]) {
    super.init(frame: .zero)
    for genre in genres {
      let label = NeoStyle.label(genre, size: 12, bold: true); label.textAlignment = .center
      label.backgroundColor = .white.withAlphaComponent(0.16); label.layer.cornerRadius = 4; label.clipsToBounds = true
      addSubview(label); badges.append(label)
    }
  }
  required init?(coder: NSCoder) { fatalError() }
  override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: measuredHeight) }
  override func layoutSubviews() {
    super.layoutSubviews(); guard bounds.width > 0 else { return }
    var x: CGFloat = 0, y: CGFloat = 0
    for badge in badges {
      let width = min(bounds.width, ceil(badge.intrinsicContentSize.width) + 16)
      if x > 0 && x + width > bounds.width { x = 0; y += 28 }
      badge.frame = CGRect(x: x, y: y, width: width, height: 24); x += width + 6
    }
    if measuredHeight != y + 24 { measuredHeight = y + 24; invalidateIntrinsicContentSize() }
  }
}

private final class NeoPlayerRecordRow: UIControl {
  private let thumbnail = NeoThumbnail(), title = NeoStyle.label(size: 14, bold: true)
  private let date = NeoStyle.label(size: 12, muted: true), summary = NeoStyle.label(size: 12, muted: true)
  private let hasThumbnail: Bool
  init(item: NeoRecording, date: String, current: Bool, api: NeoAPI?) {
    hasThumbnail = item.thumbnails?.first != nil
    super.init(frame: .zero)
    backgroundColor = current ? .white.withAlphaComponent(0.16) : NeoStyle.background
    layer.cornerRadius = 4; clipsToBounds = true; layer.borderWidth = 1; layer.borderColor = (current ? NeoStyle.accent : NeoStyle.border).cgColor
    title.text = item.name; self.date.text = date; summary.text = item.description
    [thumbnail, title, self.date, summary].forEach { $0.isUserInteractionEnabled = false; addSubview($0) }
    thumbnail.isHidden = !hasThumbnail; thumbnail.load(item.thumbnails?.first.flatMap { api?.url("/thumbnails/\($0)") })
    heightAnchor.constraint(equalToConstant: 78).isActive = true; accessibilityLabel = item.name
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() {
    super.layoutSubviews(); thumbnail.frame = CGRect(x: 0, y: 0, width: 112, height: bounds.height)
    let x: CGFloat = hasThumbnail ? 122 : 10, width = max(0, bounds.width - x - 10)
    title.frame = CGRect(x: x, y: 7, width: width, height: 22)
    date.frame = CGRect(x: x, y: 31, width: width, height: 18)
    summary.frame = CGRect(x: x, y: 51, width: width, height: 18)
  }
}

// Labels copied from core/program.ts, including the reserved and extended genres.
enum NeoPlayerGenres {
  static let major = ["ニュース・報道", "スポーツ", "情報・ワイドショー", "ドラマ", "音楽", "バラエティ", "映画", "アニメ・特撮", "ドキュメンタリー・教養", "劇場・公演", "趣味・教育", "福祉", "予備", "予備", "拡張", "その他"]
  static let minor: [[String]] = [["定時・総合", "天気", "特集・ドキュメント", "政治・国会", "経済・市況", "海外・国際", "解説", "討論・会談", "報道特番", "ローカル・地域", "交通", "", "", "", "", "その他"], ["スポーツニュース", "野球", "サッカー", "ゴルフ", "その他の球技", "相撲・格闘技", "オリンピック・国際大会", "マラソン・陸上・水泳", "モータースポーツ", "マリン・ウィンタースポーツ", "競馬・公営競技", "", "", "", "", "その他"], ["芸能・ワイドショー", "ファッション", "暮らし・住まい", "健康・医療", "ショッピング・通販", "グルメ・料理", "イベント", "番組紹介・お知らせ", "", "", "", "", "", "", "", "その他"], ["国内ドラマ", "海外ドラマ", "時代劇", "", "", "", "", "", "", "", "", "", "", "", "", "その他"], ["国内ロック・ポップス", "海外ロック・ポップス", "クラシック・オペラ", "ジャズ・フュージョン", "歌謡曲・演歌", "ライブ・コンサート", "ランキング・リクエスト", "カラオケ・のど自慢", "民謡・邦楽", "童謡・キッズ", "民族音楽・ワールドミュージック", "", "", "", "", "その他"], ["クイズ", "ゲーム", "トークバラエティ", "お笑い・コメディ", "音楽バラエティ", "旅バラエティ", "料理バラエティ", "", "", "", "", "", "", "", "", "その他"], ["洋画", "邦画", "アニメ", "", "", "", "", "", "", "", "", "", "", "", "", "その他"], ["国内アニメ", "海外アニメ", "特撮", "", "", "", "", "", "", "", "", "", "", "", "", "その他"], ["社会・時事", "歴史・紀行", "自然・動物・環境", "宇宙・科学・医学", "カルチャー・伝統文化", "文学・文芸", "スポーツ", "ドキュメンタリー全般", "インタビュー・討論", "", "", "", "", "", "", "その他"], ["現代劇・新劇", "ミュージカル", "ダンス・バレエ", "落語・演芸", "歌舞伎・古典", "", "", "", "", "", "", "", "", "", "", "その他"], ["旅・釣り・アウトドア", "園芸・ペット・手芸", "音楽・美術・工芸", "囲碁・将棋", "麻雀・パチンコ", "車・オートバイ", "コンピュータ・ＴＶゲーム", "会話・語学", "幼児・小学生", "中学生・高校生", "大学生・受験", "生涯教育・資格", "教育問題", "", "", "その他"], ["高齢者", "障害者", "社会福祉", "ボランティア", "手話", "文字（字幕）", "音声解説", "", "", "", "", "", "", "", "", "その他"], [], [], ["BS／地上デジタル放送用番組付属情報", "広帯域CSデジタル放送用拡張", "", "サーバー型番組付属情報", "IP放送用番組付属情報"], ["", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "その他"]]
  static func labels(_ item: NeoRecording) -> [String] {
    [(item.genre1, item.subGenre1), (item.genre2, item.subGenre2), (item.genre3, item.subGenre3)].compactMap { genre, sub in
      guard let genre else { return nil }
      let name = major.indices.contains(genre) ? major[genre] : "ジャンル \(genre)"
      guard let sub, minor.indices.contains(genre), minor[genre].indices.contains(sub), !minor[genre][sub].isEmpty else { return name }
      return name + " / " + minor[genre][sub]
    }
  }
}

// Explicit artwork prevents iOS 26 from substituting a large Liquid Glass thumb.
private final class NeoPlayerSeekSlider: UISlider {
  private let baseTrack = CAShapeLayer(), downloadedTrack = CAShapeLayer()
  private var downloadedRanges: [[NSNumber]] = [], mediaDuration = 0.0
  private var lastTrackRect = CGRect.null
  override init(frame: CGRect) {
    super.init(frame: frame)
    baseTrack.fillColor = UIColor.white.withAlphaComponent(0.35).cgColor
    downloadedTrack.fillColor = UIColor.white.withAlphaComponent(0.7).cgColor
    layer.insertSublayer(downloadedTrack, at: 0); layer.insertSublayer(baseTrack, at: 0)
    for (state, side) in [(UIControl.State.normal, CGFloat(12)), (.highlighted, CGFloat(16)), (.disabled, CGFloat(12))] {
      let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
        NeoStyle.accent.setFill(); UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: side, height: side)).fill()
      }
      setThumbImage(image, for: state)
    }
  }
  required init?(coder: NSCoder) { fatalError() }
  func updateDownloadedRanges(_ ranges: [[NSNumber]], duration: Double) {
    guard downloadedRanges != ranges || mediaDuration != duration else { return }
    downloadedRanges = ranges; mediaDuration = duration; redrawTracks()
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    if lastTrackRect != trackRect(forBounds: bounds) { redrawTracks() }
  }
  private func redrawTracks() {
    let track = trackRect(forBounds: bounds); lastTrackRect = track
    let path = UIBezierPath()
    if mediaDuration > 0 {
      for range in downloadedRanges where range.count == 2 {
        let start = max(0, min(1, range[0].doubleValue / mediaDuration))
        let end = max(0, min(1, range[1].doubleValue / mediaDuration))
        if end > start {
          path.append(UIBezierPath(rect: CGRect(x: track.minX + CGFloat(start) * track.width, y: track.minY,
            width: CGFloat(end - start) * track.width, height: track.height)))
        }
      }
    }
    CATransaction.begin(); CATransaction.setDisableActions(true)
    baseTrack.path = UIBezierPath(roundedRect: track, cornerRadius: track.height / 2).cgPath
    downloadedTrack.path = path.cgPath
    CATransaction.commit()
  }
#if targetEnvironment(simulator)
  func smokeDownloadedTrack() -> Bool {
    let track = trackRect(forBounds: bounds)
    guard let path = downloadedTrack.path else { return false }
    if downloadedRanges.isEmpty { return path.isEmpty }
    guard mediaDuration > 0, track.width > 0 else { return false }
    let point: (Double) -> CGPoint = { CGPoint(x: track.minX + CGFloat($0 / self.mediaDuration) * track.width, y: track.midY) }
    return path.contains(point(15)) && !path.contains(point(45)) && path.contains(point(75))
  }
#endif
  override func trackRect(forBounds bounds: CGRect) -> CGRect {
    CGRect(x: 6, y: bounds.midY - 1.5, width: max(0, bounds.width - 12), height: 3)
  }
  override func thumbRect(forBounds bounds: CGRect, trackRect rect: CGRect, value: Float) -> CGRect {
    // iPad's native slider can retain a larger drawing rectangle even with
    // small artwork. Keep the visible thumb separate from the 44pt hit area.
    let fraction = CGFloat(min(1, max(0, (value-minimumValue)/max(Float.ulpOfOne, maximumValue-minimumValue))))
    let side: CGFloat = isHighlighted ? 16 : 12
    return CGRect(x: rect.minX + rect.width*fraction-side/2, y: rect.midY-side/2, width: side, height: side)
  }
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { bounds.insetBy(dx: 0, dy: -6).contains(point) }
}
