import CoreGraphics
import PendaEngine
import PendaUI

private typealias T = PendaTokens

/// The start screens' specs from their models (step 4.4): the app and the snapshot tool draw the
/// same thing.
@MainActor
public enum StartSpecs {
    /// New canvas from the form; `update` changes the form.
    public static func newCanvas(_ form: NewCanvasForm, update: @escaping @MainActor ((inout NewCanvasForm) -> Void) -> Void,
                     create: @escaping @MainActor () -> Void, back: @escaping @MainActor () -> Void) -> NewCanvasSpec {
        func field(_ which: NewCanvasForm.Field, label: String, text: String, unit: String, width: CGFloat) -> NewCanvasSpec.Field {
            NewCanvasSpec.Field(label: label, text: text, unit: unit, width: width, message: form.message(which)) { text in
                update { $0.set(which, text) }
            }
        }
        var spec = NewCanvasSpec(
            sizes: NewCanvasForm.presets.map {
                NewCanvasSpec.SizeOption(id: $0.id, title: $0.title, detail: $0.detail,
                                         shape: CGSize(width: $0.size.width, height: $0.size.height))
            },
            selectedSize: form.preset, selectSize: { id in update { $0.choose(preset: id) } },
            width: field(.width, label: "Width", text: form.widthText, unit: "px", width: T.NewCanvas.fieldWidth),
            height: field(.height, label: "Height", text: form.heightText, unit: "px", width: T.NewCanvas.fieldWidth),
            resolution: field(.resolution, label: "Resolution", text: form.resolutionText, unit: "dpi",
                              width: T.NewCanvas.resolutionWidth),
            isPortrait: form.isPortrait, setPortrait: { portrait in update { $0.setPortrait(portrait) } },
            groups: MaterialCatalog.Group.allCases.map { ($0.rawValue, $0.title) },
            group: form.group.rawValue,
            selectGroup: { id in if let group = MaterialCatalog.Group(rawValue: id) { update { $0.show(group) } } },
            cards: MaterialCatalog.entries(in: form.group).map { NewCanvasSpec.Card(id: $0.id, name: $0.name, note: $0.card) },
            isWideGrid: form.group == .liquids,
            material: form.materialID, selectMaterial: { id in update { $0.choose(material: id) } },
            sizeText: form.sizeText, materialName: MaterialCatalog.name(form.materialID),
            canCreate: form.canCreate, create: create, back: back)
        // Step BC1: the base row under the material.
        let shown = form.base ?? BaseColour.materialDefault(library.material(id: form.materialID).params)
        spec.base = shown
        spec.customBaseText = form.customBaseText
        spec.selectBase = { hex in update { $0.choose(base: hex) } }
        spec.customBase = { update { $0.toggleCustomBase(shown: shown) } }
        spec.editCustomBase = { text in update { $0.editCustomBase(text) } }
        spec.commitCustomBase = { update { $0.commitCustomBase() } }
        return spec
    }

    private static let library = MaterialLibrary()

    /// The material picker's columns (StudioMaterial): Liquids; Surfaces then Marbling.
    /// Computed each time, so it follows MaterialAvailability (step M0).
    public static var pickerColumns: [[MaterialPickerSpec.Section]] {
        func section(_ group: MaterialCatalog.Group) -> MaterialPickerSpec.Section {
            MaterialPickerSpec.Section(title: group.title, rows: MaterialCatalog.entries(in: group).map {
                MaterialPickerSpec.Row(id: $0.id, name: $0.name, note: $0.picker)
            })
        }
        return [[section(.liquids)], [section(.surfaces), section(.marbling)]]
    }

    /// The picker's confirm for `id`, nil when choosing it needs none.
    public static func confirm(for id: String, current: String, isPainted: Bool, cancel: @escaping @MainActor () -> Void,
                               confirm: @escaping @MainActor () -> Void) -> ConfirmSpec? {
        guard case let .confirm(title, message, action) = MaterialChoice.choose(id, current: current, isPainted: isPainted) else {
            return nil
        }
        return ConfirmSpec(title: title, message: message, action: action, cancel: cancel, confirm: confirm)
    }
}
