import PendaUI
import SwiftUI

private typealias T = PendaTokens

/// Every token: colours, strokes, type, radii and spacing, each with its name and value.
struct TokenSheet: View {
    var body: some View {
        VStack(alignment: .leading, spacing: T.Spacing.s96) {
            Text("Penda tokens").pendaType(T.Typeface.display)
            group("Neutrals") { swatches(T.Neutral.all) }
            group("Brand gradient") {
                VStack(alignment: .leading, spacing: T.Spacing.s12) {
                    RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
                        .fill(T.Brand.gradient.linear)
                        .frame(width: 1200, height: T.Layout.iconButton)
                    Text(T.Brand.gradient.stops.map { "\($0.color.hexString) \(Int($0.location * 100))%" }
                        .joined(separator: "   "))
                        .pendaType(T.Typeface.caption)
                        .foregroundStyle(T.Neutral.textSecondary.color)
                }
            }
            group("Accents") { swatches(T.Accent.all) }
            group("Gradient strokes") {
                HStack(spacing: T.Spacing.s40) {
                    stroke(T.Stroke.soft, fill: AnyShapeStyle(T.Stroke.panelFill.linear), radius: T.Radius.panel)
                    stroke(T.Stroke.strong, fill: AnyShapeStyle(T.Neutral.surface.color), radius: T.Radius.panel)
                }
            }
            group("Inks and materials") { swatches(T.Material.all) }
            group("Type") {
                VStack(alignment: .leading, spacing: T.Spacing.s28) {
                    ForEach(T.Typeface.scale + T.Typeface.components, id: \.name) { style in
                        HStack(alignment: .firstTextBaseline, spacing: T.Spacing.s40) {
                            Text("\(style.name)  \(style.weight.rawValue)  \(number(style.size))/\(number(style.lineHeight)) pt")
                                .pendaType(T.Typeface.caption)
                                .foregroundStyle(T.Neutral.textSecondary.color)
                                .frame(width: 320, alignment: .leading)
                            Text("Ink blooms in still water").pendaType(style)
                        }
                    }
                }
            }
            group("Radius") {
                HStack(alignment: .bottom, spacing: T.Spacing.s40) {
                    ForEach(T.Radius.all, id: \.name) { radius in
                        VStack(spacing: T.Spacing.s12) {
                            RoundedRectangle(cornerRadius: min(radius.value, 55), style: .continuous)
                                .fill(T.Neutral.control.color)
                                .frame(width: 110, height: 110)
                            caption(radius.value.isInfinite ? "\(radius.name) (capsule)" : "\(radius.name) \(number(radius.value))")
                        }
                    }
                }
            }
            group("Spacing") {
                VStack(alignment: .leading, spacing: T.Spacing.s12) {
                    ForEach(Array(T.Spacing.scale.enumerated()), id: \.offset) { _, value in
                        HStack(spacing: T.Spacing.s20) {
                            caption(number(value)).frame(width: 80, alignment: .leading)
                            Rectangle().fill(T.Accent.cyan.color).frame(width: value, height: T.Spacing.s20)
                        }
                    }
                }
            }
        }
        .foregroundStyle(T.Neutral.text.color)
        .padding(T.Spacing.s96)
        .frame(width: 1600, alignment: .leading)
        .background(T.Neutral.base.color)
    }

    private func number(_ value: CGFloat) -> String {
        value.rounded() == value ? "\(Int(value))" : String(format: "%.1f", value)
    }

    private func caption(_ text: String) -> some View {
        Text(text).pendaType(T.Typeface.caption).foregroundStyle(T.Neutral.textSecondary.color)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: T.Spacing.s28) {
            Text(title).pendaType(T.Typeface.heading)
            content()
        }
    }

    private func swatches(_ tokens: [ColorToken]) -> some View {
        HStack(alignment: .top, spacing: T.Spacing.s28) {
            ForEach(tokens, id: \.name) { token in
                VStack(alignment: .leading, spacing: T.Spacing.s12) {
                    RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
                        .fill(token.color)
                        .overlay(RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
                            .strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
                        .frame(width: 140, height: 96)
                    Text(token.name).pendaType(T.Typeface.label)
                    caption(token.hexString)
                }
            }
        }
    }

    private func stroke(_ token: StrokeToken, fill: AnyShapeStyle, radius: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: T.Spacing.s12) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(fill)
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(token.gradient.linear, lineWidth: token.width))
                .frame(width: 400, height: 220)
            Text("\(token.name), \(number(token.width)) pt").pendaType(T.Typeface.label)
        }
    }
}

/// Every icon of the asset catalog with its name.
struct IconSheet: View {
    private let columns = Array(repeating: GridItem(.fixed(220), spacing: T.Spacing.s20), count: 6)

    var body: some View {
        VStack(alignment: .leading, spacing: T.Spacing.s56) {
            Text("Penda icons (\(PendaIcon.allCases.count))").pendaType(T.Typeface.title)
            LazyVGrid(columns: columns, alignment: .leading, spacing: T.Spacing.s28) {
                ForEach(PendaIcon.allCases, id: \.self) { icon in
                    VStack(spacing: T.Spacing.s12) {
                        icon.image
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: T.Layout.icon, height: T.Layout.icon)
                            .frame(width: T.Layout.iconButton, height: T.Layout.iconButton)
                            .background(RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
                                .fill(T.Neutral.raised.color))
                        Text(icon.name).pendaType(T.Typeface.caption)
                            .foregroundStyle(T.Neutral.textSecondary.color)
                    }
                    .frame(width: 220)
                }
            }
        }
        .foregroundStyle(T.Neutral.text.color)
        .padding(T.Spacing.s96)
        .fixedSize()
        .background(T.Neutral.base.color)
    }
}
