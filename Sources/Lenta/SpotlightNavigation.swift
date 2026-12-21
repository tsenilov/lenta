import CoreSpotlight
import Foundation

/// AppKit may deliver either callback before the initial history has loaded.
/// Keep only the latest item ID and resolve it against the live library at presentation time.
@MainActor final class SpotlightNavigation {
    private var launchFromSpotlight = false
    private var pendingID: UUID?
    private var preview: ((UUID) -> Bool)?

    func willContinue(_ activityType: String) -> Bool {
        guard activityType == CSSearchableItemActionType else { return false }
        if preview == nil {
            launchFromSpotlight = true
            pendingID = nil
        }
        return true
    }

    func receive(_ activity: NSUserActivity) -> Bool {
        guard willContinue(activity.activityType),
              let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let id = SpotlightIndex.clipID(from: identifier) else { return false }
        if let preview { return preview(id) }
        pendingID = id
        return true
    }

    /// Suppress the normal launch panel even when the requested item is no longer available.
    func start(preview: @escaping (UUID) -> Bool) -> Bool {
        self.preview = preview
        if let id = pendingID {
            pendingID = nil
            _ = preview(id)
        }
        return launchFromSpotlight
    }
}
