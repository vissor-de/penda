import AppKit
import CoreText
import SwiftUI

/// Geist (Vercel, SIL Open Font License 1.1; licence in `Fonts/OFL.txt`), weights 400, 500 and 600,
/// from the vercel/geist-font release v1.10.0. Registered for the process at launch; if it cannot
/// be, every style falls back to the system font through the same API.
@MainActor
public enum PendaFont {
    /// The PostScript names of the bundled faces, by weight.
    static let faces: [TypeToken.Weight: String] = [
        .regular: "Geist-Regular", .medium: "Geist-Medium", .semibold: "Geist-SemiBold",
    ]
    static let files = ["Geist-Regular.ttf", "Geist-Medium.ttf", "Geist-SemiBold.ttf"]

    /// True once the three Geist faces are registered and load by name.
    public private(set) static var isGeistAvailable = false
    private static var attempted = false

    /// Registers the bundled faces. Safe to call more than once.
    @discardableResult
    public static func register() -> Bool {
        if attempted { return isGeistAvailable }
        attempted = true
        let folder = Bundle.module.resourceURL?.appendingPathComponent("Fonts")
        var registered = 0
        for file in files {
            guard let url = folder?.appendingPathComponent(file) else { continue }
            var error: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                registered += 1
            } else if let error = error?.takeRetainedValue(),
                      CFErrorGetCode(error) == CTFontManagerError.alreadyRegistered.rawValue {
                registered += 1
            }
        }
        isGeistAvailable = registered == files.count
            && faces.values.allSatisfy { NSFont(name: $0, size: 12) != nil }
        return isGeistAvailable
    }

    /// The licence text shipped with the font.
    public static var licenceURL: URL? {
        Bundle.module.resourceURL?.appendingPathComponent("Fonts/OFL.txt")
    }

    /// The AppKit font for a style (Geist, or the system font as fallback).
    public static func nsFont(_ style: TypeToken) -> NSFont {
        if isGeistAvailable, let name = faces[style.weight], let font = NSFont(name: name, size: style.size) {
            return font
        }
        return NSFont.systemFont(ofSize: style.size, weight: style.weight.appKit)
    }

    /// The SwiftUI font for a style.
    public static func font(_ style: TypeToken) -> Font {
        if isGeistAvailable, let name = faces[style.weight] {
            return .custom(name, fixedSize: style.size)
        }
        return .system(size: style.size, weight: style.weight.swiftUI)
    }

    /// The width of a line of text in a style, for layout that must not clip it.
    public static func width(of text: String, in style: TypeToken, monospacedDigits: Bool = false) -> CGFloat {
        var font = nsFont(style)
        if monospacedDigits {
            let descriptor = font.fontDescriptor.addingAttributes([
                .featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                                    NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]],
            ])
            font = NSFont(descriptor: descriptor, size: style.size) ?? font
        }
        let width = (text as NSString).size(withAttributes: [.font: font, .kern: style.tracking * style.size]).width
        return ceil(width)
    }
}

extension TypeToken.Weight {
    var appKit: NSFont.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        }
    }

    var swiftUI: Font.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        }
    }
}

/// Sets a view's text in a Penda type style: font, letter spacing and line height.
struct PendaTypeModifier: ViewModifier {
    let style: TypeToken
    let monospacedDigits: Bool

    func body(content: Content) -> some View {
        let font = PendaFont.nsFont(style)
        let natural = font.ascender - font.descender + font.leading
        let base = PendaFont.font(style)
        content
            .font(monospacedDigits ? base.monospacedDigit() : base)
            .tracking(style.tracking * style.size)
            .lineSpacing(max(0, style.lineHeight - natural))
            .padding(.vertical, max(0, style.lineHeight - natural) / 2)
    }
}

public extension View {
    /// Sets text in a Penda type style (`PendaTokens.Typeface`).
    func pendaType(_ style: TypeToken, monospacedDigits: Bool = false) -> some View {
        modifier(PendaTypeModifier(style: style, monospacedDigits: monospacedDigits))
    }
}
