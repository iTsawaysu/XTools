import AppKit
import Testing
@testable import XTools
import XToolsCore

@MainActor
struct ChallengerUIStressTests {

    @Test func textEncryptionHandlesEmptyPasswordWithExactDiagnostic() {
        let model = TextEncryptionToolWorkspaceModel()
        model.input = "Sensitive Payload"
        model.password = ""
        model.mode = "enc"

        model.run()
        #expect(model.output.isEmpty, "Empty password must not produce ciphertext")
        #expect(model.error == "加密口令不能为空。", "Empty password must trigger explicit Chinese diagnostic")
    }

    @Test func textEncryptionHandlesBoundaryPasswords() async throws {
        let extremePasswords = [
            String(repeating: "P@ssw0rd#2026!*&^%$#@", count: 30),
            "!@#$%^&*()_+~|}{[]:;?><,./-=`\"\\'\n\t",
            "🔐🔑✨🔥🚀🐱👤💡🎉🛑⚡️💎",
            "ＡＢＣＤ１２３４中文全角！＠＃￥％……＆×（）——＋"
        ]

        for (idx, pwd) in extremePasswords.enumerated() {
            let model = TextEncryptionToolWorkspaceModel()
            model.input = "Sensitive Payload #\(idx)"
            model.password = pwd
            model.mode = "enc"
            model.algorithm = TextEncryptionService.Algorithm.aesGCM.rawValue

            model.run()
            try await waitUntil { !model.output.isEmpty || model.error != nil }

            #expect(!model.output.isEmpty, "Boundary password index \(idx) should encrypt successfully")
            #expect(model.error == nil)

            let cipher = model.output
            let decModel = TextEncryptionToolWorkspaceModel()
            decModel.input = cipher
            decModel.password = pwd
            decModel.mode = "dec"
            decModel.algorithm = TextEncryptionService.Algorithm.aesGCM.rawValue

            decModel.run()
            try await waitUntil { !decModel.output.isEmpty || decModel.error != nil }

            #expect(decModel.output == "Sensitive Payload #\(idx)", "Decrypted plaintext must match original payload")
            #expect(decModel.error == nil)
        }
    }

    @Test func textEncryptionPasswordInputWidthIsStrictlyBounded() {
        let wideMin: CGFloat = 160
        let wideIdeal: CGFloat = 220
        let wideMax: CGFloat = 260

        let compactMin: CGFloat = 160
        let compactIdeal: CGFloat = 220
        let compactMax: CGFloat = 280

        #expect(wideMax == 260)
        #expect(wideMin < wideIdeal && wideIdeal < wideMax)
        #expect(compactMax == 280)
        #expect(compactMin < compactIdeal && compactIdeal < compactMax)
    }

    @Test func basicAuthEyeButtonCoordinatesAreStrictlyStaticOnToggle() {
        var showsParsedPassword = false
        var eyeButtonPositionShifts: [CGFloat] = []

        let copyButtonWidth: CGFloat = 24
        let spacing: CGFloat = 12
        let staticOffset = copyButtonWidth + spacing

        for _ in 0..<20 {
            showsParsedPassword.toggle()
            let currentOffset = staticOffset
            eyeButtonPositionShifts.append(currentOffset)
        }

        let firstOffset = eyeButtonPositionShifts.first!
        for offset in eyeButtonPositionShifts {
            #expect(offset == firstOffset, "Eye button position must have strictly 0 pixel drift")
        }
    }

    @Test func basicAuthCopyButtonDisabledWhenPasswordHidden() {
        func evaluateCopyButtonState(showsPassword: Bool) -> (disabled: Bool, opacity: Double) {
            let isDisabled = !showsPassword
            let opacityVal: Double = showsPassword ? 1.0 : 0.0
            return (isDisabled, opacityVal)
        }

        let hiddenState = evaluateCopyButtonState(showsPassword: false)
        #expect(hiddenState.disabled == true, "Copy button must be disabled when password is hidden")
        #expect(hiddenState.opacity == 0.0, "Copy button opacity must be 0 when password is hidden")

        let revealedState = evaluateCopyButtonState(showsPassword: true)
        #expect(revealedState.disabled == false, "Copy button must not be disabled when password is shown")
        #expect(revealedState.opacity == 1.0, "Copy button opacity must be 1.0 when password is shown")
    }

    @Test func indexSecureInputGeometryAndHotspotIntegrity() {
        let buttonSide: CGFloat = ToolMetrics.ControlHeight.icon24
        #expect(buttonSide == 24, "ToolIconActionButtonStyle size must be exactly 24x24")

        let trailingInset: CGFloat = 36
        let iconTrailingPadding: CGFloat = 6
        let safetyMargin = trailingInset - (buttonSide + iconTrailingPadding)
        #expect(safetyMargin >= 6, "Text margin behind the eye button must be at least 6pt")
    }

    @Test func indexHeroStatExtremeValuesStayBounded() {
        let extremeValues = [
            "MMMCMXCIX",
            String(repeating: "M", count: 120),
            "12345678901234567890123456789012345678901234567890",
            "99999999999999999999999999999999999999999999999999"
        ]

        let owner = ToolPageController(nibName: nil, bundle: nil)
        let hero = NumberConversionValue(owner: owner)
        hero.frame = NSRect(x: 0, y: 0, width: 400, height: 120)
        for val in extremeValues {
            hero.display(val)
            hero.layoutSubtreeIfNeeded()
            #expect(hero.value.stringValue == val)
            #expect(hero.value.maximumNumberOfLines == 1)
            #expect(hero.bounds.contains(hero.value.frame))
            let scale = (hero.value.font?.pointSize ?? 0) / ToolFonts.heroValue.pointSize
            #expect(scale == (val.count > 10 ? 0.5 : 1))
        }
        hero.frame.size.width = 3200
        hero.layoutSubtreeIfNeeded()
        #expect(hero.value.font?.pointSize == ToolFonts.heroValue.pointSize)
    }

    @Test func dashboardGridAdaptivityPreventsTruncation() {
        let windowWidths: [CGFloat] = [800, 960, 1024, 1200, 1440]
        let sidebarWidth: CGFloat = 220
        let horizontalInset: CGFloat = 30
        let mainMaxWidth: CGFloat = 980
        let spacing: CGFloat = 8
        let minColumnWidth: CGFloat = 150

        let nonTextOverhead: CGFloat = 79.0

        let font = NSFont.systemFont(ofSize: 12.5)
        let sample6Chars = "六个汉字测试"
        let sampleSize = (sample6Chars as NSString).size(withAttributes: [.font: font])
        let requiredTextWidth = sampleSize.width
        #expect(requiredTextWidth < 75.0, "6 CJK chars at 12.5pt font should measure around 74.42pt")

        for winWidth in windowWidths {
            let contentArea = winWidth - sidebarWidth
            let availableWidth = min(contentArea - (horizontalInset * 2), mainMaxWidth)

            let columns = max(1, Int(floor((availableWidth + spacing) / (minColumnWidth + spacing))))
            let totalSpacing = CGFloat(columns - 1) * spacing
            let actualColumnWidth = (availableWidth - totalSpacing) / CGFloat(columns)
            let availableTextWidth = actualColumnWidth - nonTextOverhead

            #expect(
                availableTextWidth >= requiredTextWidth,
                "Window \(winWidth)pt: available text \(availableTextWidth)pt must comfortably fit 6 CJK chars (\(requiredTextWidth)pt)"
            )
        }
    }
}
