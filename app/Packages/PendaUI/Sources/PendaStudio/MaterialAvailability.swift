/// Which bundled materials a user can choose in v1 (step M0). Everything that lists materials
/// asks it: New canvas's cards, the material picker, Settings' New canvas material, All presets'
/// columns and New canvas's starting material. Silk is hidden for v1; a saved silk artwork still
/// opens and keeps silk (opening never asks this), and its engine, tests and previews are kept.
public enum MaterialAvailability {
    /// The one switch: silk for v1. True brings it back everywhere. Task-local, so a test turns it
    /// on for its own task with `$silk.withValue(true) { … }` and other tests never see it.
    @TaskLocal public static var silk = false

    public static func isAvailable(_ materialID: String) -> Bool {
        materialID == "silk" ? silk : true
    }
}
