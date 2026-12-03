import Foundation
import Testing
import UnrealityCore

@Suite("Onboarding content")
struct OnboardingContentTests {
    @Test("every signal is explained on some page")
    func coversEverySignal() {
        let covered = Set(OnboardingContent.pages.flatMap(\.signals))
        #expect(covered == Set(OnboardingSignal.allCases))
    }

    @Test("each signal is explained on exactly one page")
    func noSignalTwice() {
        let signals = OnboardingContent.pages.flatMap(\.signals)
        #expect(signals.count == Set(signals).count)
    }

    @Test("pages are in order, unique, and none is empty")
    func pagesWellFormed() {
        let pages = OnboardingContent.pages
        #expect(pages.map(\.id) == OnboardingPageID.allCases)
        #expect(pages.first?.id == .welcome)
        #expect(pages.last?.id == .controls)
        for page in pages {
            #expect(!page.title.isEmpty, "\(page.id)")
            #expect(!page.summary.isEmpty, "\(page.id)")
            #expect(!page.points.isEmpty, "\(page.id)")
            #expect(page.points.allSatisfy { !$0.isEmpty }, "\(page.id)")
        }
    }

    @Test("the AI page says summaries are off by default and images are never sent")
    func aiPageStatesDefaults() throws {
        let page = try #require(OnboardingContent.pages.first { $0.id == .aiSummaries })
        let text = ([page.summary] + page.points).joined(separator: " ")
        #expect(text.contains("Off by default"))
        #expect(text.contains("Screenshots and camera images are never sent"))
        #expect(!AppSettings.aiSummariesEnabled.defaultValue)
    }

    @Test("the activity page says browser sites are off by default, as the settings are (#72)")
    func browserSitesOffByDefault() throws {
        let page = try #require(OnboardingContent.pages.first { $0.id == .activity })
        #expect(page.points.joined(separator: " ").contains("Browser sites are off by default"))
        for browser in KnownBrowser.urlReadable {
            #expect(!AppSettings.browserURLsEnabled(browser).defaultValue, "\(browser.name)")
        }
    }

    @Test("stated retention defaults match the settings")
    func retentionDefaultsMatch() {
        let text = OnboardingContent.pages.flatMap { [$0.summary] + $0.points }.joined(separator: " ")
        #expect(text.contains("\(AppSettings.contentRetentionDays.defaultValue) days by default"))
        #expect(text.contains("for \(AppSettings.rawCaptureRetentionHours.defaultValue) hours by default"))
        #expect(text.contains("for \(AppSettings.idleThresholdMinutes.defaultValue) minutes"))
        #expect(text.contains("every \(RetentionJob.interval.components.seconds / 60) minutes"))
    }

    @Test("the current version lies in the setting's range")
    func versionInRange() {
        #expect(OnboardingContent.version >= 1)
        #expect(AppSettings.onboardingVersionRange.contains(OnboardingContent.version))
    }
}

@MainActor
@Suite("Onboarding model")
struct OnboardingModelTests {
    let store = InMemorySettingsStore()

    private func page(_ id: OnboardingPageID) -> OnboardingPage {
        OnboardingPage(id: id, title: "T", summary: "S", points: ["P"], signals: [])
    }

    private func makeModel(version: Int = 1) -> OnboardingModel {
        OnboardingModel(settings: store, pages: [page(.welcome), page(.activity), page(.controls)], version: version)
    }

    @Test("a first run starts incomplete on the first page")
    func firstRun() {
        let model = makeModel()
        #expect(!model.isComplete)
        #expect(model.index == 0)
        #expect(model.isFirstPage)
        #expect(!model.isLastPage)
        #expect(model.currentPage.id == .welcome)
        #expect(model.progressDescription == "Step 1 of 3")
    }

    @Test("next and back move one page and stop at the ends")
    func navigation() {
        let model = makeModel()
        model.back()
        #expect(model.index == 0)
        model.next()
        #expect(model.currentPage.id == .activity)
        #expect(model.progressDescription == "Step 2 of 3")
        model.next()
        model.next()
        #expect(model.index == 2)
        #expect(model.isLastPage)
        model.back()
        #expect(model.index == 1)
    }

    @Test("finish before the last page does nothing")
    func finishTooEarly() {
        let model = makeModel()
        var calls = 0
        model.onFinish { calls += 1 }
        model.next()
        model.finish()
        #expect(!model.isComplete)
        #expect(calls == 0)
        #expect(store.value(for: AppSettings.onboardingCompletedVersion) == 0)
    }

    @Test("finish on the last page persists the version and calls the handlers once")
    func finishPersists() {
        let model = makeModel(version: 3)
        var calls = 0
        model.onFinish { calls += 1 }
        model.onFinish { calls += 10 }
        model.next()
        model.next()
        model.finish()
        model.finish()
        #expect(model.isComplete)
        #expect(calls == 11)
        #expect(store.value(for: AppSettings.onboardingCompletedVersion) == 3)
        #expect(makeModel(version: 3).isComplete)
    }

    @Test("a completed onboarding runs a new handler at once, and finishing again does not repeat it")
    func alreadyComplete() {
        store.setValue(1, for: AppSettings.onboardingCompletedVersion)
        let model = makeModel()
        #expect(model.isComplete)
        var calls = 0
        model.onFinish { calls += 1 }
        #expect(calls == 1)
        model.next()
        model.next()
        model.finish()
        #expect(calls == 1)
    }

    @Test("a single page is both first and last and can be finished at once")
    func singlePage() {
        let model = OnboardingModel(settings: store, pages: [page(.welcome)], version: 1)
        #expect(model.isFirstPage)
        #expect(model.isLastPage)
        model.next()
        #expect(model.index == 0)
        model.finish()
        #expect(model.isComplete)
    }

    @Test("a newer version is shown again; an older one is still complete")
    func versions() {
        store.setValue(1, for: AppSettings.onboardingCompletedVersion)
        #expect(!makeModel(version: 2).isComplete)
        #expect(makeModel(version: 1).isComplete)
        store.setValue(5, for: AppSettings.onboardingCompletedVersion)
        #expect(makeModel(version: 2).isComplete)
    }

    @Test("a stored value of the wrong type counts as never finished")
    func wrongType() {
        store.setRawObject("yes", forName: AppSettings.onboardingCompletedVersion.name)
        #expect(!makeModel().isComplete)
        store.setRawObject(true, forName: AppSettings.onboardingCompletedVersion.name)
        #expect(!makeModel().isComplete)
    }

    @Test("the default pages are the shipped content")
    func defaultPages() {
        let model = OnboardingModel(settings: store)
        #expect(model.pages == OnboardingContent.pages)
        #expect(!model.isComplete)
        store.setValue(OnboardingContent.version, for: AppSettings.onboardingCompletedVersion)
        #expect(OnboardingModel(settings: store).isComplete)
    }
}
