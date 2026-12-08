import AppKit
import notify

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var viewModel: CodexStatusViewModel?
    private var panelController: IslandPanelController?
    private var configurationService: CodexConfigurationService?
    private var navigation: IslandNavigation?
    private var agyCompletionToken: Int32 = NOTIFY_TOKEN_INVALID

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--probe") {
            Task {
                let code = await CodexProbe.run()
                exit(code)
            }
            return
        }

        if let flagIndex = CommandLine.arguments.firstIndex(of: "--render-preview"),
           CommandLine.arguments.indices.contains(flagIndex + 1) {
            do {
                let outputDirectory = URL(
                    fileURLWithPath: CommandLine.arguments[flagIndex + 1],
                    isDirectory: true
                )
                let outputs = try CodexPreviewRenderer.render(to: outputDirectory)
                outputs.forEach { print($0.path) }
                exit(EXIT_SUCCESS)
            } catch {
                fputs("preview_error=\(error.localizedDescription)\n", stderr)
                exit(EXIT_FAILURE)
            }
        }

        let canPersistSettings = !Bundle.main.isOnReadOnlyVolume
        if canPersistSettings {
            let installedExecutable = URL(fileURLWithPath: AgyActivity.installedExecutablePath)
            if Bundle.main.executableURL?.resolvingSymlinksInPath() == installedExecutable.resolvingSymlinksInPath(),
               let resources = Bundle.main.resourceURL {
                AgyActivity.upgradeInstalledPlugin(from: resources.appendingPathComponent("AgyActivityPlugin", isDirectory: true))
            }

            if Bundle.main.bundleIdentifier == IslandIdentity.bundleIdentifier {
                IslandDataMigration.migratePreferences()
            } else if Bundle.main.bundleIdentifier == nil {
                IslandDataMigration.migratePreferences(previousDomain: PreviousIslandIdentity.storageName,
                                                       currentDomain: ProcessInfo.processInfo.processName)
            }
            for key in ["remainingShowsCredits", "tokenChartShowsActual", "tokenChartShowsBilled"] {
                UserDefaults.standard.removeObject(forKey: "\(IslandIdentity.preferencePrefix)\(key)")
            }
        }

        let viewModel = CodexStatusViewModel()
        let configurationURL = IslandDataMigration.configurationURLForLaunch(allowMigration: canPersistSettings)
        let configurationService = CodexConfigurationService(
            storage: canPersistSettings ? .readWrite : .readOnly,
            fileURL: configurationURL
        )
        let initialInstalled = IslandQuotaAvailability.detect()
        let navigation = IslandNavigation(installedQuotaProviders: initialInstalled, persistPreferences: canPersistSettings)
        let panelController = IslandPanelController(viewModel: viewModel, configurationService: configurationService, navigation: navigation)

        self.viewModel = viewModel
        self.panelController = panelController
        self.configurationService = configurationService
        self.navigation = navigation

        if canPersistSettings {
            notify_register_dispatch(AgyActivity.completionNotificationName, &agyCompletionToken, .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.playAgyCompletionSound()
                }
            }
        }
        panelController.start()
        if navigation.isProviderEnabled(.codex) {
            viewModel.start()
        } else {
            viewModel.stop()
        }
        configurationService.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if agyCompletionToken != NOTIFY_TOKEN_INVALID {
            notify_cancel(agyCompletionToken)
            agyCompletionToken = NOTIFY_TOKEN_INVALID
        }
        panelController?.stop()
        viewModel?.stop()
        configurationService?.stop()
    }

    private func playAgyCompletionSound() {
        guard navigation?.isProviderEnabled(.antigravity) == true,
              let volume = TaskSoundPlayer.configuredCompletionVolume else { return }
        TaskSoundPlayer.playCompletion(volume: volume)
    }
}
