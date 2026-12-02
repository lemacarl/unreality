/// Static identity of the app, shared by the core, platform layer and app shell.
///
/// Placeholder domain type for the scaffold; real domain types arrive with
/// their feature issues.
public enum AppIdentity {
    /// User-facing product name.
    public static let displayName = "Unreality"

    /// Stable bundle identifier. Must match `PRODUCT_BUNDLE_IDENTIFIER` in
    /// `project.yml`; changing it makes macOS drop privacy (TCC) grants.
    public static let bundleIdentifier = "com.lemacarl.unreality"

    /// Whether `bundleID` is Unreality's own: the app itself or a bundle
    /// nested under its identifier (a future helper, XPC service or login
    /// item, for example `com.lemacarl.unreality.helper`). Activity sources
    /// and the coordinator never read titles of such processes (#67).
    /// Case-insensitive, like the blocklist's bundle-ID match, so it fails
    /// closed for an ID that differs only in case.
    public static func isOwnBundle(_ bundleID: String?) -> Bool {
        guard let id = bundleID?.lowercased() else { return false }
        let own = bundleIdentifier.lowercased()
        return id == own || id.hasPrefix(own + ".")
    }
}
