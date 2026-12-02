import SwiftUI

/// Размер текста во всём приложении. На macOS `dynamicTypeSize` не меняет шрифты,
/// поэтому стили считаются здесь: размер стиля macOS × множитель из настроек.
enum TextScale {
    static let range: ClosedRange<Double> = 0.8...2.0
    static let step = 0.1
    static let standard = 1.2

    static func clamp(_ value: Double) -> Double {
        let rounded = (value * 10).rounded() / 10
        return min(max(rounded, range.lowerBound), range.upperBound)
    }

    /// Размеры стилей macOS при множителе 1.
    static func baseSize(_ style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: 26
        case .title: 22
        case .title2: 17
        case .title3: 15
        case .headline: 13
        case .body: 13
        case .callout: 12
        case .subheadline: 11
        case .footnote: 10
        case .caption: 10
        case .caption2: 10
        default: 13
        }
    }

    static func defaultWeight(_ style: Font.TextStyle) -> Font.Weight {
        style == .headline ? .bold : .regular
    }
}

private struct TextScaleKey: EnvironmentKey {
    static let defaultValue: Double = 1
}

extension EnvironmentValues {
    var textScale: Double {
        get { self[TextScaleKey.self] }
        set { self[TextScaleKey.self] = newValue }
    }
}

private struct ScaledFont: ViewModifier {
    @Environment(\.textScale) private var scale
    var style: Font.TextStyle
    var weight: Font.Weight?
    var design: Font.Design
    var monospacedDigit: Bool

    func body(content: Content) -> some View {
        let size = TextScale.baseSize(style) * scale
        var font = Font.system(size: size, weight: weight ?? TextScale.defaultWeight(style), design: design)
        if monospacedDigit { font = font.monospacedDigit() }
        return content.font(font)
    }
}

extension View {
    func scaledFont(_ style: Font.TextStyle, weight: Font.Weight? = nil, design: Font.Design = .default, monospacedDigit: Bool = false) -> some View {
        modifier(ScaledFont(style: style, weight: weight, design: design, monospacedDigit: monospacedDigit))
    }
}

/// Корень окна: передаёт множитель вниз и задаёт им базовый шрифт кнопок, полей и подписей.
struct ScaledRoot<Content: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder var content: Content

    var body: some View {
        content
            .environment(\.textScale, model.settings.textScale)
            .scaledFont(.body)
    }
}

/// Плашка «A− 120% A+» в углу окна.
struct TextScaleControl: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let scale = model.settings.textScale
        HStack(spacing: 2) {
            Button {
                model.settings.textScale = TextScale.clamp(scale - TextScale.step)
            } label: {
                Image(systemName: "textformat.size.smaller")
                    .frame(width: 26, height: 22)
            }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(scale <= TextScale.range.lowerBound)
            .help("Мельче (⌘−)")

            Button {
                model.settings.textScale = TextScale.standard
            } label: {
                Text("\(Int((scale * 100).rounded()))%")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .frame(minWidth: 40)
            }
            .keyboardShortcut("0", modifiers: .command)
            .help("Обычный размер (⌘0)")

            Button {
                model.settings.textScale = TextScale.clamp(scale + TextScale.step)
            } label: {
                Image(systemName: "textformat.size.larger")
                    .frame(width: 26, height: 22)
            }
            .keyboardShortcut("=", modifiers: .command)
            .disabled(scale >= TextScale.range.upperBound)
            .help("Крупнее (⌘+)")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator))
        .padding(10)
    }
}
