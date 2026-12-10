import AppKit
@testable import XTools
import Testing

func expectMotion(_ motion: ToolMotion.AppKitMotion, duration: TimeInterval,
                  curve: (x1: Double, y1: Double, x2: Double, y2: Double)) {
    var start = [Float](repeating: 0, count: 2)
    var end = start
    motion.timingFunction.getControlPoint(at: 1, values: &start)
    motion.timingFunction.getControlPoint(at: 2, values: &end)
    #expect(motion.duration == duration)
    #expect(start == [Float(curve.x1), Float(curve.y1)])
    #expect(end == [Float(curve.x2), Float(curve.y2)])
}

struct ToolMotionTests {
    @Test func motionDurationTokensStayInWorkingUiRange() {
        #expect(ToolMotion.Duration.instant == 0)
        #expect(ToolMotion.Duration.base == 0.200)
        #expect(ToolMotion.Duration.enter == 0.260)
        #expect(ToolMotion.Duration.exit == 0.160)
        #expect(ToolMotion.Duration.loop == 1.200)
        #expect(ToolMotion.Duration.micro == 0.100)
        #expect(ToolMotion.Duration.quick == 0.140)
        #expect(ToolMotion.Duration.arrival == ToolMotion.Duration.enter)
        #expect(ToolMotion.Duration.fast == ToolMotion.Duration.base)
        #expect(ToolMotion.Duration.medium == ToolMotion.Duration.base)
        #expect(ToolMotion.Duration.pageSinkEnter == ToolMotion.Duration.enter)
        #expect(ToolMotion.Duration.pageSinkExit == ToolMotion.Duration.exit)
    }

    @Test func v9CurveAndPresetValuesStayPinned() {
        let standard = ToolMotion.Curve.standardControlPoints
        #expect(standard.x1 == 0.2)
        #expect(standard.y1 == 0.0)
        #expect(standard.x2 == 0.0)
        #expect(standard.y2 == 1.0)

        let enter = ToolMotion.Curve.enterControlPoints
        #expect(enter.x1 == 0.16)
        #expect(enter.y1 == 1.0)
        #expect(enter.x2 == 0.3)
        #expect(enter.y2 == 1.0)

        let exit = ToolMotion.Curve.exitControlPoints
        #expect(exit.x1 == 0.4)
        #expect(exit.y1 == 0.0)
        #expect(exit.x2 == 1.0)
        #expect(exit.y2 == 1.0)

        expectMotion(ToolMotion.AppKitPreset.pageEnter, duration: ToolMotion.Duration.enter,
                     curve: ToolMotion.Curve.enterControlPoints)
        expectMotion(ToolMotion.AppKitPreset.pageExit, duration: ToolMotion.Duration.exit,
                     curve: ToolMotion.Curve.exitControlPoints)
        #expect(ToolMotion.Distance.pageRise == 4)
        expectMotion(ToolMotion.AppKitPreset.toastEnter, duration: ToolMotion.Duration.base,
                     curve: ToolMotion.Curve.enterControlPoints)
        expectMotion(ToolMotion.AppKitPreset.toastExit, duration: ToolMotion.Duration.exit,
                     curve: ToolMotion.Curve.exitControlPoints)
        #expect(ToolMotion.CopyTick.out == 0.200)
        #expect(ToolMotion.CopyTick.draw == 0.200)
        #expect(ToolMotion.CopyTick.back == 0.140)
        let confirmation = ToolMotion.AppKitPreset.confirmation()
        let frequency = 2 * Double.pi / 0.34
        #expect(abs(confirmation.stiffness - frequency * frequency) < 0.0001)
        #expect(abs(confirmation.damping - 2 * 0.72 * frequency) < 0.0001)
        expectMotion(ToolMotion.AppKitPreset.favoriteReducedMotion, duration: ToolMotion.Duration.micro,
                     curve: ToolMotion.Curve.standardControlPoints)
    }

    @Test func pageArrivalStaysAHostOwnedWhitelistedPreset() {
        expectMotion(ToolMotion.AppKitPreset.pageEnter, duration: ToolMotion.Duration.pageSinkEnter,
                     curve: ToolMotion.Curve.enterControlPoints)
        expectMotion(ToolMotion.AppKitPreset.pageExit, duration: ToolMotion.Duration.pageSinkExit,
                     curve: ToolMotion.Curve.exitControlPoints)
        #expect(ToolMotion.Scale.pageArrivalSink == 0.995)
        #expect(ToolMotion.Scale.pageDepartureSink == 0.992)
        #expect(ToolMotion.Distance.pageSinkRise == 10)
    }

    @Test func motionGeometryTokensStayLightweight() {
        #expect(ToolMotion.Distance.base == 8)
        #expect(ToolMotion.Distance.large == 18)
        #expect(ToolMotion.Scale.modal == 0.98)
        #expect(ToolMotion.Scale.pressed == 0.98)
        #expect(ToolMotion.Scale.iconInserted == 0.98)
        #expect(ToolMotion.Scale.iconRemoved == 1.02)
    }

    @Test func orderedDirectionUsesSharedSmallDistance() {
        #expect(ToolMotion.OrderedDirection.backward.insertionOffsetX == -ToolMotion.Distance.small)
        #expect(ToolMotion.OrderedDirection.forward.insertionOffsetX == ToolMotion.Distance.small)
    }

    @Test func resultPresenceUsesAsymmetricProductiveTiming() {
        let exit = ToolMotion.Curve.exitControlPoints

        #expect(ToolMotion.ResultPresence.appearanceDuration == ToolMotion.Duration.base)
        #expect(ToolMotion.ResultPresence.exitDuration == ToolMotion.Duration.exit)
        #expect(exit.x1 == 0.4)
        #expect(exit.y1 == 0.0)
        #expect(exit.x2 == 1.0)
        #expect(exit.y2 == 1.0)
    }

    @Test func reduceMotionGateDisablesAnimatedLayout() {
        let motion = ToolMotion.AppKitPreset.shellResize
        #expect(ToolMotion.animation(motion, reduceMotion: true) == nil)
        #expect(ToolMotion.animation(motion, reduceMotion: false)?.duration == ToolMotion.Duration.base)
    }

    @Test func emptyStateArrivalIsOneTimeline() {
        #expect(ToolMotion.EmptyArrival.riseDistance == 4)
        expectMotion(ToolMotion.AppKitPreset.pageEnter, duration: ToolMotion.Duration.enter,
                     curve: ToolMotion.Curve.enterControlPoints)
    }

    @Test func legacyToolMetricsAnimationDurationsForwardToToolMotion() {
        #expect(ToolMetrics.Animation.fast == ToolMotion.Duration.micro)
        #expect(ToolMetrics.Animation.base == ToolMotion.Duration.quick)
    }

    @Test func appKitAccordionUsesTheSharedSmoothOutToken() {
        let motion = ToolMotion.AppKitPreset.accordion
        var first = [Float](repeating: 0, count: 2)
        var second = [Float](repeating: 0, count: 2)
        motion.timingFunction.getControlPoint(at: 1, values: &first)
        motion.timingFunction.getControlPoint(at: 2, values: &second)

        #expect(motion.duration == ToolMotion.Duration.base)
        #expect(first[0] == Float(ToolMotion.Curve.standardControlPoints.x1))
        #expect(first[1] == Float(ToolMotion.Curve.standardControlPoints.y1))
        #expect(second[0] == Float(ToolMotion.Curve.standardControlPoints.x2))
        #expect(second[1] == Float(ToolMotion.Curve.standardControlPoints.y2))
    }
}
