import Foundation
import UpdateKit

final class ReleaseService: NSObject, NSXPCListenerDelegate, ReleaseChecking, URLSessionTaskDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: ReleaseChecking.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func latestRelease(withReply reply: @escaping (String?) -> Void) {
        let url = URL(string: "https://api.github.com/repos/jockerxb/FileSight/releases?per_page=100")!
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 15
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("FileSight-UpdateCheck", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        session.dataTask(with: request) { data, response, error in
            defer { session.finishTasksAndInvalidate() }
            guard error == nil, let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url == url, let data, data.count < 8_000_000,
                  let latest = try? Release.latest(from: data) else {
                reply(nil)
                return
            }
            reply(latest.tag)
        }.resume()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

let service = ReleaseService()
let listener = NSXPCListener.service()
listener.delegate = service
listener.resume()
