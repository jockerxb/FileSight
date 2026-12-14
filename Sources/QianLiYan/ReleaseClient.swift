import Foundation
import UpdateKit

// A single user-initiated request. Only the bundled XPC service can contact GitHub.
@MainActor
final class ReleaseClient {
    private var connection: NSXPCConnection?

    func check(_ completion: @escaping (Release?) -> Void) {
        cancel()
        guard let id = Bundle.main.bundleIdentifier else { completion(nil); return }
        let request = NSXPCConnection(serviceName: id + ".ReleaseCheck")
        connection = request
        request.remoteObjectInterface = NSXPCInterface(with: ReleaseChecking.self)
        let finish: (String?) -> Void = { [weak self, weak request] tag in
            DispatchQueue.main.async { [weak self, weak request] in
                guard let self, let request, self.connection === request else { return }
                self.cancel()
                completion(tag.flatMap(Release.init(tag:)))
            }
        }
        request.invalidationHandler = { finish(nil) }
        request.interruptionHandler = { finish(nil) }
        request.resume()
        let proxy = request.remoteObjectProxyWithErrorHandler { _ in finish(nil) } as? ReleaseChecking
        proxy?.latestRelease(withReply: finish)
        DispatchQueue.main.asyncAfter(deadline: .now() + 18) { finish(nil) }
    }

    func cancel() {
        let old = connection
        connection = nil
        old?.invalidate()
    }
}
