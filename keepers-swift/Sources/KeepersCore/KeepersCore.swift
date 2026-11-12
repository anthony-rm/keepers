import Foundation

/// Version marker for the package. The engine's real entry points live in the
/// individual files; this exists so the scaffold test has something to assert
/// and so a diagnostic can print the engine version.
///
/// Named `KeepersVersion`, deliberately not `KeepersCore`: a top-level enum
/// with the module's own name shadows the module for qualified lookups
/// (`KeepersCore.Group` then resolves to this enum, which has no `Group`).
public enum KeepersVersion {
    public static let version = "0.1.0"
}
