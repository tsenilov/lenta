import Combine
import Network

/// Observe local connectivity only. A usable path does not guarantee Drive access.
enum SyncNetworkMonitor {
    static func observe(_ change: @escaping @MainActor (Bool) -> Void) -> AnyCancellable {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let available = path.status == .satisfied
            DispatchQueue.main.async { change(available) }
        }
        monitor.start(queue: DispatchQueue(label: "org.lenta.sync.network"))
        return AnyCancellable { monitor.cancel() }
    }
}
