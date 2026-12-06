import QuartzCore
import SwiftUI

#if canImport(AppKit)
  import AppKit

  private typealias PlatformView = NSView
  private typealias PlatformHostingController = NSHostingController
#else
  import UIKit

  private typealias PlatformView = UIView
  private typealias PlatformHostingController = UIHostingController
#endif

/// Shared by the Mac app and Supacode Remote (iOS): compiled into both targets.
extension View {
  @MainActor
  func shimmer(isActive: Bool) -> some View {
    Shimmer(isActive: isActive, label: self)
  }
}

private struct Shimmer<Label: View>: View {
  let isActive: Bool
  let label: Label
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if isActive, !reduceMotion {
      ShimmerHost(label: label).accessibilityRepresentation { label }
    } else {
      label
    }
  }
}

#if canImport(AppKit)
  /// SwiftUI interpolates its own animations on the main thread every frame, and renders an
  /// AppKit view inside `.mask` from its model layer, so a sweep only stays off the main thread
  /// as a Core Animation mask on a layer that owns the label (#951).
  private struct ShimmerHost<Label: View>: NSViewRepresentable {
    typealias NSViewType = ShimmerHostView<EnvironmentForwarded<Label>>

    let label: Label

    func makeNSView(context: Context) -> NSViewType {
      ShimmerHostView(rootView: EnvironmentForwarded(label: label, environment: context.environment))
    }

    func updateNSView(_ nsView: NSViewType, context: Context) {
      nsView.update(rootView: EnvironmentForwarded(label: label, environment: context.environment))
      nsView.isRightToLeft = context.environment.layoutDirection == .rightToLeft
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSViewType, context: Context) -> CGSize? {
      nsView.sizeThatFits(proposal)
    }
  }
#else
  private struct ShimmerHost<Label: View>: UIViewRepresentable {
    typealias UIViewType = ShimmerHostView<EnvironmentForwarded<Label>>

    let label: Label

    func makeUIView(context: Context) -> UIViewType {
      ShimmerHostView(rootView: EnvironmentForwarded(label: label, environment: context.environment))
    }

    func updateUIView(_ uiView: UIViewType, context: Context) {
      uiView.update(rootView: EnvironmentForwarded(label: label, environment: context.environment))
      uiView.isRightToLeft = context.environment.layoutDirection == .rightToLeft
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIViewType, context: Context) -> CGSize? {
      uiView.sizeThatFits(proposal)
    }
  }
#endif

private struct EnvironmentForwarded<Label: View>: View {
  let label: Label
  let environment: EnvironmentValues

  var body: some View {
    label.environment(\.self, environment)
  }
}

private final class ShimmerHostView<Content: View>: PlatformView {
  private let hosting: PlatformHostingController<Content>
  var isRightToLeft = false {
    didSet {
      guard oldValue != isRightToLeft else { return }
      restartSweep()
    }
  }
  private let band = CAGradientLayer()
  private let bandSize: CGFloat = 0.3
  private let trackScale: CGFloat = 3
  private let sweepDelay: CFTimeInterval = 0.25
  private let sweepDuration: CFTimeInterval = 1.5
  private var sweptSize: CGSize = .zero

  init(rootView: Content) {
    hosting = PlatformHostingController(rootView: rootView)
    hosting.sizingOptions = []
    super.init(frame: .zero)
    #if canImport(AppKit)
      wantsLayer = true
    #else
      // Touches fall through to the row; the hosting view is opaque by default.
      isUserInteractionEnabled = false
      hosting.view.backgroundColor = .clear
      hosting.safeAreaRegions = []
      // `accessibilityRepresentation` already exposes the label once.
      hosting.view.accessibilityElementsHidden = true
    #endif
    addSubview(hosting.view)
    let half = bandSize / (2 * trackScale)
    let dim = CGColor(gray: 0, alpha: 0.6)
    band.colors = [dim, dim, CGColor(gray: 0, alpha: 1), dim, dim]
    band.locations = [0, 0.5 - half, 0.5, 0.5 + half, 1].map { NSNumber(value: Double($0)) }
    let mask = CALayer()
    mask.addSublayer(band)
    hostLayer?.mask = mask
  }

  private var hostLayer: CALayer? { layer }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  nonisolated deinit {}

  #if canImport(AppKit)
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      movedToWindow()
    }

    override func layout() {
      super.layout()
      layoutHosting()
    }
  #else
    override func didMoveToWindow() {
      super.didMoveToWindow()
      movedToWindow()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      layoutHosting()
    }
  #endif

  func update(rootView: Content) {
    hosting.rootView = rootView
  }

  func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize {
    hosting.sizeThatFits(in: CGSize(width: proposal.width ?? .infinity, height: proposal.height ?? .infinity))
  }

  private func movedToWindow() {
    guard window != nil, band.animation(forKey: "shimmer") == nil else { return }
    restartSweep()
  }

  private func layoutHosting() {
    hosting.view.frame = bounds
    guard bounds.size != sweptSize else { return }
    sweptSize = bounds.size
    restartSweep()
  }

  private func restartSweep() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    hostLayer?.mask?.frame = bounds
    band.startPoint = CGPoint(x: isRightToLeft ? 1 : 0, y: 0)
    band.endPoint = CGPoint(x: isRightToLeft ? 0 : 1, y: 1)
    band.bounds = CGRect(
      origin: .zero, size: CGSize(width: bounds.width * trackScale, height: bounds.height * trackScale))
    band.position = CGPoint(x: bounds.midX, y: bounds.midY)
    CATransaction.commit()
    let travelX = bounds.width * (1 + bandSize) / 2 * (isRightToLeft ? -1 : 1)
    let travelY = bounds.height * (1 + bandSize) / 2
    let start = Self.value(CGSize(width: -travelX, height: -travelY))
    let sweep = CAKeyframeAnimation(keyPath: "transform.translation")
    sweep.values = [start, start, Self.value(CGSize(width: travelX, height: travelY))]
    sweep.keyTimes = [0, NSNumber(value: sweepDelay / (sweepDelay + sweepDuration)), 1]
    sweep.duration = sweepDelay + sweepDuration
    sweep.repeatCount = .infinity
    let now = band.convertTime(CACurrentMediaTime(), from: nil)
    sweep.beginTime = now - now.truncatingRemainder(dividingBy: sweep.duration)
    sweep.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
    #if !canImport(AppKit)
      // iOS strips layer animations when the app backgrounds; keep the sweep attached.
      sweep.isRemovedOnCompletion = false
    #endif
    band.add(sweep, forKey: "shimmer")
  }

  private static func value(_ size: CGSize) -> NSValue {
    #if canImport(AppKit)
      NSValue(size: size)
    #else
      NSValue(cgSize: size)
    #endif
  }
}
