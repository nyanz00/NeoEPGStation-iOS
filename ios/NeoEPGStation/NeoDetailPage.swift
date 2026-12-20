import UIKit

final class NeoDetailPage: NeoPage {
  override var defersOpeningContent: Bool { true }
  private var fixturePresentation: Bool {
#if targetEnvironment(simulator)
    return shell?.smokeStage.isEmpty == false && shell?.api?.base.host != "recording-features.invalid"
#else
    return false
#endif
  }
  private var item: NeoRecording
  private(set) var recordingDeleted = false
  private let scroll = UIScrollView(), stack = UIStackView(), thumbnail = NeoThumbnail()
  private let loading = UIActivityIndicatorView(style: .medium)
  private var wide = false
  private var thumbnailSize: [NSLayoutConstraint] = []
  private var task: Task<Void, Never>?
  private var analysisTask: Task<Void, Never>?
  private var recordingObserver: NSObjectProtocol?
  private var annict: NeoAnnictHeader?
  private var metadataTitle: UILabel?, metadataTexts: [UILabel] = []
  private let dropStatus = NeoStyle.label(size: 14, muted: true)
  private lazy var playButton = NeoStyle.recordingButton("PLAY", icon: "PlayArrowOutlined") { [weak self] in self?.selectFile() }
  private lazy var streamingButton = NeoStyle.recordingButton("STREAMING", icon: "PlayCircleOutlineOutlined") { [weak self] in self?.selectStreamingFile() }
  private lazy var encodeButton = NeoStyle.recordingButton("ENCODE", icon: "ControlPoint", success: true) { [weak self] in
    guard let self else { return }; self.openEncode([self.item])
  }
  private lazy var thumbButton = NeoStyle.recordingButton("THUMB", icon: "ImageOutlined", success: true) { [weak self] in
    guard let self else { return }; self.performRecordingAction(.thumbnail,item:self.item)
  }
  private let buttonRow = NeoRecordingButtonRow()
  private lazy var beginningButton: UIButton = {
    let button = NeoStyle.button("最初から再生") { [weak self] in self?.selectFile(fromBeginning: true) }
    button.heightAnchor.constraint(equalToConstant: 36).isActive = true; return button
  }()
  private lazy var moreButton: UIButton = NeoStyle.iconButton("MoreVert", label: "詳細メニューを開く") { [weak self] in
    guard let self else { return }; self.showRecordingMenu(self.item, anchor: self.moreButton, detail: true)
  }
  init(item: NeoRecording, shell: NeoShell) {
#if targetEnvironment(simulator)
    NeoDetailPage.smokeConstructions += 1
#endif
    self.item = shell.api?.cachedRecording(item.id) ?? item.displayed(halfWidth:shell.api?.isHalfWidthDisplayed ?? true)
    super.init(title: "録画詳細", shell: shell)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func viewDidLoad() {
    super.viewDidLoad(); body.addSubview(scroll); body.addSubview(loading)
    actions = [moreButton]
    dropStatus.numberOfLines = 0
    dropStatus.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(showDropLog)))
    stack.axis = .vertical; stack.spacing = 8; stack.translatesAutoresizingMaskIntoConstraints = false; scroll.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 12),
      stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -12),
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
      stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -24)])
    wide = (navigationController?.view.bounds.width ?? view.bounds.width) >= 900
    recordingObserver = NotificationCenter.default.addObserver(forName:.neoRecordedChanged,object:nil,queue:.main) { [weak self] note in
      guard let self, let api = note.object as? NeoAPI, self.shell?.api === api, note.userInfo?["recordingID"] as? Int == self.item.id else { return }
      if note.userInfo?["deleted"] as? Bool == true {
        self.recordingDeleted = true
        guard let nav = self.navigationController else { return }
        if nav.topViewController === self { nav.popViewController(animated:self.viewIfLoaded?.window != nil) }
        else { nav.setViewControllers(nav.viewControllers.filter { $0 !== self },animated:false) }
      } else if self.openingContentFinished { self.refreshMetadata() }
    }
  }
  override func buildOpeningContent() async {
    if !fixturePresentation, let api = shell?.api {
      let id = item.id
      async let detail = try? api.recording(id)
      async let episode = try? api.annictEpisode(id)
      let (value,_) = await (detail,episode)
      guard !Task.isCancelled, shell?.api === api else { return }
      if let value { item = value }
    }
    guard !Task.isCancelled else { return }
    let info = beginBody()
    await NeoContentFrame.next(); guard !Task.isCancelled else { return }
    appendMetadata(to:info)
    await NeoContentFrame.next(); guard !Task.isCancelled else { return }
    appendActions(to:info)
    metadataTexts.removeAll()
    for text in [item.description,item.extended].compactMap({ $0 }) {
      await NeoContentFrame.next(); guard !Task.isCancelled else { return }
      appendText(text)
    }
    updateMetadata()
    if !fixturePresentation, let api = shell?.api {
      let control = NeoAnnictHeader(api:api,recordingID:item.id,host:self)
      control.onVisibility = { [weak self,weak control] visible in self?.headerAccessory = visible ? control : nil }
      annict = control
      if api.cachedAnnictEpisode(item.id) != nil { control.load() }
      else if api.accountReady { control.showUnavailable() }
      prefetchCheckpointAnalysis(api:api)
    }
    view.setNeedsLayout(); view.layoutIfNeeded()
  }
  private func refreshMetadata() {
    task?.cancel()
    let api = shell?.api, id = item.id
    task = Task { [weak self] in
      guard let self else { return }
      do {
#if targetEnvironment(simulator)
        if self.shell?.smokeStage.isEmpty == false, api?.base.host != "recording-features.invalid" { self.loading.stopAnimating(); return }
#endif
        guard let api else { return }
        let item = try await api.recording(id); try Task.checkCancellation()
        self.applyMetadata(item)
      } catch is CancellationError { return
      } catch { if !Task.isCancelled { self.alert(error.localizedDescription) } }
      self.loading.stopAnimating()
    }
  }
  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if openingContentFinished, let api = shell?.api { prefetchCheckpointAnalysis(api:api) }
  }
  private func prefetchCheckpointAnalysis(api: NeoAPI) {
    guard NeoPlaybackExperiment.selected == .checkpointPlayer, NeoPlaybackExperiment.checkpointMode == .automatic,
      !item.isRecording else { return }
    let files = (item.videoFiles ?? []).filter { $0.type == "encoded" }
    let revision = api.identityRevision
    analysisTask?.cancel()
    analysisTask = Task { [weak self] in
      for file in files {
        guard !Task.isCancelled, self?.shell?.api === api, api.identityRevision == revision else { return }
        _ = try? await api.checkpointVideoInfo(file.id)
      }
    }
  }
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated); task?.cancel(); analysisTask?.cancel(); analysisTask = nil
  }
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews(); scroll.frame = body.bounds; loading.center = CGPoint(x: body.bounds.midX, y: 30)
    let isWide = body.bounds.width >= 900
    if wide != isWide { wide = isWide; if openingContentFinished { render() } }
  }
  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    guard openingContentFinished else { return }
    // This controller is retained while Settings is shown in another tab.
    refreshCapabilities()
    if let value = shell?.api?.cachedRecording(item.id) { applyMetadata(value) }
    annict?.load()
    refreshMetadata()
  }
  func refreshCapabilities() {
    guard isViewLoaded else { return }
    var buttons = [playButton, streamingButton]
    if shell?.storage.hideRecordedThumbnailButton == false { buttons.append(thumbButton) }
    buttons.append(encodeButton); buttonRow.setButtons(buttons)
  }
  private func render() {
    let info = beginBody(); appendMetadata(to:info); appendActions(to:info)
    metadataTexts.removeAll()
    for text in [item.description,item.extended].compactMap({ $0 }) { appendText(text) }
    updateMetadata()
  }
  private func beginBody() -> UIStackView {
#if targetEnvironment(simulator)
    smokeRenderCount += 1
#endif
    stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
    NSLayoutConstraint.deactivate(thumbnailSize)
    thumbnail.removeFromSuperview()
    let top = UIStackView(), info = UIStackView()
    top.axis = wide ? .horizontal : .vertical; top.spacing = 8; top.alignment = wide ? .center : .fill
    info.axis = .vertical; info.spacing = 4
    thumbnail.load(item.thumbnails?.first.flatMap { shell?.api?.url("/thumbnails/\($0)") })
#if targetEnvironment(simulator)
    if shell?.smokeStage.isEmpty == false { thumbnail.showFixture(item.id) }
#endif
    top.addArrangedSubview(thumbnail); top.addArrangedSubview(info); stack.addArrangedSubview(top)
    thumbnailSize = [thumbnail.heightAnchor.constraint(equalTo: thumbnail.widthAnchor, multiplier: 9/16)]
    if wide { thumbnailSize.append(thumbnail.widthAnchor.constraint(equalToConstant: 400)) }
    NSLayoutConstraint.activate(thumbnailSize)
    return info
  }
  private func appendMetadata(to info: UIStackView) {
    let title = NeoStyle.label(item.name, size: 20, bold: true); title.numberOfLines = 0; info.addArrangedSubview(title); metadataTitle = title
    let channel = item.channelName ?? item.channelId.flatMap { shell?.channels[$0] } ?? item.channelId.map(String.init) ?? ""
    info.addArrangedSubview(NeoStyle.label(channel, size: 16))
    info.addArrangedSubview(NeoStyle.label(NeoProgramText.interval(start: item.startAt, end: item.endAt), size: 14, muted: true))
    info.addArrangedSubview(dropStatus)
  }
  private func appendActions(to info: UIStackView) {
    moreButton.isEnabled = !(item.videoFiles ?? []).isEmpty
    if !(item.videoFiles ?? []).isEmpty {
      refreshCapabilities()
      info.setCustomSpacing(12, after: dropStatus)
      info.addArrangedSubview(buttonRow)
    } else { info.addArrangedSubview(NeoStyle.label("再生できるファイルがありません。", muted: true)) }
    if let top = stack.arrangedSubviews.first { stack.setCustomSpacing(24, after:top) }
    if !(item.videoFiles ?? []).isEmpty, shell?.api?.resumePlayback == true,
      Int(shell?.api?.viewer ?? "master").map({ $0 > 0 }) == true {
      stack.addArrangedSubview(beginningButton)
    }
  }
  private func appendText(_ text: String) {
    let label = NeoStyle.label(text); label.numberOfLines = 0; stack.addArrangedSubview(label); metadataTexts.append(label)
  }
  private func updateMetadata() {
    if metadataTitle?.text != item.name { metadataTitle?.text = item.name }
    for (label,text) in zip(metadataTexts,[item.description,item.extended].compactMap({ $0 })) {
      if label.text != text { label.text = text }
    }
    let text = NeoProgramText.dropSummary(item)
    if dropStatus.text != text { dropStatus.text = text }
    let hasErrors = item.dropLogFile?.hasErrors == true
    dropStatus.textColor = hasErrors ? .systemRed : NeoStyle.muted
    dropStatus.font = .systemFont(ofSize:14,weight:hasErrors ? .bold : .regular)
    dropStatus.isUserInteractionEnabled = item.dropLogFile != nil
    dropStatus.accessibilityTraits = item.dropLogFile == nil ? .staticText : .button
  }
  private func applyMetadata(_ value: NeoRecording) {
    let sameStructure = item.videoFiles?.map(\.id) == value.videoFiles?.map(\.id)
      && item.thumbnails == value.thumbnails && metadataTexts.count == [value.description,value.extended].compactMap({ $0 }).count
    item = value
    if sameStructure { updateMetadata() } else { render() }
  }
  private func selectFile(fromBeginning: Bool = false) {
    shell?.showPopup(anchor: playButton, entries: (item.videoFiles ?? []).map { file in
      NeoMenuEntry(title: file.name) { [weak self] in
        guard let self else { return }
        self.playButton.isEnabled = false; self.loading.startAnimating()
        self.shell?.play(file, recording: self.item, fromBeginning: fromBeginning) { [weak self] in
          self?.playButton.isEnabled = true; self?.loading.stopAnimating()
        }
      }
    }, appearance: .files)
  }
  private func selectStreamingFile() {
    let config = shell?.serverConfig
    let files = (item.videoFiles ?? []).filter {
      ($0.type == "ts" && config?.isEnableTSRecordedStream == true) || ($0.type == "encoded" && config?.isEnableEncodedRecordedStream == true)
    }
    guard !files.isEmpty else { alert("STREAMINGで再生できるファイルがありません。"); return }
    shell?.showPopup(anchor: streamingButton, entries: files.map { file in
      NeoMenuEntry(title: file.name) { [weak self] in
        guard let self else { return }
        let qualities = config?.streamingQualities(file.type) ?? []
        guard !qualities.isEmpty else { self.alert("配信の画質設定がありません。"); return }
        guard let api = self.shell?.api else { return }
        let dialog = NeoStreamingDialog(file: file, qualities: qualities, source: api.url("/videos/\(file.id)")) { [weak self] mode, subtitle, comment in
          guard let self else { return }
          self.streamingButton.isEnabled = false; self.loading.startAnimating()
          self.shell?.play(file, recording: self.item, streaming: mode, streamSubtitle: subtitle, streamComment: comment) { [weak self] in
            self?.streamingButton.isEnabled = true; self?.loading.stopAnimating()
          }
        }
        self.present(dialog, animated: true)
      }
    }, appearance: .files)
  }
  @objc private func showDropLog() {
    guard let drop = item.dropLogFile, let shell else { return }
    shell.dismissPopup()
    let dialog = NeoDropLogDialog(id: drop.id, name: item.name, shell: shell)
    dialog.modalPresentationStyle = .overFullScreen; dialog.modalTransitionStyle = .crossDissolve
    present(dialog, animated: shell.smokeStage.isEmpty)
  }
#if targetEnvironment(simulator)
  static var smokeConstructions = 0
  func smokeOpenPlay() { scroll.setContentOffset(.zero, animated: false); view.layoutIfNeeded(); selectFile() }
  var smokeRenderCount = 0
  func smokeAnnictControl() -> NeoAnnictHeader? { annict?.load(); return annict }
  func smokeOpenMenu() { showRecordingMenu(item, anchor: moreButton, detail: true) }
  var smokeDropText: String { dropStatus.text ?? "" }
  var smokeTitleText: String { metadataTitle?.text ?? "" }
  var smokeDropIsError: Bool { dropStatus.textColor == .systemRed }
  var smokePlayFrame: CGRect { playButton.convert(playButton.bounds, to: shell?.view) }
  var smokeButtonsInOneRow: Bool { buttonRow.buttons.count == 3 && buttonRow.buttons.allSatisfy { $0.frame.minY == 0 && $0.frame.maxX <= buttonRow.bounds.width + 0.5 } }
  var smokeButtonTitles: [String] { buttonRow.buttons.compactMap { $0.configuration?.title } }
  func smokeOpenDropLog() { showDropLog() }
  var smokeDropDialogVisible: Bool { (presentedViewController as? NeoDropLogDialog)?.smokeReady == true }
#endif
  deinit { task?.cancel(); analysisTask?.cancel(); if let recordingObserver { NotificationCenter.default.removeObserver(recordingObserver) } }
}

// Web RecordedDetailPage action row: spacing=8, height=36. The requested
// three mobile actions fit one row; THUMB can be restored in settings.
final class NeoRecordingButtonRow: UIView {
  private(set) var buttons: [UIButton] = []
  private var height: NSLayoutConstraint!
  init() { super.init(frame: .zero); height = heightAnchor.constraint(equalToConstant: 36); height.isActive = true }
  required init?(coder: NSCoder) { fatalError() }
  func setButtons(_ buttons: [UIButton]) {
    self.buttons.forEach { $0.removeFromSuperview() }; self.buttons = buttons; buttons.forEach(addSubview); setNeedsLayout()
  }
  override func layoutSubviews() {
    super.layoutSubviews(); guard !buttons.isEmpty else { return }
    let widths = buttons.map { max(64, $0.intrinsicContentSize.width) }
    let total = widths.reduce(0, +) + CGFloat(buttons.count - 1) * 8
    let scale = buttons.count <= 3 ? min(1, max(0, bounds.width - CGFloat(buttons.count - 1) * 8) / widths.reduce(0, +)) : 1
    var x: CGFloat = 0, y: CGFloat = 0
    for (button, width) in zip(buttons, widths) {
      let width = min(bounds.width, width * scale)
      if buttons.count > 3 && x > 0 && x + width > bounds.width { x = 0; y += 44 }
      button.frame = CGRect(x: x, y: y, width: width, height: 36); x += width + 8
    }
    let wanted = buttons.count <= 3 || total <= bounds.width ? 36 : y + 36
    if height.constant != wanted { height.constant = wanted }
  }
}

final class NeoDropLogDialog: UIViewController {
  private let id: Int
  private weak var shell: NeoShell?
  private let surface = UIView(), heading: UILabel, closeButton: UIButton
  private let topLine = UIView(), bottomLine = UIView(), backdrop = UIButton(type: .custom)
  private let text = UITextView(), loading = UIActivityIndicatorView(style: .medium)
  private var task: Task<Void, Never>?
  init(id: Int, name: String, shell: NeoShell) {
    self.id = id; self.shell = shell; heading = NeoStyle.label("\(name) - ドロップログ", size: 20, bold: true)
    closeButton = NeoStyle.button("閉じる") { }
    super.init(nibName: nil, bundle: nil)
    closeButton.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func viewDidLoad() {
    super.viewDidLoad(); view.backgroundColor = .clear
    backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.5); backdrop.accessibilityLabel = "ドロップログを閉じる"
    backdrop.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
    view.addSubview(backdrop); view.addSubview(surface)
    surface.backgroundColor = NeoStyle.paper; surface.layer.cornerRadius = 12; surface.layer.borderWidth = 1
    surface.layer.borderColor = NeoStyle.border.cgColor; surface.accessibilityViewIsModal = true
    heading.numberOfLines = 0; heading.lineBreakMode = .byCharWrapping
    topLine.backgroundColor = NeoStyle.border; bottomLine.backgroundColor = NeoStyle.border
    text.backgroundColor = .clear; text.textColor = .white
    text.font = .monospacedSystemFont(ofSize: 13, weight: .regular); text.isEditable = false
    text.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16); text.textContainer.lineFragmentPadding = 0
    [heading, text, closeButton, topLine, bottomLine, loading].forEach(surface.addSubview)
    loading.startAnimating()
#if targetEnvironment(simulator)
    if shell?.smokeStage.isEmpty == false {
      text.text = String(repeating: "pid: 0x0000, error: 0, drop: 2, scrambling: 0, packet: 18073, name: PAT\n", count: 32)
      loading.stopAnimating(); return
    }
#endif
    let api = shell?.api
    task = Task { [weak self] in
      guard let self, let api else { return }
      defer { self.loading.stopAnimating() }
      do {
        let result = try await api.dropLog(self.id); try Task.checkCancellation()
        guard self.shell?.api === api else { return }; self.text.text = result; self.view.setNeedsLayout()
      } catch {
        guard !Task.isCancelled, self.shell?.api === api else { return }
        self.text.text = error.localizedDescription; self.view.setNeedsLayout()
      }
    }
  }
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews(); backdrop.frame = view.bounds
    let safe = view.safeAreaInsets, width = min(900, view.bounds.width - 24)
    let availableHeight = view.bounds.height - safe.top - safe.bottom - 24
    let titleHeight = min(availableHeight * 0.35, ceil(heading.sizeThatFits(CGSize(width: width - 32, height: .greatestFiniteMagnitude)).height))
    let headerHeight = titleHeight + 24, footerHeight: CGFloat = 60
    let contentHeight = max(160, text.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    let height = min(availableHeight, headerHeight + footerHeight + contentHeight)
    surface.frame = CGRect(x: (view.bounds.width - width) / 2, y: safe.top + 12 + (availableHeight - height) / 2, width: width, height: height)
    heading.frame = CGRect(x: 16, y: 12, width: width - 32, height: titleHeight)
    topLine.frame = CGRect(x: 0, y: headerHeight, width: width, height: 1)
    bottomLine.frame = CGRect(x: 0, y: height - footerHeight, width: width, height: 1)
    text.frame = CGRect(x: 0, y: headerHeight + 1, width: width, height: max(0, height - headerHeight - footerHeight - 2))
    closeButton.frame = CGRect(x: width - 80, y: height - footerHeight + 9, width: 64, height: 42)
    loading.center = CGPoint(x: width / 2, y: headerHeight + 64)
  }
  private func close() { task?.cancel(); dismiss(animated: shell?.smokeStage.isEmpty != false) }
  override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); task?.cancel() }
#if targetEnvironment(simulator)
  var smokeReady: Bool { isViewLoaded && presentingViewController != nil && text.text.contains("pid:") && surface.bounds.height > 0 }
#endif
  deinit { task?.cancel() }
}
