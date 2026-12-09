import SwiftUI

// MARK: - IndexProgressLabel

/// The only sanctioned processing indicator. Two layouts, one grammar:
/// - `inline` — spinner + caption in a text row (parameter changes, hashing,
///   file reads).
/// - `centered` — large centered spinner + caption for card/preview bodies
///   replaced by ongoing work.
///
/// Use IndexProgressSpinner for standalone spinners inside controls.
struct IndexProgressLabel: View {
    enum Layout {
        case inline
        case centered
    }

    var message: String
    var layout: Layout = .inline
    /// inline 行的水平对齐；缺省左对齐（工作台行内场景），
    /// 空面板占位等居中场景显式传 .center。
    var alignment: HorizontalAlignment = .leading

    var body: some View {
        switch layout {
        case .inline:
            HStack(spacing: 8) {
                spinner
                Text(message)
                    .font(ToolTypography.caption)
                    .foregroundStyle(ToolTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
        case .centered:
            VStack(spacing: 10) {
                spinner
                Text(message)
                    .font(ToolTypography.label)
                    .foregroundStyle(ToolTheme.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 120)
        }
    }

    private var spinner: some View {
        ProgressView()
            .controlSize(.small)
            .accessibilityLabel(message)
    }
}

/// Bare small spinner for in-control slots (button labels, status icons).
struct IndexProgressSpinner: View {
    var body: some View {
        ProgressView()
            .controlSize(.small)
    }
}

// MARK: - IndexProgressHairline

/// 批量转换进度。保持轨道宽度不变，填充条从左侧按完成比例缩放。
struct IndexProgressHairline: View {
    let fraction: Double
    private static let railHeight: CGFloat = 2.5

    private var clampedFraction: Double {
        return min(max(fraction, 0), 1)
    }

    var body: some View {
        GeometryReader { proxy in
            let railWidth = max(proxy.size.width, 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(ToolTheme.border)
                Capsule()
                    .fill(ToolTheme.accent)
                    .frame(width: railWidth)
                    .scaleEffect(x: clampedFraction, y: 1, anchor: .leading)
                    .toolAnimation(
                        ToolMotion.Curve.standard(duration: ToolMotion.Duration.base),
                        value: clampedFraction
                    )
            }
        }
        .frame(height: Self.railHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("处理进度")
        .accessibilityValue("\(Int((clampedFraction * 100).rounded()))%")
    }
}
