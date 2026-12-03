import Foundation
import Testing
import UnrealityCore

@MainActor
@Suite("Permissions overview (#41)")
struct PermissionsOverviewTests {
    private static let safari = FrontmostApp(bundleID: "com.apple.Safari", name: "Safari", processID: 10)
    private static let chrome = FrontmostApp(bundleID: "com.google.Chrome", name: "Google Chrome", processID: 11)
    private static let arc = FrontmostApp(bundleID: "company.thebrowser.Browser", name: "Arc", processID: 12)

    private static func browser(_ app: FrontmostApp, _ permission: BrowserAutomationPermission)
        -> BrowserAutomationEntry {
        BrowserAutomationEntry(app: app, name: app.name ?? "", permission: permission)
    }

    private static func row(
        _ permission: AppPermission, screenRecording: ScreenRecordingAccess = .granted,
        accessibility: AccessibilityTrustState = .trusted, browsers: [BrowserAutomationEntry] = [],
        camera: CameraPermission? = nil
    ) -> PermissionRow? {
        PermissionsOverview.rows(
            screenRecording: screenRecording, accessibility: accessibility, browsers: browsers, camera: camera
        ).first { $0.permission == permission }
    }

    @Test("lists every permission once, in a fixed order")
    func listsEveryPermission() {
        let rows = PermissionsOverview.rows(
            screenRecording: .notGranted, accessibility: .notTrusted, browsers: [], camera: nil
        )
        #expect(rows.map(\.permission) == AppPermission.allCases)
    }

    @Test("everything granted: all on, nothing degraded, only a link to review it in System Settings")
    func allGranted() {
        let rows = PermissionsOverview.rows(
            screenRecording: .granted, accessibility: .trusted, browsers: [Self.browser(Self.safari, .granted)],
            camera: .granted
        )
        #expect(rows.allSatisfy { $0.status == .granted && $0.effect == nil && $0.actions == [.openSettings] })
    }

    @Test("Screen Recording: each state, its degraded mode and actions", arguments: [
        (ScreenRecordingAccess.granted, PermissionStatus.granted, [PermissionAction.openSettings]),
        (.notGranted, .off, [.request, .openSettings]),
        (.lost, .lost, [.openSettings, .checkAgain])
    ])
    func screenRecording(access: ScreenRecordingAccess, status: PermissionStatus, actions: [PermissionAction]) {
        let row = Self.row(.screenRecording, screenRecording: access)
        #expect(row?.status == status)
        #expect(row?.actions == actions)
        #expect((row?.effect == nil) == (access == .granted))
        if access != .granted {
            let continues = "Apps and idle time are still recorded, and window titles and sites "
                + "where their permissions allow."
            #expect(row?.effect?.hasSuffix(continues) == true)
        }
    }

    @Test("Accessibility off: titles and sites are not read, and it can be asked for")
    func accessibilityOff() {
        let row = Self.row(.accessibility, accessibility: .notTrusted)
        #expect(row?.status == .off)
        #expect(row?.actions == [.request, .openSettings])
        #expect(row?.effect == "Window titles and browser sites are not read, so activity is recorded by app name "
            + "only, and no screenshots are taken while a browser is in front. Other apps' screenshots and screen "
            + "text are still recorded.")
        #expect(Self.row(.accessibility, accessibility: .trusted)?.status == .granted)
    }

    @Test("Automation: summarised over the running browsers", arguments: [
        ([BrowserAutomationPermission](), PermissionStatus.noBrowserRunning, [PermissionAction.openSettings]),
        ([.granted, .granted], .granted, [.openSettings]),
        ([.granted, .notDetermined], .partial, [.request, .openSettings]),
        ([.denied, .granted], .partial, [.openSettings]),
        ([.notDetermined, .notDetermined], .off, [.request, .openSettings]),
        ([.denied, .notDetermined], .partial, [.request, .openSettings]),
        ([.denied, .denied], .denied, [.openSettings]),
        ([.unknown], .partial, [.openSettings]),
        ([.granted, .notDetermined, .denied], .partial, [.request, .openSettings]),
        ([.granted, .notRunning], .granted, [.openSettings]),
        ([.notApplicable], .noBrowserRunning, [.openSettings])
    ])
    func automation(states: [BrowserAutomationPermission], status: PermissionStatus, actions: [PermissionAction]) {
        let browsers = zip([Self.safari, Self.chrome, Self.arc], states).map { Self.browser($0, $1) }
        let row = Self.row(.automation, browsers: browsers)
        #expect(row?.status == status)
        #expect(row?.actions == actions)
        // Browsers that quit meanwhile or cannot be read are left out.
        #expect(row?.browsers == browsers.filter { $0.permission != .notRunning && $0.permission != .notApplicable })
        #expect((row?.effect == nil) == status.isSatisfied)
        if !status.isSatisfied {
            #expect(row?.effect == "Sites in browsers without it are not checked, so no screenshots are taken while "
                + "those browsers are in front. Their time is still recorded, without titles or sites.")
        }
    }

    @Test("camera not wired: not used, never read or asked for")
    func cameraNotUsed() {
        let row = Self.row(.camera, camera: nil)
        #expect(row?.status == .notUsed)
        #expect(row?.actions.isEmpty == true)
        #expect(row?.effect == nil) // nothing is missing: the camera is not used
        #expect(row?.status.label.contains("never asked") == true)
    }

    @Test("camera: each state once it is used", arguments: [
        (CameraPermission.granted, PermissionStatus.granted, [PermissionAction.openSettings]),
        (.notDetermined, .off, [.request, .openSettings]),
        (.denied, .denied, [.openSettings]),
        (.restricted, .restricted, [])
    ])
    func camera(permission: CameraPermission, status: PermissionStatus, actions: [PermissionAction]) {
        let row = Self.row(.camera, camera: permission)
        #expect(row?.status == status)
        #expect(row?.actions == actions)
        #expect(row?.effect == (permission == .granted
            ? nil : "No presence checks are made, so the timeline shows no presence markers."))
    }

    @Test("every permission links to its own Privacy & Security page")
    func settingsLinks() {
        let urls = AppPermission.allCases.map(\.settingsURL.absoluteString)
        #expect(urls == [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
        ])
    }

    @Test("every status and permission has text")
    func labels() {
        #expect(PermissionStatus.allCases.allSatisfy { !$0.label.isEmpty })
        #expect(AppPermission.allCases.allSatisfy { !$0.title.isEmpty && !$0.purpose.isEmpty })
    }

    @Test("built from the real Automation model with fakes, without prompting")
    func fromBrowserAutomationModel() {
        let provider = FakeBrowserURLProvider(permissions: [
            "com.apple.Safari": .notDetermined, "com.google.Chrome": .denied
        ])
        let model = BrowserAutomationModel(
            provider: provider, apps: FakeRunningAppsSource(apps: [Self.safari, Self.chrome])
        )
        model.refresh()
        let row = Self.row(.automation, browsers: model.browsers)
        #expect(row?.status == .partial)
        #expect(row?.browsers.map(\.name) == ["Google Chrome", "Safari"])
        #expect(provider.permissionRequests.isEmpty)
    }
}
