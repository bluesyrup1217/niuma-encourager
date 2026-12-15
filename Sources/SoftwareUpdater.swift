import AppKit
import Combine
import Foundation
import Sparkle

struct UpdatePrompt: Equatable {
    enum Stage: Equatable {
        case available(isPreview: Bool = false)
        case downloading(progress: Double?)
        case extracting(progress: Double)
        case readyToRelaunch(isPreview: Bool = false)
        case installing
    }

    let version: String
    let displayVersion: String
    let stage: Stage

    var isDismissible: Bool {
        switch stage {
        case .available, .readyToRelaunch: return true
        case .downloading, .extracting, .installing: return false
        }
    }

    var isPreview: Bool {
        switch stage {
        case .available(let preview), .readyToRelaunch(let preview): return preview
        case .downloading, .extracting, .installing: return false
        }
    }
}

@MainActor
final class SoftwareUpdater: NSObject, ObservableObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    nonisolated static let bundleVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0.0.0"
    nonisolated static let displayVersion = Bundle.main.object(forInfoDictionaryKey: "NiumaDisplayVersion") as? String
        ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        ?? "未知"

    private static let dismissedVersionKey = "lastDismissedUpdateVersionV1"

    @Published private(set) var canCheck = false
    @Published private(set) var automaticallyChecks = false
    @Published private(set) var automaticallyInstalls = false
    @Published private(set) var lastCheck: Date?
    @Published private(set) var activePrompt: UpdatePrompt?

    var onBringPromptToFocus: (() -> Void)?

    private let defaults: UserDefaults
    private var dismissedVersion: String? {
        didSet {
            if let dismissedVersion {
                defaults.set(dismissedVersion, forKey: Self.dismissedVersionKey)
            } else {
                defaults.removeObject(forKey: Self.dismissedVersionKey)
            }
        }
    }
    private var stagedOnQuitItem: SUAppcastItem?
    private var pendingPushVersion: String?
    private var pushClient: UpdatePushClient?
    private var wakeObserver: NSObjectProtocol?
    private var started = false

    private lazy var standardDriver = SPUStandardUserDriver(hostBundle: .main, delegate: self)
    private lazy var quickDriver = QuickUpdateUserDriver(standard: standardDriver)
    private lazy var updater = SPUUpdater(
        hostBundle: .main,
        applicationBundle: .main,
        userDriver: quickDriver,
        delegate: self
    )

    override init() {
        defaults = .standard
        dismissedVersion = defaults.string(forKey: Self.dismissedVersionKey)
        super.init()
        configureBindings()
    }

    deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    private func configureBindings() {
        quickDriver.onPromptChanged = { [weak self] prompt in
            guard let self else { return }
            if let prompt {
                self.stagedOnQuitItem = nil
                self.activePrompt = prompt
            } else if self.stagedOnQuitItem == nil, self.activePrompt?.isPreview != true {
                self.activePrompt = nil
            }
        }
        quickDriver.shouldSuppressBackgroundPrompt = { [weak self] item in
            self?.dismissedVersion == item.versionString
        }
        quickDriver.onBringPopupToFocus = { [weak self] in
            self?.onBringPromptToFocus?()
        }

        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automaticallyChecks)
        updater.publisher(for: \.automaticallyDownloadsUpdates).assign(to: &$automaticallyInstalls)
        updater.publisher(for: \.lastUpdateCheckDate).assign(to: &$lastCheck)

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.started, self.automaticallyChecks else { return }
                self.pushClient?.reconnectNow()
            }
        }
    }

    func start() {
        guard !started else { return }
        do {
            try updater.start()
            started = true
        } catch {
            NSLog("启动软件更新器失败: %@", error.localizedDescription)
            return
        }
        if let feedURL = updater.feedURL, let eventsURL = UpdatePushEndpoint.eventsURL(fromFeedURL: feedURL) {
            pushClient = UpdatePushClient(url: eventsURL) { [weak self] message in
                self?.handlePushMessage(message)
            }
        }
        syncPushClientState()
    }

    func stop() {
        pushClient?.stop()
    }

    func check() {
        dismissedVersion = nil
        if quickDriver.handlesCurrentSession {
            onBringPromptToFocus?()
            return
        }
        if activePrompt?.isPreview == true {
            activePrompt = nil
        }
        updater.checkForUpdates()
    }

    func setAutomaticChecks(_ enabled: Bool) {
        updater.automaticallyChecksForUpdates = enabled
        syncPushClientState()
        if !enabled, let prompt = activePrompt, prompt.isDismissible, !prompt.isPreview {
            dismissPrompt(rememberVersion: false)
        }
    }

    func setAutomaticInstallation(_ enabled: Bool) {
        updater.automaticallyDownloadsUpdates = enabled
    }

    func previewPrompt() {
        if let prompt = activePrompt, !prompt.isPreview {
            onBringPromptToFocus?()
            return
        }
        activePrompt = UpdatePrompt(
            version: "preview",
            displayVersion: Self.previewVersionString,
            stage: .available(isPreview: true)
        )
        onBringPromptToFocus?()
    }

    func performPrimaryPromptAction() {
        guard let prompt = activePrompt else { return }
        if prompt.isPreview {
            activePrompt = nil
            return
        }
        if quickDriver.hasPendingChoice {
            quickDriver.acceptPendingChoice()
            return
        }
        if quickDriver.retryPendingTermination() {
            return
        }
        if let item = stagedOnQuitItem {
            stagedOnQuitItem = nil
            quickDriver.autoInstallStagedVersion = item.versionString
            activePrompt = UpdatePrompt(
                version: item.versionString,
                displayVersion: item.displayVersionString,
                stage: .installing
            )
            updater.checkForUpdates()
        }
    }

    func cancelPromptDownload() {
        quickDriver.cancelDownload()
    }

    func dismissPrompt(rememberVersion: Bool) {
        guard let prompt = activePrompt else { return }
        if prompt.isPreview {
            activePrompt = nil
            return
        }
        guard prompt.isDismissible else { return }
        if rememberVersion {
            dismissedVersion = prompt.version
        }
        stagedOnQuitItem = nil
        if quickDriver.hasPendingChoice {
            quickDriver.dismissPendingChoice()
        }
        activePrompt = nil
    }

    private func syncPushClientState() {
        guard started else { return }
        if updater.automaticallyChecksForUpdates {
            pushClient?.start()
        } else {
            pushClient?.stop()
        }
    }

    private func handlePushMessage(_ message: UpdatePushMessage) {
        guard started, updater.automaticallyChecksForUpdates else { return }
        let current = UpdateVersion(Self.bundleVersion)
        let activeVersion = activePrompt.flatMap { $0.isPreview ? nil : $0.version }
        guard UpdatePushDecision.shouldTriggerCheck(
            currentVersion: current,
            dismissedVersion: dismissedVersion,
            activePromptVersion: activeVersion,
            message: message
        ) else { return }

        if updater.sessionInProgress {
            pendingPushVersion = message.version
            return
        }
        pendingPushVersion = nil
        updater.checkForUpdatesInBackground()
    }

    private static var previewVersionString: String {
        if let parsed = UpdateVersion(bundleVersion) {
            return "\(parsed.major).\(parsed.minor).\(parsed.patch + 1)"
        }
        return displayVersion
    }

    // MARK: - SPUUpdaterDelegate

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        if dismissedVersion != item.versionString {
            stagedOnQuitItem = item
            activePrompt = UpdatePrompt(
                version: item.versionString,
                displayVersion: item.displayVersionString,
                stage: .readyToRelaunch()
            )
        }
        return false
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        guard let queued = pendingPushVersion else { return }
        pendingPushVersion = nil
        guard started, updater.automaticallyChecksForUpdates,
              let current = UpdateVersion(Self.bundleVersion),
              let incoming = UpdateVersion(queued),
              incoming > current,
              dismissedVersion != queued,
              !updater.sessionInProgress else { return }
        let activeVersion = activePrompt.flatMap { $0.isPreview ? nil : $0.version }
        if let active = activeVersion.flatMap(UpdateVersion.init), active >= incoming { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.started, self.updater.automaticallyChecksForUpdates,
                  !self.updater.sessionInProgress else { return }
            self.updater.checkForUpdatesInBackground()
        }
    }

    // MARK: - SPUStandardUserDriverDelegate

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverRequestsVersionDisplayer() -> (any SUVersionDisplay)? {
        UpdateVersionDisplay()
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                              forUpdate update: SUAppcastItem,
                                                              state: SPUUserUpdateState) {
        if handleShowingUpdate && !state.userInitiated {
            DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
        }
    }
}

@MainActor
private final class QuickUpdateUserDriver: NSObject, SPUUserDriver {
    private let standard: SPUStandardUserDriver

    private(set) var handlesCurrentSession = false
    var autoInstallStagedVersion: String?
    var onPromptChanged: ((UpdatePrompt?) -> Void)?
    var shouldSuppressBackgroundPrompt: ((SUAppcastItem) -> Bool)?
    var onBringPopupToFocus: (() -> Void)?

    private var currentItem: SUAppcastItem?
    private var pendingChoiceReply: ((SPUUserUpdateChoice) -> Void)?
    private var pendingChoiceIsReadyToInstall = false
    private var downloadCancellation: (() -> Void)?
    private var retryTerminationHandler: (() -> Void)?
    private var expectedBytes: UInt64 = 0
    private var downloadedBytes: UInt64 = 0

    var hasPendingChoice: Bool { pendingChoiceReply != nil }

    init(standard: SPUStandardUserDriver) {
        self.standard = standard
        super.init()
    }

    func acceptPendingChoice() {
        guard let reply = pendingChoiceReply else { return }
        let readyToInstall = pendingChoiceIsReadyToInstall
        pendingChoiceReply = nil
        pendingChoiceIsReadyToInstall = false
        if let item = currentItem {
            onPromptChanged?(UpdatePrompt(
                version: item.versionString,
                displayVersion: item.displayVersionString,
                stage: readyToInstall ? .installing : .downloading(progress: nil)
            ))
        }
        reply(.install)
    }

    func retryPendingTermination() -> Bool {
        guard let retry = retryTerminationHandler else { return false }
        retry()
        return true
    }

    func dismissPendingChoice() {
        guard let reply = pendingChoiceReply else { return }
        pendingChoiceReply = nil
        pendingChoiceIsReadyToInstall = false
        resetSession()
        reply(.dismiss)
    }

    func cancelDownload() {
        let cancel = downloadCancellation
        downloadCancellation = nil
        cancel?()
    }

    private func resetSession() {
        handlesCurrentSession = false
        autoInstallStagedVersion = nil
        currentItem = nil
        pendingChoiceReply = nil
        pendingChoiceIsReadyToInstall = false
        downloadCancellation = nil
        retryTerminationHandler = nil
        expectedBytes = 0
        downloadedBytes = 0
        onPromptChanged?(nil)
    }

    private func publishStage(_ stage: UpdatePrompt.Stage) {
        guard let item = currentItem else { return }
        onPromptChanged?(UpdatePrompt(
            version: item.versionString,
            displayVersion: item.displayVersionString,
            stage: stage
        ))
    }

    // MARK: - SPUUserDriver

    func show(_ request: SPUUpdatePermissionRequest,
              reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        standard.show(request, reply: reply)
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        if autoInstallStagedVersion != nil {
            return
        }
        handlesCurrentSession = false
        onPromptChanged?(nil)
        standard.showUserInitiatedUpdateCheck(cancellation: cancellation)
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if let target = autoInstallStagedVersion, target == appcastItem.versionString,
           state.stage == .installing {
            autoInstallStagedVersion = nil
            handlesCurrentSession = true
            currentItem = appcastItem
            publishStage(.installing)
            reply(.install)
            return
        }

        autoInstallStagedVersion = nil

        if state.userInitiated || appcastItem.isInformationOnlyUpdate {
            handlesCurrentSession = false
            onPromptChanged?(nil)
            standard.showUpdateFound(with: appcastItem, state: state, reply: reply)
            return
        }

        if shouldSuppressBackgroundPrompt?(appcastItem) == true {
            reply(.dismiss)
            return
        }

        handlesCurrentSession = true
        currentItem = appcastItem
        pendingChoiceReply = reply
        pendingChoiceIsReadyToInstall = state.stage == .installing
        let stage: UpdatePrompt.Stage = pendingChoiceIsReadyToInstall ? .readyToRelaunch() : .available()
        publishStage(stage)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        if !handlesCurrentSession {
            standard.showUpdateReleaseNotes(with: downloadData)
        }
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {
        if !handlesCurrentSession {
            standard.showUpdateReleaseNotesFailedToDownloadWithError(error)
        }
    }

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        let wasAutoInstalling = autoInstallStagedVersion != nil
        autoInstallStagedVersion = nil
        if handlesCurrentSession || wasAutoInstalling {
            resetSession()
            acknowledgement()
        } else {
            standard.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement)
        }
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        let wasQuick = handlesCurrentSession || autoInstallStagedVersion != nil
        if wasQuick {
            resetSession()
            NSApp.activate(ignoringOtherApps: true)
        }
        standard.showUpdaterError(error, acknowledgement: acknowledgement)
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        guard handlesCurrentSession else {
            standard.showDownloadInitiated(cancellation: cancellation)
            return
        }
        downloadCancellation = cancellation
        expectedBytes = currentItem?.contentLength ?? 0
        downloadedBytes = 0
        publishStage(.downloading(progress: expectedBytes > 0 ? 0 : nil))
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        guard handlesCurrentSession else {
            standard.showDownloadDidReceiveExpectedContentLength(expectedContentLength)
            return
        }
        if expectedContentLength > 0 {
            expectedBytes = expectedContentLength
        }
        let progress = expectedBytes > 0 ? min(1, Double(downloadedBytes) / Double(expectedBytes)) : nil
        publishStage(.downloading(progress: progress))
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        guard handlesCurrentSession else {
            standard.showDownloadDidReceiveData(ofLength: length)
            return
        }
        downloadedBytes &+= length
        let progress = expectedBytes > 0 ? min(1, Double(downloadedBytes) / Double(expectedBytes)) : nil
        publishStage(.downloading(progress: progress))
    }

    func showDownloadDidStartExtractingUpdate() {
        guard handlesCurrentSession else {
            standard.showDownloadDidStartExtractingUpdate()
            return
        }
        downloadCancellation = nil
        publishStage(.extracting(progress: 0))
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        guard handlesCurrentSession else {
            standard.showExtractionReceivedProgress(progress)
            return
        }
        publishStage(.extracting(progress: min(max(progress, 0), 1)))
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard handlesCurrentSession else {
            standard.showReady(toInstallAndRelaunch: reply)
            return
        }
        downloadCancellation = nil
        pendingChoiceReply = reply
        pendingChoiceIsReadyToInstall = true
        publishStage(.readyToRelaunch())
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {
        guard handlesCurrentSession else {
            standard.showInstallingUpdate(
                withApplicationTerminated: applicationTerminated,
                retryTerminatingApplication: retryTerminatingApplication
            )
            return
        }
        retryTerminationHandler = applicationTerminated ? nil : retryTerminatingApplication
        publishStage(.installing)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        guard handlesCurrentSession else {
            standard.showUpdateInstalledAndRelaunched(relaunched, acknowledgement: acknowledgement)
            return
        }
        resetSession()
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        if handlesCurrentSession {
            resetSession()
        } else {
            standard.dismissUpdateInstallation()
        }
    }

    func showUpdateInFocus() {
        if handlesCurrentSession {
            onBringPopupToFocus?()
        } else {
            standard.showUpdateInFocus()
        }
    }
}

private final class UpdateVersionDisplay: NSObject, SUVersionDisplay {
    func formatUpdateVersion(fromUpdate update: SUAppcastItem,
                             andBundleDisplayVersion current: AutoreleasingUnsafeMutablePointer<NSString>,
                             withBundleVersion bundleVersion: String) -> String {
        current.pointee = SoftwareUpdater.displayVersion as NSString
        return update.displayVersionString
    }

    func formatBundleDisplayVersion(_ bundleDisplayVersion: String, withBundleVersion bundleVersion: String,
                                    matchingUpdate: SUAppcastItem?) -> String {
        SoftwareUpdater.displayVersion
    }
}
