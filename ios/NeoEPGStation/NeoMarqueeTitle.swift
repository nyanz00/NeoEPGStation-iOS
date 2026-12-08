import UIKit

// Animate only overflowing, visible titles. Updating force/progress does not
// restart the text; reuse and width changes invalidate the old animation.
final class NeoMarqueeTitle: UIView {
  private let label = NeoStyle.label(size:16,bold:true)
  private static let animationKey = "title.marquee"
  private var measuredSize: CGSize?
  private var activeObserver: NSObjectProtocol?
  var fixedTravelDuration: TimeInterval? {
    didSet { if oldValue != fixedTravelDuration { invalidateMarquee() } }
  }
  private(set) var animationGeneration = 0
  var text: String? {
    get { label.text }
    set {
      guard label.text != newValue else { return }
      label.text = newValue
      accessibilityLabel = newValue
      invalidateMarquee()
    }
  }
  var font: UIFont {
    get { label.font }
    set {
      guard label.font != newValue else { return }
      label.font = newValue
      invalidateMarquee()
    }
  }
  var textColor: UIColor {
    get { label.textColor }
    set { label.textColor = newValue }
  }
  var allowsAnimation = true {
    didSet { if oldValue != allowsAnimation { invalidateMarquee() } }
  }
  override init(frame: CGRect) {
    super.init(frame:frame); clipsToBounds = true; isUserInteractionEnabled = false; addSubview(label)
    label.lineBreakMode = .byClipping
    activeObserver = NotificationCenter.default.addObserver(forName:UIApplication.didBecomeActiveNotification,object:nil,queue:.main) { [weak self] _ in
      guard let self, self.window != nil, self.allowsAnimation else { return }
      self.invalidateMarquee()
    }
  }
  deinit { if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) } }
  required init?(coder: NSCoder) { fatalError() }
  override func didMoveToWindow() {
    super.didMoveToWindow()
    invalidateMarquee()
  }
  private func invalidateMarquee() {
    label.layer.removeAnimation(forKey: Self.animationKey)
    measuredSize = nil
    setNeedsLayout()
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    guard measuredSize != bounds.size else { return }
    measuredSize = bounds.size
    label.layer.removeAnimation(forKey: Self.animationKey)
    let width = ceil(label.intrinsicContentSize.width)
    label.frame = CGRect(x:0,y:0,width:max(bounds.width,width),height:bounds.height)
    guard allowsAnimation, window != nil, width > bounds.width, bounds.width > 0, !UIAccessibility.isReduceMotionEnabled else { return }
    let distance = width - bounds.width
    let travel = fixedTravelDuration ?? Double(distance / 28)
    let duration = travel + 3
    let animation = CAKeyframeAnimation(keyPath:"transform.translation.x")
    animation.values = [0,0,-distance,-distance]
    animation.keyTimes = [0,NSNumber(value:1.5/duration),NSNumber(value:(1.5+travel)/duration),1]
    animation.duration = duration; animation.repeatCount = .infinity; animation.calculationMode = .linear
    // Repeating jumps from the end back to x=0 without reversing.
    label.layer.add(animation,forKey:Self.animationKey)
    animationGeneration += 1
  }
  var scrolling: Bool { label.layer.animation(forKey:Self.animationKey) != nil }
#if targetEnvironment(simulator)
  func smokeInterrupt() { label.layer.removeAnimation(forKey:Self.animationKey) }
  var smokeOneWay: Bool {
    guard let values = (label.layer.animation(forKey:Self.animationKey) as? CAKeyframeAnimation)?.values as? [NSNumber], values.count > 2 else { return false }
    return zip(values,values.dropFirst()).allSatisfy { $0.doubleValue >= $1.doubleValue } && values.last!.doubleValue < 0
  }
#endif
}

