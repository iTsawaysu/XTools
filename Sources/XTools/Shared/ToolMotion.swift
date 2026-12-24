import AppKit
import QuartzCore

enum ToolMotion {
    enum Duration {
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
        static let pageSinkEnter: TimeInterval = enter
        static let pageSinkExit: TimeInterval = exit
        static let pressDown: TimeInterval = 0.080
        static let hoverIn: TimeInterval = micro
        static let hoverOut: TimeInterval = micro
        static let rowStagger: TimeInterval = 0.030
        static let valueSwapDelay: TimeInterval = 0.060
        static let themeCrossfade: TimeInterval = base
        static let labelXfade: TimeInterval = quick
    }

    enum Distance {
        static let valueSwapRise: CGFloat = 8
        static let micro: CGFloat = 3
        static let small: CGFloat = 6
        static let base: CGFloat = 8
        static let medium: CGFloat = 12
        static let large: CGFloat = 18
        static let headerRise: CGFloat = 4
        static let pageSinkRise: CGFloat = 10
        static let pageRise: CGFloat = 4
    }

    enum Scale {
        static let modal: CGFloat = 0.98
        static let pressed: CGFloat = 0.98
        static let iconInserted: CGFloat = 0.98
        static let iconRemoved: CGFloat = 1.02
        static let pageArrivalSink: CGFloat = 0.995
        static let pageDepartureSink: CGFloat = 0.992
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
        static let exitControlPoints = (
            x1: 0.4,
            y1: 0.0,
            x2: 1.0,
            y2: 1.0
        )

        static let standardControlPoints = (
            x1: 0.2,
            y1: 0.0,
            x2: 0.0,
            y2: 1.0
        )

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
        static let duration: TimeInterval = 0.9
        static let washPeak: Double = 0.06
        static let peakFraction: Double = 0.13
        static let washCornerRadius: CGFloat = 2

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

        static func applySurfaceTransition(to layer: CALayer?, reduceMotion: Bool) {
            guard let layer, !reduceMotion, !systemReduceMotionEnabled else { return }
            let transition = CATransition()
            transition.type = .fade
            transition.duration = Duration.hoverIn
            transition.timingFunction = controlFeedback.timingFunction
            layer.add(transition, forKey: "surfaceFeedback")
        }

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

        static func favoriteBounce() -> CASpringAnimation {
            let spring = CASpringAnimation(keyPath: "transform.scale")
            spring.stiffness = 340
            spring.damping = 26.6
            spring.fromValue = Scale.iconInserted
            spring.toValue = 1
            spring.duration = spring.settlingDuration
            return spring
        }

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

        static func selectionSlide() -> CASpringAnimation {
            let spring = CASpringAnimation(keyPath: "position.y")
            spring.mass = 1
            spring.stiffness = 170
            spring.damping = 22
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
