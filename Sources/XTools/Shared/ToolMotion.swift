import AppKit
import QuartzCore

/// Shared motion vocabulary for the macOS tool UI.
///
/// Motion stays intentionally lightweight: tokens describe state feedback,
/// panel reveal, modal reveal, and icon/text swaps without changing workspace
/// ownership, scroll behavior, or split/focus semantics.
enum ToolMotion {
    enum Duration {
        /// v9 canonical vocabulary. `instant` means an explicit no-animation
        /// transaction, not a zero-length curve.
        static let instant: TimeInterval = 0
        static let micro: TimeInterval = 0.100
        static let quick: TimeInterval = 0.140
        static let base: TimeInterval = 0.200
        static let enter: TimeInterval = 0.260
        static let exit: TimeInterval = 0.160
        static let loop: TimeInterval = 1.200
        static let arrival: TimeInterval = enter
        static let fast: TimeInterval = base
        static let medium: TimeInterval = base
        /// 01 景深沉降 (PAGE-TRANSITIONS t-1): incoming page settles over
        /// 260ms on enter curve.
        static let pageSinkEnter: TimeInterval = enter
        /// Outgoing page leaves on the v9 exit beat.
        static let pageSinkExit: TimeInterval = exit
        /// Press-down response: immediate tactile feedback.
        static let pressDown: TimeInterval = 0.080
        /// Hover transition: shared across all buttons and interactive rows.
        static let hoverIn: TimeInterval = micro
        static let hoverOut: TimeInterval = micro
        static let outputBreathDelay: TimeInterval = 0.08
        static let outputBreathHalfArc: TimeInterval = base
        static let errorTintIn: TimeInterval = base
        static let errorTintOut: TimeInterval = micro
        static let errorTintDelay: TimeInterval = 0.08
        /// Stagger interval for generated row list entries.
        static let rowStagger: TimeInterval = 0.030
        /// Subtle delay for secondary readout value hand-off.
        static let valueSwapDelay: TimeInterval = 0.060
        /// Theme crossfade envelope.
        static let themeCrossfade: TimeInterval = base
        /// Segmented-control active-label cross-fade.
        static let labelXfade: TimeInterval = quick
    }

    enum Distance {
        /// Hero readout hand-off clears the glyph height: at display sizes a
        /// 3pt shift still lets old/new strings sit on top of each other.
        static let valueSwapRise: CGFloat = 8
        static let micro: CGFloat = 3
        static let small: CGFloat = 6
        static let base: CGFloat = 8
        static let medium: CGFloat = 12
        static let large: CGFloat = 18
        /// Page-header arrival rise: one whole-header fade/4pt move.
        static let headerRise: CGFloat = 4
        /// 01 景深沉降: incoming page rises 10pt while settling (prototype
        /// translateY(10px)).
        static let pageSinkRise: CGFloat = 10
        /// v9 page arrival: one whole-page fade with a 4pt rise; no scale.
        static let pageRise: CGFloat = 4
    }

    enum Scale {
        static let modal: CGFloat = 0.98
        static let pressed: CGFloat = 0.98
        static let iconInserted: CGFloat = 0.98
        static let iconRemoved: CGFloat = 1.02
        /// Page-arrival depth: incoming tool pages settle from 99.5% scale.
        static let pageArrivalSink: CGFloat = 0.995
        /// 01 景深沉降: outgoing pages sink to 99.2% while fading — depth on
        /// the exit without a readable zoom.
        static let pageDepartureSink: CGFloat = 0.992
        /// Image-result reveal: incoming frames settle from 98.5% — a barely
        /// readable depth cue, not a zoom.
        static let imageReveal: CGFloat = 0.99
    }

    enum ResultPresence {
        static let appearanceDuration = Duration.base
        static let exitDuration = Duration.exit
    }

    enum OrderedDirection {
        case backward
        case forward

        var insertionOffsetX: CGFloat {
            switch self {
            case .backward: -Distance.small
            case .forward: Distance.small
            }
        }
    }

    enum Curve {
        /// v9 exit curve: content leaves quickly and accelerates away.
        static let exitControlPoints = (
            x1: 0.4,
            y1: 0.0,
            x2: 1.0,
            y2: 1.0
        )

        /// v9 standard curve: the only state/color/position/reorder curve.
        static let standardControlPoints = (
            x1: 0.2,
            y1: 0.0,
            x2: 0.0,
            y2: 1.0
        )

        /// v9 enter curve: arrivals only.
        static let enterControlPoints = (
            x1: 0.16,
            y1: 1.0,
            x2: 0.3,
            y2: 1.0
        )

    }

    enum EmptyArrival {
        static let riseDistance: CGFloat = 4
    }

    enum PaletteMotion {
        static let riseDistance: CGFloat = 0
    }

    enum CopyTick {
        static let out: TimeInterval = 0.200
        static let draw: TimeInterval = 0.200
        static let back: TimeInterval = 0.140
        static let hold: TimeInterval = 1.2
    }

    enum SegmentedCursor {
        static let stretchPeak: CGFloat = 1.10
    }

    enum LocatingWash {
        /// Total wash arc, redone to the GitHub line-fade profile: quick
        /// attack then a long readable decay (was 360ms, which read as a
        /// flash slab).
        static let duration: TimeInterval = 0.9
        /// Peak wash opacity — accent at 6%, restrained (was 10%).
        static let washPeak: Double = 0.06
        /// Peak position across the arc: ≈120ms attack, ≈780ms decay.
        static let peakFraction: Double = 0.13
        /// Wash corner radius.
        static let washCornerRadius: CGFloat = 2

        /// The single-arc opacity keyframe for AppKit-hosted wash surfaces
        /// (control points come from the shared curve tokens; callers pass
        /// their peak, the wash passes `washPeak`).
        static func opacityKeyframe(peak: Double) -> CAKeyframeAnimation {
            let smooth = Curve.standardControlPoints
            let exit = Curve.exitControlPoints
            let arc = CAKeyframeAnimation(keyPath: "opacity")
            arc.values = [0.0, peak, 0.0]
            arc.keyTimes = [0.0, NSNumber(value: peakFraction), 1.0]
            arc.duration = duration
            arc.timingFunctions = [
                CAMediaTimingFunction(
                    controlPoints: Float(smooth.x1),
                    Float(smooth.y1),
                    Float(smooth.x2),
                    Float(smooth.y2)
                ),
                CAMediaTimingFunction(
                    controlPoints: Float(exit.x1),
                    Float(exit.y1),
                    Float(exit.x2),
                    Float(exit.y2)
                )
            ]
            arc.isRemovedOnCompletion = true
            return arc
        }
    }

    struct AppKitMotion {
        let duration: TimeInterval
        let timingFunction: CAMediaTimingFunction

        @MainActor
        func animate(_ changes: () -> Void, completion: (@MainActor @Sendable () -> Void)? = nil) {
            NSAnimationContext.beginGrouping()
            defer { NSAnimationContext.endGrouping() }
            let context = NSAnimationContext.current
            context.duration = duration
            context.timingFunction = timingFunction
            if let completion {
                context.completionHandler = { Task { @MainActor in completion() } }
            }
            changes()
        }
    }

    enum AppKitPreset {
        private static func motion(
            _ duration: TimeInterval,
            _ curve: (x1: Double, y1: Double, x2: Double, y2: Double)
        ) -> AppKitMotion {
            AppKitMotion(duration: duration, timingFunction: CAMediaTimingFunction(
                controlPoints: Float(curve.x1), Float(curve.y1), Float(curve.x2), Float(curve.y2)
            ))
        }

        static func paneHover(_ hovered: Bool) -> AppKitMotion {
            motion(hovered ? Duration.hoverIn : Duration.hoverOut, Curve.standardControlPoints)
        }

        static var controlFeedback: AppKitMotion { motion(Duration.micro, Curve.standardControlPoints) }
        static var imageReveal: AppKitMotion { motion(Duration.base, Curve.enterControlPoints) }
        static var paletteOpen: AppKitMotion { motion(Duration.quick, Curve.standardControlPoints) }
        static var paletteClose: AppKitMotion { motion(Duration.exit, Curve.standardControlPoints) }
        static var pageEnter: AppKitMotion { motion(Duration.enter, Curve.enterControlPoints) }
        static var pageExit: AppKitMotion { motion(Duration.exit, Curve.exitControlPoints) }
        static var segmentedCursor: AppKitMotion { motion(Duration.base, Curve.standardControlPoints) }
        static var toastEnter: AppKitMotion { motion(Duration.base, Curve.enterControlPoints) }
        static var toastExit: AppKitMotion { motion(Duration.exit, Curve.exitControlPoints) }

        static var shellResize: AppKitMotion { motion(Duration.base, Curve.standardControlPoints) }
        static var accordion: AppKitMotion { motion(Duration.base, Curve.standardControlPoints) }
        static var favoriteReorder: AppKitMotion { motion(Duration.base, Curve.standardControlPoints) }
        static var favoriteReducedMotion: AppKitMotion { motion(Duration.micro, Curve.standardControlPoints) }
        static var favoriteToggle: AppKitMotion { motion(Duration.base, Curve.standardControlPoints) }

        static func applyErrorTint(to layer: CALayer, color: CGColor, active: Bool, animated: Bool) {
            layer.borderColor = color
        }

        /// 统一的控件悬停/状态切换微过渡，让按钮和行背景平滑切换而非瞬切。
        static func applySurfaceTransition(to layer: CALayer?, reduceMotion: Bool) {
            guard let layer, !reduceMotion, !systemReduceMotionEnabled else { return }
            let transition = CATransition()
            transition.type = .fade
            transition.duration = Duration.hoverIn
            transition.timingFunction = controlFeedback.timingFunction
            layer.add(transition, forKey: "surfaceFeedback")
        }

        /// 统一的按钮按下微缩手感：按下 80ms 缩至 0.98，松开 100ms 弹回 1.0。
        /// Reduce Motion 开启时跳过几何缩放，仅保留底色反馈。
        @MainActor
        static func applyPressScale(to view: NSView, pressed: Bool, reduceMotion: Bool) {
            view.wantsLayer = true
            guard let layer = view.layer else { return }
            if reduceMotion || systemReduceMotionEnabled {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.removeAnimation(forKey: "pressScale")
                layer.transform = CATransform3DIdentity
                CATransaction.commit()
                return
            }
            let target: CGFloat = pressed ? Scale.pressed : 1
            let bounds = layer.bounds
            guard bounds.width > 0, bounds.height > 0 else { return }
            let centerTransform: CATransform3D = pressed
                ? {
                    var t = CATransform3DIdentity
                    t = CATransform3DTranslate(t, bounds.midX, bounds.midY, 0)
                    t = CATransform3DScale(t, target, target, 1)
                    t = CATransform3DTranslate(t, -bounds.midX, -bounds.midY, 0)
                    return t
                }()
                : CATransform3DIdentity
            let current = layer.presentation()?.transform ?? layer.transform
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = centerTransform
            CATransaction.commit()
            let anim = CABasicAnimation(keyPath: "transform")
            anim.fromValue = NSValue(caTransform3D: current)
            anim.toValue = NSValue(caTransform3D: centerTransform)
            anim.duration = pressed ? Duration.pressDown : Duration.micro
            anim.timingFunction = controlFeedback.timingFunction
            layer.add(anim, forKey: "pressScale")
        }

        /// 收藏星标切换时的轻快回弹，统一图标反馈弹性。
        static func favoriteBounce() -> CASpringAnimation {
            let spring = CASpringAnimation(keyPath: "transform.scale")
            spring.stiffness = 340
            spring.damping = 26.6
            spring.fromValue = Scale.iconInserted
            spring.toValue = 1
            spring.duration = spring.settlingDuration
            return spring
        }

        /// 统一的列表行依次入场动画，供生成器结果等动态列表共用。
        @MainActor
        static func applyRowReveal(to view: NSView, index: Int, reduceMotion: Bool) {
            guard !reduceMotion, !systemReduceMotionEnabled else { return }
            view.wantsLayer = true
            guard let layer = view.layer else { return }
            let delay = Double(min(index, 6)) * Duration.rowStagger
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            let rise = CABasicAnimation(keyPath: "transform.translation.y")
            rise.fromValue = 2
            rise.toValue = 0
            let group = CAAnimationGroup()
            group.animations = [fade, rise]
            group.duration = Duration.base
            group.beginTime = CACurrentMediaTime() + delay
            group.fillMode = .backwards
            group.timingFunction = pageEnter.timingFunction
            layer.add(group, forKey: "rowReveal")
        }

        /// 与原确认图标的弹性响应、阻尼比一致，仅作用于图标。
        static func confirmation() -> CASpringAnimation {
            let spring = CASpringAnimation(keyPath: "transform.scale")
            let frequency = 2 * Double.pi / 0.34
            spring.mass = 1
            spring.stiffness = frequency * frequency
            spring.damping = 2 * 0.72 * frequency
            spring.fromValue = Scale.iconInserted
            spring.toValue = 1
            spring.duration = spring.settlingDuration
            return spring
        }

        /// Sliding spring for the sidebar selection chrome. Replicates the
        /// prototype's hand-integrated rail spring exactly (transition-lab
        /// PHYS.spring { s: 170, d: 22 }, mass 1): ωn ≈ 13.0 rad/s, ζ ≈ 0.84 —
        /// slow, soft, and inertial, which is the "settles like liquid" feel
        /// the prototype's rail has. Deliberately NOT the 0.3/0.85
        /// `gentleSpring` family: that one reads snappy here, not silky.
        /// CoreAnimation integrates the spring off the main thread, which beats
        /// the prototype's rAF loop on frame budget; the one trade is that an
        /// interrupted slide restarts from its presentation position with zero
        /// velocity (CASpringAnimation cannot inject the in-flight velocity the
        /// prototype carried over on retarget).
        static func selectionSlide() -> CASpringAnimation {
            let spring = CASpringAnimation(keyPath: "position.y")
            spring.mass = 1
            spring.stiffness = 170
            spring.damping = 22
            // settlingDuration self-reports short: at that timestamp the spring
            // can still be a few pixels from rest on long jumps, and CASpring
            // hard-cuts to the model value when the animation ends — the
            // "slams to a stop" feel. The +0.12s tail lets the arc settle to
            // sub-pixel residual before the cut, restoring the prototype's
            // liquid landing (its rAF loop ran until |Δ| < 0.05px).
            spring.duration = spring.settlingDuration + 0.12
            return spring
        }
    }

    static var systemReduceMotionEnabled: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static func animation(_ motion: AppKitMotion, reduceMotion: Bool) -> AppKitMotion? {
        reduceMotion ? nil : motion
    }
}
