import Testing
import UnrealityCore

@Suite("AppIdentity")
struct AppIdentityTests {
    @Test("display name is Unreality")
    func displayName() {
        #expect(AppIdentity.displayName == "Unreality")
    }

    @Test("bundle identifier is the stable reverse-DNS ID")
    func bundleIdentifier() {
        #expect(AppIdentity.bundleIdentifier == "com.lemacarl.unreality")
    }

    @Test("own bundles are the app and bundles nested under its identifier (#67)")
    func ownBundle() {
        #expect(AppIdentity.isOwnBundle("com.lemacarl.unreality"))
        #expect(AppIdentity.isOwnBundle("com.lemacarl.unreality.helper"))
        #expect(AppIdentity.isOwnBundle("com.lemacarl.unreality.LoginItem.xpc"))
        #expect(!AppIdentity.isOwnBundle(nil))
        #expect(!AppIdentity.isOwnBundle(""))
        #expect(!AppIdentity.isOwnBundle("com.lemacarl"))
        #expect(!AppIdentity.isOwnBundle("com.lemacarl.unrealityhelper"))
        #expect(!AppIdentity.isOwnBundle("com.lemacarl.other"))
        // Case-insensitive, like the blocklist: fails closed.
        #expect(AppIdentity.isOwnBundle("COM.LEMACARL.UNREALITY"))
        #expect(AppIdentity.isOwnBundle("com.lemacarl.Unreality.Helper"))
    }
}
