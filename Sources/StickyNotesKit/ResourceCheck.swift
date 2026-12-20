import AppKit
import KeyboardShortcuts

/// Loads every package resource the app uses, so a check can run the shipped
/// app with `--check-resources`: a package's `Bundle.module` stops the process
/// when its resource bundle is not where the toolchain's lookup expects it.
public enum ResourceCheck {
    @MainActor
    public static func run() {
        _ = KeyboardShortcuts.RecorderCocoa(for: .newNote)
        print("resources: ok")
    }
}
