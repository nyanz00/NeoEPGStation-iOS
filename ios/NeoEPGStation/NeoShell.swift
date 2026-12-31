import UIKit

@MainActor
final class NeoDeferredScrollUpdate {
  private var pending: (() -> Void)?
  private var wait: Task<Void, Never>?
#if targetEnvironment(simulator)
  var smokeScrolling = false
#endif

  private func isMoving(_ scrollView: UIScrollView) -> Bool {
#if targetEnvironment(simulator)
    if smokeScrolling { return true }
#endif
    return scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating
  }

  /// Returns true when the update must wait for scrolling to settle.
  @discardableResult
  func submit(in scrollView: UIScrollView, _ update: @escaping () -> Void) -> Bool {
    guard isMoving(scrollView) else {
      cancel()
      update()
      return false
    }
    pending = update
    if wait == nil {
      // Tracking can interrupt deceleration without a matching drag-end callback.
      wait = Task { [weak self, weak scrollView] in
        while !Task.isCancelled {
          try? await Task.sleep(nanoseconds: 50_000_000)
          guard !Task.isCancelled, let self else { return }
          if let scrollView, isMoving(scrollView) { continue }
          let update = pending
          pending = nil; wait = nil
          if scrollView != nil { update?() }
          return
        }
      }
    }
    return true
  }

  func cancel() {
    wait?.cancel(); wait = nil; pending = nil
  }

  deinit { wait?.cancel() }
}

/// A horizontally scrolling view that still lets the shell's drawer swipe
/// start in some cases (the program guide's left edge).
@MainActor protocol NeoShellSwipePassing: UIScrollView {
  func acceptsShellSwipe(at point: CGPoint) -> Bool
}

struct NeoDestination {
  let id: String; let title: String; let icon: String
  var count: Int? = nil
  static let all: [NeoDestination] = [
    .init(id: "dashboard", title: "ダッシュボード", icon: "DashboardOutlined"),
    .init(id: "onair", title: "放映中", icon: "LiveTvOutlined"),
    .init(id: "guide", title: "番組表", icon: "TelevisionGuide"),
    .init(id: "anime", title: "アニメ", icon: "AlphaA"),
    .init(id: "recording", title: "録画中", icon: "RadioButtonUncheckedOutlined"),
    .init(id: "recorded", title: "録画済み", icon: "FilmstripBoxMultiple"),
    .init(id: "encode", title: "エンコード", icon: "SyncOutlined"),
    .init(id: "reserves", title: "予約", icon: "ScheduleOutlined"),
    .init(id: "search", title: "検索", icon: "SearchOutlined"),
    .init(id: "rule", title: "ルール", icon: "CalendarMonthOutlined"),
    .init(id: "history", title: "視聴履歴", icon: "HistoryOutlined"),
    .init(id: "system", title: "システム", icon: "DnsOutlined"),
    .init(id: "settings", title: "設定", icon: "SettingsOutlined")]
}

private extension NeoProgramReserveKind {
  var sidebarDestination: String { self == .normal ? "reserves" : "reserves-" + queryType }
}

// A public UIKit interactive transition, rather than forwarding touches into
// UINavigationController's private edge-gesture implementation.
@objc(NeoSwipeBackAnimator)
final class NeoSwipeBackAnimator: NSObject, UIViewControllerAnimatedTransitioning {
  var duration: TimeInterval = 0.15
  private var animator: UIViewPropertyAnimator?
  var curve: UIView.AnimationCurve = .linear
  var onCompletion: ((Bool) -> Void)?
  func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
    UIAccessibility.isReduceMotionEnabled ? 0.01 : duration
  }
  func animateTransition(using context: UIViewControllerContextTransitioning) {
    interruptibleAnimator(using: context).startAnimation()
  }
  func interruptibleAnimator(using context: UIViewControllerContextTransitioning) -> UIViewImplicitlyAnimating {
    if let animator { return animator }
    guard let from = context.view(forKey: .from), let to = context.view(forKey: .to),
      let target = context.viewController(forKey: .to) else { fatalError("Missing native navigation transition views") }
    let container = context.containerView, width = container.bounds.width
    to.frame = context.finalFrame(for: target); container.insertSubview(to, belowSubview: from)
    to.transform = CGAffineTransform(translationX: -width * 0.25, y: 0)
    let animator = UIViewPropertyAnimator(duration: transitionDuration(using: context), curve: curve) {
      from.transform = CGAffineTransform(translationX: width, y: 0); to.transform = .identity
    }
    animator.addCompletion { position in
      from.transform = .identity; to.transform = .identity
      context.completeTransition(position == .end && !context.transitionWasCancelled)
    }
    self.animator = animator; return animator
  }
  func animationEnded(_ transitionCompleted: Bool) { animator = nil; onCompletion?(transitionCompleted) }
}

// Own the push animator so a back gesture can take over its current visual
// position instead of waiting for UINavigationController's default push.
private final class NeoPagePushAnimator: NSObject, UIViewControllerAnimatedTransitioning {
  private var animator: UIViewPropertyAnimator?
  private weak var incoming: UIView?
  private var width: CGFloat = 1
#if targetEnvironment(simulator)
  var smokeIsRunning: Bool { animator?.state == .active && animator?.isRunning == true }
#endif
  func transitionDuration(using context: UIViewControllerContextTransitioning?) -> TimeInterval {
    UIAccessibility.isReduceMotionEnabled ? 0.01 : 0.15
  }
  func animateTransition(using context: UIViewControllerContextTransitioning) { interruptibleAnimator(using:context).startAnimation() }
  func interruptibleAnimator(using context: UIViewControllerContextTransitioning) -> UIViewImplicitlyAnimating {
    if let animator { return animator }
    guard let from = context.view(forKey:.from), let to = context.view(forKey:.to),
      let target = context.viewController(forKey:.to) else { fatalError("Missing navigation push views") }
    width = max(1,context.containerView.bounds.width); incoming = to
    to.frame = context.finalFrame(for:target); context.containerView.addSubview(to)
    // Resolve destination geometry before recording transform animations.
    // Prepared pages already completed this work while their source was idle.
    to.setNeedsLayout(); to.layoutIfNeeded()
    to.transform = CGAffineTransform(translationX:width,y:0)
    let animator = UIViewPropertyAnimator(duration:transitionDuration(using:context),curve:.easeOut) {
      to.transform = .identity; from.transform = CGAffineTransform(translationX:-self.width*0.25,y:0)
    }
#if targetEnvironment(simulator)
    if let page = target as? NeoPage, let began = page.smokeOpeningBegan {
      page.smokeOpeningTimes["handlerToAnimatorMs"] = (CACurrentMediaTime()-began)*1000
      NeoOpeningFrameProbe(page:page,width:width).start()
    }
#endif
    animator.addCompletion { position in
      from.transform = .identity; to.transform = .identity
      context.completeTransition(position == .end && !context.transitionWasCancelled)
    }
    self.animator = animator; return animator
  }
  func takeOverForBack() -> CGFloat? {
    guard let animator, animator.state == .active, let incoming else { return nil }
    let offset = min(width,max(0,incoming.layer.presentation()?.affineTransform().tx ?? incoming.transform.tx))
    animator.stopAnimation(false); animator.finishAnimation(at:.end)
    // Complete UIKit's push bookkeeping in this turn, but leave its pixels at
    // the captured position until the interactive pop starts on the next turn.
    incoming.transform = CGAffineTransform(translationX:offset,y:0)
    return offset/width
  }
  func animationEnded(_ transitionCompleted: Bool) { animator = nil; incoming = nil }
}

#if targetEnvironment(simulator)
// Observe presentation-layer movement, rather than treating a push request or
// the configured duration as proof that the screen has started moving.
private final class NeoOpeningFrameProbe: NSObject {
  private weak var page: NeoPage?
  private let width: CGFloat
  private var link: CADisplayLink?
  init(page: NeoPage, width: CGFloat) { self.page = page; self.width = width }
  func start() { link = CADisplayLink(target:self,selector:#selector(tick)); link?.add(to:.main,forMode:.common) }
  @objc private func tick() {
    guard let page, let began = page.smokeOpeningBegan else { link?.invalidate(); link = nil; return }
    let elapsed = CACurrentMediaTime()-began
    if let layer = page.view.layer.presentation(), layer.affineTransform().tx < width-0.5 {
      page.smokeOpeningTimes["handlerToFirstMovementMs"] = elapsed*1000
      link?.invalidate(); link = nil
    } else if elapsed > 1 { link?.invalidate(); link = nil }
  }
}
#endif

// UIKit creates the interactive context on a later run-loop iteration. Keep an
// early update/end from a short drag until that context has actually started.
private final class NeoPlayerInteractiveTransition: UIPercentDrivenInteractiveTransition {
  private var ready = false
  private var pendingProgress: CGFloat?
  private var pendingFinish: Bool?
  override func startInteractiveTransition(_ context: UIViewControllerContextTransitioning) {
    super.startInteractiveTransition(context)
    DispatchQueue.main.async { [self] in
      ready = true
      if let progress = pendingProgress { update(progress) }
      if let finish = pendingFinish { if finish { self.finish() } else { cancel() } }
      pendingProgress = nil; pendingFinish = nil
    }
  }
  override func update(_ percentComplete: CGFloat) {
    if ready { super.update(percentComplete) } else { pendingProgress = percentComplete }
  }
  override func finish() { if ready { super.finish() } else { pendingFinish = true } }
  override func cancel() { if ready { super.cancel() } else { pendingFinish = false } }
}

// Retained by the player: both its back button and its completed right swipe
// dismiss through the same horizontal animator used by detail navigation.
@objc(NeoPlayerTransition)
final class NeoPlayerTransition: NSObject, UIViewControllerTransitioningDelegate {
  private var interaction: UIPercentDrivenInteractiveTransition?
  @objc var onCompletion: ((Bool) -> Void)?
  @objc var interactive: Bool { interaction != nil }
  @objc func beginInteractiveDismissal(_ controller: UIViewController) -> Bool {
    guard interaction == nil, controller.presentingViewController != nil, controller.transitionCoordinator == nil else { return false }
    let driver = NeoPlayerInteractiveTransition(); driver.completionCurve = .easeOut
    interaction = driver; controller.dismiss(animated: true); return true
  }
  @objc func updateInteractiveDismissal(_ progress: CGFloat) { interaction?.update(min(1, max(0, progress))) }
  @objc func endInteractiveDismissal(_ finish: Bool) {
    if finish { interaction?.finish() } else { interaction?.cancel() }
  }
  func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
    let animator = NeoSwipeBackAnimator()
    animator.duration = 0.15
    animator.curve = interactive ? .linear : .easeOut
    animator.onCompletion = { [weak self] completed in
      guard let self else { return }; self.interaction = nil; self.onCompletion?(completed)
    }
    return animator
  }
  func interactionControllerForDismissal(using animator: UIViewControllerAnimatedTransitioning) -> UIViewControllerInteractiveTransitioning? {
    interaction
  }
}

class NeoPage: UIViewController {
  var recordingActions: NeoRecordingActions?
  var encodeActions: NeoEncodeActions?
  var defersOpeningContent: Bool { false }
  private(set) var openingContentFinished = false
  private var openingLink: CADisplayLink?, openingTask: Task<Void,Never>?
  private var openingTicks = 0
  private var openingGeneration = 0
  private let openingSpinner = UIActivityIndicatorView(style:.medium)
  func buildOpeningContent() async { }
  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    guard defersOpeningContent, !openingContentFinished, openingTask == nil else { return }
    body.alpha = 0; openingSpinner.startAnimating(); openingTicks = 0
    openingLink?.invalidate(); openingLink = CADisplayLink(target:self,selector:#selector(openingFrame))
    openingLink?.add(to:.main,forMode:.common)
  }
  @objc private func openingFrame() {
    guard view.window != nil, navigationController?.topViewController === self else { return }
    openingTicks += 1; guard openingTicks >= 2 else { return }
    if transitionCoordinator != nil {
      guard let layer = view.layer.presentation(), layer.affineTransform().tx < view.bounds.width-0.5 else { return }
    }
    openingLink?.invalidate(); openingLink = nil
    openingGeneration += 1; let attempt = openingGeneration
    openingTask = Task { [weak self] in
      guard let self else { return }
#if targetEnvironment(simulator)
      if let began = smokeOpeningBegan { smokeOpeningTimes["handlerToContentStartMs"] = (CACurrentMediaTime()-began)*1000 }
#endif
      await buildOpeningContent()
      guard !Task.isCancelled, openingGeneration == attempt, navigationController?.topViewController === self else {
        if openingGeneration == attempt { openingTask = nil }; return
      }
      openingContentFinished = true; openingSpinner.stopAnimating(); openingTask = nil
#if targetEnvironment(simulator)
      if let began = smokeOpeningBegan { smokeOpeningTimes["handlerToContentReadyMs"] = (CACurrentMediaTime()-began)*1000 }
#endif
      UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0 : 0.1) { self.body.alpha = 1; self.headerAccessory?.alpha = 1 }
    }
  }
  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated); openingLink?.invalidate(); openingLink = nil
    openingGeneration += 1
    openingTask?.cancel(); openingTask = nil; openingSpinner.stopAnimating()
  }
  override func loadView() {
    view = UIView(frame:CGRect(origin:.zero,size:shell?.initialPageSize ?? UIScreen.main.bounds.size))
  }
#if targetEnvironment(simulator)
  var smokeOpeningBegan: CFTimeInterval?
  var smokeOpeningTimes: [String:Double] = [:]
#endif
  weak var shell: NeoShell?
  let header = UIView(), body = UIView()
  let titleLabel = NeoStyle.label(size: 20, bold: true)
  var headerAccessory: UIView? { didSet { guard oldValue !== headerAccessory else { return }; oldValue?.removeFromSuperview(); if let headerAccessory { headerAccessory.alpha = body.alpha; header.addSubview(headerAccessory) }; view.setNeedsLayout() } }
  private var menu: UIButton!, back: UIButton!
  var actions: [UIView] = [] { didSet { oldValue.forEach { $0.removeFromSuperview() }; actions.forEach(header.addSubview); view.setNeedsLayout() } }
  func width(forHeaderAction action: UIView) -> CGFloat { 44 }
  init(title: String, shell: NeoShell) { super.init(nibName: nil, bundle: nil); self.shell = shell; titleLabel.text = title }
  required init?(coder: NSCoder) { fatalError() }
  override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
  override var supportedInterfaceOrientations: UIInterfaceOrientationMask { shell?.tablet == true ? .all : .portrait }
  override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { shell?.tablet == true ? view.window?.windowScene?.interfaceOrientation ?? .portrait : .portrait }
  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard presentedViewController == nil, shell?.tablet != true else { return }
    setNeedsUpdateOfSupportedInterfaceOrientations()
    if let scene = view.window?.windowScene, !scene.interfaceOrientation.isPortrait { scene.requestGeometryUpdate(.iOS(interfaceOrientations:.portrait)) }
  }
  override func viewDidLoad() {
    super.viewDidLoad(); view.backgroundColor = NeoStyle.background; header.backgroundColor = NeoStyle.paper
    titleLabel.font = .systemFont(ofSize: 20, weight: .medium)
    view.addSubview(body); view.addSubview(header)
    menu = NeoStyle.iconButton("Menu", label: "サイドメニューを開閉") { [weak self] in self?.shell?.toggleMenu() }
    back = NeoStyle.iconButton("ArrowBack", label: "戻る") { [weak self] in self?.shell?.goBack() }
    header.addSubview(menu); header.addSubview(back); header.addSubview(titleLabel)
    let line = UIView(); line.backgroundColor = UIColor.white.withAlphaComponent(0.18); line.tag = 701; header.addSubview(line)
    if defersOpeningContent { body.alpha = 0; view.addSubview(openingSpinner) }
    layoutChrome()
  }
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    layoutChrome()
  }
  private func layoutChrome() {
    let width = view.bounds.width; header.frame = CGRect(x: 0, y: 0, width: width, height: 56)
    body.frame = CGRect(x: 0, y: 56, width: width, height: max(0, view.bounds.height - 56))
    openingSpinner.center = CGPoint(x:width/2,y:body.frame.minY+40)
    menu.frame = CGRect(x: 4, y: 6, width: 44, height: 44)
    menu.isHidden = shell?.api == nil
    let canBack = (navigationController?.viewControllers.count ?? 1) > 1 || shell?.canReturnToHistory == true
    back.isHidden = !canBack; back.frame = CGRect(x: 48, y: 6, width: 40, height: 44)
    var right = width - 4
    for action in actions.reversed() {
      let actionWidth = self.width(forHeaderAction: action)
      right -= actionWidth
      action.frame = CGRect(x: right, y: 6, width: actionWidth, height: 44)
    }
    if let headerAccessory {
      right -= 162
      headerAccessory.frame = CGRect(x: right, y: 8, width: 160, height: 40)
      right -= 8
    }
    let left: CGFloat = menu.isHidden ? 16 : canBack ? 88 : 48
    titleLabel.frame = CGRect(x: left, y: 0, width: max(0, right - left - 4), height: 56)
    header.viewWithTag(701)?.frame = CGRect(x: 0, y: 55.5, width: width, height: 0.5)
  }
  func alert(_ text: String) {
    let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "閉じる", style: .cancel)); present(alert, animated: true)
  }
  deinit { openingLink?.invalidate(); openingTask?.cancel() }
}

@MainActor enum NeoContentFrame {
  static func next() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void,Never>) in NeoContentFrameWaiter(continuation).start() }
  }
}
@MainActor private final class NeoContentFrameWaiter: NSObject {
  private var continuation: CheckedContinuation<Void,Never>?, link: CADisplayLink?
  init(_ continuation: CheckedContinuation<Void,Never>) { self.continuation = continuation }
  func start() { link = CADisplayLink(target:self,selector:#selector(tick)); link?.add(to:.main,forMode:.common) }
  @objc private func tick() { link?.invalidate(); link = nil; continuation?.resume(); continuation = nil }
}

// The same drawer content is used by navigation and fullscreen playback.
// Explicit safe-area margins keep the brand and icons aligned in either host.
private final class NeoSidebarCell: UITableViewCell {
  let icon = UIImageView(), caption = NeoStyle.label(size: 14)
  let badge = NeoStyle.label(size: 12, bold: true)
  var leftInset: CGFloat = 0 { didSet { setNeedsLayout() } }
  var iconWidth: CGFloat = 24 { didSet { setNeedsLayout() } }
  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    // Own the row geometry. UIListContentView can retain safe-area margins
    // from a previous orientation on only the reused/visible rows.
    addSubview(icon); addSubview(caption); addSubview(badge); icon.contentMode = .scaleAspectFit
    badge.backgroundColor = NeoStyle.accent; badge.textColor = NeoStyle.successText
    badge.textAlignment = .center; badge.layer.cornerRadius = 10; badge.clipsToBounds = true
    icon.tintColor = NeoStyle.muted; isAccessibilityElement = true
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() {
    super.layoutSubviews()
    icon.frame = CGRect(x: leftInset+16, y: (bounds.height-27)/2, width: iconWidth, height: 27)
    let available = max(0, bounds.width - leftInset - 72)
    if badge.isHidden {
      caption.frame = CGRect(x: leftInset+56, y: 0, width: available, height: bounds.height)
    } else {
      let badgeWidth = min(available, max(20, ceil(badge.intrinsicContentSize.width) + 10))
      let captionWidth = min(ceil(caption.intrinsicContentSize.width), max(0, available - badgeWidth - 6))
      caption.frame = CGRect(x: leftInset+56, y: 0, width: captionWidth, height: bounds.height)
      badge.frame = CGRect(x: caption.frame.maxX+6, y: (bounds.height-20)/2, width: badgeWidth, height: 20)
    }
  }
}

private final class NeoNavigationButton: UIButton {
  var showsCaption = true { didSet { caption.isHidden = !showsCaption; setNeedsLayout() } }
  let icon = UIImageView(), caption = NeoStyle.label(size: 10)
  init(item: NeoDestination) {
    super.init(frame: .zero)
    icon.image = NeoIcon.image(item.icon); icon.contentMode = .scaleAspectFit
    caption.text = item.title; caption.textAlignment = .center
    addSubview(icon); addSubview(caption); isAccessibilityElement = true
  }
  required init?(coder: NSCoder) { fatalError() }
  override func tintColorDidChange() { super.tintColorDidChange(); icon.tintColor = tintColor; caption.textColor = tintColor }
  override func layoutSubviews() {
    super.layoutSubviews()
    icon.frame = CGRect(x: (bounds.width-24)/2, y: showsCaption ? 7 : (bounds.height-24)/2, width: 24, height: 24)
    caption.frame = CGRect(x: 1, y: 34, width: max(0, bounds.width-2), height: 14)
  }
}

final class NeoSidebar: UIView, UITableViewDataSource, UITableViewDelegate {
  let brand = NeoStyle.label("NeoEPGStation", size: 18, bold: true)
  let logo = UIImageView(image: UIImage(named: "Brand"))
  let list = UITableView(frame: .zero, style: .plain)
  var onSelect: ((String) -> Void)?
  private var items = NeoDestination.all
  var hasActiveRecording = false {
    didSet {
      guard oldValue != hasActiveRecording, let row = items.firstIndex(where: { $0.id == "recording" }),
        let cell = list.cellForRow(at: IndexPath(row: row, section: 0)) as? NeoSidebarCell else { return }
      cell.icon.image = NeoIcon.image(recordingIcon)
    }
  }
  private var recordingIcon: String { hasActiveRecording ? "RadioButtonCheckedOutlined" : "RadioButtonUncheckedOutlined" }
  var reservationCounts: NeoReservationCounts? {
    didSet {
      guard oldValue != reservationCounts else { return }
      items = NeoDestination.all.flatMap { item -> [NeoDestination] in
        guard item.id == "reserves", let reservationCounts else { return [item] }
        let warnings: [(NeoProgramReserveKind, Int)] = [(.conflict, reservationCounts.conflicts), (.overlap, reservationCounts.overlaps)]
        return [item] + warnings.filter { $0.1 > 0 }.map { kind, count in
          NeoDestination(id: kind.sidebarDestination, title: kind.label, icon: "PendingActionsOutlined", count: count)
        }
      }
      list.reloadData()
    }
  }
  var selected = "recorded" { didSet { if oldValue != selected { list.reloadData() } } }
  var contentSafeArea = UIEdgeInsets.zero {
    didSet {
      if oldValue.left != contentSafeArea.left { list.reloadData() }
      if oldValue != contentSafeArea { setNeedsLayout() }
    }
  }
  override init(frame: CGRect) {
    super.init(frame: frame); backgroundColor = NeoStyle.paper
    [brand, logo, list].forEach(addSubview); logo.contentMode = .scaleAspectFit
    list.backgroundColor = .clear; list.separatorStyle = .none; list.rowHeight = 40
    list.delaysContentTouches = false; list.panGestureRecognizer.delaysTouchesEnded = false
    list.contentInsetAdjustmentBehavior = .never; list.insetsContentViewsToSafeArea = false
    list.contentInset.top = 8; list.dataSource = self; list.delegate = self
    list.register(NeoSidebarCell.self, forCellReuseIdentifier: "navigation")
    layer.borderColor = NeoStyle.border.cgColor; layer.borderWidth = 0.5
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() {
    super.layoutSubviews(); let safe = contentSafeArea
    let logoWidth = (logo.image?.size.width ?? 28) / max(1, logo.image?.size.height ?? 28) * 28
    let left = safe.left + 16
    brand.frame = CGRect(x: left, y: safe.top, width: min(ceil(brand.intrinsicContentSize.width), max(0, bounds.width - left - logoWidth - 11)), height: 60)
    logo.frame = CGRect(x: brand.frame.maxX + 7, y: safe.top + 16, width: logoWidth, height: 28)
    list.frame = CGRect(x: 0, y: safe.top + 60, width: bounds.width, height: max(0, bounds.height - safe.top - 60 - safe.bottom))
  }
  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { items.count }
  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "navigation", for: indexPath) as! NeoSidebarCell, item = items[indexPath.row]
    cell.insetsLayoutMarginsFromSafeArea = false; cell.preservesSuperviewLayoutMargins = false
    cell.contentView.insetsLayoutMarginsFromSafeArea = false; cell.contentView.preservesSuperviewLayoutMargins = false
    cell.leftInset = contentSafeArea.left
    cell.icon.image = NeoIcon.image(item.id == "recording" ? recordingIcon : item.icon); cell.caption.text = item.title
    cell.iconWidth = item.icon == "AlphaA" ? 27 : 24
    cell.accessibilityLabel = item.title
    cell.badge.text = item.count.map { String($0) }; cell.badge.isHidden = item.count == nil
    cell.accessibilityValue = item.count.map { "\($0)件" }
    cell.backgroundColor = item.id == selected ? NeoStyle.accent.withAlphaComponent(0.16) : .clear
    cell.accessibilityTraits = item.id == selected ? [.button, .selected] : .button
    cell.accessibilityIdentifier = "menu-" + item.id; return cell
  }
  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: false); onSelect?(items[indexPath.row].id)
  }
  func rowHasExpectedLayout(_ cell: UITableViewCell) -> Bool {
    guard let cell = cell as? NeoSidebarCell else { return false }
    cell.layoutIfNeeded()
    return cell.icon.frame.minX == contentSafeArea.left+16 && cell.icon.bounds.size == CGSize(width: cell.iconWidth, height: 27)
      && cell.caption.frame.minX == contentSafeArea.left+56
  }
}

final class NeoShell: UIViewController, UIGestureRecognizerDelegate, UINavigationControllerDelegate {
  let storage = NeoNative()
  private(set) var api: NeoAPI?
  private(set) var account: NeoAccountCoordinator?
  private var preparingPlay = false
  private var playPreparationTask: Task<Void, Never>?
  private weak var preparationOrigin: UIViewController?
#if targetEnvironment(simulator)
  private var checkpointAnalysisProbe: ((NeoCheckpointDecision?) -> Void)?
#endif
  private(set) var channels: [Int: String] = [:]
  private(set) var serverConfig: NeoServerConfig?
  private(set) var route = "recorded"
  // Each destination keeps its own stack. Switching tabs never adds a back target.
  private var controllers: [String: UINavigationController] = [:]
  private var active: UINavigationController?
  private var searchReturnRoute: String?
  private var historyReturnSnapshot: UIView?
  private var historyReturnRevision: Int?
  private var routeBackPreview: UIView?
  private var routeBackRunning = false
  var canReturnToHistory: Bool { route == "recorded" && historyReturnRevision != nil && historyReturnRevision == api?.identityRevision && controllers["history"] != nil }
  private let content = UIView(), bottom = UIView(), dim = UIView()
  private let sidebar = NeoSidebar()
  private let reservationUpdates = NeoServerStatusUpdates()
  private var reservationFeed: NeoReservationSession?
  private var reservationSocketPort: Int?
  private var reservationCountRead: Task<Void, Never>?
  private var reservationCountRefreshPending = false
  private var activeRecordingCountRead: Task<Void, Never>?
  private var activeRecordingCountRefreshPending = false
  private(set) var hasActiveRecording = false {
    didSet { sidebar.hasActiveRecording = hasActiveRecording }
  }
  private var reservationsBackgrounded = false
  private var sidebarWidth: CGFloat { 240 + view.safeAreaInsets.left }
  private var shortcuts: [String] = []
  private var bottomButtons: [UIButton] = []
  private var menuOpen = false, tabletExpanded = true
  private var tabletReveal: CGFloat = 1
#if targetEnvironment(simulator)
  func smokeUseAPI(_ value: NeoAPI?) {
    stopReservationFeed(clearCounts: true)
    api = value; account = value.map { NeoAccountCoordinator(api: $0, shell: self) }
    synchronizeReservationFeed()
  }
  func smokeUseServerConfig(config: NeoServerConfig?) { serverConfig = config }
  private var startupDrawerWasStill = false
#endif
  private var contentPan: UIPanGestureRecognizer!, closingPan: UIPanGestureRecognizer!, backdropPan: UIPanGestureRecognizer!, sidebarBackPan: UIPanGestureRecognizer!
  private weak var closingScroll: UIScrollView?
  private var closingScrollWasEnabled = false
  private var popup: NeoAnchoredMenu?
  private var swipeStart = CGPoint.zero
  private var swipeAction: NeoSwipeAction?
  private weak var pageSwipe: NeoRecordedPage?
  private var popupHiddenForNavigation = false
  private var tabSwipe: (sign: CGFloat, complete: () -> Void)?
  private weak var swipeScroll: UIScrollView?
  private var scrollWasEnabled = false
  private var popInteraction: UIPercentDrivenInteractiveTransition?
  private weak var pushingNavigation: UINavigationController?
  private weak var pushingPage: UIViewController?
  private var pushingAnimator: NeoPagePushAnimator?
  private var backInitialProgress: CGFloat = 0
  private var pendingBack: (navigation: UINavigationController, target: UIViewController,
    state: UIGestureRecognizer.State, translation: CGFloat, velocity: CGFloat, initialProgress: CGFloat)?
  private var panStart: CGFloat = 0
  private var menuDragging = false
  private var player: UIViewController?
  private var mini: NeoMiniPlayer?
  private var miniPlacement = NeoMiniPlayer.Placement()
  private var miniRevision = 0

  // Prepare the actual navigation stack behind the full-screen presentation.
  // The back button and interactive dismissal then reveal the same destination.
  private func playbackReturn(recording: NeoRecording?) -> () -> Void {
    guard let recording else {
      return { [weak self] in self?.selectDestination("onair") }
    }
    let source = route, stack = active?.viewControllers ?? []
    let detail = stack.last as? NeoDetailPage
    let previous = stack.dropLast().last
    let restoreList = (previous as? NeoRecordedPage)?.playbackReturn(for: recording.id)
    return { [weak self] in
      guard let self else { return }
      if let detail, restoreList != nil || previous is NeoHistoryPage || previous is NeoActiveRecordingsPage {
        self.showRoute(source)
        guard self.route == source, let nav = self.active else { return }
        let target = detail.recordingDeleted ? Array(stack.dropLast()) : stack
        if nav.viewControllers != target { nav.setViewControllers(target, animated: false) }
        if !detail.recordingDeleted { restoreList?() }
      } else {
        // A related recording can have a different detail page as its parent.
        self.showRoute("recorded")
        guard self.route == "recorded", let nav = self.active,
              let list = nav.viewControllers.first as? NeoRecordedPage else { return }
        if detail?.recordingDeleted == true { nav.popToRootViewController(animated: false); return }
        nav.setViewControllers([list, NeoDetailPage(item: recording, shell: self)], animated: false)
        list.loadViewIfNeeded()
        list.playbackReturn(for: recording.id)()
      }
    }
  }

  private func enableMiniPlayer(_ controller: NeoPlayerController, api: NeoAPI, recording: NeoRecording?) {
    let restore = playbackReturn(recording: recording)
    miniPlacement = .init()
    miniRevision = api.identityRevision
    controller.onMinimize = { [weak self, weak controller, weak api] route, recordingID in
      guard let self, let controller, let api, self.api === api, self.player === controller,
            self.presentedViewController === controller, controller.presentedViewController == nil,
            !controller.isBeingDismissed, !controller.isBeingPresented, self.mini == nil else { return }
      let source = controller.inlineVideoFrame
      let floating = NeoMiniPlayer(placement: self.miniPlacement)
      controller.onMiniState = { [weak floating] playing, active, possible in
        floating?.update(playing: playing, systemPiP: active, possible: possible)
      }
      controller.enterMiniPlayer()
      // Nonanimated dismissal skips the swipe-back animator and its teardown.
      controller.dismiss(animated: false) { [weak self] in
        guard let self, self.player === controller else { controller.closeMiniPlayer(); return }
        guard self.api === api, api.identityRevision == self.miniRevision else {
          controller.closeMiniPlayer()
          return
        }
        self.mini = floating
        floating.onToggle = { [weak controller] in controller?.toggleMiniPlayback() }
        floating.onPiP = { [weak controller] in controller?.startMiniPiP() }
        floating.onClose = { [weak self, weak floating] in
          guard let self, self.mini === floating else { return }
          self.stopMiniPlayer()
        }
        floating.onExpand = { [weak self] in self?.expandMiniPlayer(restore: restore) }
        self.addChild(controller)
        if self.tablet { self.view.addSubview(floating) }
        else { self.view.insertSubview(floating, belowSubview: self.dim) }
        self.fitMiniPlayer()
        floating.attach(controller.view)
        controller.didMove(toParent: self)
        floating.shrink(from: source)
        if let route { self.selectDestination(route, fromSidebar: true) }
        else if recordingID > 0 { controller.onRecording?(recordingID) }
      }
    }
  }

  private func fitMiniPlayer() {
    guard let mini else { return }
    var area = view.bounds.inset(by: view.safeAreaInsets)
    if !bottom.isHidden { area.size.height = max(0, bottom.frame.minY - area.minY) }
    mini.fit(in: area.insetBy(dx: 8, dy: 8))
  }

  private func removeMiniPlayer(_ controller: NeoPlayerController, _ floating: NeoMiniPlayer) {
    miniPlacement = floating.placement
    mini = nil
    controller.onMiniState = nil
    controller.willMove(toParent: nil)
    floating.detach()
    controller.removeFromParent()
  }

  private func expandMiniPlayer(restore: @escaping () -> Void) {
    guard let mini, let controller = player as? NeoPlayerController, presentedViewController == nil else { return }
    dismissPopup()
    view.endEditing(true)
    let width = view.bounds.width
    let target = width > view.bounds.height ? view.bounds :
      CGRect(x: 0, y: view.safeAreaInsets.top, width: width, height: width * 9 / 16)
    mini.grow(to: target) { [weak self, weak mini] in
      guard let self, let mini, self.mini === mini, self.player === controller else { return }
      guard self.presentedViewController == nil else {
        mini.cancelGrowth()
        return
      }
      self.removeMiniPlayer(controller, mini)
      controller.leaveMiniPlayer()
      controller.view.frame = self.view.bounds
      self.present(controller, animated: false, completion: restore)
    }
  }

  private func stopMiniPlayer(then next: (() -> Void)? = nil) {
    guard let mini, let controller = player as? NeoPlayerController else { return }
    removeMiniPlayer(controller, mini)
    // VLC stops asynchronously. Wait until the old player has relinquished
    // the audio session before creating the replacement, even for live TV.
    if let next {
      let closed = controller.onClose
      controller.onClose = { closed?(); next() }
    }
    controller.closeMiniPlayer()
  }

  var tablet: Bool { traitCollection.userInterfaceIdiom == .pad }
  var smokeStage: String {
#if targetEnvironment(simulator)
    return ProcessInfo.processInfo.environment["NEO_EPG_UI_SMOKE"] ?? ""
#else
    return ""
#endif
  }
  override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
  override var supportedInterfaceOrientations: UIInterfaceOrientationMask { tablet ? .all : .portrait }
  override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { tablet ? view.window?.windowScene?.interfaceOrientation ?? .portrait : .portrait }
  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if presentedViewController == nil && !tablet {
      setNeedsUpdateOfSupportedInterfaceOrientations()
      view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
    }
#if targetEnvironment(simulator)
    scheduleUISmoke()
#endif
  }
  override func viewDidLoad() {
    super.viewDidLoad(); overrideUserInterfaceStyle = .dark; view.backgroundColor = NeoStyle.paper
    content.clipsToBounds = true
    shortcuts = storage.shortcuts
    view.addSubview(content); view.addSubview(bottom); view.addSubview(dim); view.addSubview(sidebar)
    sidebar.backgroundColor = NeoStyle.paper; bottom.backgroundColor = NeoStyle.paper
    sidebar.onSelect = { [weak self] in self?.selectDestination($0, fromSidebar: true) }
    let notifications = NotificationCenter.default
    notifications.addObserver(self, selector: #selector(reservationAccountChanged(_:)), name: .neoAccountChanged, object: nil)
    notifications.addObserver(self, selector: #selector(reservationDataChanged(_:)), name: .neoReservationsChanged, object: nil)
    notifications.addObserver(self, selector: #selector(activeRecordingDataChanged(_:)), name: .neoRecordedChanged, object: nil)
    notifications.addObserver(self, selector: #selector(suspendReservationFeed), name: UIApplication.didEnterBackgroundNotification, object: nil)
    notifications.addObserver(self, selector: #selector(resumeReservationFeed), name: UIApplication.didBecomeActiveNotification, object: nil)
    dim.backgroundColor = UIColor.black.withAlphaComponent(0.5); dim.alpha = 0
    dim.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(closeMenu)))
    contentPan = UIPanGestureRecognizer(target: self, action: #selector(dragContent(_:))); contentPan.delegate = self
    contentPan.maximumNumberOfTouches = 1; view.addGestureRecognizer(contentPan)
    closingPan = UIPanGestureRecognizer(target: self, action: #selector(dragMenu(_:))); closingPan.delegate = self
    closingPan.maximumNumberOfTouches = 1
    sidebar.addGestureRecognizer(closingPan)
    sidebarBackPan = UIPanGestureRecognizer(target: self, action: #selector(dragContent(_:))); sidebarBackPan.delegate = self
    sidebarBackPan.maximumNumberOfTouches = 1; sidebar.addGestureRecognizer(sidebarBackPan)
    backdropPan = UIPanGestureRecognizer(target: self, action: #selector(dragMenu(_:))); backdropPan.delegate = self
    backdropPan.maximumNumberOfTouches = 1; dim.addGestureRecognizer(backdropPan)
    for pan in [contentPan,closingPan,sidebarBackPan,backdropPan] { pan?.delaysTouchesBegan = false; pan?.delaysTouchesEnded = false }
    rebuildBottom()
    setMenu(false, animated: false)
    if !smokeStage.isEmpty {
      api = NeoAPI(base: URL(string: "https://example.com")!); channels = [1: "サンプル放送 BS"]
      serverConfig = NeoServerConfig(encode: ["Sample"], developerMode: true, isEnableTSRecordedStream: true, isEnableEncodedRecordedStream: true)
      showRoute("recorded")
    } else {
      do {
        if let url = try storage.loadConnection() { connect(url) }
        else { showConnection() }
      } catch { showConnection(message: error.localizedDescription) }
    }
#if targetEnvironment(simulator)
    startupDrawerWasStill = !menuOpen && (sidebar.layer.animationKeys()?.isEmpty ?? true)
#endif
  }
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let safe = view.safeAreaInsets, width = view.bounds.width
    let sidebarWidth: CGFloat = api != nil && tablet ? self.sidebarWidth * tabletReveal : 0
    let navHeight: CGFloat = tablet ? 0 : 56
    content.frame = CGRect(x: sidebarWidth, y: safe.top, width: max(0, width - sidebarWidth), height: max(0, view.bounds.height - safe.top - safe.bottom - navHeight))
    active?.view.frame = content.bounds
    bottom.isHidden = tablet || api == nil
    if api == nil { content.frame.size.height += navHeight; active?.view.frame = content.bounds }
    bottom.frame = CGRect(x: 0, y: view.bounds.height - safe.bottom - navHeight, width: width, height: navHeight + safe.bottom)
    for (i, b) in bottomButtons.enumerated() {
      b.frame = CGRect(x: CGFloat(i) * width / CGFloat(bottomButtons.count), y: 0, width: width / CGFloat(bottomButtons.count), height: navHeight)
    }
    dim.frame = view.bounds; dim.isHidden = tablet || api == nil
    sidebar.isHidden = api == nil
    let sidebarX: CGFloat = tablet ? self.sidebarWidth * (tabletReveal - 1) : menuDragging ? sidebar.frame.minX : menuOpen ? 0 : -self.sidebarWidth
    sidebar.frame = CGRect(x: sidebarX, y: 0, width: self.sidebarWidth, height: view.bounds.height)
    sidebar.contentSafeArea = safe
    sidebar.list.isScrollEnabled = !tablet; sidebar.list.bounces = !tablet
    sidebar.list.alwaysBounceVertical = !tablet
    fitMiniPlayer()
    bottom.layer.borderColor = NeoStyle.border.cgColor; bottom.layer.borderWidth = 0.5
    popup?.setNeedsLayout()
#if targetEnvironment(simulator)
    scheduleUISmoke()
#endif
  }
  func connect(_ url: URL) {
    stopMiniPlayer()
    cancelRecordingActions()
    stopReservationFeed(clearCounts: true)
    dismissPopup(); historyReturnSnapshot = nil; historyReturnRevision = nil; api = NeoAPI(base: url); channels = [:]; serverConfig = nil
    for controller in controllers.values { controller.willMove(toParent: nil); controller.view.removeFromSuperview(); controller.removeFromParent() }
    controllers.removeAll(); active = nil
    showRoute("recorded")
    let api = self.api!
    account = NeoAccountCoordinator(api: api, shell: self)
    DispatchQueue.main.async { [weak self, weak api] in
      guard let self, self.api === api else { return }; self.account?.restore()
    }
    Task { [weak self] in await self?.refreshServerConfig() }
    Task { [weak self] in
      if let channels = try? await api.channels(), self?.api === api {
        self?.channels = Dictionary(channels.map { ($0.id, $0.name) }, uniquingKeysWith: { _, new in new })
        (self?.controllers["recorded"]?.viewControllers.first as? NeoRecordedPage)?.reloadLabels()
      }
    }
  }
  func refreshServerConfig() async {
    guard let api, serverConfig == nil else { return }
    guard let config = try? await api.configuration(), self.api === api else { return }
    serverConfig = config
    synchronizeReservationFeed()
    for nav in controllers.values {
      for case let detail as NeoDetailPage in nav.viewControllers where detail.isViewLoaded { detail.refreshCapabilities() }
    }
  }
  func cacheChannels(_ values: [NeoChannel]) {
    channels = Dictionary(values.map { ($0.id,$0.name) },uniquingKeysWith:{ _,new in new })
  }
  func revalidateAccount() {
#if targetEnvironment(simulator)
    // Smoke scenarios install their own API/session and explicitly exercise
    // restore. A late launch activation must not overwrite that fixture.
    if !smokeStage.isEmpty { return }
#endif
    if player == nil { account?.restore() }
  }
  func showConnection(message: String? = nil) {
    stopMiniPlayer()
    cancelRecordingActions()
    stopReservationFeed(clearCounts: true)
    dismissPopup()
    api = nil; account = nil; menuOpen = false; route = "connection"; searchReturnRoute = nil
    let page = NeoConnectionPage(shell: self)
    page.initialMessage = message
    let nav = UINavigationController(rootViewController: page); nav.setNavigationBarHidden(true, animated: false)
    attach(nav); view.setNeedsLayout()
  }
  private func cancelRecordingActions() {
    api?.stopRecordingUpdates()
    for nav in controllers.values { for case let page as NeoPage in nav.viewControllers { page.recordingActions?.cancel(); page.encodeActions?.cancel() } }
  }
  func showRoute(_ id: String, reservationKind: NeoProgramReserveKind = .normal) {
    guard api != nil, popInteraction == nil, !routeBackRunning else { return }
    if id != route {
      searchReturnRoute = nil
      pageSwipe?.cancelPageHistoryInteraction(); recordedHistoryPage?.cancelPageHistoryInteraction(); pageSwipe = nil
      if scrollWasEnabled { swipeScroll?.isScrollEnabled = true }
      swipeScroll = nil; swipeAction = nil; tabSwipe = nil
    }
    dismissPopup()
    if id != route { historyReturnSnapshot = nil; historyReturnRevision = nil }
    route = id
    let nav: UINavigationController
    if let cached = controllers[id] { nav = cached }
    else {
      let page: NeoPage
      if id == "recorded" { page = NeoRecordedPage(shell: self) }
      else if id == "onair" { page = NeoOnAirPage(shell: self) }
      else if id == "encode" { page = NeoEncodePage(shell: self) }
      else if id == "recording" { page = NeoActiveRecordingsPage(shell: self) }
      else if id == "search" { page = NeoProgramSearchPage(shell: self) }
      else if id == "reserves" { page = NeoReservationsPage(shell: self, kind: reservationKind) }
      else if id == "rule" { page = NeoRulesPage(shell: self) }
      else if id == "settings" { page = NeoSettingsPage(shell: self) }
      else if id == "history" { page = NeoHistoryPage(shell: self) }
      else if id == "guide" { page = NeoGuidePage(shell: self) }
      else { page = NeoPlaceholderPage(id: id, shell: self) }
      nav = UINavigationController(rootViewController: page); nav.setNavigationBarHidden(true, animated: false)
      nav.delegate = self
      nav.interactivePopGestureRecognizer?.isEnabled = false
      controllers[id] = nav
    }
    attach(nav)
    sidebar.selected = (nav.viewControllers.first as? NeoReservationsPage)?.kind.sidebarDestination ?? route
    updateBottom(); setMenu(false, animated: true)
    synchronizeReservationFeed()
  }

  func reservationTabDidChange(_ page: NeoReservationsPage) {
    if active?.viewControllers.first === page { sidebar.selected = page.kind.sidebarDestination }
  }

  private var sidebarShowsReservations: Bool { tablet ? tabletExpanded : menuOpen }

  @objc private func reservationAccountChanged(_ note: Notification) {
    guard let api, note.object as? NeoAPI === api else { return }
    if mini != nil && miniRevision != api.identityRevision { stopMiniPlayer() }
    stopReservationFeed(clearCounts: true)
    synchronizeReservationFeed()
  }

  @objc private func reservationDataChanged(_ note: Notification) {
    guard let api, note.object as? NeoAPI === api else { return }
    scheduleReservationCounts()
  }

  @objc private func activeRecordingDataChanged(_ note: Notification) {
    guard let api, note.object as? NeoAPI === api else { return }
    scheduleActiveRecordingCount()
  }

  @objc private func suspendReservationFeed() {
    reservationsBackgrounded = true
    stopReservationFeed()
  }

  @objc private func resumeReservationFeed() {
    reservationsBackgrounded = false
    synchronizeReservationFeed()
  }

  private func stopReservationFeed(clearCounts: Bool = false) {
    reservationUpdates.stop(); reservationFeed = nil; reservationSocketPort = nil
    reservationCountRead?.cancel(); reservationCountRead = nil; reservationCountRefreshPending = false
    activeRecordingCountRead?.cancel(); activeRecordingCountRead = nil; activeRecordingCountRefreshPending = false
    if clearCounts { sidebar.reservationCounts = nil; hasActiveRecording = false }
  }

  private func synchronizeReservationFeed() {
    guard !reservationsBackgrounded, let api, api.accountReady else {
      stopReservationFeed()
      return
    }
    let session = NeoReservationSession(api), port = serverConfig?.socketIOPort
    if reservationFeed != session || reservationSocketPort != port {
      stopReservationFeed()
      reservationFeed = session; reservationSocketPort = port
      reservationUpdates.start(api: api, port: port, events: ["updateStatus"]) { [weak self] in
        guard let self, session.isCurrent(self.api) else { return }
        (self.active?.topViewController as? NeoReservationsPage)?.refreshOnServerStatus()
        if let recording = self.active?.topViewController as? NeoActiveRecordingsPage { recording.refreshOnServerStatus() }
        else { self.scheduleActiveRecordingCount() }
        self.scheduleReservationCounts()
      }
      scheduleActiveRecordingCount()
    }
    scheduleReservationCounts()
  }

  func activeRecordingTotalChanged(_ total: Int, session: NeoReservationSession) {
    guard session.isCurrent(api) else { return }
    activeRecordingCountRead?.cancel()
    activeRecordingCountRead = nil; activeRecordingCountRefreshPending = false
    hasActiveRecording = total > 0
  }

  private func scheduleActiveRecordingCount() {
    guard let session = reservationFeed, session.isCurrent(api) else { return }
    if activeRecordingCountRead != nil { activeRecordingCountRefreshPending = true; return }
    activeRecordingCountRead = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(300))
      guard let self, !Task.isCancelled, session.isCurrent(api) else { return }
      activeRecordingCountRefreshPending = false
      let result = try? await session.api.activeRecordings(offset: 0, limit: 1, halfWidth: false,
        user: session.viewer, headers: session.headers)
      guard !Task.isCancelled else { return }
      activeRecordingCountRead = nil
      if session.isCurrent(api), let result { hasActiveRecording = result.total > 0 }
      if activeRecordingCountRefreshPending { scheduleActiveRecordingCount() }
    }
  }

  private func scheduleReservationCounts() {
    guard sidebarShowsReservations, let session = reservationFeed, session.isCurrent(api) else { return }
    if reservationCountRead != nil { reservationCountRefreshPending = true; return }
    reservationCountRead = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(300))
      guard let self, !Task.isCancelled else { return }
      reservationCountRefreshPending = false
      guard sidebarShowsReservations, session.isCurrent(api) else { reservationCountRead = nil; return }
      let counts = try? await session.counts()
      guard !Task.isCancelled else { return }
      reservationCountRead = nil
      if session.isCurrent(api), let counts { sidebar.reservationCounts = counts }
      if reservationCountRefreshPending { scheduleReservationCounts() }
    }
  }
  // A navigation button returns to the retained list first. Only a second tap
  // on that list resets pagination; programmatic route changes keep the stack.
  private func selectDestination(_ destination: String, fromSidebar: Bool = false) {
    guard api != nil, popInteraction == nil, !routeBackRunning, active?.transitionCoordinator == nil else { return }
    // Guide: the side menu and a second tap on the shown guide open the
    // initial (current time) position; switching tabs keeps the last one.
    let guideShown = destination == "guide" && route == "guide" && controllers["guide"]?.topViewController is NeoGuidePage
    let reserveTab = NeoProgramReserveKind.allCases.first { $0.sidebarDestination == destination }
    let id = reserveTab == nil ? destination : "reserves"
    let searchOrigin = id == "search" && id != route && controllers[route] != nil ? route : nil
    historyReturnSnapshot = nil; historyReturnRevision = nil
    if let nav = controllers[id] {
      if let reserveTab, let page = nav.viewControllers.first as? NeoReservationsPage { page.switchKind(reserveTab) }
      if id == "rule" { nav.popToRootViewController(animated: id == route) }
      else if id == route, let list = nav.topViewController as? NeoRecordedPage {
        if nav.viewControllers.count > 1 { nav.popViewController(animated: true) }
        else { list.returnToFirstPage() }
      } else if let list = nav.viewControllers.last(where: { $0 is NeoRecordedPage }) {
        nav.popToViewController(list, animated: id == route)
      } else {
        nav.popToRootViewController(animated: id == route)
      }
    }
    showRoute(id, reservationKind: reserveTab ?? .normal)
    if id == "guide", fromSidebar || guideShown, let guide = controllers[id]?.viewControllers.first as? NeoGuidePage {
      guide.showInitialPosition()
    }
    if id == "search" {
      if let searchOrigin { searchReturnRoute = searchOrigin }
      (controllers[id]?.viewControllers.first as? NeoProgramSearchPage)?.resetForNavigation()
    }
  }

  /// Web /guide?channelId=…&time=…: the station's 8-day guide.
  func openGuide(channelID: Int, startAt: Double? = nil) {
    guard api != nil, popInteraction == nil, !routeBackRunning else { return }
    historyReturnSnapshot = nil; historyReturnRevision = nil
    showRoute("guide")
    guard route == "guide", let nav = controllers["guide"], let guide = nav.viewControllers.first as? NeoGuidePage else { return }
    nav.popToRootViewController(animated: false)
    guide.showStation(channelID, startAt: startAt)
  }

  /// Whether a rightward content swipe would open the drawer right now.
  var menuSwipeAvailable: Bool {
    api != nil && !menuOpen && presentedViewController == nil && popInteraction == nil && pendingBack == nil
      && !routeBackRunning && active?.transitionCoordinator == nil && !(tablet && tabletExpanded)
  }

  func returnAfterRuleSave(from page: NeoProgramSearchPage) -> Bool {
    guard let active, active.topViewController === page else { return false }
    if active.viewControllers.count > 1 {
      goBack()
      return true
    }
    guard route == "search", let origin = searchReturnRoute, controllers[origin] != nil else { return false }
    showRoute(origin)
    return route == origin
  }

#if targetEnvironment(simulator)
  func smokeSelectDestination(_ id: String) { selectDestination(id) }
  func smokeReservationMenu(_ open: Bool) -> UITableView {
    if tablet { setTabletMenu(open, animated: false) }
    else { setMenu(open, animated: false) }
    view.layoutIfNeeded()
    return sidebar.list
  }

  func smokeReservationSwipe(in scroll: UIScrollView, velocity: CGPoint, translation: CGFloat,
    edgeX: CGFloat? = nil, cancelled: Bool = false) -> (tab: Bool, menu: Bool) {
    swipeStart = scroll.convert(CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: view)
    if let edgeX { swipeStart.x = edgeX }
    swipeScroll = scroll
    let begins = beginNavigationSwipe(contentPan, velocity: velocity)
    let tab = begins && tabSwipe != nil, menu = begins && swipeAction == .menu
    if tab {
      updateContentSwipe(state: .began, translation: 0, velocity: velocity.x)
      updateContentSwipe(state: cancelled ? .cancelled : .ended, translation: translation, velocity: velocity.x)
    }
    swipeScroll = nil; swipeAction = nil; tabSwipe = nil
    return (tab, menu)
  }
#endif
  private func attach(_ nav: UINavigationController) {
    if active !== nav {
      pendingBack?.target.view.transform = .identity
      pendingBack = nil
      active?.willMove(toParent: nil); active?.view.removeFromSuperview(); active?.removeFromParent()
      addChild(nav); content.addSubview(nav.view); nav.view.frame = content.bounds; nav.didMove(toParent: self); active = nav
    }
    // The built-in edge recognizer may not exist until the navigation view loads.
    nav.interactivePopGestureRecognizer?.isEnabled = false
    active?.topViewController?.view.setNeedsLayout(); view.setNeedsLayout()
  }
  func goBack() {
    guard active?.transitionCoordinator == nil, !routeBackRunning, recordedHistoryPage?.pageHistoryNavigationBusy != true else { return }
    dismissPopup()
    if let active, active.viewControllers.count > 1 { active.popViewController(animated: true) }
    else if let page = recordedHistoryPage, page.canPageBack { page.navigatePageHistory(-1) }
    else if canReturnToHistory { beginHistoryReturn(); finishHistoryReturn(true) }
  }
  func openDetail(_ recording: NeoRecording) {
    let began = CACurrentMediaTime()
    dismissPopup()
    (active?.topViewController as? NeoRecordedPage)?.rememberDetail(recording.id)
    pushPage(requestedAt:began) { NeoDetailPage(item:recording,shell:self) }
  }
  var pageSize: CGSize { active?.view.bounds.size ?? content.bounds.size }
  var initialPageSize: CGSize { content.bounds.width > 0 ? content.bounds.size : UIScreen.main.bounds.size }
  func pushPage(requestedAt: CFTimeInterval = CACurrentMediaTime(), _ make: () -> NeoPage) {
#if targetEnvironment(simulator)
    let began = requestedAt
#endif
    let page = make()
#if targetEnvironment(simulator)
    page.smokeOpeningBegan = began
    page.smokeOpeningTimes["constructionMs"] = (CACurrentMediaTime()-began)*1000
#endif
    active?.pushViewController(page,animated:true)
#if targetEnvironment(simulator)
    page.smokeOpeningTimes["handlerToPushReturnedMs"] = (CACurrentMediaTime()-began)*1000
#endif
  }
  func locateRecording(_ id: Int, position: NeoListPosition) {
    guard !routeBackRunning, popInteraction == nil else { return }
    let fromHistory = route == "history"
    let origin = fromHistory ? active?.view.snapshotView(afterScreenUpdates: false) : nil
    showRoute("recorded")
    guard let nav = controllers["recorded"], let list = nav.viewControllers.first as? NeoRecordedPage else { return }
    nav.popToRootViewController(animated: false)
    historyReturnSnapshot = origin; historyReturnRevision = fromHistory ? api?.identityRevision : nil
    list.locate(id, page: position.page, userID: position.userId); list.view.setNeedsLayout()
  }
  func play(_ file: NeoVideoFile, recording: NeoRecording, fromBeginning: Bool = false, streaming: Int? = nil, streamSubtitle: Int? = nil, streamComment: Int? = nil, onPrepared: (() -> Void)? = nil) {
    if mini != nil, let api, api.accountReady {
      let revision = api.identityRevision
      stopMiniPlayer { [weak self, weak api] in
        guard let self, let api, self.api === api, api.identityRevision == revision else { onPrepared?(); return }
        self.play(file, recording: recording, fromBeginning: fromBeginning, streaming: streaming,
          streamSubtitle: streamSubtitle, streamComment: streamComment, onPrepared: onPrepared)
      }
      return
    }
    guard player == nil, !preparingPlay, let api else { onPrepared?(); return }
    guard api.accountReady else {
      (active?.topViewController as? NeoPage)?.alert("アクティブユーザーの確認が必要です。設定のアカウントで確認してください。")
      onPrepared?(); return
    }
    preparingPlay = true
    let user = api.viewer, revision = api.identityRevision, origin = active?.topViewController
    let experiment = NeoPlaybackExperiment.selected, checkpointMode = NeoPlaybackExperiment.checkpointMode
    preparationOrigin = origin
    playPreparationTask = Task { [weak self, weak origin] in
      guard let self else { return }
      var analysisAlert: UIAlertController?
      defer {
        if let alert = analysisAlert, alert.presentingViewController != nil, !alert.isBeingDismissed { alert.dismiss(animated: false) }
        preparingPlay = false; playPreparationTask = nil; preparationOrigin = nil; onPrepared?()
      }
      var start = 0.0
      if !fromBeginning, api.resumePlayback, Int(user).map({ $0 > 0 }) == true {
        do { start = try await api.playback(recording.id, user: user).resumePosition ?? 0 }
        catch {
          guard self.api === api, api.identityRevision == revision, active?.topViewController === origin else { return }
          let alert = UIAlertController(title: "再生位置を取得できません", message: error.localizedDescription, preferredStyle: .alert)
          alert.addAction(UIAlertAction(title: "再試行", style: .default) { [weak self] _ in self?.play(file, recording: recording, streaming: streaming, streamSubtitle: streamSubtitle, streamComment: streamComment) })
          alert.addAction(UIAlertAction(title: "最初から再生", style: .default) { [weak self] _ in self?.play(file, recording: recording, fromBeginning: true, streaming: streaming, streamSubtitle: streamSubtitle, streamComment: streamComment) })
          alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel)); origin?.present(alert, animated: true); return
        }
      }
      var decision: NeoCheckpointDecision?
      if experiment == .checkpointPlayer, streaming == nil, experiment.applies(fileType: file.type, streaming: streaming != nil, recording: recording.isRecording) {
        if checkpointMode == .automatic {
          do {
            let result = try await NeoCheckpointAnalysis.resolve(fetch: { try await api.checkpointVideoInfo(file.id) },
              isCurrent: { self.viewIfLoaded?.window != nil && self.api === api && api.accountReady && api.identityRevision == revision && self.active?.topViewController === origin },
              progress: { _ in
                guard analysisAlert == nil, let origin, origin.presentedViewController == nil else { return }
                let alert = UIAlertController(title: "解析中", message: "再生方法を選択しています。解析が完了するまでお待ちください。", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel) { [weak self] _ in self?.playPreparationTask?.cancel() })
                analysisAlert = alert; origin.present(alert, animated: true)
              })
            decision = result.decision
          } catch { return }
          if let alert = analysisAlert, alert.presentingViewController != nil, !alert.isBeingDismissed {
            await withCheckedContinuation { continuation in alert.dismiss(animated: true) { continuation.resume() } }
          }
        } else { decision = NeoCheckpointDecision.choose(checkpointMode, info: nil) }
      }
      guard !Task.isCancelled, self.api === api, api.accountReady, api.identityRevision == revision, active?.topViewController === origin, player == nil else { return }
#if targetEnvironment(simulator)
      if let probe = checkpointAnalysisProbe { probe(decision); return }
#endif
      presentPlayer(file, recording: recording, api: api, user: user, start: start, streaming: streaming, streamSubtitle: streamSubtitle, streamComment: streamComment,
        experiment: experiment, checkpointDecision: decision)
    }
  }
  private func presentPlayer(_ file: NeoVideoFile, recording: NeoRecording, api: NeoAPI, user: String, start: Double, streaming: Int?, streamSubtitle: Int?, streamComment: Int?,
    experiment: NeoPlaybackExperiment, checkpointDecision: NeoCheckpointDecision?) {
    if (experiment == .decodeTrial || experiment == .checkpointTrial), experiment.applies(fileType: file.type, streaming: streaming != nil, recording: recording.isRecording) {
      let controller = NeoDecodeTrialController(source: api.url("/videos/\(file.id)"), checkpoint: experiment == .checkpointTrial)
      player = controller; controller.onClose = { [weak self] in self?.player = nil }
      present(controller, animated: true); return
    }
    if experiment == .avplayer, experiment.applies(fileType: file.type, streaming: streaming != nil, recording: recording.isRecording) {
      let controller = NeoAVPlayerComparison(url: api.url("/videos/\(file.id)/web"), title: recording.name,
        context: ["baseURL": api.base.absoluteString, "id": recording.id, "disableHistory": true,
          "channelId": recording.channelId ?? 0, "channelName": recording.channelName ?? "",
          "name": recording.name, "startAt": recording.startAt, "endAt": recording.endAt,
          "description": recording.description ?? "", "extended": recording.extended ?? ""])
      player = controller; controller.onClose = { [weak self] in self?.player = nil }
      present(controller, animated: true); return
    }
    let controller = NeoPlayerController(url: api.url("/videos/\(file.id)"), title: recording.name, username: "", password: "", networkCaching: NeoViewingPreferences.networkSeconds*1000)
    controller.initialPosition = start
    if (experiment == .aether || experiment == .checkpointPlayer), experiment.applies(fileType:file.type, streaming:streaming != nil, recording:recording.isRecording) {
      var options: [String:Any] = ["checkpointEnabled":streaming == nil && checkpointDecision?.enabled == true]
      if let checkpointDecision { options["checkpointSelection"] = checkpointDecision.diagnosticFields }
      controller.aetherOptions = options
    }
    controller.recordingContext = ["baseURL": api.base.absoluteString, "id": recording.id, "user": user,
      "disableHistory": api.disablePlaybackHistory, "videoFileType": file.type,
      "channelId": recording.channelId ?? 0, "channelName": recording.channelName ?? recording.channelId.flatMap { channels[$0] } ?? "",
      "name": recording.name, "startAt": recording.startAt, "endAt": recording.endAt, "isRecording": recording.isRecording,
      "description": recording.description ?? "", "extended": recording.extended ?? "", "ruleId": recording.ruleId ?? 0]
    controller.recordingAudio = NeoRecordingAudio(api:api,fileID:file.id,user:user)
    controller.annictTracker = NeoAnnictPlayback(api:api,recordingID:recording.id)
    if let mode = streaming {
      let qualities = serverConfig?.streamingQualities(file.type) ?? []
      guard qualities.indices.contains(mode), !qualities[mode].isEmpty else { return }
      var context = controller.recordingContext ?? [:]
      context["streaming"] = true; context["streamMode"] = mode; context["streamQualities"] = qualities
      if file.type == "encoded", let streamSubtitle { context["streamSubtitleIndex"] = streamSubtitle }
      if file.type == "encoded", let streamComment { context["streamCommentIndex"] = streamComment }
      controller.recordingContext = context
    }
    controller.modalPresentationStyle = .fullScreen; player = controller
    controller.onClose = { [weak self] in
      self?.player = nil
      NotificationCenter.default.post(name: .neoHistoryChanged, object: api)
    }
    controller.onNavigate = { [weak self] route in self?.selectDestination(route) }
    controller.onRecording = { [weak self, weak api] id in
      Task { [weak self] in
        guard let self, let api else { return }
        do { let item = try await api.recording(id); guard self.api === api else { return }; self.openDetail(item) }
        catch { self.active?.topViewController.flatMap { $0 as? NeoPage }?.alert(error.localizedDescription) }
      }
    }
    enableMiniPlayer(controller, api: api, recording: recording)
    present(controller, animated: true)
  }
  func playLive(_ schedule: NeoLiveSchedule, option: NeoLiveOption, options: [NeoLiveOption], schedules: [NeoLiveSchedule], api: NeoAPI) {
    if mini != nil, self.api === api {
      let revision = api.identityRevision
      stopMiniPlayer { [weak self] in
        guard api.identityRevision == revision else { return }
        self?.playLive(schedule, option: option, options: options, schedules: schedules, api: api)
      }
      return
    }
    guard player == nil, !preparingPlay, self.api === api else { return }
    var context = schedule.context(base:api.base)
    context["liveType"] = option.type; context["liveMode"] = option.mode; context["liveQuality"] = option.quality
    context["liveOptions"] = options.map(\.dictionary); context["liveChannels"] = schedules.map { $0.context(base:api.base) }
    context["liveHeaders"] = api.liveRequestHeaders
    let buffer = UserDefaults.standard.object(forKey:"live.bufferMs") as? Int ?? (option.type == "m2tsll" ? 300 : 1500)
    let controller = NeoPlayerController(url:option.url(api:api,channel:schedule.channel.id),title:schedule.program?.name ?? schedule.channel.name,
      username:"",password:"",networkCaching:buffer)
    controller.recordingContext = context; controller.modalPresentationStyle = .fullScreen; player = controller
    controller.onClose = { [weak self] in self?.player = nil }
    controller.onNavigate = { [weak self] route in self?.selectDestination(route) }
    enableMiniPlayer(controller, api: api, recording: nil)
    present(controller,animated:true)
  }
  func showPopup(anchor: UIView, entries: [NeoMenuEntry], appearance: NeoAnchoredMenu.Appearance) {
    dismissPopup(); guard !entries.isEmpty, anchor.window != nil else { return }
    let menu = NeoAnchoredMenu(anchor: anchor, entries: entries, appearance: appearance)
    menu.onDismiss = { [weak self] in self?.popup = nil; self?.popupHiddenForNavigation = false }
    popup = menu; menu.show(in: view)
  }
  func dismissPopup() { popup?.dismiss() }
  func toggleMenu() {
    guard !routeBackRunning else { return }
    if tablet { setTabletMenu(!tabletExpanded, animated: true) }
    else { setMenu(!menuOpen, animated: true) }
  }
  private func setTabletMenu(_ open: Bool, animated: Bool) {
    if open { dismissPopup() }
    tabletExpanded = open; tabletReveal = open ? 1 : 0
    synchronizeReservationFeed()
    let changes = { self.view.setNeedsLayout(); self.view.layoutIfNeeded() }
    if animated && view.window != nil && !UIAccessibility.isReduceMotionEnabled {
      UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut], animations: changes)
    } else { changes() }
  }
  @objc private func closeMenu() { setMenu(false, animated: true) }
  private func setMenu(_ open: Bool, animated: Bool) {
    guard !tablet else { return }
    if open { dismissPopup() }
    let changed = menuOpen != open
    menuOpen = open
    if changed { synchronizeReservationFeed() }
    // A fading backdrop must stop intercepting the new page immediately.
    // Its opacity animation previously swallowed the first swipe after routing.
    dim.isUserInteractionEnabled = open
    let changes = { self.sidebar.frame.origin.x = open ? 0 : -self.sidebarWidth; self.dim.alpha = open ? 1 : 0 }
    if animated && (changed || menuDragging || sidebar.bounds.width > 0 && sidebar.frame.minX > -sidebarWidth && !open) && view.window != nil {
      UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut], animations: changes)
    }
    else { changes() }
    sidebar.accessibilityViewIsModal = open
  }
  @objc private func dragMenu(_ recognizer: UIPanGestureRecognizer) {
    if recognizer === closingPan || recognizer === backdropPan {
      if recognizer.state == .began {
        closingScrollWasEnabled = closingScroll?.isScrollEnabled == true; closingScroll?.isScrollEnabled = false
      }
      if [.ended, .cancelled, .failed].contains(recognizer.state) {
        if closingScrollWasEnabled { closingScroll?.isScrollEnabled = true }; closingScroll = nil
      }
    }
    updateMenu(state: recognizer.state, translation: recognizer.translation(in: view).x, velocity: recognizer.velocity(in: view).x)
  }
  private func updateMenu(state: UIGestureRecognizer.State, translation: CGFloat, velocity: CGFloat) {
    if tablet {
      if state == .began {
        let current = content.layer.presentation()?.frame.minX ?? content.frame.minX
        content.layer.removeAllAnimations(); active?.view.layer.removeAllAnimations(); sidebar.layer.removeAllAnimations()
        menuDragging = true; panStart = min(sidebarWidth, max(0, current))
      }
      let progress = min(sidebarWidth, max(0, panStart + translation))
      if state == .began || state == .changed {
        tabletReveal = progress / max(1, sidebarWidth); view.setNeedsLayout(); view.layoutIfNeeded()
      } else if [.ended, .cancelled, .failed].contains(state) {
        menuDragging = false
        let open = state == .ended ? (abs(velocity) > 350 ? velocity > 0 : progress > sidebarWidth / 2) : tabletExpanded
        setTabletMenu(open, animated: true)
      }
      return
    }
    if state == .began {
      menuDragging = true
      let x = sidebar.layer.presentation()?.frame.minX ?? sidebar.frame.minX
      sidebar.layer.removeAllAnimations(); dim.layer.removeAllAnimations()
      sidebar.frame.origin.x = x; panStart = min(sidebarWidth, max(0, x + sidebarWidth)); dim.alpha = panStart / sidebarWidth
    }
    let progress = min(sidebarWidth, max(0, panStart + translation))
    if state == .changed || state == .began {
      sidebar.frame.origin.x = progress - sidebarWidth; dim.alpha = progress / sidebarWidth
    } else if state == .ended {
      menuDragging = false
      setMenu(abs(velocity) > 350 ? velocity > 0 : progress > sidebarWidth / 2, animated: true)
    } else if state == .cancelled || state == .failed { menuDragging = false; setMenu(menuOpen, animated: true) }
  }
  private var recordedHistoryPage: NeoRecordedPage? {
    guard route == "recorded", active?.viewControllers.count == 1 else { return nil }
    return active?.topViewController as? NeoRecordedPage
  }
  private var canGoBack: Bool { (active?.viewControllers.count ?? 1) > 1 || recordedHistoryPage?.canPageBack == true || canReturnToHistory }
  @objc private func dragContent(_ recognizer: UIPanGestureRecognizer) {
    updateContentSwipe(state:recognizer.state,translation:recognizer.translation(in:content).x,velocity:recognizer.velocity(in:content).x)
  }
  private func updateContentSwipe(state: UIGestureRecognizer.State, translation: CGFloat, velocity: CGFloat) {
    if state == .began {
      scrollWasEnabled = swipeScroll?.isScrollEnabled == true
      swipeScroll?.isScrollEnabled = false
      if popup != nil { popup?.hideForNavigation(); popupHiddenForNavigation = true }
      if let page = pageSwipe {
        let direction = swipeAction == .forward ? 1 : -1
        if !page.beginHistorySwipe(direction) { pageSwipe = nil; swipeAction = nil }
      }
    }
    if tabSwipe != nil {
      if state == .ended { finishTabSwipe(translation: translation, velocity: velocity) }
    } else if let page = pageSwipe {
      if state == .changed || state == .began { page.updateHistorySwipe(translation:translation) }
      else if [.ended,.cancelled,.failed].contains(state) {
        let sign: CGFloat = swipeAction == .forward ? -1 : 1
        let complete = state == .ended && (translation*sign > content.bounds.width*0.28 || velocity*sign > 450)
        page.finishHistorySwipe(complete)
      }
    } else if swipeAction == .menu { updateMenu(state:state,translation:translation,velocity:velocity) }
    else if swipeAction == .back { updateBack(state:state,translation:translation,velocity:velocity) }
    if [.ended, .cancelled, .failed].contains(state) {
      if scrollWasEnabled { swipeScroll?.isScrollEnabled = true }
      swipeScroll = nil; swipeAction = nil; tabSwipe = nil
      pageSwipe = nil
      if popupHiddenForNavigation { dismissPopup(); popupHiddenForNavigation = false }
    }
  }
  private func beginWaveSwipe(horizontal: CGFloat) -> Bool {
    guard let page = active?.topViewController as? NeoOnAirPage, let direction = page.waveSwipeDirection(horizontal:horizontal) else { return false }
    tabSwipe = (-CGFloat(direction), { [weak self, weak page] in
      guard let page, self?.active?.topViewController === page else { return }
      page.swipeWave(direction)
    })
    swipeAction = nil
    return true
  }
  private func finishTabSwipe(translation: CGFloat, velocity: CGFloat) {
    guard let swipe = tabSwipe, translation * swipe.sign >= 44 || velocity * swipe.sign >= 350 else { return }
    swipe.complete()
  }
#if targetEnvironment(simulator)
  func smokeSwipeWave(horizontal: CGFloat, complete: Bool = true) -> Bool {
    let owns = beginWaveSwipe(horizontal:horizontal)
    if owns, complete { finishTabSwipe(translation: horizontal, velocity: horizontal * 5) }
    tabSwipe = nil; return owns
  }
#endif
  private func dragBack(_ recognizer: UIPanGestureRecognizer) {
    updateBack(state: recognizer.state, translation: recognizer.translation(in: content).x, velocity: recognizer.velocity(in: content).x)
  }
  private func updateBack(state: UIGestureRecognizer.State, translation: CGFloat, velocity: CGFloat) {
    guard let active else { return }
    // Finish only UIKit's push bookkeeping immediately and keep its visual
    // progress. The next run-loop turn can start a pop at exactly that point.
    if pendingBack != nil || (state == .began && canDeferBackUntilPushCompletes) {
      if let target = active.topViewController {
        let first = pendingBack == nil
        pendingBack = (active,target,state,translation,velocity,pendingBack?.initialProgress ?? 0)
        if first, let progress = pushingAnimator?.takeOverForBack() { pendingBack?.initialProgress = progress }
      }
      return
    }
    let width = max(1, content.bounds.width)
    let progress = min(1, max(0, translation / width))
    let visualProgress = min(1,max(0,backInitialProgress+translation/width))
    // Choose the gesture's owner at begin. UINavigationController removes
    // the outgoing detail from its stack before an interactive pop finishes;
    // that must not turn its subsequent change/cancel into a history return.
    if routeBackRunning || (state == .began && active.viewControllers.count == 1 && canReturnToHistory) {
      switch state {
      case .began: beginHistoryReturn()
      case .changed: active.view.transform = CGAffineTransform(translationX: max(0, translation), y: 0)
      case .ended, .cancelled, .failed: finishHistoryReturn(state == .ended && (progress > 0.28 || velocity > 450))
      default: break
      }
      return
    }
    switch state {
    case .began:
      if active.viewControllers.count > 1 {
        let interaction = NeoPlayerInteractiveTransition(); interaction.completionCurve = .easeOut
        popInteraction = interaction; active.popViewController(animated: true)
        interaction.update(backInitialProgress)
#if targetEnvironment(simulator)
        backSmokeDetails["detailContextInteractive"] = active.transitionCoordinator?.isInteractive == true
#endif
        active.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] _ in self?.popInteraction = nil }
      }
    case .changed:
#if targetEnvironment(simulator)
      if active.viewControllers.count > 1 || popInteraction != nil { backSmokeDetails["detailDriverOnChange"] = popInteraction != nil }
#endif
      if let interaction = popInteraction { interaction.update(visualProgress) }
    case .ended, .cancelled, .failed:
#if targetEnvironment(simulator)
      if state == .cancelled { backSmokeDetails["detailDriverOnCancel"] = popInteraction != nil }
#endif
      let finish = state == .ended && (progress > 0.28 || velocity > 450)
      if let interaction = popInteraction {
        if finish { interaction.finish() } else { interaction.cancel() }
      }
    default: break
    }
  }
  // Only history's recorded-list deep link creates a cross-tab back target.
  // Keep both stacks intact and move the recorded view over a retained preview.
  private func beginHistoryReturn() {
    guard canReturnToHistory, !routeBackRunning, let active else { return }
    let origin = historyReturnSnapshot ?? UIView()
    origin.backgroundColor = NeoStyle.background; origin.isUserInteractionEnabled = false
    routeBackRunning = true; origin.frame = content.bounds; routeBackPreview = origin
    content.insertSubview(origin, belowSubview: active.view)
  }
  private func finishHistoryReturn(_ finish: Bool) {
    guard routeBackRunning, let active else { return }
    UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.15, delay: 0,
      options: [.beginFromCurrentState, .curveEaseOut], animations: {
        active.view.transform = finish ? CGAffineTransform(translationX: self.content.bounds.width, y: 0) : .identity
      }, completion: { [weak self] _ in
        guard let self else { return }
        UIView.performWithoutAnimation {
          active.view.transform = .identity; active.view.frame = self.content.bounds
          self.routeBackPreview?.removeFromSuperview(); self.routeBackPreview = nil
        }
        self.routeBackRunning = false
        if finish { self.showRoute("history") }
      })
  }
  func navigationController(_ navigationController: UINavigationController,
    animationControllerFor operation: UINavigationController.Operation,
    from fromVC: UIViewController, to toVC: UIViewController) -> UIViewControllerAnimatedTransitioning? {
    if operation == .push {
      pushingNavigation = navigationController; pushingPage = toVC
      let animator = NeoPagePushAnimator(); pushingAnimator = animator; return animator
    }
    if operation == .pop && popInteraction != nil { fromVC.view.transform = .identity }
    if operation == .pop {
      let animator = NeoSwipeBackAnimator(); animator.curve = popInteraction == nil ? .easeOut : .linear
      return animator
    }
    return nil
  }
  func navigationController(_ navigationController: UINavigationController,
    interactionControllerFor animationController: UIViewControllerAnimatedTransitioning) -> UIViewControllerInteractiveTransitioning? {
#if targetEnvironment(simulator)
    backSmokeDetails["interactionControllerRequested"] = true
#endif
    return popInteraction
  }
  func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
    if navigationController === active, preparingPlay, viewController !== preparationOrigin { playPreparationTask?.cancel() }
    if pushingNavigation === navigationController { pushingNavigation = nil; pushingPage = nil; pushingAnimator = nil }
    if navigationController === active { popInteraction = nil; backInitialProgress = 0 }
    viewController.view.setNeedsLayout()
    // didShow can run before UIKit releases its transition context. The next
    // turn hands off the drag; the interrupted animation is already finished.
    DispatchQueue.main.async { [weak self] in self?.resumePendingBack() }
  }
  private var canDeferBackUntilPushCompletes: Bool {
    guard let active, active === pushingNavigation, active.topViewController === pushingPage,
      active.viewControllers.count > 1, let transition = active.transitionCoordinator else { return false }
    return !transition.isInteractive && pushingAnimator != nil
  }
  private func resumePendingBack() {
    guard let pending = pendingBack else { return }
    guard active === pending.navigation, active?.topViewController === pending.target else { pending.target.view.transform = .identity; pendingBack = nil; return }
    guard active?.transitionCoordinator == nil else { return }
    pendingBack = nil
    backInitialProgress = pending.initialProgress
    updateBack(state:.began,translation:0,velocity:pending.velocity)
    updateBack(state:.changed,translation:pending.translation,velocity:pending.velocity)
    if [.ended,.cancelled,.failed].contains(pending.state) { updateBack(state:pending.state,translation:pending.translation,velocity:pending.velocity) }
  }
  private func acceptsSidebarBack(start: CGPoint) -> Bool {
    tablet && tabletExpanded && start.x <= max(24, view.safeAreaInsets.left+24) && canGoBack
  }
  func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    if let mini, touch.view?.isDescendant(of: mini) == true { return false }
    if recognizer === closingPan || recognizer === backdropPan {
      closingScroll = nil
      var candidate = touch.view
      while let current = candidate, current !== sidebar && current !== dim {
        if let scroll = current as? UIScrollView { closingScroll = scroll; break }
        candidate = current.superview
      }
      return true
    }
    if recognizer === sidebarBackPan {
      swipeStart = touch.location(in: view); swipeScroll = nil
      return acceptsSidebarBack(start: swipeStart)
    }
    if recognizer !== contentPan { return true }
    guard let touched = touch.view,
      touched.isDescendant(of:content) || popup.map({ touched.isDescendant(of:$0) }) == true else { return false }
    swipeStart = touch.location(in: view); swipeScroll = nil
    var candidate = touch.view
    while let current = candidate, current !== view {
      if current is UISlider || current is UISwitch || current is UITextField || current is UITextView { return false }
      if let scroll = current as? UIScrollView {
        if let passing = scroll as? NeoShellSwipePassing {
          // The guide passes only edge swipes, even when it fits horizontally.
          guard passing.acceptsShellSwipe(at: touch.location(in: scroll)) else { return false }
        } else if scroll.contentSize.width > scroll.bounds.width + 1 { return false }
        if swipeScroll == nil { swipeScroll = scroll }
      }
      candidate = current.superview
    }
    return true
  }
  func gestureRecognizer(_ recognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
    // Allow vertical scrolling to start naturally; freeze it only after a
    // horizontal drawer/back drag has actually been recognized.
    (recognizer === contentPan && other === swipeScroll?.panGestureRecognizer)
      || (recognizer === closingPan && other === closingScroll?.panGestureRecognizer)
  }
  func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
    let pan = recognizer as? UIPanGestureRecognizer
    let velocity = pan?.velocity(in: view) ?? .zero
    return beginNavigationSwipe(recognizer, velocity:velocity)
  }
  private func beginNavigationSwipe(_ recognizer: UIGestureRecognizer, velocity: CGPoint) -> Bool {
    guard abs(velocity.x) >= abs(velocity.y), abs(velocity.x) > 0 else { return false }
    if recognizer === closingPan || recognizer === backdropPan { return (tablet ? tabletReveal > 0 : menuOpen) && velocity.x < 0 }
    guard recognizer === contentPan || recognizer === sidebarBackPan, api != nil, !menuOpen, presentedViewController == nil,
      popInteraction == nil, pendingBack == nil, !routeBackRunning else { return false }
    guard recordedHistoryPage?.pageHistoryNavigationBusy != true else { return false }
    pageSwipe = nil
    tabSwipe = nil
    if popup == nil, active?.transitionCoordinator == nil, recognizer === contentPan {
      if let page = active?.topViewController as? NeoReservationsPage, page.ownsTabSwipe(in: swipeScroll),
        swipeStart.x > view.safeAreaInsets.left + 24, swipeStart.x < view.bounds.width - view.safeAreaInsets.right - 24,
        let target = page.adjacentTab(horizontal: velocity.x) {
        tabSwipe = (velocity.x < 0 ? -1 : 1, { [weak self, weak page] in
          guard let page, self?.active?.topViewController === page else { return }
          page.switchKind(target)
        })
        swipeAction = nil
        return true
      }
      if beginWaveSwipe(horizontal:velocity.x) { return true }
    }
    swipeAction = NeoNavigationGesture.action(startY: Double(swipeStart.y), height: Double(view.bounds.height),
      canGoBack: canGoBack, tablet: tablet && tabletExpanded, horizontal: Double(velocity.x), vertical: Double(velocity.y), persistentMenu: tablet,
      fullScreenBack:true,canGoForward:recordedHistoryPage?.canPageForward == true)
    if active?.transitionCoordinator != nil && !(swipeAction == .back && canDeferBackUntilPushCompletes) { return false }
    if let page = recordedHistoryPage,
      (swipeAction == .back && page.canPageBack) || (swipeAction == .forward && page.canPageForward) { pageSwipe = page }
    if recognizer === sidebarBackPan {
      let allowed = tablet && tabletExpanded && swipeAction == .back
      if !allowed { pageSwipe = nil }; return allowed
    }
    return swipeAction != nil
  }
  func saveShortcuts(_ values: [String]) throws { try storage.saveShortcuts(values); shortcuts = values; rebuildBottom(); view.setNeedsLayout() }
  func refreshNavigationLabels() {
    for case let button as NeoNavigationButton in bottomButtons { button.showsCaption = NeoViewingPreferences.navigationLabels }
  }
  private func rebuildBottom() {
    bottomButtons.forEach { $0.removeFromSuperview() }; bottomButtons = []
    for id in shortcuts {
      guard let item = NeoDestination.all.first(where: { $0.id == id }) else { continue }
      let b = NeoNavigationButton(item: item)
      b.showsCaption = NeoViewingPreferences.navigationLabels
      b.accessibilityLabel = item.title; b.accessibilityIdentifier = "tab-" + id
      b.addAction(UIAction { [weak self] _ in self?.selectDestination(id) }, for: .touchUpInside)
      bottom.addSubview(b); bottomButtons.append(b)
    }
    updateBottom()
  }
  private func updateBottom() {
    for (i, b) in bottomButtons.enumerated() {
      b.tintColor = shortcuts[i] == route ? NeoStyle.accent : NeoStyle.muted
      // Selection is expressed by the Web accent, not iOS 26's automatic pill.
      b.isSelected = false
      b.accessibilityTraits = shortcuts[i] == route ? [.button, .selected] : .button
    }
  }

#if targetEnvironment(simulator)
  func smokeMeasureOpening() async -> (checks:[String:Bool],timings:[String:[String:Double]]) {
    var checks = [String:Bool](), timings = [String:[String:Double]]()
    for name in ["generalCold","viewingCold","detailCold","general","viewing","detail"] {
      let kind = name.replacingOccurrences(of:"Cold",with:""), cold = name.hasSuffix("Cold")
      showRoute(kind == "detail" ? "recorded" : "settings"); active?.popToRootViewController(animated:false); view.layoutIfNeeded()
      if kind == "detail" {
        let item = NeoRecordedPage.fixtures.records[0]
        if !cold, let api {
          _ = try? await api.recording(item.id)
          _ = try? await api.annictEpisode(item.id)
        }
        openDetail(item)
      }
      else if let root = active?.topViewController as? NeoSettingsPage {
        checks["settingsTapDoesNotWaitForScroll"] = root.smokeTapDeliveryImmediate
        root.smokeOpenCategory(kind == "general" ? .general : .viewing)
      }
      let page = active?.topViewController as? NeoPage
      for _ in 0..<100 {
        if page?.smokeOpeningTimes["handlerToFirstMovementMs"] != nil && page?.openingContentFinished == true && active?.transitionCoordinator == nil { break }
        try? await Task.sleep(nanoseconds:10_000_000)
      }
      timings[name] = page?.smokeOpeningTimes ?? [:]
      checks[name+"FirstMovementMeasured"] = page?.smokeOpeningTimes["handlerToFirstMovementMs"] != nil
      checks[name+"ContentBuiltAfterSlideStarted"] = (page?.smokeOpeningTimes["handlerToContentStartMs"] ?? 0)+1 >= (page?.smokeOpeningTimes["handlerToFirstMovementMs"] ?? .infinity)
      if name == "viewing", let settings = page as? NeoSettingsCategoryPage {
        checks["viewingBuildStartsAfterFirstMovement"] = (settings.smokeOpeningTimes["handlerToContentStartMs"] ?? 0)+1 >= (settings.smokeOpeningTimes["handlerToFirstMovementMs"] ?? .infinity)
        checks["viewingListRendersVisibleRowsAndReachesBottom"] = settings.smokeViewingListScrolls()
        checks["viewingVisibleControlsHaveSizeAndFit"] = settings.smokeVisibleViewingControlsFit
        settings.smokeSaveRowGeometry()
      }
      if name == "viewing", let window = view.window {
        let image = UIGraphicsImageRenderer(bounds:window.bounds).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) }
        try? image.pngData()?.write(to:NeoPiPSmoke.directory.appendingPathComponent("recording-viewing-settings.png"))
      }
      active?.popToRootViewController(animated:false)
    }
    checks["cachedDataOpeningWithin100ms"] = ["general","viewing","detail"].allSatisfy { (timings[$0]?["handlerToFirstMovementMs"] ?? .infinity) <= 100 }
    checks["coldOpeningWithin100ms"] = ["generalCold","viewingCold","detailCold"].allSatisfy { (timings[$0]?["handlerToFirstMovementMs"] ?? .infinity) <= 100 }
    return (checks,timings)
  }
  func smokeShowFeaturePage(_ page: UIViewController) {
    showRoute("settings"); active?.pushViewController(page,animated:false); view.setNeedsLayout(); view.layoutIfNeeded()
  }
  func smokePopFeaturePage() { active?.popViewController(animated:false); view.layoutIfNeeded() }
  func smokeFeaturePageVisible(_ page: UIViewController) -> Bool {
    active?.topViewController === page && page.viewIfLoaded?.window != nil && presentedViewController == nil
  }
  var smokePushAnimationDuration: Double { NeoPagePushAnimator().transitionDuration(using:nil) }
  func runViewingSettingsProbe(base: URL) -> [String:Bool] {
    let keys = ["player.network.seconds","player.comments.size","player.comments.absoluteOpacity","player.comments.enabled","player.comments.waitBeforePlayback","neoepgstation.navigation.labels","watch.subtitleKeywords"]
    let old = keys.map { UserDefaults.standard.object(forKey:$0) }
    defer { for (key,value) in zip(keys,old) { if let value { UserDefaults.standard.set(value,forKey:key) } else { UserDefaults.standard.removeObject(forKey:key) } }; refreshNavigationLabels() }
    smokeUseAPI(NeoAPI(base:base)); showRoute("settings"); view.layoutIfNeeded()
    func capture(_ name: String) {
      view.layoutIfNeeded()
      let image = UIGraphicsImageRenderer(bounds:view.bounds).image { _ in view.drawHierarchy(in:view.bounds,afterScreenUpdates:true) }
      try? image.pngData()?.write(to:NeoPiPSmoke.directory.appendingPathComponent(name+".png"))
    }
    func all(_ view: UIView) -> [UIView] { [view]+view.subviews.flatMap(all) }
    let root = active!.topViewController!; root.loadViewIfNeeded()
    let cells = (root as? NeoSettingsPage)?.smokeCategoryDescriptionsRemoved ?? false
    var checks = ["settingsSevenCategories":NeoSettingsCategory.allCases.count == 7,"categoryDescriptionsRemoved":cells]
    checks["generalFirstAboutLast"] = NeoSettingsCategory.allCases.first == .general && NeoSettingsCategory.allCases.last == .about && !NeoSettingsCategory.allCases.contains { $0.rawValue == "app" }
    capture("feedback-settings-categories")
    for category in [NeoSettingsCategory.discord] {
      let page = NeoSettingsCategoryPage(category:category,shell:self); page.loadViewIfNeeded()
      checks[category.rawValue+"Empty"] = page.smokeSettingCount == 0
    }
    let annictPage = NeoSettingsCategoryPage(category:.annict,shell:self); annictPage.loadViewIfNeeded()
    checks["annictSettingsPopulated"] = annictPage.smokeSettingCount > 0
    NeoViewingPreferences.subtitleKeywords = ["","",""]
    let viewing = NeoSettingsCategoryPage(category:.viewing,shell:self); active!.pushViewController(viewing,animated:false); view.layoutIfNeeded()
    let views = viewing.smokeAllSettingViews
    let engine = views.contains { $0.accessibilityIdentifier == "playback-experiment-engine" }
    checks["engineInViewing"] = engine
    let network = views.first { $0.accessibilityIdentifier == "viewing-network-cache" } as? UIStepper
    network?.value = 7; network?.sendActions(for:.valueChanged)
    checks["globalNetworkPersists"] = NeoViewingPreferences.networkSeconds == 7
    let overlay = NeoCommentOverlay(frame:.zero)
    func control(_ id: String) -> UIControl? { viewing.smokeAllSettingViews.first { $0.accessibilityIdentifier == id } as? UIControl }
    control("viewing-subtitle-add")?.sendActions(for:.touchUpInside)
    control("viewing-subtitle-add")?.sendActions(for:.touchUpInside)
    let fourth = control("viewing-subtitle-priority-3") as? UITextField
    fourth?.text = "Fourth priority"; fourth?.sendActions(for:.editingChanged)
    let fifth = control("viewing-subtitle-priority-4") as? UITextField
    fifth?.text = "Fifth priority"; fifth?.sendActions(for:.editingChanged)
    checks["priorityUIAddsAndSavesBeyondThree"] = NeoViewingPreferences.subtitleKeywords.count == 5 && NeoViewingPreferences.subtitleKeywords[4] == "Fifth priority"
    control("viewing-subtitle-remove-3")?.sendActions(for:.touchUpInside)
    checks["priorityUIRemovesAndRenumbers"] = NeoViewingPreferences.subtitleKeywords.count == 4 && (control("viewing-subtitle-priority-3") as? UITextField)?.text == "Fifth priority" && control("viewing-subtitle-remove-2") == nil
    let visibility = viewing.smokeAllSettingViews.compactMap { $0 as? UISwitch }.first { $0.accessibilityLabel == "コメントを表示" }
    visibility?.isOn = false; visibility?.sendActions(for:.valueChanged)
    checks["globalVisibilityReachesPlayer"] = visibility != nil && !overlay.enabled && !NeoViewingPreferences.commentsEnabled
    overlay.enabled = true; viewing.viewWillAppear(false)
    checks["playerVisibilityReachesGlobal"] = NeoViewingPreferences.commentsEnabled && viewing.smokeAllSettingViews.compactMap { $0 as? UISwitch }.first { $0.accessibilityLabel == "コメントを表示" }?.isOn == true
    checks["outlinedSelectUsesAnchoredDropdown"] = viewing.smokeAllSettingViews.compactMap { $0 as? NeoSelectButton }.allSatisfy {
      $0.menu == nil && $0.hasDropdown && $0.layer.borderWidth == 1
    }
    let size = viewing.smokeAllSettingViews.first { $0.accessibilityIdentifier == "viewing-comment-size" } as? UISlider
    size?.value = 1.25; size?.sendActions(for:.valueChanged)
    checks["globalSizeReachesPlayer"] = overlay.sizeMultiplier == 1.25
    let opacity = viewing.smokeAllSettingViews.first { $0.accessibilityIdentifier == "viewing-comment-opacity" } as? UISlider
    opacity?.value = 0.65; opacity?.sendActions(for:.valueChanged)
    checks["globalOpacityReachesPlayer"] = abs(overlay.opacity-0.65)<0.001
    let wait = viewing.smokeAllSettingViews.compactMap { $0 as? UISwitch }.first { $0.accessibilityLabel == "字幕・コメントの準備を待ってPLAY再生を開始" }
    wait?.isOn = true; wait?.sendActions(for:.valueChanged)
    checks["globalWaitSharesPlayerSetting"] = wait != nil && NeoCommentOverlay.waitBeforePlayback
    capture("feedback-viewing-settings")
    checks["viewingControlsFitViewport"] = viewing.smokeControlsWithinWidth
    let general = NeoSettingsCategoryPage(category:.general,shell:self); general.loadViewIfNeeded()
    checks["engineRemovedFromGeneral"] = !all(general.view).contains { $0.accessibilityIdentifier == "playback-experiment-engine" }
    checks["generalHasAppPreferences"] = all(general.view).compactMap { $0 as? UIButton }.contains { $0.title(for:.normal) == "接続先を変更" } && all(general.view).contains { $0.accessibilityLabel == "下部ナビゲーションのラベルを表示" }
    let about = NeoSettingsCategoryPage(category:.about,shell:self); active!.pushViewController(about,animated:false); view.layoutIfNeeded()
    let aboutLabels = all(about.view).compactMap { ($0 as? UILabel)?.text }
    checks["aboutUsesInstalledVersionAndBuild"] = aboutLabels.contains("バージョン：\(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "—")") && aboutLabels.contains("ビルド番号：\(Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "—")") && !aboutLabels.contains { $0.lowercased().contains("ios") }
    checks["licensesBundledAndReadable"] = !NeoLicensePage.documents.isEmpty && NeoLicensePage.documents.allSatisfy { (try? String(contentsOf:$0,encoding:.utf8).isEmpty) == false }
    capture("feedback-about")
    NeoViewingPreferences.navigationLabels = false; refreshNavigationLabels(); bottom.layoutIfNeeded(); bottomButtons.forEach { $0.layoutIfNeeded() }
    checks["labelsOffCentersIcons"] = bottomButtons.allSatisfy { ($0 as? NeoNavigationButton).map { $0.caption.isHidden && abs($0.icon.frame.midY-$0.bounds.midY)<0.5 } ?? false }
    NeoViewingPreferences.navigationLabels = true; refreshNavigationLabels()
    checks["labelsRestored"] = bottomButtons.allSatisfy { ($0 as? NeoNavigationButton)?.caption.isHidden == false }
    setMenu(true,animated:false); setMenu(false,animated:true)
    checks["closingBackdropDoesNotBlockNewPage"] = !menuOpen && (tablet ? dim.isHidden : !dim.isUserInteractionEnabled)
    overlay.stop()
    return checks
  }
  private var backSmokeDetails: [String: Any] = [:]
  func runCheckpointAnalysisProbe(base: URL, scenario: String) {
    let oldEngine = NeoPlaybackExperiment.selected, oldMode = NeoPlaybackExperiment.checkpointMode
    NeoPlaybackExperiment.selected = .checkpointPlayer; NeoPlaybackExperiment.checkpointMode = .automatic
    let api = NeoAPI(base: base); smokeUseAPI(api)
    let payload = #"{"id":1,"name":"Synthetic analysis","startAt":0,"endAt":120000,"isRecording":false,"videoFiles":[{"id":17,"name":"AV1","type":"encoded","size":1024}]}"#
    let item = try! JSONDecoder().decode(NeoRecording.self, from: Data(payload.utf8))
    let page = NeoDetailPage(item: item, shell: self)
    let nav = UINavigationController(rootViewController: page); nav.setNavigationBarHidden(true, animated: false); nav.delegate = self
    route = "recorded"; controllers[route] = nav; attach(nav)
    Task { [weak self] in
      guard let self else { return }
      defer { NeoPlaybackExperiment.selected = oldEngine; NeoPlaybackExperiment.checkpointMode = oldMode; checkpointAnalysisProbe = nil }
      try? await Task.sleep(for: .milliseconds(700))
      var choice: NeoCheckpointDecision?, prepared = false, sawWaiting = false
      checkpointAnalysisProbe = { choice = $0 }
      play(item.videoFiles![0], recording: item, fromBeginning: true) { prepared = true }
      let deadline = ProcessInfo.processInfo.systemUptime+18
      while !prepared && ProcessInfo.processInfo.systemUptime < deadline {
        if let alert = page.presentedViewController as? UIAlertController, alert.title == "解析中" {
          sawWaiting = true
          if scenario == "cancel", !alert.isBeingPresented { playPreparationTask?.cancel() }
        }
        try? await Task.sleep(for: .milliseconds(50))
      }
      try? await Task.sleep(for: .milliseconds(500))
      var checks: [String: Bool] = ["finished": prepared && !preparingPlay, "noPlayerBeforeChoice": player == nil,
        "waitingDialogDismissed": page.presentedViewController == nil]
      if scenario == "cancel" {
        checks["cancelledWithoutChoice"] = choice == nil && sawWaiting
      } else {
        checks["currentVersionAccepted"] = choice?.analysisVersion == 2 && choice?.analysisCurrentVersion == 2 && choice?.analysisStale == false
        checks["correctRoute"] = choice?.enabled == (scenario == "stale")
        checks["completionWaited"] = scenario == "stale" ? sawWaiting && (choice?.analysisRequests ?? 0) >= 2 && (choice?.analysisWaitMs ?? 0) >= 2500 : !sawWaiting
      }
      NeoPiPSmoke.save("checkpoint-analysis-smoke", ["success": checks.values.allSatisfy { $0 }, "checks": checks,
        "scenario": scenario, "reason": choice?.reason ?? "cancelled", "requests": choice?.analysisRequests ?? 0])
    }
  }
  static func reflowSmoke(in host: UIView) -> [String: Bool] {
    let drawer = NeoSidebar(frame: CGRect(x: 0, y: 0, width: 300, height: 650)); host.addSubview(drawer)
    var aligned = true
    for inset: CGFloat in [0, 59, 0, 59, 0] {
      drawer.contentSafeArea = UIEdgeInsets(top: 0, left: inset, bottom: 0, right: 0)
      drawer.setNeedsLayout(); drawer.layoutIfNeeded(); drawer.list.layoutIfNeeded()
      for row in [0, 5, 11, 0] {
        drawer.list.scrollToRow(at: IndexPath(row: row, section: 0), at: .top, animated: false); drawer.list.layoutIfNeeded()
        for case let cell as NeoSidebarCell in drawer.list.visibleCells {
          cell.layoutIfNeeded()
          aligned = aligned && cell.icon.frame.minX == inset+16 && cell.caption.frame.minX == inset+56
        }
      }
    }
    drawer.removeFromSuperview()
    let buttons = ["recorded", "onair", "guide", "history", "settings"].compactMap { id in NeoDestination.all.first { $0.id == id } }.map(NeoNavigationButton.init)
    var centered = true
    for width: CGFloat in [390, 844, 390, 1194, 834, 390] {
      for (i, button) in buttons.enumerated() {
        button.frame = CGRect(x: CGFloat(i)*width/5, y: 0, width: width/5, height: 56)
        button.setNeedsLayout(); button.layoutIfNeeded()
        centered = centered && abs(button.icon.frame.midX-button.bounds.midX) < 0.1 && abs(button.caption.frame.midX-button.bounds.midX) < 0.1
      }
    }
    return ["sidebarSafeAreaAndReusedRowsAligned": aligned, "bottomIconsAndTitlesStayCentered": centered,
      "recordedVisibleCellsFollowWidth": NeoRecordedPage.reflowSmoke(in: host),
      "detailBackCompletesFaster": NeoSwipeBackAnimator().transitionDuration(using: nil) == 0.15]
  }
  private var uiSmokeScheduled = false
  private func scheduleUISmoke() {
    guard !smokeStage.isEmpty, !uiSmokeScheduled, viewIfLoaded?.window != nil else { return }
    uiSmokeScheduled = true
    DispatchQueue.main.asyncAfter(deadline:.now()+0.6) { [weak self] in self?.runUISmoke() }
  }
  private func runUISmoke() {
    try? Data("started\n".utf8).write(to:NeoPiPSmoke.directory.appendingPathComponent("ui-\(smokeStage)-progress.txt"))
    let recorded = controllers["recorded"]!.viewControllers.first as! NeoRecordedPage
    let original = recorded.collection
    showRoute("settings"); showRoute("recorded")
    let retained = original === recorded.collection
    if smokeStage == "program-search" {
      Task { [self] in
        var checks = await NeoProgramSearchSmoke.run(shell: self)
        checks["guideBounceOnlyOnNewDragAtEdge"] = NeoGuideCollectionView.smokeEdgeBounce()
        let searchAPI = api
        let rulesChecks = await NeoRulesSmoke.run(shell: self)
        checks.merge(rulesChecks) { _, new in new }
        smokeUseAPI(searchAPI)
        showRoute("search")
        checks["streamingDropdownOutsideCardSelectsWithoutClosingDialog"] = NeoStreamingDialog.smokeQualityMenuKeepsValueInPlace()
        writeIPadSmoke(recorded, checks: checks, retained: retained)
      }
      return
    }
    if smokeStage == "recorded-bulk" {
      Task { [self] in
        let checks = await NeoRecordedBulkSmoke.run(shell:self)
        writeIPadSmoke(recorded,checks:checks,retained:retained)
      }
      return
    }
    if smokeStage == "encode" {
      Task { [self] in
        var checks = await runRecordedHistorySmoke(recorded)
        checks["streamingQualityDropdownKeepsFieldFixed"] = NeoStreamingDialog.smokeQualityMenuKeepsValueInPlace()
        let encodeChecks = await NeoEncodeSmoke.run(shell:self)
        checks.merge(encodeChecks,uniquingKeysWith:{ _,new in new })
        showRoute("onair")
        if let onAir = active?.topViewController as? NeoOnAirPage {
          checks.merge(await onAir.smokeAutomaticRefresh(), uniquingKeysWith: { _, new in new })
          checks.merge(await onAir.smokeWaveScrollChecks(), uniquingKeysWith: { _, new in new })
        } else {
          checks["onAirRefreshFixturesDisplayed"] = false
        }
        showRoute("recorded")
        writeIPadSmoke(recorded,checks:checks,retained:retained)
      }
      return
    }
    if smokeStage == "detail-tools" {
      Task { [self] in
        let checks = await NeoMediaToolsSmoke.run(shell:self)
        writeIPadSmoke(recorded,checks:checks,retained:retained)
      }
      return
    }
    if smokeStage == "recording-actions" {
      Task { [self] in
        var checks = await NeoRecordingActionsSmoke.run(shell:self)
        checks.merge(await NeoActiveRecordingsSmoke.run(shell: self)) { _, activeRecordingCheck in activeRecordingCheck }
        writeIPadSmoke(recorded,checks:checks,retained:retained)
      }
      return
    }
    if smokeStage == "recorded-fixes" {
      Task { [self] in
        let checks = await runRecordedFixesSmoke(recorded)
        writeIPadSmoke(recorded,checks:checks,retained:retained)
      }
      return
    }
    if smokeStage == "captions" {
      writeIPadSmoke(recorded,checks:NeoCaptionStyleSmoke.run(),retained:retained)
      return
    }
    if smokeStage == "recording-features" {
      Task { [self] in
        let checks = await NeoRecordingFeaturesSmoke.run(shell:self)
        writeIPadSmoke(recorded,checks:checks,retained:retained)
      }
      return
    }
    if smokeStage == "mini-player" {
      Task { [self] in
        let checks = await runMiniPlayerSmoke()
        writeIPadSmoke(recorded, checks: checks, retained: retained)
      }
      return
    }
    if smokeStage == "navigation" {
      Task { [self] in
        let checks = await runNavigationTimingSmoke()
        writeIPadSmoke(recorded,checks:checks,retained:retained)
      }
      return
    }
    if smokeStage == "ipad-connection" {
      showConnection(); view.layoutIfNeeded()
      let original = view.bounds
      let layouts = [CGSize(width: 1024, height: 1366), CGSize(width: 1366, height: 1024)].map { size -> Bool in
        view.bounds.size = size; view.setNeedsLayout(); view.layoutIfNeeded()
        return content.frame.minX == 0 && content.frame.width == size.width && sidebar.isHidden && bottom.isHidden
      }
      view.bounds = original; view.setNeedsLayout(); view.layoutIfNeeded()
      writeIPadSmoke(recorded, checks: ["connectionHasNoSidebarReservation": layouts.allSatisfy { $0 }], retained: retained)
      return
    }
    if smokeStage == "ipad-menu" {
      Task { [self] in
        toggleMenu(); try? await Task.sleep(nanoseconds: 90_000_000)
        let x = content.layer.presentation()?.frame.minX ?? 0
        let animated = x > 0 && x < sidebarWidth
        try? await Task.sleep(nanoseconds: 200_000_000)
        let closed = content.frame.minX == 0 && !tabletExpanded
        let action = NeoNavigationGesture.action(startY: 10, height: Double(view.bounds.height), canGoBack: false, tablet: tablet && tabletExpanded, horizontal: 100, vertical: 0)
        updateMenu(state: .began, translation: 0, velocity: 100)
        updateMenu(state: .changed, translation: sidebarWidth/2, velocity: 100)
        let followed = abs(content.frame.minX-sidebarWidth/2) < 1
        updateMenu(state: .ended, translation: sidebarWidth, velocity: 400)
        try? await Task.sleep(nanoseconds: 300_000_000)
        let reopened = tabletExpanded && content.frame.minX == sidebarWidth
        updateMenu(state: .began, translation: 0, velocity: -100)
        updateMenu(state: .changed, translation: -sidebarWidth, velocity: -100)
        updateMenu(state: .ended, translation: -sidebarWidth, velocity: -400)
        try? await Task.sleep(nanoseconds: 300_000_000)
        let swipeClosed = !tabletExpanded && content.frame.minX == 0
        let back = NeoNavigationGesture.action(startY: Double(view.bounds.height)*0.8, height: Double(view.bounds.height), canGoBack: true, tablet: false, horizontal: 100, vertical: 0) == .back
        setTabletMenu(true, animated: false); view.layoutIfNeeded()
        let historyReturn = await runHistoryReturnChecks(recorded)
        let noScroll = !sidebar.list.isScrollEnabled && !sidebar.list.bounces
        let below30 = NeoNavigationGesture.action(startY: Double(view.bounds.height)*0.31, height: Double(view.bounds.height), canGoBack: true, tablet: true, horizontal: 100, vertical: 0, persistentMenu: true) == .back
        writeIPadSmoke(recorded, checks: ["tabletMenuDoesNotScroll": noScroll, "tabletBackBoundaryThirtyPercent": below30,
          "tabletSidebarEdgeBack": historyReturn, "historyListReturnsToOrigin": historyReturn, "tabletMenuAnimates": animated, "tabletMenuClosesWithoutGap": closed,
          "collapsedTabletMenuSwipeRecognized": action == .menu, "tabletMenuFollowsFinger": followed,
          "tabletMenuSwipeReopens": reopened, "tabletMenuSwipeCloses": swipeClosed,
          "tabletBackRegionPreserved": back, "userSelectorMatchesHeader": recorded.smokeSelectorAligned], retained: retained)
      }
      return
    }
    if smokeStage == "ipad-player" {
      let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("player-tap.ts")
      let player = NeoPlayerController(url: file, title: "Synthetic iPad rotation", username: "", password: "", networkCaching: 100)
      player.recordingContext = ["id": 1, "disableHistory": true]; player.modalPresentationStyle = .fullScreen
      present(player, animated: false) { [weak self] in
        DispatchQueue.main.asyncAfter(deadline: .now()+3) {
          player.runIPadOrientationSmoke { result in
            guard let self else { return }
            if let file = NeoPlaybackDiagnostics.exportURL(), let data = try? Data(contentsOf: file) {
              try? data.write(to: file.deletingLastPathComponent().appendingPathComponent("ipad-orientation-diagnostics.json"))
            }
            NeoNative.writeSmoke("ui-ipad-player-smoke", result.merging(["stage": self.smokeStage, "route": self.route,
              "recordCount": recorded.records.count, "theme": "neon-teal-dark", "uiEngine": "Swift / UIKit", "retainedList": retained, "sidebarWidth": 240]) { old, _ in old })
          }
        }
      }
      return
    }
    if smokeStage == "gestures" {
      Task { [self] in
        let popupCycles = NeoAnchoredMenu.runSmoke(in: view)
        setMenu(true, animated: false)
        // Commit the open frame before reading the presentation layer, as a
        // real user's next touch would. Otherwise the smoke drag starts closed.
        try? await Task.sleep(nanoseconds: 100_000_000)
        updateMenu(state: .began, translation: 0, velocity: -100)
        updateMenu(state: .changed, translation: -150, velocity: -100)
        let drawerFollowed = sidebar.frame.minX == -150 && dim.alpha == 0.375
        updateMenu(state: .ended, translation: -150, velocity: -500)
        try? await Task.sleep(nanoseconds: 300_000_000)
        let drawerClosed = drawerFollowed && !menuOpen && sidebar.frame.minX == -240 && dim.alpha == 0
        let thumbnails = await NeoThumbnail.runSmoke()
        recorded.smokePageSeven(); try? await Task.sleep(nanoseconds: 100_000_000)
        let freshFade = recorded.lastFadeDuration
        recorded.smokePageOne(); try? await Task.sleep(nanoseconds: 400_000_000)
        let cachedFade = recorded.lastFadeDuration
        runBackSmoke(recorded) { [weak self] correct in
          guard let self else { return }
          Task { [self] in
            let navigationButtons = await self.runNavigationButtonChecks(recorded)
            let listFeatures = await recorded.smokeListFeatures()
            let historyReturn = await self.runHistoryReturnChecks(recorded)
            let gap = self.sidebar.logo.frame.minX - self.sidebar.brand.frame.maxX
            NeoNative.writeSmoke("ui-gestures-smoke", ["success": correct && navigationButtons && listFeatures && historyReturn && self.startupDrawerWasStill && drawerClosed && popupCycles && gap == 7 && thumbnails && freshFade == 0.5 && cachedFade == 0.32,
              "stage": "gestures", "route": self.route, "recordCount": recorded.records.count,
              "theme": "neon-teal-dark", "uiEngine": "Swift / UIKit", "retainedList": retained,
              "shortcuts": self.shortcuts, "brandGap": gap, "interactiveBack": correct, "thumbnailLoading": thumbnails,
              "freshFade": freshFade, "cachedFade": cachedFade, "backDetails": self.backSmokeDetails,
              "drawerClosedByLeftSwipe": drawerClosed, "popupCycles": popupCycles,
              "startupDrawerDoesNotAnimate": self.startupDrawerWasStill, "navigationButtonReturnsThenResets": navigationButtons, "recordedFiltersAndHighlight": listFeatures, "historyListReturnsToOrigin": historyReturn])
          }
        }
      }
      return
    }
    if smokeStage == "menu" { setMenu(true, animated: false) }
    if smokeStage == "settings" { showRoute("settings") }
    if smokeStage == "history" { showRoute("history") }
    if ["settings-viewing", "settings-account", "settings-display"].contains(smokeStage) {
      showRoute("settings")
      active?.pushViewController(NeoSettingsCategoryPage(category: smokeStage == "settings-viewing" ? .viewing : smokeStage == "settings-display" ? .display : .account, shell: self), animated: false)
    }
    if ["detail", "detail-actions", "play-popup", "drop-dialog"].contains(smokeStage) { openDetail(NeoRecordedPage.fixtures.records[0]) }
    if smokeStage == "pagination" { recorded.smokePageSeven() }
    if smokeStage == "recorded-search" { recorded.smokeOpenSearch() }
    view.layoutIfNeeded()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
      guard let self else { return }
      let cardHeight = recorded.cardHeight
      let pages = recorded.renderedPages
      var popupCorrect = true
      if self.smokeStage == "recorded-search" {
        popupCorrect = ((recorded.presentedViewController as? UINavigationController)?.topViewController as? NeoRecordedSearch)?.smokeValid == true
      }
      if let settings = self.active?.topViewController as? NeoSettingsPage {
        popupCorrect = settings.smokeHistoryPreferences()
      }
      if self.smokeStage == "settings-account" { popupCorrect = (self.active?.topViewController as? NeoSettingsCategoryPage)?.smokeAccountSelector == true }
      if self.smokeStage == "history" { popupCorrect = (self.active?.topViewController as? NeoHistoryPage)?.smokeReady == true }
      if self.smokeStage.hasPrefix("settings-") {
        popupCorrect = popupCorrect && self.active?.viewControllers.count == 2 && self.active?.topViewController is NeoSettingsCategoryPage
      }
      var dropText = ""
      if self.smokeStage == "record-actions" {
        recorded.smokeOpenFirstMenu()
        popupCorrect = self.popup?.titles == ["rule", "search", "user", "encode", "Info", "protect", "delete"]
      }
      if self.smokeStage == "list-actions" {
        recorded.smokeOpenListMenu()
        popupCorrect = self.popup?.titles == ["編集", "クリーンアップ", "アップロード"]
      }
      if let detail = self.active?.topViewController as? NeoDetailPage {
        detail.view.layoutIfNeeded(); dropText = detail.smokeDropText
        popupCorrect = dropText == "drop: 2, error: 0, scrambling: 0 1.33 GB"
          && detail.smokeButtonsInOneRow && detail.smokeButtonTitles == ["PLAY", "STREAMING", "ENCODE"]
        if self.smokeStage == "detail-actions" {
          detail.smokeOpenMenu()
          popupCorrect = popupCorrect && self.popup?.titles == ["download", "rule", "search", "user", "encode", "thumbnail", "subtitle", "Info", "protect", "delete"]
        }
        if self.smokeStage == "play-popup" {
          detail.smokeOpenPlay()
          popupCorrect = popupCorrect && self.popup?.titles == ["TS", "AV1 / MKV"]
            && self.popup?.menuFrame.minY == detail.smokePlayFrame.maxY
            && self.popup?.menuFrame.minX == detail.smokePlayFrame.minX
            && self.popup?.smokeFileStyle == true
        }
        if self.smokeStage == "drop-dialog" {
          detail.smokeOpenDropLog(); detail.presentedViewController?.view.layoutIfNeeded()
          popupCorrect = popupCorrect && detail.smokeDropDialogVisible && self.active?.viewControllers.count == 2
        }
      }
      let correct = popupCorrect && retained && recorded.smokeSelectorAligned && (self.tablet || cardHeight == 108) && self.controllers["recorded"]?.viewControllers.first === recorded
        && (self.smokeStage != "pagination" || pages == ["5", "6", "7", "8", "9"])
      NeoNative.writeSmoke("ui-\(self.smokeStage)-smoke", ["success": correct, "stage": self.smokeStage,
        "route": self.route, "recordCount": recorded.records.count, "theme": "neon-teal-dark", "sidebarWidth": self.tablet ? 240 : 0,
        "uiEngine": "Swift / UIKit", "retainedList": retained, "cardHeight": cardHeight,
        "pagination": pages, "shortcuts": self.shortcuts, "popupTitles": self.popup?.titles ?? [], "dropSummary": dropText,
        "detailButtons": (self.active?.topViewController as? NeoDetailPage)?.smokeButtonTitles ?? [],
        "dropDialogVisible": (self.active?.topViewController as? NeoDetailPage)?.smokeDropDialogVisible ?? false])
    }
  }
  private func runRecordedFixesSmoke(_ recorded: NeoRecordedPage) async -> [String:Bool] {
    var checks = [String:Bool]()
    func waitFor(_ condition: () -> Bool) async -> Bool {
      for _ in 0..<100 {
        if condition() { return true }
        try? await Task.sleep(nanoseconds:20_000_000)
      }
      return condition()
    }
    func screenshot(_ name:String) {
      let image = UIGraphicsImageRenderer(bounds:view.bounds).image { _ in view.drawHierarchy(in:view.bounds,afterScreenUpdates:true) }
      try? image.pngData()?.write(to:NeoPiPSmoke.directory.appendingPathComponent("recording-fixes-\(name).png"))
    }
    recorded.smokeOpenFirstMenu()
    checks["developerListHasNoSubtitle"] = popup?.titles.contains("subtitle") == false
    dismissPopup()
    recorded.smokeOpenSearch()
    let opened = await waitFor { (recorded.presentedViewController as? UINavigationController)?.topViewController?.viewIfLoaded?.window != nil && recorded.presentedViewController?.isBeingPresented == false }
    if opened, let search = (recorded.presentedViewController as? UINavigationController)?.topViewController as? NeoRecordedSearch {
      // The sheet's appearance callback installs its initial first responder.
      try? await Task.sleep(nanoseconds:150_000_000)
      checks.merge(search.smokeInputChecks(),uniquingKeysWith:{ _,new in new })
      screenshot("search")
    } else { checks["searchPresented"] = false }
    recorded.dismiss(animated:false)
    _ = await waitFor { recorded.presentedViewController == nil }

    showRoute("onair")
    if let onair = active?.topViewController as? NeoOnAirPage {
      onair.view.layoutIfNeeded()
      checks.merge(await onair.smokeWaveScrollChecks(),uniquingKeysWith:{ _,new in new })
      screenshot("waves")
    } else { checks["onairPresented"] = false }
    showRoute("recorded")

    let old = storage.hideRecordedThumbnailButton
    defer { storage.hideRecordedThumbnailButton = old }
    storage.hideRecordedThumbnailButton = true
    openDetail(NeoRecordedPage.fixtures.records[0])
    let built = await waitFor { (self.active?.topViewController as? NeoDetailPage)?.openingContentFinished == true && self.active?.transitionCoordinator == nil }
    guard built, let detail = active?.topViewController as? NeoDetailPage else { checks["detailBuilt"] = false; return checks }
    detail.smokeOpenMenu()
    checks["developerDetailKeepsSubtitle"] = popup?.titles.contains("subtitle") == true
    checks["hiddenThumbUsesMenu"] = popup?.titles.contains("thumbnail") == true && !detail.smokeButtonTitles.contains("THUMB")
    dismissPopup()

    showRoute("settings")
    let settings = NeoSettingsCategoryPage(category:.display,shell:self)
    active?.pushViewController(settings,animated:false)
    _ = await waitFor { settings.openingContentFinished }
    func descendants(_ root:UIView) -> [UIView] { [root]+root.subviews.flatMap { descendants($0) } }
    guard let toggle = descendants(settings.view).compactMap({ $0 as? UISwitch }).first(where:{ $0.accessibilityLabel == "THUMBボタンを表示しない" }) else {
      checks["thumbSettingExists"] = false; showRoute("recorded"); return checks
    }
    toggle.isOn = false; toggle.sendActions(for:.valueChanged)
    showRoute("recorded")
    checks["thumbSettingUpdatesRetainedDetail"] = active?.topViewController === detail && detail.smokeButtonTitles.contains("THUMB")
    detail.smokeOpenMenu()
    checks["visibleThumbNotDuplicatedInMenu"] = popup?.titles.contains("thumbnail") == false
    dismissPopup(); screenshot("thumb-visible")
    showRoute("settings"); toggle.isOn = true; toggle.sendActions(for:.valueChanged); showRoute("recorded")
    checks["thumbCanBeHiddenAgainWithoutReopening"] = active?.topViewController === detail && !detail.smokeButtonTitles.contains("THUMB")
    return checks
  }
  private func writeIPadSmoke(_ recorded: NeoRecordedPage, checks: [String: Bool], retained: Bool) {
    NeoNative.writeSmoke("ui-\(smokeStage)-smoke", ["success": checks.values.allSatisfy { $0 }, "checks": checks,
      "stage": smokeStage, "route": route, "recordCount": recorded.records.count, "theme": "neon-teal-dark",
      "uiEngine": "Swift / UIKit", "retainedList": retained, "sidebarWidth": api == nil ? 0 : 240,
      "backDetails": backSmokeDetails])
  }
  private func runRecordedHistorySmoke(_ recorded: NeoRecordedPage) async -> [String:Bool] {
    var checks: [String:Bool] = [:]
    func wait(_ condition: () -> Bool) async -> Bool {
      for _ in 0..<150 { if condition() { return true }; try? await Task.sleep(nanoseconds:20_000_000) }
      return condition()
    }
    func classify(_ forward: Bool) -> Bool {
      swipeStart = CGPoint(x:sidebarWidth+80,y:view.bounds.height*0.1)
      return beginNavigationSwipe(contentPan,velocity:CGPoint(x:forward ? -500 : 500,y:0))
    }
    @discardableResult func swipe(_ forward: Bool, finish: Bool) -> Bool {
      guard classify(forward) else { return false }
      let oldPage = recorded.smokeCurrentPage, originX = recorded.collection.frame.minX
      let tx = content.bounds.width*(forward ? -0.35 : 0.35)
      updateContentSwipe(state:.began,translation:0,velocity:forward ? -500 : 500)
      updateContentSwipe(state:.changed,translation:tx,velocity:0)
      recorded.view.setNeedsLayout(); recorded.view.layoutIfNeeded()
      checks["pageSwipeFollowsFingerBeforeChangingPage"] = (checks["pageSwipeFollowsFingerBeforeChangingPage"] ?? true)
        && abs(recorded.collection.transform.tx-tx)<1 && abs(recorded.collection.frame.minX-originX-tx)<1 && recorded.smokeCurrentPage == oldPage
      updateContentSwipe(state:finish ? .ended : .cancelled,translation:tx,velocity:forward ? -500 : 500)
      return true
    }
    showRoute("recorded"); active?.popToRootViewController(animated:false); setMenu(false,animated:false)
    historyReturnRevision = nil; historyReturnSnapshot = nil
    let oldUser = api?.viewer ?? "master", oldHeaders = api?.profileHeaders ?? [:]
    recorded.smokeHistoryFixture(true)
    defer {
      dismissPopup(); popInteraction?.cancel(); popInteraction = nil; pendingBack = nil; pageSwipe = nil; swipeAction = nil
      active?.popToRootViewController(animated:false)
      api?.activate(user:oldUser,headers:oldHeaders); recorded.smokeHistoryUser(nil); recorded.smokeHistoryFixture(false)
    }
    let ready = await wait { recorded.smokeLoadSettled && recorded.records.count == 24 }
    checks["pageHistoryFixtureLoaded"] = ready
    guard ready else { return checks }
    view.layoutIfNeeded(); recorded.collection.layoutIfNeeded()
    recorded.collection.setContentOffset(CGPoint(x:0,y:120),animated:false)
    recorded.smokeSelectPage(7); _ = await wait { recorded.smokeLoadSettled && recorded.smokeCurrentPage == 7 }
    recorded.collection.setContentOffset(CGPoint(x:0,y:240),animated:false)
    recorded.smokeSelectPage(3); _ = await wait { recorded.smokeLoadSettled && recorded.smokeCurrentPage == 3 }
    recorded.collection.setContentOffset(CGPoint(x:0,y:360),animated:false)
    checks["pageVisitsKeepVisitedOrder"] = recorded.smokeHistoryPages == [1,7,3]
    let cancelled = swipe(false,finish:false)
    _ = await wait { !recorded.pageHistoryNavigationBusy }
    checks["cancelledPageSwipeKeepsPageCursorAndScroll"] = cancelled && recorded.smokeCurrentPage == 3
      && recorded.smokeHistoryIndex == 2 && abs(recorded.collection.contentOffset.y-360)<1 && recorded.collection.transform == .identity
    recorded.smokeFailNextHistoryRestore()
    let failedSwipe = swipe(false,finish:true)
    let failureShown = await wait {
      guard let alert = recorded.presentedViewController as? UIAlertController else { return false }
      return !alert.isBeingPresented && alert.viewIfLoaded?.window != nil
    }
    checks["failedPageLoadDoesNotConsumeHistory"] = failedSwipe && failureShown && recorded.smokeCurrentPage == 3
      && recorded.smokeHistoryIndex == 2 && !recorded.collection.isHidden && abs(recorded.collection.contentOffset.y-360)<1
    recorded.presentedViewController?.dismiss(animated:false)
    _ = await wait { recorded.presentedViewController == nil && presentedViewController == nil }
    let back = swipe(false,finish:true)
    _ = await wait { recorded.smokeLoadSettled && !recorded.pageHistoryNavigationBusy && recorded.smokeCurrentPage == 7 }
    checks["backRestoresVisitedPageAndScroll"] = back && recorded.smokeHistoryIndex == 1 && abs(recorded.collection.contentOffset.y-240)<1
    let forward = swipe(true,finish:true)
    _ = await wait { recorded.smokeLoadSettled && !recorded.pageHistoryNavigationBusy && recorded.smokeCurrentPage == 3 }
    checks["forwardRestoresPageAndScroll"] = forward && recorded.smokeHistoryIndex == 2 && abs(recorded.collection.contentOffset.y-360)<1
    _ = swipe(false,finish:true); _ = await wait { recorded.smokeLoadSettled && !recorded.pageHistoryNavigationBusy && recorded.smokeCurrentPage == 7 }
    recorded.smokeSelectPage(2); _ = await wait { recorded.smokeLoadSettled && recorded.smokeCurrentPage == 2 }
    checks["newVisitDiscardsForwardPages"] = recorded.smokeHistoryPages == [1,7,2] && !recorded.canPageForward
    openDetail(NeoRecordedPage.fixtures.records[0])
    let detailReady = await wait { (active?.topViewController as? NeoDetailPage)?.openingContentFinished == true && active?.transitionCoordinator == nil }
    if detailReady, let detail = active?.topViewController as? NeoDetailPage {
      detail.smokeOpenPlay()
      let opened = popup?.titles == ["TS","AV1 / MKV"] && popup?.superview === view && contentPan.view === view
      let accepted = classify(false) && swipeAction == .back && pageSwipe == nil
      checks["playPopupAllowsFullScreenBack"] = opened && accepted
      if accepted {
        let held = popup
        updateContentSwipe(state:.began,translation:0,velocity:500)
        checks["popupHidesWithoutRemovingGestureAncestor"] = held === popup && held?.superview === view && held?.smokeNavigationClosing == true
        updateContentSwipe(state:.changed,translation:content.bounds.width*0.4,velocity:500)
        updateContentSwipe(state:.ended,translation:content.bounds.width*0.4,velocity:500)
        _ = await wait { active?.topViewController === recorded && active?.transitionCoordinator == nil && popInteraction == nil }
      }
      checks["popupAndDetailCloseInSameSwipe"] = active?.topViewController === recorded && popup == nil && recorded.smokeCurrentPage == 2
    } else { checks["playPopupAllowsFullScreenBack"] = false }
    checks["hiddenPopupCannotActivateCandidate"] = NeoAnchoredMenu.navigationDismissalSmoke(in:view)
    api?.activate(user:"8",headers:[:])
    _ = await wait { recorded.smokeLoadSettled }
    checks["accountChangeClearsRecordedPageHistory"] = !recorded.canPageBack && !recorded.canPageForward && recorded.smokeHistoryPages.count == 1
    recorded.smokeHistoryUser(nil); _ = await wait { recorded.smokeLoadSettled }
    recorded.smokeHistoryUser(7); _ = await wait { recorded.smokeLoadSettled && recorded.smokeCurrentPage == 1 }
    recorded.smokeSelectPage(4); _ = await wait { recorded.smokeLoadSettled && recorded.smokeCurrentPage == 4 }
    let filteredHistory = recorded.smokeHistoryPages == [1,4]
    recorded.smokeHistoryUser(nil); _ = await wait { recorded.smokeLoadSettled && recorded.smokeCurrentPage == 1 }
    checks["filterChangeKeepsHistorySeparate"] = filteredHistory && recorded.smokeHistoryPages == [1] && !recorded.canPageBack && !recorded.canPageForward
    checks["noForwardHistoryIgnoresLeftSwipe"] = !classify(true)
    let rootAccepted = classify(false)
    checks["menuOnlyAfterBackHistoryExhausted"] = tablet && tabletExpanded ? !rootAccepted : rootAccepted && swipeAction == .menu
    pageSwipe = nil; swipeAction = nil
    return checks
  }
  private func runMiniPlayerSmoke() async -> [String: Bool] {
    guard let api else { return ["miniAPI": false] }
    var checks = [String: Bool]()
    func wait(_ condition: () -> Bool) async -> Bool {
      for _ in 0..<160 {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 50_000_000)
      }
      return false
    }
    guard let nav = active, let list = nav.topViewController as? NeoRecordedPage else { return ["miniList": false] }
    let item = NeoRecordedPage.fixtures.records[0]
    checks["miniListReady"] = await wait { list.smokeLoadSettled }
    list.smokeSelectPage(3)
    checks["miniSourcePage"] = await wait { list.smokeLoadSettled && list.smokeCurrentPage == 3 }
    let detail = NeoDetailPage(item: item, shell: self)
    list.rememberDetail(item.id)
    nav.pushViewController(detail, animated: false)
    view.layoutIfNeeded()
    let file = NeoPiPSmoke.directory.appendingPathComponent("player-tap.ts")
    let controller = NeoPlayerController(url: file, title: "Mini player", username: "", password: "", networkCaching: 100)
    controller.recordingContext = ["id": 1, "disableHistory": true]
    controller.modalPresentationStyle = .fullScreen
    player = controller
    controller.onClose = { [weak self] in self?.player = nil }
    enableMiniPlayer(controller, api: api, recording: item)
    present(controller, animated: false)
    func frames() -> Int { (controller.piPSmokeState()["capturedFrames"] as? NSNumber)?.intValue ?? 0 }
    checks["miniSourcePlaying"] = await wait { frames() > 3 }
    let initial = frames()
    let chrome = controller.view.subviews.flatMap { $0.subviews }.compactMap { $0 as? NeoPlayerChrome }.first
    chrome?.onAction?("navigate:settings")
    checks["miniNavigation"] = await wait { self.route == "settings" && self.mini != nil && frames() > initial + 3 }
    guard let floating = mini else { return checks }
    checks["miniOwnsSameController"] = controller.parent === self && controller.view.isDescendant(of: floating)
      && presentedViewController == nil && floating.window != nil
    selectDestination("recorded")
    list.returnToFirstPage()
    checks["miniBrowseAnotherPage"] = await wait {
      nav.topViewController === list && list.smokeLoadSettled && list.smokeCurrentPage == 1
    }
    showRoute("settings")
    try? await Task.sleep(nanoseconds: 350_000_000)
    checks["miniControlsAndDock"] = floating.smokeControls()
    let small = floating.frame
    checks["miniVideoAndComments"] = chrome?.videoView.bounds == chrome?.commentViewport.bounds
      && chrome?.videoView.bounds.width == 640 && chrome?.commentViewport.subviews.isEmpty == false
    checks["miniSameVideoAfterSwitch"] = controller.view.window != nil && self.player === controller
    let before = frames()
    floating.smokeExpand()
    checks["miniExpanded"] = await wait {
      self.presentedViewController === controller && self.mini == nil && frames() > before + 3
    }
    checks["miniRestoresDetail"] = await wait {
      self.route == "recorded" && self.active?.topViewController === detail
        && list.smokeLoadSettled && list.smokeCurrentPage == 3
    }
    chrome?.onAction?("minimize")
    checks["miniPlacement"] = await wait { self.mini?.frame == small }
    showRoute("settings")
    mini?.smokeClose()
    checks["miniStopped"] = await wait { self.player == nil && self.mini == nil && controller.parent == nil }
    checks["miniCloseKeepsRoute"] = route == "settings"
    showRoute("recorded")
    goBack()
    checks["miniBackToSourceList"] = await wait {
      self.active?.topViewController === list && nav.transitionCoordinator == nil && list.smokeCurrentPage == 3
    }
    return checks
  }

  private func runNavigationTimingSmoke() async -> [String:Bool] {
    var checks = [String:Bool]()
    func settle() async {
      for _ in 0..<150 {
        if active?.transitionCoordinator == nil && popInteraction == nil && pendingBack == nil { return }
        try? await Task.sleep(nanoseconds:20_000_000)
      }
    }
    func classify() -> Bool {
      swipeStart = CGPoint(x:tablet ? 8 : 100,y:view.bounds.height*0.7)
      return beginNavigationSwipe(tablet ? sidebarBackPan : contentPan,velocity:CGPoint(x:500,y:0)) && swipeAction == .back
    }
    for (routeName,delay) in [("settings",30_000_000),("detail",30_000_000),("settings",70_000_000),("detail",70_000_000)] {
      let name = routeName+(delay == 30_000_000 ? "Early" : "Mid")
      showRoute(routeName == "settings" ? "settings" : "recorded"); view.layoutIfNeeded(); await settle()
      guard let nav = active else { checks[name+"NavigationExists"] = false; continue }
      nav.popToRootViewController(animated:false)
      let page: UIViewController = routeName == "settings" ? NeoSettingsCategoryPage(category:.general,shell:self) : NeoDetailPage(item:NeoRecordedPage.fixtures.records[0],shell:self)
      nav.pushViewController(page,animated:true)
      try? await Task.sleep(nanoseconds:UInt64(delay))
      checks[name+"PushActuallyInProgress"] = nav.transitionCoordinator != nil && canDeferBackUntilPushCompletes
      checks[name+"EarlySwipeAccepted"] = classify()
      let hit = view.hitTest(swipeStart,with:nil)
      checks[name+"EarlySwipeSurfaceReceivesTouches"] = hit != nil && (hit === (tablet ? sidebar : content) || hit!.isDescendant(of:tablet ? sidebar : content))
      let originalPush = pushingAnimator, pushWasRunning = pushingAnimator?.smokeIsRunning == true
      updateBack(state:.began,translation:0,velocity:500)
      let handedOffImmediately = pushWasRunning && originalPush?.smokeIsRunning == false && (pendingBack != nil || popInteraction != nil)
      let initial = pendingBack?.initialProgress ?? backInitialProgress
      checks[name+"CapturesVisiblePushPosition"] = initial > 0 && initial < 1
      updateBack(state:.changed,translation:content.bounds.width*0.1,velocity:100)
      for _ in 0..<20 {
        if popInteraction != nil && pendingBack == nil { break }
        try? await Task.sleep(nanoseconds:5_000_000)
      }
      // The operation starts before UIKit constructs/lays out the page. Its
      // wall clock is not the push animation's elapsed time. Verify that the
      // running animator stopped and accepted the back request in this turn.
      checks[name+"TakesOverBeforeOriginalPushEnds"] = handedOffImmediately && initial > 0 && initial < 1 && popInteraction != nil && pendingBack == nil && pushingNavigation == nil
      try? await Task.sleep(nanoseconds:40_000_000)
      let expected = min(1,initial+0.1)
      let painted = (page.view.layer.presentation()?.affineTransform().tx ?? page.view.transform.tx)/max(1,content.bounds.width)
      checks[name+"PixelsFollowCapturedPositionAndFinger"] = abs(painted-expected)<0.05 && abs((popInteraction?.percentComplete ?? -1)-expected)<0.01
      updateBack(state:.changed,translation:content.bounds.width*0.15,velocity:100)
      try? await Task.sleep(nanoseconds:40_000_000)
      let paintedAgain = (page.view.layer.presentation()?.affineTransform().tx ?? page.view.transform.tx)/max(1,content.bounds.width)
      backSmokeDetails[name] = ["initial":initial,"expected":expected,"painted":painted,"paintedAgain":paintedAgain,
        "pushWasRunning":pushWasRunning,"handedOffImmediately":handedOffImmediately,
        "pending":pendingBack != nil,"interactive":popInteraction != nil,"pushing":pushingNavigation != nil]
      checks[name+"ContinuesFollowingFinger"] = abs(paintedAgain-min(1,initial+0.15))<0.05
      updateBack(state:.ended,translation:content.bounds.width*0.5,velocity:500)
      await settle()
      checks[name+"FirstSwipeReturnsToRoot"] = nav.viewControllers.count == 1 && pendingBack == nil && popInteraction == nil
    }
    showRoute("settings"); view.layoutIfNeeded(); await settle()
    guard let nav = active else { return checks }
    for cancel in [true,false] {
      let page = NeoSettingsCategoryPage(category:.general,shell:self)
      nav.pushViewController(page,animated:true)
      try? await Task.sleep(nanoseconds:50_000_000)
      checks[cancel ? "CancelledEarlySwipeAccepted" : "ShortEarlySwipeAccepted"] = classify()
      updateBack(state:.began,translation:0,velocity:100)
      updateBack(state:cancel ? .cancelled : .ended,translation:10,velocity:0)
      await settle()
      checks[cancel ? "CancelledSwipeNeverReplayed" : "ShortSwipeNeverReplayed"] = nav.topViewController === page && pendingBack == nil
      checks[cancel ? "CancelledSwipeRestoresFullPage" : "ShortSwipeRestoresFullPage"] = page.view.transform == .identity
      checks[cancel ? "NextSwipeReadyAfterCancellation" : "NextSwipeReadyAfterShortDrag"] = classify()
      updateBack(state:.began,translation:0,velocity:500)
      updateBack(state:.changed,translation:content.bounds.width*0.5,velocity:500)
      updateBack(state:.ended,translation:content.bounds.width*0.5,velocity:500)
      checks[cancel ? "OverlappingPopRejectedAfterCancellation" : "OverlappingPopRejectedAfterShortDrag"] = !classify()
      await settle()
      checks[cancel ? "NextSwipeReturnsAfterCancellation" : "NextSwipeReturnsAfterShortDrag"] = nav.viewControllers.count == 1
    }
    showRoute("recorded"); goBack()
    checks["RootDoesNotReturnAcrossTabs"] = route == "recorded" && active?.viewControllers.count == 1
    if let nav = active {
      let page = NeoDetailPage(item:NeoRecordedPage.fixtures.records[0],shell:self)
      nav.pushViewController(page,animated:true)
      try? await Task.sleep(nanoseconds:50_000_000)
      checks["UninterruptedPushStillAnimates"] = canDeferBackUntilPushCompletes
      await settle(); goBack(); await settle()
      checks["UninterruptedPushAndButtonBackSettle"] = nav.viewControllers.count == 1 && page.view.transform == .identity
    }
    return checks
  }
  private func runHistoryReturnChecks(_ recorded: NeoRecordedPage) async -> Bool {
    func settle() async {
      try? await Task.sleep(nanoseconds: 100_000_000)
      for _ in 0..<100 {
        if active?.transitionCoordinator == nil && popInteraction == nil && !routeBackRunning { return }
        try? await Task.sleep(nanoseconds: 20_000_000)
      }
    }
    await settle()
    showRoute("history"); view.layoutIfNeeded(); await settle()
    let history = active
    let position = NeoListPosition(page: 7, userId: nil)
    locateRecording(1, position: position); view.layoutIfNeeded(); await settle()
    for _ in 0..<100 {
      if recorded.smokeLoadSettled && recorded.smokeCurrentPage == 7 { break }
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    let pageReady = recorded.smokeLoadSettled && recorded.smokeCurrentPage == 7
    let target = canReturnToHistory && canGoBack && recorded.smokeCurrentPage == 7
    updateBack(state: .began, translation: 0, velocity: 100)
    updateBack(state: .changed, translation: content.bounds.width*0.2, velocity: 100)
    let followed = abs((active?.view.transform.tx ?? 0)-content.bounds.width*0.2) < 1
    updateBack(state: .cancelled, translation: 0, velocity: 0); await settle()
    let transform = active?.view.transform ?? .identity
    let restored = abs(transform.tx) < 1 && abs(transform.ty) < 1 && abs(transform.a-1) < 0.000001
      && abs(transform.d-1) < 0.000001 && abs(transform.b) < 0.000001 && abs(transform.c) < 0.000001
    let cancelled = canReturnToHistory && !routeBackRunning && route == "recorded" && restored
    backSmokeDetails["historyCancelState"] = ["target": canReturnToHistory, "running": routeBackRunning, "route": route,
      "x": transform.tx, "y": transform.ty, "a": transform.a, "d": transform.d, "b": transform.b, "c": transform.c]
    openDetail(NeoRecordedPage.fixtures.records[0]); await settle(); goBack(); await settle()
    let detailFirst = canReturnToHistory && route == "recorded" && active?.topViewController === recorded
    if tablet {
      // Same edge and height classification used by the sidebar recognizer.
      let edge = acceptsSidebarBack(start: CGPoint(x: 8, y: view.bounds.height*0.31))
      let center = acceptsSidebarBack(start: CGPoint(x: sidebarWidth/2, y: view.bounds.height*0.31))
      guard edge && !center else { return false }
    }
    updateBack(state: .began, translation: 0, velocity: 100)
    updateBack(state: .changed, translation: content.bounds.width*0.5, velocity: 100)
    updateBack(state: .ended, translation: content.bounds.width*0.5, velocity: 500); await settle()
    let returned = route == "history" && active === history && !canReturnToHistory
    locateRecording(1, position: position); await settle(); goBack(); await settle()
    let button = route == "history" && active === history
    locateRecording(1, position: position); await settle(); selectDestination("recorded")
    let cleared = !canReturnToHistory
    showRoute("settings"); goBack(); let isolated = route == "settings"
    showRoute("recorded"); view.layoutIfNeeded()
    backSmokeDetails["historyReturn"] = ["pageReady": pageReady, "target": target, "finger": followed,
      "cancel": cancelled, "detailFirst": detailFirst, "swipe": returned, "button": button, "clear": cleared, "isolate": isolated]
    return pageReady && target && followed && cancelled && detailFirst && returned && button && cleared && isolated
  }
  private func runBackSmoke(_ recorded: NeoRecordedPage, completion: @escaping (Bool) -> Void) {
    // This scenario isolates stack navigation from pagination history.
    recorded.returnToFirstPage()
    func later(_ delay: TimeInterval = 0.45, _ action: @escaping () -> Void) {
      DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: action)
    }
    func settled(_ attempts: Int = 0, _ action: @escaping () -> Void) {
      if active?.transitionCoordinator != nil && attempts < 50 {
        later(0.1) { settled(attempts + 1, action) }
      } else { action() }
    }
    func perform(cancel: Bool, done: @escaping () -> Void) {
      settled { [self] in
        backSmokeDetails[cancel ? "transitionBeforeCancel" : "transitionBeforeFinish"] = active?.transitionCoordinator != nil
        updateBack(state: .began, translation: 0, velocity: 100)
      // UIKit must have a run-loop turn to create the transition context,
      // just as it does between actual began/changed touch events.
      later(0.05) { [self] in
        updateBack(state: .changed, translation: content.bounds.width * 0.4, velocity: 100)
        later(0.05) { [self] in
          updateBack(state: cancel ? .cancelled : .ended, translation: content.bounds.width * 0.4, velocity: 500)
          later { settled { done() } }
        }
      }
      }
    }
    openDetail(NeoRecordedPage.fixtures.records[0])
    later(0.6) { [self] in
      perform(cancel: true) { [self] in
        let cancelled = active?.viewControllers.count == 2 && popInteraction == nil
        backSmokeDetails["detailCancelled"] = cancelled; backSmokeDetails["stackAfterCancel"] = active?.viewControllers.count ?? 0
        let detail = active?.topViewController
        showRoute("settings"); view.layoutIfNeeded()
        let settings = active
        let settingsRoot = !canGoBack
        goBack()
        // Even a direct back-transition request at a tab root must not switch tabs.
        updateBack(state: .began, translation: 0, velocity: 100)
        updateBack(state: .changed, translation: content.bounds.width * 0.4, velocity: 100)
        updateBack(state: .ended, translation: content.bounds.width * 0.4, velocity: 500)
        let isolated = settingsRoot && route == "settings" && active === settings && !canGoBack && popInteraction == nil
        backSmokeDetails["settingsRootIsolated"] = isolated
        showRoute("recorded"); view.layoutIfNeeded()
        let retainedDetail = canGoBack && active?.topViewController === detail && active?.viewControllers.count == 2
        backSmokeDetails["retainedDetailAcrossTabs"] = retainedDetail
        perform(cancel: false) { [self] in
          let finished = route == "recorded" && active?.viewControllers.count == 1 && active?.topViewController === recorded && !canGoBack
          backSmokeDetails["detailFinished"] = finished; backSmokeDetails["stackAfterFinish"] = active?.viewControllers.count ?? 0
          goBack()
          let recordedRoot = route == "recorded" && active?.topViewController === recorded
          backSmokeDetails["recordedRootIsolated"] = recordedRoot
          let rootMenu = NeoNavigationGesture.action(startY: Double(view.bounds.height) * 0.8,
            height: Double(view.bounds.height), canGoBack: canGoBack, tablet: false, horizontal: 100, vertical: 0) == .menu
          backSmokeDetails["rootLowerSwipeOpensMenu"] = rootMenu
          let search = NeoRecordedPage(shell: self, keyword: "サンプル")
          active?.pushViewController(search, animated: true)
          later(0.6) { [self] in
            settled { [self] in
              let searchOpened = route == "recorded" && canGoBack && active?.topViewController === search
              goBack()
              later(0.6) { [self] in
                settled { [self] in
                  let searchReturned = searchOpened && route == "recorded" && !canGoBack && active?.topViewController === recorded
                  backSmokeDetails["searchReturnedWithinTab"] = searchReturned
                  completion(cancelled && isolated && retainedDetail && finished && recordedRoot && rootMenu && searchReturned)
                }
              }
            }
          }
        }
      }
    }
  }
  private func runNavigationButtonChecks(_ recorded: NeoRecordedPage) async -> Bool {
    func waitForPage(_ list: NeoRecordedPage, _ page: Int) async -> Bool {
      for _ in 0..<60 {
        if list.smokeLoadSettled && list.smokeCurrentPage == page { return true }
        try? await Task.sleep(nanoseconds: 100_000_000)
      }
      backSmokeDetails["pageWaitFailure"] = ["expected": page, "actual": list.smokeCurrentPage,
        "requested": list.smokeRequestedPage, "settled": list.smokeLoadSettled,
        "root": list === recorded, "stack": active?.viewControllers.count ?? 0]
      return false
    }
    func settledNavigation() async {
      for _ in 0..<60 {
        if active?.transitionCoordinator == nil { return }
        try? await Task.sleep(nanoseconds: 100_000_000)
      }
    }
    await settledNavigation()
    guard await waitForPage(recorded, recorded.smokeRequestedPage) else { return false }
    recorded.smokePageSeven()
    guard await waitForPage(recorded, 7) else { return false }
    let oldInset = recorded.collection.contentInset
    recorded.collection.contentInset.bottom = 1000
    defer { recorded.collection.contentInset = oldInset }
    recorded.collection.setContentOffset(CGPoint(x: 0, y: 40), animated: false)
    let offset = recorded.collection.contentOffset
    openDetail(NeoRecordedPage.fixtures.records[0])
    await settledNavigation()
    selectDestination("recorded")
    await settledNavigation()
    let returned = active?.topViewController === recorded && recorded.smokeCurrentPage == 7 && recorded.collection.contentOffset == offset
    selectDestination("recorded")
    guard await waitForPage(recorded, 1) else { return false }
    let reset = active?.topViewController === recorded && recorded.collection.contentOffset.y == 0
    recorded.smokePageSeven()
    guard await waitForPage(recorded, 7) else { return false }
    showRoute("settings"); selectDestination("recorded")
    let acrossTabs = active?.topViewController === recorded && recorded.smokeCurrentPage == 7
    recorded.collection.setContentOffset(CGPoint(x: 0, y: 40), animated: false)
    let searchOffset = recorded.collection.contentOffset
    // A detail opened from a search must return to that same filtered list.
    let search = NeoRecordedPage(shell: self, keyword: "サンプル")
    active?.pushViewController(search, animated: false); view.layoutIfNeeded()
    await settledNavigation()
    guard await waitForPage(search, 1) else { return false }
    search.smokePageSeven()
    guard await waitForPage(search, 7) else { return false }
    openDetail(NeoRecordedPage.fixtures.records[0])
    await settledNavigation()
    selectDestination("recorded")
    await settledNavigation()
    let searchReturned = active?.topViewController === search && search.smokeCurrentPage == 7
    selectDestination("recorded")
    await settledNavigation()
    let searchReturnsOriginal = active?.topViewController === recorded && recorded.smokeCurrentPage == 7 && recorded.collection.contentOffset == searchOffset
    selectDestination("recorded")
    let searchReset = await waitForPage(recorded, 1)
    recorded.smokePageSeven()
    guard await waitForPage(recorded, 7) else { return false }
    let directSearch = NeoRecordedPage(shell: self, keyword: "サンプル")
    active?.pushViewController(directSearch, animated: false); view.layoutIfNeeded()
    await settledNavigation()
    guard await waitForPage(directSearch, 1) else { return false }
    selectDestination("recorded")
    await settledNavigation()
    let directReturn = active?.topViewController === recorded && recorded.smokeCurrentPage == 7
    selectDestination("recorded")
    let directReset = await waitForPage(recorded, 1)
    backSmokeDetails["navigationReturnsListPageAndOffset"] = returned
    backSmokeDetails["navigationSecondTapResetsPage"] = reset
    backSmokeDetails["navigationAcrossTabsPreservesPage"] = acrossTabs
    backSmokeDetails["navigationPreservesSearchList"] = searchReturned && searchReturnsOriginal && searchReset
    backSmokeDetails["searchReturnsOriginalPage"] = searchReturnsOriginal
    backSmokeDetails["searchWithoutDetailReturnsOriginalThenFirstPage"] = directReturn && directReset
    active?.popToRootViewController(animated: false); recorded.returnToFirstPage()
    _ = await waitForPage(recorded, 1)
    return returned && reset && acrossTabs && searchReturned && searchReturnsOriginal && searchReset && directReturn && directReset
  }
#endif
}
