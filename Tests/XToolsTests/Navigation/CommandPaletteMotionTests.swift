import Foundation
@testable import XTools
import Testing

@Suite(.serialized)
struct CommandPaletteMotionTests {
    @Test
    func visibilityGeometryIsAContinuousFunctionOfProgress() {
        var previous = CommandPaletteVisibilityGeometry.resolve(
            progress: 0,
            reduceMotion: false
        )
        for progress in stride(from: CGFloat(0.05), through: 1, by: 0.05) {
            let current = CommandPaletteVisibilityGeometry.resolve(
                progress: progress,
                reduceMotion: false
            )

            #expect(abs(current.opacity - Double(progress)) < 0.000_001)
            #expect(abs(current.offsetY - previous.offsetY) <= ToolMotion.PaletteMotion.riseDistance * 0.05 + 0.000_001)
            previous = current
        }

        #expect(previous.offsetY == 0)
    }

    @Test
    func reduceMotionKeepsOffsetFixedAndOpacityLinearAcrossAllProgress() {
        for progress in stride(from: CGFloat(0), through: 1, by: 0.05) {
            let geometry = CommandPaletteVisibilityGeometry.resolve(
                progress: progress,
                reduceMotion: true
            )

            #expect(geometry.offsetY == 0)
            #expect(geometry.opacity == Double(progress))
        }
    }

    @Test
    func paletteMotionTokensMatchWave2Prototype() {
        #expect(ToolMotion.PaletteMotion.riseDistance == 0)
        expectMotion(ToolMotion.AppKitPreset.paletteOpen, duration: ToolMotion.Duration.quick,
                     curve: ToolMotion.Curve.standardControlPoints)
        expectMotion(ToolMotion.AppKitPreset.paletteClose, duration: ToolMotion.Duration.exit,
                     curve: ToolMotion.Curve.standardControlPoints)
    }

    @Test
    func visibilityGeometryMatchesWave2Endpoints() {
        let start = CommandPaletteVisibilityGeometry.resolve(
            progress: 0,
            reduceMotion: false
        )
        let settled = CommandPaletteVisibilityGeometry.resolve(
            progress: 1,
            reduceMotion: false
        )

        #expect(start.offsetY == ToolMotion.PaletteMotion.riseDistance)
        #expect(start.opacity == 0)
        #expect(settled.offsetY == 0)
        #expect(settled.opacity == 1)

        for progress in stride(from: CGFloat(0.05), to: 1, by: 0.05) {
            let geometry = CommandPaletteVisibilityGeometry.resolve(
                progress: progress,
                reduceMotion: false
            )
            #expect(geometry.offsetY == 0)
            #expect(geometry.opacity > 0 && geometry.opacity < 1)
        }
    }

}
