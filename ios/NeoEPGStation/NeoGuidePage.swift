import UIKit

/// Web GuidePage. Normal view: all stations of the chosen wave for the guide
/// length; single-station view: one station, eight days side by side.
final class NeoGuidePage: NeoPage, UICollectionViewDataSource, UICollectionViewDelegate {
  private struct Position: Equatable {
    var wave: String?
    var channelID: Int?
    var startAt: Double
    static func initial() -> Position { Position(wave: nil, channelID: nil, startAt: NeoGuideTime.startOfHour(NeoGuideTime.now)) }
  }
  private enum Stage: Equatable { case loading, configFailed, failed(String), empty, noMatch, ready }
  private enum ReserveStatus { case pending, failed, ready }
  private static let singleStationDays = 8
  private static let basicTypes = ["GR", "BS", "CS", "SKY", "BS4K"]

  private let layout = NeoGuideLayout()
  private lazy var grid = NeoGuideCollectionView(layout: layout)
  private lazy var programDialog: NeoProgramDialogPresenter = {
    let value = NeoProgramDialogPresenter(page: self)
    value.encodeModes = { [weak self] in self?.shell?.serverConfig?.encode ?? [] }
    return value
  }()
  private var position = Position.initial()
  private var filterText = ""
  private var stage = Stage.loading
  private var schedules: [NeoGuideSchedule] = []
  private var shown: [NeoGuideSchedule] = []
  private var shownStart: Double = 0, shownColumnStarts: [Double]?, shownHours = 24
  private var size = NeoGuideSize.mobile
  private var palette = NeoGuidePalette.current(nil)
  /// Settings the shown data was fetched with (guideLength, isShowOnlyFreePrograms).
  private var loadedSettings: (hours: Int, onlyFree: Bool)?
  private var mobile = true
  private var hiddenGenres = Set<Int>()
  private var reserves: [Int: NeoProgramReserveStatus] = [:]
  private var reserveStates: [Int: NeoGuideReserveState] = [:]
  private var reserveStatus = ReserveStatus.pending
  private var availableTypes: [String] = []
  private var loadTask: Task<Void, Never>?, reserveTask: Task<Void, Never>?, layoutTask: Task<Void, Never>?
  private var loadGeneration = 0, reserveGeneration = 0, layoutGeneration = 0
  private var loadedAt: Date?
  private weak var loadedAPI: NeoAPI?
  private var loadedIdentity: (revision: Int, viewer: String, halfWidth: Bool)?
  private var nowTimer: Timer?
  private var headerMarqueesVisible = false
  private var observers: [NSObjectProtocol] = []
  private weak var panel: NeoGuidePanel?

  private let spinner = UIActivityIndicatorView(style: .large)
  private let message = NeoStyle.label(size: 16, muted: true)
  private lazy var retry: UIButton = {
    let button = UIButton(type: .system)
    var config = UIButton.Configuration.plain()
    config.title = "再試行"
    config.image = NeoIcon.image("RefreshOutlined").withRenderingMode(.alwaysTemplate)
    config.imagePadding = 8; config.baseForegroundColor = NeoStyle.accent
    config.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 15, bottom: 5, trailing: 15)
    button.configuration = config
    button.layer.cornerRadius = 4; button.layer.borderWidth = 1; button.layer.borderColor = NeoStyle.accent.withAlphaComponent(0.5).cgColor
    button.addAction(UIAction { [weak self] _ in self?.reload(keepOffset: false) }, for: .touchUpInside)
    return button
  }()
  private let reserveWarning = UIView()
  private let reserveWarningText = NeoStyle.label(size: 14)
  private lazy var reserveWarningRetry = NeoStyle.button("再試行") { [weak self] in self?.loadReserves() }

  private let waveSelect = NeoSelectButton(frame: .zero)
  private lazy var searchButton = NeoStyle.iconButton("SearchOutlined", label: "放送局を絞り込み") { [weak self] in self?.openFilter() }
  private let inlineFilter = NeoGuideFilterField()
  private lazy var timeButton = NeoStyle.iconButton("ScheduleOutlined", label: "表示時刻を選択") { [weak self] in self?.openTimeMenu() }
  private lazy var moreButton = NeoStyle.iconButton("MoreVert", label: "番組表メニュー") { [weak self] in self?.openMenu() }
  private let titleLogo = NeoThumbnail()

  private var isSingleStation: Bool { position.channelID != nil }
  private var guideHours: Int { isSingleStation ? 24 : shell?.api?.guideLength ?? 24 }
  private var viewportWidth: CGFloat { view.window?.bounds.width ?? UIScreen.main.bounds.width }
  /// theme.breakpoints.down('md')
  private var compactHeader: Bool { viewportWidth < 900 }
  private var wideControlsWidth: CGFloat { min(740, max(400, viewportWidth * 0.4)) }

  init(shell: NeoShell) { super.init(title: "番組表", shell: shell) }
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = NeoStyle.background
    palette = .current(shell?.api)
    grid.backgroundColor = palette.background
    grid.dataSource = self; grid.delegate = self
    grid.register(NeoGuideProgramCell.self, forCellWithReuseIdentifier: "program")
    grid.accessibilityIdentifier = "guide-grid"
    grid.menuSwipeAvailable = { [weak self] in self?.shell?.menuSwipeAvailable == true }
    body.addSubview(grid)
    message.numberOfLines = 0; message.textAlignment = .center
    [spinner, message, retry].forEach(body.addSubview)
    spinner.color = NeoStyle.accent
    reserveWarning.backgroundColor = UIColor(red: 25 / 255, green: 18 / 255, blue: 7 / 255, alpha: 1)
    reserveWarningText.text = "予約情報を取得できませんでした。予約を変更するには再試行してください。"
    reserveWarningText.textColor = NeoStyle.warning; reserveWarningText.numberOfLines = 0
    reserveWarningRetry.tintColor = NeoStyle.warning
    reserveWarning.addSubview(reserveWarningText); reserveWarning.addSubview(reserveWarningRetry)
    reserveWarning.isHidden = true
    body.addSubview(reserveWarning)

    waveSelect.accessibilityLabel = "放送波"; waveSelect.accessibilityIdentifier = "guide.wave"
    inlineFilter.onChange = { [weak self] in self?.changeFilter($0) }
    titleLogo.backgroundColor = .clear; titleLogo.contentMode = .scaleAspectFit; titleLogo.isHidden = true
    header.addSubview(titleLogo)
    titleLabel.isUserInteractionEnabled = true
    titleLabel.accessibilityTraits = .button
    titleLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(openDayDialog)))

    let center = NotificationCenter.default
    observers.append(center.addObserver(forName: .neoReservationsChanged, object: nil, queue: .main) { [weak self] note in
      guard let self, (note.object as? NeoAPI) === self.shell?.api else { return }
      self.loadReserves()
    })
    observers.append(center.addObserver(forName: .neoGuidePreferencesChanged, object: nil, queue: .main) { [weak self] note in
      guard let self, (note.object as? NeoAPI) === self.shell?.api else { return }
      self.applyPreferences()
    })
    for name in [Notification.Name.neoAccountChanged, .neoTextPreferencesChanged] {
      observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
        guard let self, (note.object as? NeoAPI) === self.shell?.api else { return }
        self.synchronizeIdentity()
      })
    }
    mobile = viewportWidth < 600
    size = NeoGuideSize.effective(mobile: mobile, base: shell?.api?.base)
    hiddenGenres = NeoGuidePreferences.hiddenGenres(base: shell?.api?.base)
    updateHeader()
    render()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    synchronizeIdentity()
    if let loadedAt, Date().timeIntervalSince(loadedAt) > 300, loadTask == nil { reload(keepOffset: true) }
    else if loadTask == nil && schedules.isEmpty && stage == .loading { reload(keepOffset: false) }
    else { loadReserves() }
    nowTimer?.invalidate()
    nowTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.updateNowLine() }
    updateNowLine()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    headerMarqueesVisible = true
    updateHeaderMarquees(scrolling: grid.isDragging || grid.isDecelerating)
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    headerMarqueesVisible = false
    updateHeaderMarquees(scrolling: true)
    nowTimer?.invalidate(); nowTimer = nil
    panel?.dismiss()
  }

  deinit {
    loadTask?.cancel(); reserveTask?.cancel(); layoutTask?.cancel(); nowTimer?.invalidate()
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
  }

  // MARK: Entry points

  /// Side menu, or the bottom bar tapped again while the guide is shown.
  func showInitialPosition() {
    panel?.dismiss()
    let next = Position.initial()
    let filterWasSet = !filterText.isEmpty
    filterText = ""; inlineFilter.text = ""
    if next == position, !schedules.isEmpty, stage != .loading, !filterWasSet {
      scrollToOrigin()
    } else {
      position = next
      reload(keepOffset: false)
    }
  }

  /// Web /guide?channelId=…(&time=…).
  func showStation(_ channelID: Int, startAt: Double?) {
    panel?.dismiss()
    position = Position(wave: nil, channelID: channelID, startAt: NeoGuideTime.startOfHour(startAt ?? NeoGuideTime.now))
    reload(keepOffset: false)
  }

  // MARK: Loading

  private func synchronizeIdentity() {
    guard let api = shell?.api else { return }
    let identity = (api.identityRevision, api.viewer, api.isHalfWidthDisplayed)
    guard let loaded = loadedIdentity else { return }
    if loadedAPI !== api || loaded.revision != identity.0 || loaded.viewer != identity.1 || loaded.halfWidth != identity.2 {
      programDialog.reset()
      reload(keepOffset: loadedAPI === api)
    }
  }

  /// Settings page changes: refetch for the guide length or free-only
  /// filter, otherwise redraw for the colors and informational channels.
  private func applyPreferences() {
    guard isViewLoaded, let api = shell?.api else { return }
    palette = .current(api)
    grid.backgroundColor = palette.background
    size = NeoGuideSize.effective(mobile: mobile, base: api.base)
    if let loaded = loadedSettings, loaded.hours != guideHours || loaded.onlyFree != api.guideOnlyFreePrograms {
      reload(keepOffset: true)
    } else if !schedules.isEmpty {
      rebuildLayout(offset: stage == .ready ? grid.contentOffset : nil)
    }
  }

  private func reload(keepOffset: Bool) {
    guard let shell, let api = shell.api else { return }
    loadGeneration += 1
    let attempt = loadGeneration
    loadTask?.cancel(); layoutTask?.cancel(); layoutGeneration += 1
    let requested = position, hours = guideHours
    let offset = keepOffset && stage == .ready ? grid.contentOffset : nil
    loadedIdentity = (api.identityRevision, api.viewer, api.isHalfWidthDisplayed); loadedAPI = api
    if offset == nil { stage = .loading; reserveStatus = .pending; reserves = [:]; reserveStates = [:] }
    updateHeader(); render()
    loadReserves()
    guard api.accountReady else { loadTask = nil; return }
    let halfWidth = api.isHalfWidthDisplayed, user = api.viewer, headers = api.profileHeaders, onlyFree = api.guideOnlyFreePrograms
    loadedSettings = (hours, onlyFree)
    loadTask = Task { [weak self] in
      if shell.serverConfig == nil { await shell.refreshServerConfig() }
      guard let self, !Task.isCancelled, attempt == loadGeneration, shell.api === api else { return }
      guard let config = shell.serverConfig else {
        loadTask = nil; stage = .configFailed; render(); return
      }
      let types = Self.orderedTypes(config.broadcast)
      availableTypes = types
      var target = requested
      if let wave = target.wave, !types.contains(wave) { target.wave = nil; position.wave = nil }
      do {
        let result: [NeoGuideSchedule]
        if let channel = target.channelID {
          result = try await api.guideChannelSchedules(channelID: channel, startAt: target.startAt, days: Self.singleStationDays,
            halfWidth: halfWidth, onlyFree: onlyFree, user: user, headers: headers)
        } else {
          result = try await api.guideSchedules(startAt: target.startAt, endAt: target.startAt + Double(hours) * NeoGuideTime.hour,
            wave: target.wave, availableTypes: types, halfWidth: halfWidth, onlyFree: onlyFree, user: user, headers: headers)
        }
        guard !Task.isCancelled, attempt == loadGeneration, shell.api === api else { return }
        loadTask = nil
        schedules = result
        loadedAt = Date()
        updateHeader()
        rebuildLayout(offset: offset)
      } catch {
        guard !Task.isCancelled, attempt == loadGeneration else { return }
        loadTask = nil
        if offset == nil || schedules.isEmpty { stage = .failed(error.localizedDescription); render() }
      }
    }
  }

  private static func orderedTypes(_ broadcast: [String: Bool]?) -> [String] {
    let enabled = (broadcast ?? [:]).filter(\.value).map(\.key)
    let order = ["GR", "GR-ALT1", "GR-ALT2", "GR-ALT3", "BS", "CS", "SKY", "BS4K"]
    return enabled.sorted { a, b in
      let left = order.firstIndex(of: a) ?? Int.max, right = order.firstIndex(of: b) ?? Int.max
      return left == right ? a < b : left < right
    }
  }

  private func loadReserves() {
    guard let api = shell?.api, api.accountReady else { return }
    reserveGeneration += 1
    let attempt = reserveGeneration, start = position.startAt
    let end = isSingleStation ? start + Double(Self.singleStationDays) * NeoGuideTime.day : start + Double(guideHours) * NeoGuideTime.hour
    let session = NeoReservationSession(api)
    reserveTask?.cancel()
    reserveTask = Task { [weak self] in
      do {
        let lists = try await api.programReservationLists(startAt: start, endAt: end, user: session.viewer, headers: session.headers)
        guard let self, !Task.isCancelled, attempt == reserveGeneration, session.hasSameIdentity(as: shell?.api) else { return }
        reserveTask = nil
        applyReserves(lists.index)
      } catch {
        guard let self, !Task.isCancelled, attempt == reserveGeneration else { return }
        reserveTask = nil
        reserveStatus = .failed
        render()
      }
    }
  }

  /// Updates only the visible program frames; scrolling and inertia continue.
  private func applyReserves(_ index: [Int: NeoProgramReserveStatus]) {
    let wasReady = reserveStatus == .ready
    reserveStatus = .ready
    if !wasReady { render() }
    guard index != reserves else { return }
    reserves = index
    reserveStates = index.mapValues(NeoGuideReserveState.init)
    refreshVisibleCells()
  }

  private func refreshVisibleCells() {
    for path in grid.indexPathsForVisibleItems {
      if let cell = grid.cellForItem(at: path) as? NeoGuideProgramCell { configure(cell, at: path.item) }
    }
  }

  // MARK: Layout

  private func changeFilter(_ text: String) {
    filterText = text
    guard !schedules.isEmpty, !isSingleStation else { return }
    // Web: changing the filter returns to the left edge, keeping the time.
    rebuildLayout(offset: CGPoint(x: -grid.contentInset.left, y: stage == .ready ? grid.contentOffset.y : -grid.contentInset.top))
  }

  /// GuidePage visibleSchedules: informational channels only when enabled (normal view).
  private var visibleSchedules: [NeoGuideSchedule] {
    guard !isSingleStation else { return schedules }
    let informational = shell?.api?.showInformationalChannels ?? false
    return schedules.filter { $0.channel.isVisible(showInformational: informational) }
  }

  private func filtered() -> [NeoGuideSchedule] {
    let schedules = visibleSchedules
    guard !isSingleStation else { return schedules }
    let tokens = filterText.components(separatedBy: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{3000}")))
      .map(Self.normalizeFilter).filter { !$0.isEmpty }
    guard !tokens.isEmpty else { return schedules }
    return schedules.filter { schedule in
      let name = Self.normalizeFilter(schedule.channel.name)
      return tokens.allSatisfy { name.contains($0) }
    }
  }

  /// normalizeChannelFilter: NFKC, lower case, no spaces.
  private static func normalizeFilter(_ value: String) -> String {
    value.precomposedStringWithCompatibilityMapping.lowercased(with: Locale(identifier: "ja_JP"))
      .replacingOccurrences(of: "[\\s\u{3000}]+", with: "", options: .regularExpression)
  }

  /// Positions are computed off the main thread, once per data set.
  private func rebuildLayout(offset: CGPoint?) {
    layoutGeneration += 1
    let attempt = layoutGeneration
    let columns = filtered(), size = self.size, start = position.startAt, single = isSingleStation
    let hours = guideHours
    let columnStarts: [Double]? = single ? (0..<Self.singleStationDays).map { start + Double($0) * NeoGuideTime.day } : nil
    let end = start + Double(hours) * NeoGuideTime.hour
    layoutTask?.cancel()
    layoutTask = Task { [weak self] in
      let data = await Task.detached(priority: .userInitiated) {
        NeoGuideLayoutData.build(columns, size: size, startAt: start, endAt: end,
          columnStartAts: columnStarts, columnDuration: single ? NeoGuideTime.day : nil)
      }.value
      guard let self, !Task.isCancelled, attempt == layoutGeneration else { return }
      layoutTask = nil
      shown = columns; shownStart = start; shownColumnStarts = columnStarts; shownHours = hours
      layout.update(data, columnWidth: CGFloat(size.channelWidth), hourHeight: CGFloat(size.timescaleHeight))
      buildOverlays()
      grid.reloadData()
      stage = visibleSchedules.isEmpty ? .empty : columns.isEmpty ? .noMatch : .ready
      render()
      view.layoutIfNeeded(); grid.layoutIfNeeded()
      setOffset(offset ?? CGPoint(x: -grid.contentInset.left, y: -grid.contentInset.top))
      updateNowLine()
    }
  }

  private func setOffset(_ value: CGPoint) {
    let inset = grid.contentInset
    let maxX = max(-inset.left, grid.contentSize.width + inset.right - grid.bounds.width)
    let maxY = max(-inset.top, grid.contentSize.height + inset.bottom - grid.bounds.height)
    grid.setContentOffset(CGPoint(x: min(max(value.x, -inset.left), maxX), y: min(max(value.y, -inset.top), maxY)), animated: false)
    grid.pinOverlays()
    updateHeaderMarquees(scrolling: grid.isDragging || grid.isDecelerating)
  }

  private func scrollToOrigin() {
    guard stage == .ready else { return }
    setOffset(CGPoint(x: -grid.contentInset.left, y: -grid.contentInset.top))
  }

  private func buildOverlays() {
    let width = CGFloat(size.channelWidth), height = CGFloat(size.channelHeight)
    let timeWidth = CGFloat(size.timescaleWidth), hourHeight = CGFloat(size.timescaleHeight)
    grid.contentInset = UIEdgeInsets(top: height, left: timeWidth, bottom: 0, right: 0)
    grid.verticalScrollIndicatorInsets = UIEdgeInsets(top: height, left: 0, bottom: 0, right: 0)
    grid.horizontalScrollIndicatorInsets = UIEdgeInsets(top: 0, left: timeWidth, bottom: 0, right: 0)

    grid.corner.subviews.forEach { $0.removeFromSuperview() }
    grid.corner.frame.size = CGSize(width: timeWidth, height: height)
    grid.corner.backgroundColor = palette.cornerBackground
    let cornerLine = UIView(frame: CGRect(x: timeWidth - 1, y: 0, width: 1, height: height))
    cornerLine.backgroundColor = palette.cornerBorder; grid.corner.addSubview(cornerLine)

    grid.channelStrip.subviews.forEach { $0.removeFromSuperview() }
    grid.channelStrip.frame.size = CGSize(width: CGFloat(shown.count) * width, height: height)
    let api = shell?.api
    for (index, schedule) in shown.enumerated() {
      let frame = CGRect(x: CGFloat(index) * width, y: 0, width: width, height: height)
      if isSingleStation {
        let date = NeoGuideDateHeader(text: NeoGuideTime.dateLabel(shownColumnStarts?[safeIndex: index] ?? shownStart), size: size, palette: palette)
        date.frame = frame; grid.channelStrip.addSubview(date)
      } else {
        let channel = schedule.channel
        let logo = channel.hasLogoData == true ? api?.url("/channels/\(channel.id)/logo") : nil
        let button = NeoGuideChannelHeader(channel: channel, size: size, palette: palette, logoURL: logo)
        button.frame = frame
        button.addAction(UIAction { [weak self] _ in self?.openStream(channel.id) }, for: .touchUpInside)
        grid.channelStrip.addSubview(button)
      }
    }

    grid.timescale.subviews.forEach { $0.removeFromSuperview() }
    grid.timescale.frame.size = CGSize(width: timeWidth, height: CGFloat(shownHours) * hourHeight)
    for index in 0..<shownHours {
      let hour = NeoGuideHourView(hour: NeoGuideTime.hourOfDay(shownStart + Double(index) * NeoGuideTime.hour), size: size)
      hour.frame = CGRect(x: 0, y: CGFloat(index) * hourHeight, width: timeWidth, height: hourHeight)
      grid.timescale.addSubview(hour)
    }
    grid.pinOverlays()
  }

  /// Only headers currently exposed to the right of the pinned time gutter may
  /// animate. Disabling animation resets each title to its leading edge.
  private func updateHeaderMarquees(scrolling: Bool) {
    let visibleMinX = grid.bounds.minX + grid.contentInset.left
    let visibleMaxX = grid.bounds.maxX
    let canAnimate = headerMarqueesVisible && !scrolling && stage == .ready && !grid.isHidden
    for header in grid.channelStrip.subviews {
      guard let header = header as? NeoGuideChannelHeader else { continue }
      header.allowsNameAnimation = canAnimate && header.frame.minX < visibleMaxX && header.frame.maxX > visibleMinX
    }
  }

  private func updateNowLine() {
    guard stage == .ready else { grid.nowLine.isHidden = true; return }
    let now = NeoGuideTime.now
    let columnIndex = isSingleStation ? Int(floor((now - shownStart) / NeoGuideTime.day)) : 0
    let columnStart = shownStart + Double(columnIndex) * NeoGuideTime.day
    let top = CGFloat((now - columnStart) / NeoGuideTime.hour) * CGFloat(size.timescaleHeight)
    let duration = CGFloat(shownHours) * CGFloat(size.timescaleHeight)
    let columns = isSingleStation ? shown.count : 1
    let visibleLine = columnIndex >= 0 && columnIndex < max(1, columns) && top >= 0 && top <= duration
    grid.nowLine.isHidden = !visibleLine
    let width = CGFloat(size.channelWidth)
    grid.nowLine.frame = isSingleStation
      ? CGRect(x: CGFloat(columnIndex) * width, y: top, width: width, height: 2)
      : CGRect(x: 0, y: top, width: CGFloat(shown.count) * width, height: 2)
  }

  // MARK: Rendering

  private func render() {
    let ready = stage == .ready
    grid.isHidden = !ready
    spinner.isHidden = stage != .loading
    if stage == .loading { spinner.startAnimating() } else { spinner.stopAnimating() }
    switch stage {
    case .configFailed: message.text = "番組表の設定を取得できませんでした"; message.textColor = NeoStyle.error
    case .failed(let reason): message.text = "番組表を取得できませんでした: \(reason)"; message.textColor = NeoStyle.error
    case .empty: message.text = "番組情報はありません"; message.textColor = NeoStyle.muted
    case .noMatch: message.text = "「\(filterText.trimmingCharacters(in: .whitespaces))」に一致する放送局はありません"; message.textColor = NeoStyle.muted
    default: message.text = nil
    }
    message.isHidden = message.text == nil
    var failed = stage == .configFailed
    if case .failed = stage { failed = true }
    retry.isHidden = !failed
    reserveWarning.isHidden = !(ready && reserveStatus == .failed)
    view.setNeedsLayout()
  }

  private func updateHeader() {
    // Title: date (mobile) / "番組表 date" / single station logo + name.
    let titleFont = UIFont.systemFont(ofSize: mobile ? 13.12 : 18.4, weight: .bold)
    titleLabel.font = titleFont
    if isSingleStation {
      let channel = schedules.first?.channel
      titleLabel.text = channel?.name ?? "番組表"
      let url = channel?.hasLogoData == true ? channel.flatMap { shell?.api?.url("/channels/\($0.id)/logo") } : nil
      titleLogo.isHidden = url == nil
      titleLogo.load(url)
    } else {
      let date = NeoGuideTime.dateLabel(position.startAt)
      titleLabel.text = mobile ? date : "番組表 \(date)"
      titleLogo.isHidden = true
    }
    titleLabel.accessibilityHint = "表示日付を選択"

    waveSelect.setTitle(position.wave.map(Self.waveLabel) ?? "全波", for: .normal)
    waveSelect.dropdownRows = ([nil] + availableTypes.map(Optional.some)).map { type in
      .init(title: type.map(Self.waveLabel) ?? "全波", selected: type == position.wave) { [weak self] in self?.changeWave(type) }
    }
    var next: [UIView] = []
    if !isSingleStation {
      next.append(waveSelect)
      next.append(compactHeader ? searchButton : inlineFilter)
    }
    next += [timeButton, moreButton]
    if next.count != actions.count || zip(next, actions).contains(where: { $0 !== $1 }) { actions = next }
    view.setNeedsLayout()
  }

  private static func waveLabel(_ type: String) -> String { type.hasPrefix("GR-ALT") ? String(type.dropFirst(3)) : type }

  override func width(forHeaderAction action: UIView) -> CGFloat {
    if action === waveSelect { return compactHeader ? (mobile ? 82 : 120) : floor(wideControlsWidth * 0.7) - 2 }
    if action === inlineFilter { return floor(wideControlsWidth * 0.3) - 2 }
    return 40
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let nowMobile = viewportWidth < 600
    if nowMobile != mobile {
      mobile = nowMobile
      size = NeoGuideSize.effective(mobile: mobile, base: shell?.api?.base)
      updateHeader()
      if !schedules.isEmpty { rebuildLayout(offset: nil) }
    }
    if !compactHeader, inlineFilter.superview != nil {
      inlineFilter.frame = inlineFilter.frame.insetBy(dx: 0, dy: 2)
    }
    if !titleLogo.isHidden {
      let logoSize = mobile ? CGSize(width: 36, height: 26) : CGSize(width: 44, height: 32)
      let frame = titleLabel.frame, gap: CGFloat = mobile ? 6 : 8
      titleLogo.frame = CGRect(x: frame.minX, y: (56 - logoSize.height) / 2, width: logoSize.width, height: logoSize.height)
      titleLabel.frame = CGRect(x: frame.minX + logoSize.width + gap, y: frame.minY, width: max(0, frame.width - logoSize.width - gap), height: frame.height)
    }
    let bounds = body.bounds
    var top: CGFloat = 0
    if !reserveWarning.isHidden {
      let textWidth = bounds.width - 32 - 80
      let textHeight = reserveWarningText.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
      let height = max(48, textHeight + 16)
      reserveWarning.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
      reserveWarningText.frame = CGRect(x: 16, y: (height - textHeight) / 2, width: textWidth, height: textHeight)
      reserveWarningRetry.frame = CGRect(x: bounds.width - 88, y: (height - 32) / 2, width: 76, height: 32)
      top = height
    }
    let gridFrame = CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
    if grid.frame != gridFrame {
      grid.frame = gridFrame
      updateHeaderMarquees(scrolling: grid.isDragging || grid.isDecelerating)
    }
    spinner.center = CGPoint(x: bounds.midX, y: min(200, bounds.midY))
    let messageHeight = message.sizeThatFits(CGSize(width: bounds.width - 32, height: .greatestFiniteMagnitude)).height
    message.frame = CGRect(x: 16, y: 64, width: bounds.width - 32, height: messageHeight)
    let retrySize = retry.sizeThatFits(CGSize(width: 200, height: 40))
    retry.frame = CGRect(x: (bounds.width - retrySize.width) / 2, y: message.frame.maxY + 12, width: retrySize.width, height: max(36, retrySize.height))
  }

  // MARK: Collection

  func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { layout.data.placements.count }

  func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
    let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "program", for: indexPath) as! NeoGuideProgramCell
    configure(cell, at: indexPath.item)
    return cell
  }

  private func configure(_ cell: NeoGuideProgramCell, at index: Int) {
    guard layout.data.placements.indices.contains(index) else { return }
    let placement = layout.data.placements[index]
    guard shown.indices.contains(placement.column), shown[placement.column].programs.indices.contains(placement.program) else { return }
    let program = shown[placement.column].programs[placement.program]
    let genre = program.genre1 ?? program.genre2 ?? program.genre3
    cell.configure(program, palette: palette, reserve: reserveStates[program.id], genreHidden: genre.map { hiddenGenres.contains($0) } ?? false,
      fontSize: size.programFont, showNote: placement.frame.height >= 24 && size.channelWidth >= 48)
  }

  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    collectionView.deselectItem(at: indexPath, animated: false)
    guard layout.data.placements.indices.contains(indexPath.item), let api = shell?.api else { return }
    let placement = layout.data.placements[indexPath.item]
    guard shown.indices.contains(placement.column) else { return }
    let schedule = shown[placement.column]
    guard schedule.programs.indices.contains(placement.program) else { return }
    let program = schedule.programs[placement.program]
    panel?.dismiss()
    let notice: String? = switch reserveStatus {
    case .ready: nil
    case .pending: "予約情報を取得しています…"
    case .failed: "予約情報を取得できないため、予約操作を一時的に無効にしています。"
    }
    programDialog.present(program: program, channel: schedule.channel, status: reserves[program.id],
      reservationNotice: notice, api: api)
  }

  func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
    guard scrollView === grid else { return }
    grid.updateBounce(beginningDrag: true)
    updateHeaderMarquees(scrolling: true)
  }

  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    guard scrollView === grid else { return }
    grid.updateBounce(beginningDrag: false)
  }

  func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
    guard scrollView === grid, !decelerate else { return }
    updateHeaderMarquees(scrolling: false)
  }

  func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
    guard scrollView === grid else { return }
    updateHeaderMarquees(scrolling: false)
  }

  func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
    guard scrollView === grid else { return }
    updateHeaderMarquees(scrolling: false)
  }

  // MARK: Header actions

  private func changeWave(_ wave: String?) {
    position.channelID = nil; position.wave = wave
    reload(keepOffset: false)
  }

  private func changeStartAt(_ value: Double) {
    position.startAt = value
    reload(keepOffset: false)
  }

  private func openStream(_ channelID: Int) {
    guard let schedule = shown.first(where: { $0.channel.id == channelID }) else { return }
    let now = NeoGuideTime.now
    func live(_ value: NeoGuideSchedule) -> NeoLiveSchedule {
      let current = value.programs.first { $0.startAt <= now && now < $0.endAt }.map {
        NeoLiveProgram(id: $0.id, name: $0.name, startAt: $0.startAt, endAt: $0.endAt, description: $0.description, extended: $0.extended)
      }
      return NeoLiveSchedule(channel: value.channel, programs: current.map { [$0] } ?? [])
    }
    presentLiveStream(live(schedule), schedules: shown.map(live))
  }

  private func openFilter() {
    panel?.dismiss()
    let field = NeoGuideFilterField()
    field.text = filterText
    field.onChange = { [weak self] in self?.changeFilter($0) }
    let content = UIView(); content.addSubview(field)
    let value = NeoGuidePanel(content: content, placement: .anchored(searchButton), dimmed: false) { width in
      CGSize(width: min(320, width - 24), height: 56)
    }
    field.onClose = { [weak value] in value?.dismiss() }
    value.layoutContent = { bounds in field.frame = CGRect(x: 8, y: 8, width: max(0, bounds.width - 16), height: 40) }
    panel = value; value.show(in: view)
    field.field.becomeFirstResponder()
  }

  private func openTimeMenu() {
    panel?.dismiss()
    let today = NeoGuideTime.startOfDay(NeoGuideTime.now)
    var day = NeoGuideTime.startOfDay(position.startAt), hour = NeoGuideTime.hourOfDay(position.startAt)
    let content = UIView()
    let date = NeoSelectButton(frame: .zero), time = NeoSelectButton(frame: .zero)
    date.setFieldLabel("日付", alwaysFloated: true); time.setFieldLabel("時刻", alwaysFloated: true)
    func refresh() {
      date.setTitle(NeoGuideTime.dateLabel(day), for: .normal); time.setTitle("\(hour)時", for: .normal)
      date.dropdownRows = (0..<8).map { index in
        let value = today + Double(index) * NeoGuideTime.day
        return .init(title: NeoGuideTime.dateLabel(value), selected: value == day) { day = value; refresh() }
      }
      time.dropdownRows = (0..<24).map { value in .init(title: "\(value)時", selected: value == hour) { hour = value; refresh() } }
    }
    refresh()
    let value = NeoGuidePanel(content: content, placement: .anchored(timeButton), dimmed: false) { width in
      CGSize(width: min(310, width - 24), height: 116)
    }
    let close = NeoStyle.button("閉じる") { [weak value] in value?.dismiss() }
    close.tintColor = NeoStyle.error
    let apply = NeoStyle.button("表示") { [weak self, weak value] in
      value?.dismiss()
      self?.changeStartAt(NeoGuideTime.dateAndHour(day, hour))
    }
    [date, time, close, apply].forEach(content.addSubview)
    value.layoutContent = { bounds in
      let width = bounds.width
      time.frame = CGRect(x: width - 16 - 92, y: 16, width: 92, height: 44)
      date.frame = CGRect(x: 16, y: 16, width: max(0, time.frame.minX - 8 - 16), height: 44)
      apply.frame = CGRect(x: width - 16 - 64, y: 68, width: 64, height: 36)
      close.frame = CGRect(x: apply.frame.minX - 8 - 72, y: 68, width: 72, height: 36)
    }
    panel = value; value.show(in: view)
  }

  @objc private func openDayDialog() {
    panel?.dismiss()
    let today = NeoGuideTime.startOfDay(NeoGuideTime.now)
    let scrollTop = stage == .ready ? grid.contentOffset.y + grid.contentInset.top : 0
    let stack = UIStackView(); stack.axis = .vertical
    let content = UIView(); content.addSubview(stack)
    let value = NeoGuidePanel(content: content, placement: .centered, dimmed: true) { width in
      CGSize(width: min(150, width - 32), height: 8 * 48 + 16)
    }
    for index in 0..<8 {
      let target = index == 0 ? NeoGuideTime.startOfHour(NeoGuideTime.now) : today + Double(index) * NeoGuideTime.day
      let button = UIButton(type: .system)
      button.setTitle(NeoGuideTime.dateLabel(today + Double(index) * NeoGuideTime.day), for: .normal)
      button.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
      button.setTitleColor(.white, for: .normal); button.setTitleColor(UIColor.white.withAlphaComponent(0.3), for: .disabled)
      button.isEnabled = !(position.startAt == target && scrollTop <= 1)
      button.addAction(UIAction { [weak self, weak value] _ in
        value?.dismiss(); self?.selectDay(target)
      }, for: .touchUpInside)
      button.heightAnchor.constraint(equalToConstant: 48).isActive = true
      stack.addArrangedSubview(button)
    }
    value.layoutContent = { bounds in stack.frame = CGRect(x: 0, y: 8, width: bounds.width, height: 8 * 48) }
    panel = value; value.show(in: view)
  }

  private func selectDay(_ target: Double) {
    if position.startAt != target { changeStartAt(target); return }
    guard stage == .ready else { return }
    setOffset(CGPoint(x: grid.contentOffset.x, y: -grid.contentInset.top))
  }

  private func openMenu() {
    panel?.dismiss()
    shell?.showPopup(anchor: moreButton, entries: [
      NeoMenuEntry(title: "予約情報更新", icon: "RefreshOutlined") { [weak self] in self?.rebuildReservations() },
      NeoMenuEntry(title: "表示ジャンル", icon: "BookmarkOutlined") { [weak self] in self?.openGenres() },
      NeoMenuEntry(title: "表示設定", icon: "SettingsOutlined") { [weak self] in self?.openSettings() },
    ], appearance: .actions)
  }

  /// Web /guide/setting.
  private func openSettings() {
    guard let shell, shell.api != nil, navigationController?.topViewController === self else { return }
    shell.pushPage { NeoGuideSettingsPage(shell: shell) }
  }

  private func rebuildReservations() {
    guard let api = shell?.api, api.accountReady else { return }
    let session = NeoReservationSession(api)
    Task { [weak self] in
      do {
        try await session.rebuild()
        guard let self, session.hasSameIdentity(as: shell?.api) else { return }
        loadReserves()
        shell?.recordingNotice("予約情報の更新を開始しました")
      } catch {
        guard let self, session.hasSameIdentity(as: shell?.api) else { return }
        shell?.recordingNotice("予約情報の更新を開始できませんでした: \(error.localizedDescription)", error: true)
      }
    }
  }

  private func openGenres() {
    guard let base = shell?.api?.base else { return }
    var draft = hiddenGenres
    let dialog = NeoLiveDialog(title: "表示ジャンル")
    for (index, name) in NeoProgramSearchMetadata.genreNames.enumerated() {
      let row = UIStackView(); row.alignment = .center
      row.heightAnchor.constraint(equalToConstant: 48).isActive = true
      let label = NeoStyle.label(name, size: 16)
      let toggle = UISwitch(); toggle.onTintColor = NeoStyle.accent; toggle.isOn = !draft.contains(index)
      toggle.accessibilityLabel = name
      toggle.addAction(UIAction { [weak toggle] _ in
        if toggle?.isOn == true { draft.remove(index) } else { draft.insert(index) }
      }, for: .valueChanged)
      row.addArrangedSubview(label); row.addArrangedSubview(toggle)
      dialog.addView(row)
    }
    let cancel = dialog.addAction("キャンセル") { [weak dialog] in dialog?.cancel() }
    cancel.tintColor = NeoStyle.error; cancel.layer.borderWidth = 0
    let save = dialog.addAction("更新") { [weak self, weak dialog] in
      NeoGuidePreferences.saveHiddenGenres(draft, base: base)
      self?.hiddenGenres = draft
      self?.refreshVisibleCells()
      dialog?.cancel()
    }
    save.tintColor = NeoStyle.accent; save.layer.borderWidth = 0
    present(dialog, animated: true)
  }
}

private extension Array {
  subscript(safeIndex index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
