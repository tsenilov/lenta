import LentaCore
import AppKit
import Sparkle

extension AppUpdateService {
    func showUpdatePermissionRequest(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }
    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        cancelUpdate = cancellation; stage = "checking"; setDriverStatus(L10n.tr("Проверяем обновления…"))
    }
    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        offeredVersion = appcastItem.displayVersionString
        releaseNotes = offeredNotes ?? ReleaseNotes.localized(appcastItem.itemDescription ?? "", language: L10n.language)
        downloadExercise?.offered(state.stage)
        presentOffer(at: state.stage, reply: reply)
    }
    func presentOffer(at updateStage: SPUUserUpdateStage, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        resetRelaunchPlan()
        // A resumed installation is already staged. Dismissing it would
        // preserve installation on quit, and accepting it relaunches immediately.
        if updateStage == .installing {
            showReady(toInstallAndRelaunch: reply)
            return
        }
        updateReply = reply; cancelUpdate = { reply(.dismiss) }; stage = "available"; progress = nil
        setDriverStatus(L10n.tr("Доступна Lenta {0}", arguments: [offeredVersion ?? ""]))
    }
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}
    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        resetRelaunchPlan()
        stage = "current"; progress = nil; setDriverStatus(L10n.tr("Установлена актуальная версия {0}", arguments: [String(describing: currentVersion)])); acknowledgement()
    }
    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        resetRelaunchPlan()
        progress = nil
        reportUpdateFailure(error)
        acknowledgement()
    }
    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        cancelUpdate = cancellation; stage = "downloading"; progress = 0; downloadedBytes = 0; expectedBytes = 0
        setDriverStatus(L10n.tr("Загружаем обновление…"))
        handleDownloadStart()
    }
    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        guard expectedContentLength <= (signedArchiveLength ?? 999_999_999) else {
            cancelCurrentUpdate()
            return
        }
        expectedBytes = expectedContentLength
        updateDownloadProgress()
    }
    func showDownloadDidReceiveData(ofLength length: UInt64) {
        let limit = signedArchiveLength ?? 999_999_999
        guard downloadedBytes <= limit, length <= limit - downloadedBytes else {
            cancelCurrentUpdate()
            return
        }
        downloadedBytes += length
        updateDownloadProgress()
    }
    private func updateDownloadProgress() {
        progress = expectedBytes > 0 ? min(1, Double(downloadedBytes) / Double(expectedBytes)) : nil
    }
    func showDownloadDidStartExtractingUpdate() { cancelUpdate = nil; stage = "extracting"; progress = 0; setDriverStatus(L10n.tr("Проверяем подпись и готовим установку…")) }
    func showExtractionReceivedProgress(_ progress: Double) { self.progress = min(1, max(0, progress)) }
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        updateReply = reply; cancelUpdate = { reply(.skip) }; stage = "ready"; progress = 1
        setDriverStatus(L10n.tr("Готово к установке. Lenta будет перезапущена."))
        handlePreparedUpdate()
    }
    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        stage = "installing"; progress = nil; setDriverStatus(L10n.tr("Устанавливаем обновление…"))
    }
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        resetRelaunchPlan()
        stage = "current"; progress = nil; setDriverStatus(L10n.tr("Обновление установлено")); acknowledgement()
    }
    func dismissUpdateInstallation() { resetRelaunchPlan(); updateReply = nil; cancelUpdate = nil; if stage != "error" && stage != "current" { stage = "idle" }; progress = nil }
    func showUpdateInFocus() { willShowUpdate?() }
}
