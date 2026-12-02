import Foundation
import Testing
import UnrealityCore

@Suite("Privacy rules for stored captures")
struct FilteredCaptureTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)
    private let thumbnail = TestCaptures.image("thumb")
    private let fullSize = TestCaptures.image("full")

    private func admit(_ app: String?, rules: PrivacyRules = PrivacyRules()) -> FilteredCapture? {
        rules.capture(TestCaptures.frameText(at: date, app: app, lines: ["one", "two"]),
                      thumbnail: thumbnail, fullSize: fullSize)
    }

    @Test("an allowed app's capture keeps its time, bundle ID, text and images")
    func keeps() throws {
        let capture = try #require(admit(" com.apple.finder "))
        #expect(capture.capturedAt == date)
        #expect(capture.appBundleID == "com.apple.finder")
        #expect(capture.text == "one\ntwo")
        #expect(capture.thumbnail == thumbnail)
        #expect(capture.fullSize == fullSize)
    }

    @Test("excluded apps, Unreality itself and captures without a bundle ID are dropped",
          arguments: ["com.1password.1password", "com.apple.MobileSMS", AppIdentity.bundleIdentifier,
                      AppIdentity.bundleIdentifier.uppercased(), "", "   "])
    func drops(_ app: String) {
        #expect(admit(app) == nil)
    }

    @Test("no bundle ID is dropped")
    func dropsMissingBundleID() {
        #expect(admit(nil) == nil)
    }

    @Test("a user blocklist entry drops the app")
    func userEntry() {
        let rules = PrivacyRules(blocklist: Blocklist.defaults.union(Blocklist(bundleIDPatterns: ["com.example.*"])))
        #expect(admit("com.example.editor", rules: rules) == nil)
        #expect(admit("com.example.editor") != nil)
    }

    @Test("the filter checks the rules current at store time, not those at capture time")
    @MainActor
    func currentRules() {
        let filter = PrivacyFilter()
        let text = TestCaptures.frameText(at: date, app: "com.example.editor")
        #expect(filter.capture(text, thumbnail: thumbnail, fullSize: nil) != nil)
        filter.rules = PrivacyRules(blocklist: Blocklist(bundleIDPatterns: ["com.example.editor"]))
        #expect(filter.capture(text, thumbnail: thumbnail, fullSize: nil) == nil)
    }

    @Test("a thumbnail larger than the limit on either side is dropped")
    func oversizedThumbnail() {
        let text = TestCaptures.frameText(at: date)
        let limit = FilteredCapture.maxThumbnailPixelSize
        let fits = TestCaptures.image("thumb", width: limit, height: limit)
        #expect(PrivacyRules().capture(text, thumbnail: fits, fullSize: nil) != nil)
        for (width, height) in [(limit + 1, 10), (10, limit + 1)] {
            let big = TestCaptures.image("full", width: width, height: height)
            #expect(PrivacyRules().capture(text, thumbnail: big, fullSize: nil) == nil)
        }
    }

    @Test("thumbnail bytes over the limit are dropped whatever size is stated")
    func oversizedThumbnailBytes() {
        let text = TestCaptures.frameText(at: date)
        let bytes = Data(count: FilteredCapture.maxThumbnailBytes + 1)
        let big = EncodedImage(data: bytes, format: .jpeg, pixelWidth: 4, pixelHeight: 3)
        #expect(PrivacyRules().capture(text, thumbnail: big, fullSize: nil) == nil)
    }
}
