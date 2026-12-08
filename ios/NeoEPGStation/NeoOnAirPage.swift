import UIKit

private final class NeoOnAirCell: UICollectionViewCell {
  private let logo = UIImageView(), station = NeoStyle.label(size:16,bold:true)
  private let wave = NeoStyle.label(size:12,muted:true), force = NeoStyle.label(size:12,bold:true)
  private let fallback = NeoStyle.label(size:12,bold:true,muted:true)
  private let fire = UIImageView(), title = NeoMarqueeTitle()
  private let times = NeoStyle.label(size:12,muted:true), summary = NeoStyle.label(size:13,muted:true)
  private let info = UIButton(type:.custom), watch = UIButton(type:.custom), pin = UIButton(type:.system)
  private let track = UIView(), progress = UIView()
  private var imageTask: URLSessionDataTask?, imageID = 0, fraction = 0.0
  private var logoChannel = -1
  var onWatch: (() -> Void)?, onInfo: (() -> Void)?, onPin: (() -> Void)?
  override init(frame: CGRect) {
    super.init(frame:frame)
    contentView.backgroundColor = NeoStyle.paper; contentView.layer.cornerRadius = 6
    contentView.layer.borderWidth = 1; contentView.layer.borderColor = NeoStyle.border.cgColor; contentView.clipsToBounds = true
    logo.contentMode = .scaleAspectFit; fallback.textAlignment = .center
    [logo,fallback,station,wave,force,fire,title,times,summary,info,watch,pin,track].forEach(contentView.addSubview)
    [logo,station,wave,force,fire,title,times,summary].forEach { $0.isUserInteractionEnabled = false }
    fire.image = NeoIcon.image("LocalFireDepartmentOutlined")
    summary.numberOfLines = 2
    track.backgroundColor = NeoStyle.border; progress.backgroundColor = NeoStyle.accent; track.addSubview(progress)
    pin.addAction(UIAction { [weak self] _ in self?.onPin?() },for:.touchUpInside)
    info.addAction(UIAction { [weak self] _ in self?.onInfo?() },for:.touchUpInside)
    watch.addAction(UIAction { [weak self] _ in self?.onWatch?() },for:.touchUpInside)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func prepareForReuse() { super.prepareForReuse(); imageTask?.cancel(); imageTask = nil; imageID += 1; logo.image = nil; logoChannel = -1; title.text = nil }
  func configure(_ schedule: NeoLiveSchedule, force amount: Int?, pinned: Bool, api: NeoAPI, now: Double) {
    fallback.text = schedule.channel.waveLabel; fallback.isHidden = schedule.channel.hasLogoData == true
    station.text = schedule.channel.name
    wave.text = schedule.channel.waveLabel+(schedule.channel.remoteControlKeyId.map { " \($0)" } ?? "")
    updateForce(amount)
    pin.setImage(NeoIcon.image(pinned ? "PushPin" : "PushPinOutlined"),for:.normal); pin.tintColor = pinned ? NeoStyle.accent : NeoStyle.muted
    pin.accessibilityLabel = schedule.channel.name+(pinned ? "のピン留めを解除" : "をピン留め")
    watch.accessibilityLabel = schedule.channel.name+"を視聴"; info.accessibilityLabel = schedule.channel.name+"の番組詳細を開く"
    updateProgram(schedule.program, now: now)
    if logoChannel != schedule.channel.id {
    logoChannel = schedule.channel.id; imageTask?.cancel(); imageID += 1; let version = imageID; logo.image = nil
    if schedule.channel.hasLogoData == true {
      imageTask = api.session.dataTask(with:api.url("/channels/\(schedule.channel.id)/logo")) { [weak self] data,response,_ in
        guard let data, (response as? HTTPURLResponse)?.statusCode == 200, let image = UIImage(data:data) else { return }
        DispatchQueue.main.async { guard let self, self.imageID == version else { return }; self.logo.image = image }
      }; imageTask?.resume()
    }
    }
    setNeedsLayout()
  }
  func updateForce(_ amount: Int?) {
    force.text = (amount.map { NumberFormatter.localizedString(from:NSNumber(value:$0),number:.decimal) } ?? "--")+" コメ/分"
    // OnAirPage.forceColor, MUI dark warning.main orange[400], error.main red[500].
    let value = amount ?? 0
    let color: UIColor = value < 100 ? NeoStyle.muted : value < 200 ? NeoStyle.accent : value < 500 ?
      UIColor(red:255/255,green:167/255,blue:38/255,alpha:1) : UIColor(red:244/255,green:67/255,blue:54/255,alpha:1)
    force.textColor = color; fire.tintColor = color
  }
  func updateProgram(_ program: NeoLiveProgram?, now: Double) {
    if let program {
      title.text = program.name; summary.text = program.description; times.text = NeoOnAirPage.programTime(program)
    } else {
      times.text = nil
    }
    info.isEnabled = program != nil
    updateClock(program, now: now)
    setNeedsLayout()
  }
  func updateClock(_ program: NeoLiveProgram?, now: Double) {
    if program == nil {
      let hour = Calendar(identifier:.gregorian).dateComponents(in:TimeZone(identifier:"Asia/Tokyo")!,from:Date(timeIntervalSince1970:now/1000)).hour ?? 12
      let paused = hour >= 23 || hour < 7
      let fallbackTitle = paused ? "放送休止" : "番組情報を取得できません"
      if title.text != fallbackTitle {
        title.text = fallbackTitle
        summary.text = paused ? "この時間は放送を休止しています" : "放送局を選択して視聴できます"
        setNeedsLayout()
      }
    }
    let value = program?.progress(now) ?? 0
    if fraction != value {
      fraction = value
      progress.frame.size.width = track.bounds.width * fraction
    }
  }
  override func layoutSubviews() {
    super.layoutSubviews(); let tablet = bounds.height >= 250, inset: CGFloat = tablet ? 16 : 10
    summary.numberOfLines = tablet ? 3 : 2
    let head: CGFloat = tablet ? 62 : 54, logoWidth: CGFloat = tablet ? 68 : 58
    logo.frame = CGRect(x:inset,y:12,width:logoWidth,height:tablet ? 38 : 34)
    fallback.frame = logo.frame
    let x = inset+logoWidth+8, available = max(0,bounds.width-x-42)
    station.frame = CGRect(x:x,y:5,width:available,height:22)
    wave.sizeToFit(); let waveWidth = min(available,wave.intrinsicContentSize.width)
    wave.frame = CGRect(x:x,y:28,width:waveWidth,height:18)
    fire.frame = CGRect(x:x+waveWidth+6,y:29,width:15,height:15)
    force.frame = CGRect(x:fire.frame.maxX+2,y:28,width:max(0,bounds.width-fire.frame.maxX-12),height:18)
    pin.frame = CGRect(x:bounds.width-42,y:9,width:34,height:34)
    title.frame = CGRect(x:inset,y:head,width:bounds.width-2*inset,height:23)
    times.frame = CGRect(x:inset,y:title.frame.maxY+3,width:title.bounds.width,height:18)
    summary.frame = CGRect(x:inset,y:times.frame.maxY+3,width:title.bounds.width,height:min(tablet ? 64 : 40,summary.sizeThatFits(CGSize(width:title.bounds.width,height:.greatestFiniteMagnitude)).height))
    info.frame = CGRect(x:0,y:0,width:bounds.width-43,height:head)
    watch.frame = CGRect(x:0,y:head,width:bounds.width,height:max(0,bounds.height-head-4))
    track.frame = CGRect(x:0,y:bounds.height-4,width:bounds.width,height:4)
    progress.frame = CGRect(x:0,y:0,width:track.bounds.width*fraction,height:4)
  }
#if targetEnvironment(simulator)
  var smokeProgram: String? { title.text }
  var smokeForce: String? { force.text }
  var smokeFraction: Double { fraction }
#endif
}

final class NeoOnAirPage: NeoPage, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
  private let waveSlide = NeoListSlide()
  // Animate an unscrolled surface. UICollectionView.bounds.origin contains
  // contentOffset, so its frame must not also serve as the slide's geometry.
  private let listViewport = UIView(), listSurface = UIView()
  private let tabs = UIScrollView(), tabLine = UIView(), indicator = UIView()
  private let list = UICollectionView(frame:.zero,collectionViewLayout:UICollectionViewFlowLayout())
  private let message = NeoStyle.label(size:14,muted:true), spinner = UIActivityIndicatorView(style:.medium)
  private let refresh = UIRefreshControl()
  private var task: Task<Void,Never>?, timer: Timer?, progressTimer: Timer?
  private let scrollUpdate = NeoDeferredScrollUpdate()
  private var schedules: [NeoLiveSchedule] = [], forces: [Int:Int] = [:], buttons: [UIButton] = []
  private var visible: [NeoLiveSchedule] = [], waves: [String] = [], wave = "", active = false
  private var pins = Set<Int>()
  private var textObserver: NSObjectProtocol?, channelObserver: NSObjectProtocol?
  private var reloadID = UUID()
  private var pinKey: String { "onair.pins."+(shell?.api?.base.absoluteString ?? "") }
  init(shell: NeoShell) { super.init(title:"放映中",shell:shell) }
  required init?(coder: NSCoder) { fatalError() }
  override func viewDidLoad() {
    super.viewDidLoad(); pins = Set(UserDefaults.standard.array(forKey:pinKey) as? [Int] ?? [])
    body.addSubview(tabs); body.addSubview(listViewport); listViewport.addSubview(listSurface); listSurface.addSubview(list)
    listViewport.clipsToBounds = true
    body.addSubview(message); body.addSubview(spinner)
    tabs.showsHorizontalScrollIndicator = false; tabs.backgroundColor = NeoStyle.paper
    tabLine.backgroundColor = NeoStyle.border; tabs.addSubview(tabLine); indicator.backgroundColor = NeoStyle.accent; tabs.addSubview(indicator)
    list.backgroundColor = .clear; list.dataSource = self; list.delegate = self; list.alwaysBounceVertical = true
    list.register(NeoOnAirCell.self,forCellWithReuseIdentifier:"onair"); list.accessibilityIdentifier = "onair-list"
    list.refreshControl = refresh; refresh.tintColor = NeoStyle.accent
    refresh.addAction(UIAction { [weak self] _ in self?.reload() },for:.valueChanged)
    message.textAlignment = .center; message.numberOfLines = 0; message.isHidden = true
    actions = [NeoStyle.iconButton("Refresh",label:"放映中を更新") { [weak self] in self?.reload() }]
    textObserver = NotificationCenter.default.addObserver(forName:.neoTextPreferencesChanged,object:nil,queue:.main) { [weak self] note in
      guard let self, let api = note.object as? NeoAPI, self.shell?.api === api else { return }
      self.scrollUpdate.cancel()
      self.task?.cancel(); self.task = nil; self.schedules = []; self.visible = []; self.list.reloadData(); self.reload()
    }
    // 案内・データ局を表示 also applies to on air.
    channelObserver = NotificationCenter.default.addObserver(forName:.neoGuidePreferencesChanged,object:nil,queue:.main) { [weak self] note in
      guard let self, let api = note.object as? NeoAPI, self.shell?.api === api else { return }
      self.reload()
    }
    reload()
  }
  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated); active = true; reload()
    timer?.invalidate(); timer = Timer.scheduledTimer(withTimeInterval:30,repeats:true) { [weak self] _ in self?.reload() }
    progressTimer?.invalidate(); progressTimer = Timer.scheduledTimer(withTimeInterval:10,repeats:true) { [weak self] _ in self?.updateCards() }
  }
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated); active = false; timer?.invalidate(); timer = nil; progressTimer?.invalidate(); progressTimer = nil
    scrollUpdate.cancel(); reloadID = UUID(); task?.cancel(); task = nil
    spinner.stopAnimating(); refresh.endRefreshing()
  }
  func reload() {
#if targetEnvironment(simulator)
    if shell?.smokeStage == "recorded-fixes" || shell?.smokeStage == "encode" {
      let fixtures = (0..<60).map { index in
        NeoLiveSchedule(channel:NeoLiveChannel(id:index+1,name:"Fixture channel \(index+1)",channelType:index < 30 ? "GR" : "BS"),
          programs:[NeoLiveProgram(id:index+1,name:"Fixture program",startAt:0,endAt:3600000)])
      }
      receiveSchedules(fixtures, forces: [:]); return
    }
#endif
    guard task == nil, let api = shell?.api else { return }
    if schedules.isEmpty { spinner.startAnimating() }
    let halfWidth = api.isHalfWidthDisplayed
    let attempt = UUID(); reloadID = attempt
    task = Task { [weak self, api] in
      guard let self else { return }
      defer { if self.reloadID == attempt {
        self.task = nil; self.spinner.stopAnimating()
        if self.refresh.isRefreshing { self.refresh.endRefreshing() }
      } }
      do {
        async let schedule = api.broadcasting()
        async let status = try? api.liveForces()
        if self.shell?.serverConfig == nil { await self.shell?.refreshServerConfig() }
        let result = try await schedule, forceValues = await status
        try Task.checkCancellation(); guard self.shell?.api === api, api.isHalfWidthDisplayed == halfWidth else { return }
        let nextForces = Dictionary((forceValues ?? []).compactMap { item in item.force.map { (item.channelId,$0) } },uniquingKeysWith: { _,new in new })
        self.receiveSchedules(result, forces: nextForces)
      } catch { if !Task.isCancelled, self.reloadID == attempt, self.schedules.isEmpty { self.message.text = "番組情報を取得できませんでした。"; self.message.isHidden = false } }
    }
  }
  private func receiveSchedules(_ result: [NeoLiveSchedule], forces: [Int: Int]) {
    let config = shell?.serverConfig
    let informational = shell?.api?.showInformationalChannels ?? false
    let next = result.filter { config?.broadcast?[$0.channel.channelType] != false && $0.channel.isVisible(showInformational: informational) }
    let sameRows = next.count == schedules.count && zip(next, schedules).allSatisfy {
      $0.0.channel.id == $0.1.channel.id && $0.0.channel.channelType == $0.1.channel.channelType
    }
    if sameRows {
      scrollUpdate.cancel()
      applySchedules(next, forces: forces)
    } else if scrollUpdate.submit(in: list, { [weak self] in self?.applySchedules(next, forces: forces) }) {
      let updates = Dictionary(next.map { ($0.channel.id, $0) }, uniquingKeysWith: { first, _ in first })
      let current = schedules.map { old in
        guard let new = updates[old.channel.id], old.channel.channelType == new.channel.channelType else { return old }
        return new
      }
      applySchedules(current, forces: forces)
    }
  }
  private func applySchedules(_ next: [NeoLiveSchedule], forces: [Int: Int]) {
    let previous = visible, previousForces = self.forces
    schedules = next; self.forces = forces
    if waves.isEmpty { updateWaveButtons() }
    visible = schedulesForSelectedWave()
    updateEmptyMessage()
    guard visible.map(\.channel.id) == previous.map(\.channel.id) else {
      list.reloadData()
      return
    }
    let now = Date().timeIntervalSince1970 * 1000
    for path in list.indexPathsForVisibleItems {
      guard visible.indices.contains(path.item), let cell = list.cellForItem(at: path) as? NeoOnAirCell else { continue }
      let schedule = visible[path.item], old = previous[path.item], id = schedule.channel.id
      if schedule.channel != old.channel {
        configure(cell, at: path)
      } else {
        if schedule.program != old.program { cell.updateProgram(schedule.program, now: now) }
        if forces[id] != previousForces[id] { cell.updateForce(forces[id]) }
      }
    }
  }
  private func updateWaveButtons() {
    let order = ["GR","GR-ALT1","GR-ALT2","GR-ALT3","BS","CS","SKY","BS4K"]
    var next = waves.filter { $0 != "PINNED" }
    if next.isEmpty {
      next = Array(Set(schedules.map { $0.channel.channelType })).sorted {
        let a = order.firstIndex(of:$0) ?? 100, b = order.firstIndex(of:$1) ?? 100
        return a == b ? $0.localizedCompare($1) == .orderedAscending : a < b
      }
    }
    if schedules.contains(where: { pins.contains($0.channel.id) }) { next.insert("PINNED",at:0) }
    guard next != waves else { return }
    waves = next
    if !waves.contains(wave) { wave = waves.first ?? "" }
    buttons.forEach { $0.removeFromSuperview() }
    buttons = waves.map { id in
      let button = UIButton(type:.system); button.setTitle(id == "PINNED" ? "Pinned" : id.hasPrefix("GR-ALT") ? String(id.dropFirst(3)) : id,for:.normal)
      button.titleLabel?.font = .systemFont(ofSize:14,weight:.medium)
      button.accessibilityIdentifier = "onair-wave-"+id
      button.addAction(UIAction { [weak self] _ in self?.selectWave(id) },for:.touchUpInside)
      tabs.addSubview(button); return button
    }
    updateWaveSelection()
    view.setNeedsLayout()
  }
  private func selectWave(_ id: String) {
    guard waves.contains(id), id != wave else { return }
    let direction: CGFloat = (waves.firstIndex(of:id) ?? 0) > (waves.firstIndex(of:wave) ?? 0) ? 1 : -1
    waveSlide.move(in: listViewport, surface: listSurface, direction: direction) {
      wave = id; filter(); view.layoutIfNeeded(); list.layoutIfNeeded()
      list.setContentOffset(CGPoint(x:0,y:-list.adjustedContentInset.top),animated:false)
      list.layoutIfNeeded()
    }
    if let index = waves.firstIndex(of:id), buttons.indices.contains(index) { tabs.scrollRectToVisible(buttons[index].frame,animated:true) }
  }
  // A right swipe at the first wave belongs to the shell's drawer.
  func waveSwipeDirection(horizontal: CGFloat) -> Int? {
    guard let index = waves.firstIndex(of:wave) else { return nil }
    return horizontal < 0 ? 1 : index > 0 ? -1 : nil
  }
  func swipeWave(_ direction: Int) {
    guard let index = waves.firstIndex(of:wave), waves.indices.contains(index+direction) else { return }
    selectWave(waves[index+direction])
  }
  private func filter() {
    visible = schedulesForSelectedWave()
    updateEmptyMessage()
    updateWaveSelection()
    list.reloadData(); view.setNeedsLayout()
  }
  private func schedulesForSelectedWave() -> [NeoLiveSchedule] {
    schedules.filter { wave == "PINNED" ? pins.contains($0.channel.id) : $0.channel.channelType == wave }
  }
  private func updateEmptyMessage() {
    let text = "表示できる放送局がありません。"
    if message.text != text { message.text = text }
    let hidden = !visible.isEmpty
    if message.isHidden != hidden { message.isHidden = hidden }
  }
  private func updateWaveSelection() {
    for (index,button) in buttons.enumerated() {
      button.tintColor = waves[index] == wave ? NeoStyle.accent : NeoStyle.muted
      button.accessibilityTraits = waves[index] == wave ? [.button,.selected] : .button
    }
  }
  private func updateCards() {
    let now = Date().timeIntervalSince1970 * 1000
    for path in list.indexPathsForVisibleItems {
      if let cell = list.cellForItem(at: path) as? NeoOnAirCell, visible.indices.contains(path.item) {
        cell.updateClock(visible[path.item].program, now: now)
      }
    }
  }
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews(); let tabHeight: CGFloat = waves.isEmpty ? 0 : 48
    tabs.frame = CGRect(x:0,y:0,width:body.bounds.width,height:tabHeight)
    var x: CGFloat = 0
    for button in buttons { let width = max(90,(button.titleLabel?.intrinsicContentSize.width ?? 0)+32); button.frame = CGRect(x:x,y:0,width:width,height:48); x += width }
    tabs.contentSize = CGSize(width:x,height:48); tabLine.frame = CGRect(x:0,y:47,width:max(x,tabs.bounds.width),height:1)
    if let index = waves.firstIndex(of:wave), buttons.indices.contains(index) { let frame = buttons[index].frame; indicator.frame = CGRect(x:frame.minX,y:46,width:frame.width,height:2) }
    listViewport.frame = CGRect(x:0,y:tabHeight,width:body.bounds.width,height:body.bounds.height-tabHeight)
    // Assign bounds and center, not frame, while the surface is transformed.
    listSurface.bounds = listViewport.bounds
    listSurface.center = CGPoint(x:listViewport.bounds.midX,y:listViewport.bounds.midY)
    if list.bounds.size != listSurface.bounds.size {
      list.frame = listSurface.bounds
      list.collectionViewLayout.invalidateLayout()
    }
    message.frame = CGRect(x:16,y:tabHeight+30,width:max(0,body.bounds.width-32),height:180)
    spinner.center = CGPoint(x:body.bounds.midX,y:tabHeight+130)
  }
  func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { visible.count }
  func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
    let cell = collectionView.dequeueReusableCell(withReuseIdentifier:"onair",for:indexPath) as! NeoOnAirCell; configure(cell,at:indexPath); return cell
  }
  private func configure(_ cell: NeoOnAirCell, at path: IndexPath) {
    guard visible.indices.contains(path.item), let api = shell?.api else { return }; let schedule = visible[path.item]
    cell.configure(schedule,force:forces[schedule.channel.id],pinned:pins.contains(schedule.channel.id),api:api,now:Date().timeIntervalSince1970*1000)
    let id = schedule.channel.id
    cell.onWatch = { [weak self] in
      guard let self, let current = visible.first(where: { $0.channel.id == id }) else { return }
      watch(current)
    }
    cell.onInfo = { [weak self] in
      guard let self, let current = visible.first(where: { $0.channel.id == id }) else { return }
      program(current)
    }
    cell.onPin = { [weak self] in
      guard let self else { return }
      if !pins.insert(id).inserted { pins.remove(id) }
      UserDefaults.standard.set(Array(pins), forKey: pinKey)
      updateWaveButtons()
      filter()
    }
  }
  func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt path: IndexPath) -> CGSize {
    let columns: CGFloat = collectionView.bounds.width >= 1536 ? 4 : collectionView.bounds.width >= 1200 ? 3 : collectionView.bounds.width >= 600 ? 2 : 1
    let inset: CGFloat = collectionView.bounds.width >= 1200 ? 20 : columns == 1 ? 8 : 16, gap: CGFloat = columns == 1 ? 8 : 14
    return CGSize(width:floor((collectionView.bounds.width-2*inset-(columns-1)*gap)/columns),height:columns == 1 ? 188 : 270)
  }
  func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout, insetForSectionAt section: Int) -> UIEdgeInsets {
    let value: CGFloat = collectionView.bounds.width >= 1200 ? 20 : collectionView.bounds.width >= 600 ? 16 : 8; return UIEdgeInsets(top:value,left:value,bottom:value,right:value)
  }
  func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout, minimumLineSpacingForSectionAt section: Int) -> CGFloat { collectionView.bounds.width >= 600 ? 14 : 8 }
  func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout, minimumInteritemSpacingForSectionAt section: Int) -> CGFloat { collectionView.bounds.width >= 600 ? 14 : 8 }
  static func programTime(_ program: NeoLiveProgram) -> String {
    let formatter = DateFormatter(); formatter.locale = Locale(identifier:"ja_JP"); formatter.timeZone = TimeZone(identifier:"Asia/Tokyo"); formatter.dateFormat = "HH:mm"
    let start = formatter.string(from:Date(timeIntervalSince1970:program.startAt/1000)), end = formatter.string(from:Date(timeIntervalSince1970:program.endAt/1000))
    return "\(start) - \(end)（\(max(0,Int(((program.endAt-program.startAt)/60000).rounded())))分）"
  }
  private func program(_ schedule: NeoLiveSchedule) {
    guard let program = schedule.program else { return }
    let dialog = NeoLiveDialog(title:program.name)
    dialog.addText(schedule.channel.name,bold:true); dialog.addText(Self.programTime(program)); dialog.addText(program.description ?? "")
    if let extended = program.extended { dialog.addText(extended) }
    dialog.addAction("閉じる") { [weak dialog] in dialog?.dismiss(animated:true) }
    dialog.addAction("視聴",filled:true) { [weak self, weak dialog] in dialog?.dismiss(animated:true) { self?.watch(schedule) } }
    present(dialog,animated:true)
  }
  private func watch(_ schedule: NeoLiveSchedule) {
    presentLiveStream(schedule, schedules: schedules) { [weak self] in
      self?.shell?.openGuide(channelID: schedule.channel.id)
    }
  }
#if targetEnvironment(simulator)
  func smokeAutomaticRefresh() async -> [String: Bool] {
    // viewDidAppear issues the initial refresh again. Let it finish before
    // injecting later snapshots so it cannot overwrite the test inputs.
    for _ in 0..<100 where !active {
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    guard active else { return ["onAirInitialAppearanceCompleted": false] }
    view.layoutIfNeeded(); list.layoutIfNeeded()
    scrollUpdate.smokeScrolling = true
    defer { scrollUpdate.smokeScrolling = false }
    guard let first = visible.first, let card = list.cellForItem(at: IndexPath(item: 0, section: 0)) as? NeoOnAirCell,
      let offset = schedules.firstIndex(of: first), let button = buttons.first else {
      return ["onAirRefreshFixturesDisplayed": false]
    }
    let initialCount = schedules.count, now = Date().timeIntervalSince1970 * 1000
    var updated = schedules
    let program = NeoLiveProgram(id: 7001, name: "Updated fixture program", startAt: now - 30_000, endAt: now + 90_000)
    updated[offset] = NeoLiveSchedule(channel: first.channel, programs: [program])
    let forces = [first.channel.id: 220]
    receiveSchedules(updated, forces: forces)
    let contentUpdated = card.smokeProgram == program.name && card.smokeForce == "220 コメ/分"
      && card === list.cellForItem(at: IndexPath(item: 0, section: 0)) && buttons.first === button
    let progressUpdated = card.smokeFraction > 0.2 && card.smokeFraction < 0.3
    let firstNew = NeoLiveSchedule(channel: NeoLiveChannel(id: 7010, name: "First additional station", channelType: first.channel.channelType), programs: [])
    let latestNew = NeoLiveSchedule(channel: NeoLiveChannel(id: 7011, name: "Latest additional station", channelType: first.channel.channelType), programs: [])
    receiveSchedules(updated + [firstNew], forces: forces)
    let firstHeld = schedules.count == initialCount
    receiveSchedules(updated + [latestNew], forces: forces)
    let latestHeld = schedules.count == initialCount
    scrollUpdate.smokeScrolling = false
    for _ in 0..<30 where schedules.count == initialCount {
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return [
      "onAirRefreshUsesExistingCardsAndWaveButtons": contentUpdated && progressUpdated,
      "onAirChannelChangesWaitWhileScrolling": firstHeld && latestHeld,
      "onAirAppliesOnlyLatestChannelChangesAfterScrolling": schedules.count == initialCount + 1 && schedules.last == latestNew,
      "onAirChannelChangesKeepWaveButtons": buttons.first === button,
    ]
  }

  func smokeWaveScrollChecks() async -> [String:Bool] {
    view.layoutIfNeeded(); list.layoutIfNeeded()
    // The test has just attached this route. A real tap occurs after it has
    // painted; snapshotView can return nil before that first committed frame.
    await NeoContentFrame.next(); await NeoContentFrame.next()
    var checks = [String:Bool]()
    for (name,index) in [("forward",1),("backward",0)] {
      guard buttons.indices.contains(index) else { checks["waveFixturesExist"] = false; return checks }
      list.setContentOffset(CGPoint(x:0,y:400),animated:false); list.layoutIfNeeded()
      checks[name+"StartsScrolled"] = list.contentOffset.y > 300
      buttons[index].sendActions(for:.touchUpInside)
      checks[name+"ResetsBeforeSlide"] = abs(list.contentOffset.y+list.adjustedContentInset.top)<1
      let animations = (listSurface.layer.animationKeys() ?? []).compactMap { listSurface.layer.animation(forKey:$0) }
      checks[name+"Keeps022Duration"] = UIAccessibility.isReduceMotionEnabled || animations.contains { abs($0.duration-0.22)<0.001 }
      var yStable = true, observedMotion = UIAccessibility.isReduceMotionEnabled
      for sample in 0..<10 {
        try? await Task.sleep(nanoseconds:16_000_000)
        // Exercise the normal parent layout while the slide is in flight.
        if sample == 2 { view.setNeedsLayout(); view.layoutIfNeeded() }
        if let surface = listSurface.layer.presentation() {
          yStable = yStable && abs(surface.frame.minY)<0.5 && abs(surface.frame.height-listViewport.bounds.height)<0.5
          observedMotion = observedMotion || abs(surface.frame.minX)>1
        }
        yStable = yStable && abs(list.contentOffset.y+list.adjustedContentInset.top)<1
      }
      checks[name+"HasHorizontalMotion"] = observedMotion
      checks[name+"HasNoVerticalMotion"] = yStable
      try? await Task.sleep(nanoseconds:90_000_000)
      checks[name+"FinishesAtViewport"] = waveSlide.snapshot == nil && listSurface.transform == .identity
    }
    // Reverse before completion, including a second scrolled starting point.
    selectWave(waves[1]); try? await Task.sleep(nanoseconds:35_000_000)
    list.setContentOffset(CGPoint(x:0,y:400),animated:false); selectWave(waves[0])
    try? await Task.sleep(nanoseconds:70_000_000)
    let surface = listSurface.layer.presentation()?.frame ?? listSurface.frame
    checks["rapidSwitchHasNoVerticalMotion"] = abs(surface.minY)<0.5 && abs(list.contentOffset.y+list.adjustedContentInset.top)<1
    try? await Task.sleep(nanoseconds:200_000_000)
    checks["rapidSwitchReleasesSnapshot"] = waveSlide.snapshot == nil && wave == waves[0]
    return checks
  }
  func runLiveUIProbe(_ completion: @escaping ([String:Bool]) -> Void) {
    var checks = ["liveRoute":!visible.isEmpty,"waveTabs":waves.contains("GR") && waves.contains("BS"),
      "forceFetched":forces.values.contains(220),"streamModes":shell?.serverConfig.map { NeoLiveOption.available($0).count >= 3 } ?? false]
    view.layoutIfNeeded(); list.layoutIfNeeded()
    let original = wave
    selectWave(waves.first ?? original)
    checks["firstWaveRightSwipeUsesDrawer"] = shell?.smokeSwipeWave(horizontal:100) == false
    if waves.count > 1 {
      checks["leftSwipeChangesWave"] = shell?.smokeSwipeWave(horizontal:-100) == true && wave == waves[1]
      checks["waveSlideAnimated"] = UIAccessibility.isReduceMotionEnabled || (waveSlide.snapshot != nil && !(listSurface.layer.animationKeys()?.isEmpty ?? true))
      list.setContentOffset(CGPoint(x:0,y:200),animated:false); filter(); list.layoutIfNeeded()
      checks["refreshPreservesScroll"] = list.contentOffset.y > 150
      checks["rightSwipeChangesWave"] = shell?.smokeSwipeWave(horizontal:100) == true && wave == waves[0]
      checks["swipeResetsScroll"] = abs(list.contentOffset.y+list.adjustedContentInset.top)<1
      list.setContentOffset(CGPoint(x:0,y:200),animated:false); buttons[1].sendActions(for:.touchUpInside)
      checks["buttonResetsScroll"] = wave == waves[1] && abs(list.contentOffset.y+list.adjustedContentInset.top)<1
      let before = wave; _ = shell?.smokeSwipeWave(horizontal:100,complete:false)
      checks["cancelledSwipeKeepsWave"] = wave == before
    }
    selectWave(original)
    let marquee = NeoMarqueeTitle(frame:CGRect(x:0,y:0,width:100,height:23)); body.addSubview(marquee)
    marquee.text = String(repeating:"Long program title ",count:5); marquee.layoutIfNeeded()
    checks["overflowingTitleScrolls"] = UIAccessibility.isReduceMotionEnabled || marquee.scrolling
    marquee.allowsAnimation = false
    checks["marqueeStopsImmediately"] = !marquee.scrolling
    marquee.allowsAnimation = true; marquee.layoutIfNeeded()
    checks["marqueeRestartsFromBeginning"] = UIAccessibility.isReduceMotionEnabled || marquee.smokeOneWay
    marquee.frame.size.width = 3000; marquee.layoutIfNeeded()
    checks["fittingTitleDoesNotScroll"] = !marquee.scrolling
    marquee.removeFromSuperview()
    checks["cardsInsideViewport"] = list.visibleCells.allSatisfy { $0.bounds.width > 0 && $0.bounds.width <= list.bounds.width }
    guard let item = visible.first else { completion(checks); return }
    let renderer = UIGraphicsImageRenderer(bounds:view.bounds)
    try? renderer.image { _ in view.drawHierarchy(in:view.bounds,afterScreenUpdates:true) }.pngData()?.write(to:NeoPiPSmoke.directory.appendingPathComponent("live-onair.png"))
    watch(item)
    DispatchQueue.main.asyncAfter(deadline:.now()+0.5) { [weak self] in
      guard let self, let dialog = self.presentedViewController as? NeoLiveDialog else { checks["dialogPresented"] = false; completion(checks); return }
      dialog.view.layoutIfNeeded(); checks["dialogCompact"] = dialog.smokeCompact
      checks["dialogTitleMatchesWeb"] = abs(dialog.smokeTitleHeight-(dialog.view.bounds.width >= 600 ? 78 : 62))<1
      checks["nativePlaybackOnly"] = dialog.smokeNativeOnly
      let image = UIGraphicsImageRenderer(bounds:dialog.view.bounds).image { _ in dialog.view.drawHierarchy(in:dialog.view.bounds,afterScreenUpdates:true) }
      try? image.pngData()?.write(to:NeoPiPSmoke.directory.appendingPathComponent("live-dialog.png"))
      dialog.smokeOutsideTap(inside:true)
      checks["insideTapKeepsDialog"] = self.presentedViewController === dialog && !dialog.isBeingDismissed
      dialog.smokeOnCancel = {
        checks["outsideTapCancels"] = dialog.view.window == nil && self.presentedViewController !== dialog
        self.watch(item)
        DispatchQueue.main.asyncAfter(deadline:.now()+0.5) {
          guard let cancelDialog = self.presentedViewController as? NeoLiveDialog else { checks["cancelButtonCloses"] = false; completion(checks); return }
          cancelDialog.smokeOnCancel = {
            checks["cancelButtonCloses"] = cancelDialog.view.window == nil && self.presentedViewController !== cancelDialog
            completion(checks)
          }
          cancelDialog.smokePressCancel()
        }
      }
      dialog.smokeOutsideTap(inside:false)
    }
  }
#endif
  deinit { task?.cancel(); timer?.invalidate(); progressTimer?.invalidate(); if let textObserver { NotificationCenter.default.removeObserver(textObserver) }
    if let channelObserver { NotificationCenter.default.removeObserver(channelObserver) } }
}

// Same compact, centered outlined dialog surface as the mobile Web player.
class NeoLiveDialog: UIViewController {
  var bottomAvoidance: CGFloat = 0
  var maximumWidth: CGFloat { 444 }
  var showsCloseButton: Bool { false }
  var titleInset: CGFloat? { nil }
  var titleVerticalInset: CGFloat? { nil }
  var contentBackground: UIColor { UIColor.white.withAlphaComponent(0.08) }
  var contentHorizontalInset: CGFloat { 24 }
  var screenHorizontalInset: CGFloat { 12 }
  private let backdrop = UIControl(), card = UIView(), scroll = UIScrollView(), stack = UIStackView(), actions = UIStackView()
  private let headingLabel = NeoStyle.label(size:20,bold:true), contentFill = UIView(), topLine = UIView(), bottomLine = UIView()
  private lazy var closeButton = NeoStyle.iconButton("Close",label:"閉じる") { [weak self] in self?.cancel() }
  private let heading: String
  init(title: String) { heading = title; super.init(nibName:nil,bundle:nil); modalPresentationStyle = .overFullScreen; modalTransitionStyle = .crossDissolve }
  required init?(coder: NSCoder) { fatalError() }
#if targetEnvironment(simulator)
  var smokeCompact: Bool { card.bounds.height < 400 && card.bounds.width <= 444 && card.frame.minY > 0 }
  var smokeTitleHeight: CGFloat { contentFill.frame.minY }
  var smokeCardHeight: CGFloat { card.frame.height }
  var smokeOnCancel: (() -> Void)?
  func smokeOutsideTap(inside: Bool) {
    let point = inside ? card.center : CGPoint(x: 1, y: 1)
    if view.hitTest(point, with: nil) === backdrop { backdrop.sendActions(for: .touchUpInside) }
  }
  func smokePressCancel() { actions.arrangedSubviews.compactMap { $0 as? UIButton }.first { $0.title(for:.normal) == "キャンセル" }?.sendActions(for:.touchUpInside) }
  var smokeNativeOnly: Bool {
    func hasSwitch(_ view: UIView) -> Bool { view is UISwitch || view.subviews.contains(where:hasSwitch) }
    return !hasSwitch(view)
  }
#endif
  override func loadView() {
    view = UIView(); view.backgroundColor = .clear
    backdrop.backgroundColor = .black.withAlphaComponent(0.5)
    backdrop.isAccessibilityElement = false
    backdrop.accessibilityIdentifier = "liveDialog.backdrop"
    backdrop.addTarget(self, action: #selector(backdropTapped), for: .touchUpInside)
    card.backgroundColor = NeoStyle.paper; card.layer.cornerRadius = 12; card.layer.borderColor = NeoStyle.border.cgColor; card.layer.borderWidth = 1
    card.clipsToBounds = true; contentFill.backgroundColor = contentBackground
    topLine.backgroundColor = NeoStyle.border; bottomLine.backgroundColor = NeoStyle.border
    view.addSubview(backdrop); view.addSubview(card); [contentFill,scroll,headingLabel,actions,topLine,bottomLine].forEach(card.addSubview); scroll.addSubview(stack)
    stack.axis = .vertical; stack.spacing = 14; actions.spacing = 12; actions.alignment = .center; actions.addArrangedSubview(UIView())
    stack.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:scroll.contentLayoutGuide.leadingAnchor),stack.trailingAnchor.constraint(equalTo:scroll.contentLayoutGuide.trailingAnchor),
      stack.topAnchor.constraint(equalTo:scroll.contentLayoutGuide.topAnchor),stack.bottomAnchor.constraint(equalTo:scroll.contentLayoutGuide.bottomAnchor),stack.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor)])
    headingLabel.attributedText = NeoStyle.dialogTitle(heading).attributedText; headingLabel.numberOfLines = 0
    if showsCloseButton { card.addSubview(closeButton) }
  }
  func cancel() {
    guard !isBeingDismissed else { return }
    let presenter = presentingViewController ?? self
    presenter.dismiss(animated:true) {
#if targetEnvironment(simulator)
      let completion = self.smokeOnCancel; self.smokeOnCancel = nil; completion?()
#endif
    }
  }
  func setCloseEnabled(_ enabled: Bool) { closeButton.isEnabled = enabled }
  @objc private func backdropTapped() { cancel() }
  func addText(_ text: String, bold: Bool = false) {
    loadViewIfNeeded(); guard !text.isEmpty else { return }; let label = NeoStyle.label(text,size:bold ? 20 : 14,bold:bold,muted:!bold); label.numberOfLines = 0; stack.addArrangedSubview(label)
  }
  func addView(_ value: UIView) { loadViewIfNeeded(); stack.addArrangedSubview(value) }
  @discardableResult func addChoice(_ label: String, container: UIStackView? = nil) -> NeoDropdownButton {
    loadViewIfNeeded(); let field = UIStackView(); field.axis = .vertical; field.spacing = 3
    field.addArrangedSubview(NeoStyle.label(label,size:14,muted:true))
    let button = NeoDropdownButton(frame:.zero); button.contentHorizontalAlignment = .left; button.titleLabel?.font = .systemFont(ofSize:18)
    button.setTitleColor(.white, for: .normal)
    button.heightAnchor.constraint(equalToConstant:38).isActive = true; field.addArrangedSubview(button)
    let line = UIView(); line.backgroundColor = NeoStyle.muted; line.heightAnchor.constraint(equalToConstant:1).isActive = true; field.addArrangedSubview(line); (container ?? stack).addArrangedSubview(field); return button
  }
  @discardableResult func addAction(_ title: String, filled: Bool = false, enabled: Bool = true, action: @escaping () -> Void) -> UIButton {
    loadViewIfNeeded(); let button = NeoStyle.button(title,filled:filled,action:action); button.isEnabled = enabled
    if !filled { button.tintColor = .white; button.layer.borderWidth = 1; button.layer.borderColor = UIColor.white.withAlphaComponent(0.7).cgColor }
    button.heightAnchor.constraint(equalToConstant:42).isActive = true; button.widthAnchor.constraint(greaterThanOrEqualToConstant:74).isActive = true; actions.addArrangedSubview(button)
    return button
  }
  /// A text button at the start of the actions (MUI mr: 'auto').
  @discardableResult func addLeadingAction(_ title: String, action: @escaping () -> Void) -> UIButton {
    loadViewIfNeeded(); let button = NeoStyle.button(title,action:action)
    button.heightAnchor.constraint(equalToConstant:42).isActive = true; button.widthAnchor.constraint(greaterThanOrEqualToConstant:64).isActive = true
    actions.insertArrangedSubview(button, at: 0)
    return button
  }
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews(); backdrop.frame = view.bounds
    let width = min(maximumWidth,max(0,view.bounds.width-2*screenHorizontalInset))
    let content = stack.systemLayoutSizeFitting(CGSize(width:width-2*contentHorizontalInset,height:UIView.layoutFittingCompressedSize.height),withHorizontalFittingPriority:.required,verticalFittingPriority:.fittingSizeLevel).height
    let inset = titleInset ?? NeoStyle.dialogTitleInset(viewportWidth:view.bounds.width)
    let verticalInset = titleVerticalInset ?? inset
    let titleWidth = width-2*inset-(showsCloseButton ? 40 : 0)
    let header = headingLabel.sizeThatFits(CGSize(width:titleWidth,height:CGFloat.greatestFiniteMagnitude)).height+2*verticalInset
    let availableHeight = view.bounds.height-bottomAvoidance
    let height = min(max(200,header+content+92),max(200,availableHeight-view.safeAreaInsets.top-view.safeAreaInsets.bottom-32))
    card.frame = CGRect(x:(view.bounds.width-width)/2,y:(availableHeight-height)/2,width:width,height:height)
    headingLabel.frame = CGRect(x:inset,y:verticalInset,width:titleWidth,height:header-2*verticalInset)
    if showsCloseButton { closeButton.frame = CGRect(x:width-(view.bounds.width >= 600 ? 16 : 12)-36,y:view.bounds.width >= 600 ? 16 : 12,width:36,height:36) }
    contentFill.frame = CGRect(x:0,y:header,width:width,height:height-header-60)
    topLine.frame = CGRect(x:0,y:header,width:width,height:1); bottomLine.frame = CGRect(x:0,y:height-60,width:width,height:1)
    scroll.frame = CGRect(x:contentHorizontalInset,y:header+16,width:width-2*contentHorizontalInset,height:max(0,height-header-92)); actions.frame = CGRect(x:12,y:height-54,width:width-24,height:48)
  }
}

extension NeoPage {
  /// OnAirSelectStreamDialog. onGuide adds the Web "番組表" button.
  func presentLiveStream(_ schedule: NeoLiveSchedule, schedules: [NeoLiveSchedule], onGuide: (() -> Void)? = nil) {
    guard let shell, let api = shell.api else { return }
    guard let config = shell.serverConfig else { alert("配信設定を取得できませんでした。更新して再試行してください。"); return }
    let options = NeoLiveOption.available(config)
    let dialog = NeoLiveStreamDialog(title:schedule.channel.name,options:options,onGuide:onGuide)
    dialog.onWatch = { [weak shell] selected in
      shell?.playLive(schedule,option:selected,options:options,schedules:schedules,api:api)
    }
    present(dialog,animated:true)
  }
}

private final class NeoLiveStreamDialog: NeoLiveDialog {
  private let options: [NeoLiveOption]
  private var selected: NeoLiveOption?
  private var stream: NeoDropdownButton!, quality: NeoDropdownButton!
  var onWatch: ((NeoLiveOption) -> Void)?
  init(title: String, options: [NeoLiveOption], onGuide: (() -> Void)? = nil) {
    self.options = options
    let type = NeoViewingPreferences.lowLatency && options.contains { $0.type == "m2tsll" } ? "m2tsll" : options.first?.type ?? "m2ts"
    let available = options.filter { $0.type == type }
    let remembered = available.firstIndex { $0.mode == UserDefaults.standard.integer(forKey:"live.mode") } ?? 0
    let mode = NeoViewingPreferences.initialQuality(available.map(\.quality),saved:remembered)
    selected = available.indices.contains(mode) ? available[mode] : options.first
    super.init(title:title)
    let fields = UIStackView(); fields.spacing = 14; fields.distribution = .fillEqually
    stream = addChoice("ストリーム",container:fields); quality = addChoice("画質",container:fields); addView(fields)
    if options.isEmpty { addText("利用できる視聴設定がありません。") }
    if let onGuide {
      addLeadingAction("番組表") { [weak self] in
        guard let self else { return }
        (presentingViewController ?? self).dismiss(animated: true, completion: onGuide)
      }
    }
    addAction("キャンセル") { [weak self] in self?.cancel() }
    addAction("視聴",filled:true,enabled:!options.isEmpty) { [weak self] in
      guard let self, let value = self.selected else { return }
      UserDefaults.standard.set(value.type,forKey:"live.type"); UserDefaults.standard.set(value.mode,forKey:"live.mode")
      let callback = self.onWatch
      self.dismiss(animated:true) { callback?(value) }
    }
    updateChoices()
  }
  required init?(coder: NSCoder) { fatalError() }
  private func updateChoices() {
    stream.setTitle((selected?.label ?? "")+" ▾",for:.normal); quality.setTitle((selected?.quality ?? "")+" ▾",for:.normal)
    let types = (NeoViewingPreferences.lowLatency ? ["m2tsll","m2ts"] : ["m2ts","m2tsll"]).filter { type in options.contains { $0.type == type } }
    stream.dropdownRows = types.map { type in
      .init(title: type == "m2tsll" ? "M2TS-LL" : "M2TS", selected: type == selected?.type) { [weak self] in
        guard let self else { return }
        let values = options.filter { $0.type == type }
        let index = NeoViewingPreferences.initialQuality(values.map(\.quality), saved: 0)
        selected = values.indices.contains(index) ? values[index] : nil
        updateChoices()
      }
    }
    quality.dropdownRows = options.filter { $0.type == selected?.type }.map { value in
      .init(title: value.quality, selected: value == selected) { [weak self] in self?.selected = value; self?.updateChoices() }
    }
  }
}
