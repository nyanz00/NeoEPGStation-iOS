import UIKit

/// Keep the drawable at a stable logical size during pinches. Only its transform
/// changes, so captions and scrolling comments scale with the same video.
final class NeoMiniPlayer: UIView, UIGestureRecognizerDelegate {
  struct Placement {
    var right = true, bottom = true
    var width: CGFloat = 0
  }

  private(set) var placement: Placement
  private var area = CGRect.zero
  private var tucked = false
  private var moving = false
  private var origin = CGPoint.zero
  private var originalWidth: CGFloat = 0
  private var currentPlaying: Bool?
  private let surface = UIView()
  private let play = UIButton(type: .system), close = UIButton(type: .system)
  private let pip = UIButton(type: .system), handle = UIButton(type: .system)
  private let expand = UIButton(type: .custom)
  private let drag = UIPanGestureRecognizer()
  private let pinch = UIPinchGestureRecognizer()
  var onExpand: (() -> Void)?
  var onClose: (() -> Void)?
  var onToggle: (() -> Void)?
  var onPiP: (() -> Void)?
  private var maxWidth: CGFloat { max(1, min(area.width, area.height * 16 / 9, 640)) }
  private var minWidth: CGFloat { min(maxWidth, max(156, maxWidth * 0.5)) }
  private var dock: CGRect {
    let w = min(maxWidth, max(minWidth, placement.width == 0 ? maxWidth : placement.width))
    let h = w * 9 / 16
    return CGRect(x: placement.right ? area.maxX - w : area.minX,
                  y: placement.bottom ? area.maxY - h : area.minY, width: w, height: h)
  }
  private var duration: TimeInterval { UIAccessibility.isReduceMotionEnabled ? 0 : 0.24 }

  init(placement: Placement) {
    self.placement = placement
    super.init(frame: .zero)
    accessibilityIdentifier = "player-mini"
    layer.shadowOpacity = 0.38; layer.shadowRadius = 6; layer.shadowOffset = CGSize(width: 0, height: 2)
    surface.backgroundColor = .black; surface.clipsToBounds = true; surface.layer.cornerRadius = 12
    addSubview(surface)
    expand.accessibilityLabel = "通常プレイヤーに戻る"
    expand.addAction(UIAction { [weak self] _ in self?.onExpand?() }, for: .touchUpInside)
    surface.addSubview(expand)
    for button in [play, close, pip, handle] {
      button.tintColor = .white
      button.backgroundColor = UIColor.black.withAlphaComponent(0.62)
      button.layer.cornerRadius = 18
      button.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold), forImageIn: .normal)
      if button === handle { addSubview(button) } else { surface.addSubview(button) }
    }
    close.setImage(UIImage(systemName: "xmark"), for: .normal); close.accessibilityLabel = "再生を終了"
    pip.setImage(UIImage(systemName: "pip.enter"), for: .normal); pip.accessibilityLabel = "ピクチャインピクチャ"
    handle.accessibilityLabel = "ミニプレイヤーを戻す"; handle.isHidden = true
    play.addAction(UIAction { [weak self] _ in self?.onToggle?() }, for: .touchUpInside)
    close.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
    pip.addAction(UIAction { [weak self] _ in self?.onPiP?() }, for: .touchUpInside)
    handle.addAction(UIAction { [weak self] _ in self?.settle(tuck: false) }, for: .touchUpInside)
    drag.maximumNumberOfTouches = 1
    drag.addTarget(self, action: #selector(moveWindow(_:)))
    pinch.addTarget(self, action: #selector(resize(_:)))
    for gesture in [drag, pinch] { gesture.delegate = self; addGestureRecognizer(gesture) }
  }
  required init?(coder: NSCoder) { fatalError() }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    if gestureRecognizer === pinch { return !tucked }
    guard let target = touch.view else { return false }
    return target.isDescendant(of: handle) || target.isDescendant(of: expand) || target === surface
  }

  func update(playing: Bool, systemPiP: Bool, possible: Bool) {
    if currentPlaying != playing {
      currentPlaying = playing
      play.setImage(UIImage(systemName: playing ? "pause.fill" : "play.fill"), for: .normal)
      play.accessibilityLabel = playing ? "一時停止" : "再生"
    }
    pip.isHidden = !possible
    // Leave the source in the window for the sample-buffer PiP compositor.
    if isUserInteractionEnabled { alpha = systemPiP ? 0 : 1 }
  }

  private weak var movie: UIView?
  func attach(_ view: UIView) {
    movie = view
    view.isUserInteractionEnabled = false
    view.autoresizingMask = []
    view.bounds = CGRect(x: 0, y: 0, width: 640, height: 360)
    surface.insertSubview(view, at: 0)
    view.setNeedsLayout(); view.layoutIfNeeded()
    setNeedsLayout(); layoutIfNeeded()
  }
  func detach() {
    movie?.removeFromSuperview()
    movie?.transform = .identity
    movie?.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    movie?.isUserInteractionEnabled = true
    movie = nil
    removeFromSuperview()
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    surface.frame = bounds
    expand.frame = bounds
    movie?.center = CGPoint(x: bounds.midX, y: bounds.midY)
    let scale = min(bounds.width / 640, bounds.height / 360)
    movie?.transform = CGAffineTransform(scaleX: scale, y: scale)
    play.frame = CGRect(x: 5, y: 5, width: 36, height: 36)
    close.frame = CGRect(x: bounds.width - 41, y: 5, width: 36, height: 36)
    pip.frame = CGRect(x: bounds.width - 41, y: bounds.height - 41, width: 36, height: 36)
    handle.frame = CGRect(x: placement.right ? 0 : bounds.width - 36, y: bounds.midY - 28, width: 36, height: 56)
  }

  func fit(in region: CGRect) {
    guard region.width > 0, region.height > 0, area != region else { return }
    area = region
    if !moving { frame = destination }
  }
  private var destination: CGRect {
    var target = dock
    if tucked { target.origin.x = placement.right ? area.maxX - 36 : area.minX + 36 - target.width }
    return target
  }
  private func settle(tuck: Bool) {
    moving = false; tucked = tuck
    handle.isHidden = !tuck
    surface.accessibilityElementsHidden = tuck
    handle.setImage(UIImage(systemName: placement.right ? "chevron.left" : "chevron.right"), for: .normal)
    UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction]) {
      self.frame = self.destination
      self.surface.alpha = tuck ? 0 : 1
      self.layoutIfNeeded()
    }
  }
  func shrink(from rect: CGRect) {
    guard rect.width > 0 && rect.height > 0 else { return }
    frame = rect; layoutIfNeeded()
    settle(tuck: false)
  }
  func grow(to rect: CGRect, completion: @escaping () -> Void) {
    isUserInteractionEnabled = false
    moving = true
    UIView.animate(withDuration: duration, animations: {
      self.frame = rect
      self.surface.layer.cornerRadius = 0
      [self.play, self.pip, self.close].forEach { $0.alpha = 0 }
      self.layoutIfNeeded()
    }) { _ in completion() }
  }
  func cancelGrowth() {
    isUserInteractionEnabled = true
    surface.layer.cornerRadius = 12
    [play, pip, close].forEach { $0.alpha = 1 }
    settle(tuck: false)
  }
  @objc private func moveWindow(_ pan: UIPanGestureRecognizer) {
    let delta = pan.translation(in: superview), speed = pan.velocity(in: superview)
    switch pan.state {
    case .began:
      moving = true; origin = center
    case .changed:
      center = CGPoint(x: origin.x + (tucked ? 0 : delta.x), y: origin.y + delta.y)
    case .ended:
      let side = abs(delta.x) > abs(delta.y)
      let outside = frame.maxY > area.maxY + min(55, bounds.height * 0.4)
      if !tucked && !side && outside && delta.y > 50 && speed.y >= 0 {
        isUserInteractionEnabled = false
        UIView.animate(withDuration: duration, animations: {
          self.center.y += self.bounds.height; self.alpha = 0
        }) { _ in self.onClose?() }
        return
      }
      placement.bottom = center.y + speed.y * 0.12 > area.midY
      let outward = delta.x > 0 ? frame.maxX - area.maxX : area.minX - frame.minX
      if !tucked { placement.right = center.x + speed.x * 0.12 > area.midX }
      let hide = side && outward > min(56, bounds.width * 0.25) && abs(delta.x) > 36
      let reveal = side && (placement.right ? -delta.x : delta.x) > 24
      settle(tuck: tucked ? !reveal : hide)
    case .failed, .cancelled: settle(tuck: tucked)
    default: break
    }
  }
#if targetEnvironment(simulator)
  func smokeControls() -> Bool {
    let initial = frame
    placement.width = minWidth; placement.right = false; placement.bottom = false
    UIView.performWithoutAnimation { settle(tuck: true) }
    let stored = !handle.isHidden && surface.alpha == 0
    UIView.performWithoutAnimation { handle.sendActions(for: .touchUpInside) }
    let restored = handle.isHidden && surface.alpha == 1 && frame.width < initial.width
      && abs(frame.minX - area.minX) < 1 && abs(frame.minY - area.minY) < 1
    let playing = currentPlaying == true
    play.sendActions(for: .touchUpInside)
    let paused = currentPlaying == false
    play.sendActions(for: .touchUpInside)
    return stored && restored && playing && paused && currentPlaying == true
  }
  func smokeExpand() { expand.sendActions(for: .touchUpInside) }
  func smokeClose() { close.sendActions(for: .touchUpInside) }
#endif
  @objc private func resize(_ gesture: UIPinchGestureRecognizer) {
    switch gesture.state {
    case .began: moving = true; originalWidth = bounds.width
    case .changed:
      placement.width = min(maxWidth, max(minWidth, originalWidth * gesture.scale))
      frame = dock
    case .cancelled, .failed: placement.width = originalWidth; settle(tuck: false)
    case .ended: settle(tuck: false)
    default: break
    }
  }
}
