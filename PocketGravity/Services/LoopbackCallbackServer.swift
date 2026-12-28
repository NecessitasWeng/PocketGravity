import Foundation
import Network

/// Lightweight in-process 127.0.0.1 HTTP listener that catches OAuth localhost callbacks
/// (required by providers like OpenRouter PKCE and desktop/CLI OAuth flows) and redirects
/// immediately to `pocketgravity://oauth/callback?...` so ASWebAuthenticationSession closes cleanly.
final class LoopbackCallbackServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.pocketgravity.oauth.loopback")
    private var activePort: UInt16 = 0
    private var onCallback: ((URL) -> Void)?
    private var didDeliver = false

    func start(preferredPort: Int, onCallback: @escaping (URL) -> Void) throws -> UInt16 {
        stop()
        self.onCallback = onCallback
        self.didDeliver = false

        let candidatePorts: [UInt16]
        if preferredPort >= 1024 && preferredPort <= 65535 {
            candidatePorts = [UInt16(preferredPort), 0]
        } else {
            candidatePorts = [14555, 0]
        }

        var lastError: Error = NSError(domain: "LoopbackCallbackServer", code: -1, userInfo: [NSLocalizedDescriptionKey: "无法启动本地回环监听"])

        for portCandidate in candidatePorts {
            do {
                let boundPort = try startListener(on: portCandidate)
                self.activePort = boundPort
                return boundPort
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func startListener(on port: UInt16) throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if port > 0, let nwPort = NWEndpoint.Port(rawValue: port) {
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
        } else {
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        }

        let newListener = try NWListener(using: params)
        let semaphore = DispatchSemaphore(value: 0)
        var startError: Error?
        var resolvedPort: UInt16 = port

        newListener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if let actualPort = newListener.port?.rawValue, actualPort > 0 {
                    resolvedPort = actualPort
                }
                semaphore.signal()
            case .failed(let error):
                startError = error
                semaphore.signal()
            default:
                break
            }
        }

        newListener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }

        newListener.start(queue: queue)
        let waitResult = semaphore.wait(timeout: .now() + 3.0)
        if waitResult == .timedOut {
            newListener.cancel()
            throw NSError(domain: "LoopbackCallbackServer", code: -2, userInfo: [NSLocalizedDescriptionKey: "本地回环服务启动超时"])
        }
        if let err = startError {
            newListener.cancel()
            throw err
        }

        self.listener = newListener
        return resolvedPort
    }

    func stop() {
        listener?.cancel()
        listener = nil
        onCallback = nil
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            guard let self = self else {
                connection.cancel()
                return
            }
            guard let data = data, let requestText = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }

            // Parse first line: GET /callback?code=...&state=... HTTP/1.1
            let firstLine = requestText.components(separatedBy: "\r\n").first ?? ""
            let parts = firstLine.split(separator: " ")
            let target = parts.count >= 2 ? String(parts[1]) : "/"

            // Ignore favicon requests
            if target.hasPrefix("/favicon") {
                let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: notFound.data(using: .utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                })
                return
            }

            let queryString: String
            if let qIdx = target.firstIndex(of: "?") {
                queryString = String(target[target.index(after: qIdx)...])
            } else {
                queryString = ""
            }

            let redirectTarget = queryString.isEmpty
                ? "pocketgravity://oauth/callback"
                : "pocketgravity://oauth/callback?\(queryString)"

            let html = """
            <!doctype html>
            <html>
            <head>
              <meta charset="utf-8">
              <meta name="viewport" content="width=device-width,initial-scale=1">
              <title>PocketGravity 授权完成</title>
              <style>
                body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; background: #0B0E14; color: #F8FAFC; display:flex; align-items:center; justify-content:center; min-height:100vh; margin:0; text-align:center; padding:24px; }
                .card { background:#131823; border:1px solid #263147; border-radius:16px; padding:28px; max-width:340px; }
                a { display:inline-block; margin-top:16px; padding:10px 18px; background:#6366F1; color:#fff; border-radius:10px; text-decoration:none; font-weight:600; }
              </style>
            </head>
            <body>
              <div class="card">
                <h2>授权成功</h2>
                <p>正在自动返回 PocketGravity...</p>
                <a href="\(redirectTarget)">返回 App</a>
              </div>
              <script>window.location.href = "\(redirectTarget)";</script>
            </body>
            </html>
            """

            let headers = [
                "HTTP/1.1 302 Found",
                "Location: \(redirectTarget)",
                "Content-Type: text/html; charset=utf-8",
                "Content-Length: \(html.utf8.count)",
                "Connection: close",
                "",
                ""
            ].joined(separator: "\r\n")
            let response = headers + html

            connection.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in
                connection.cancel()
            })

            if !self.didDeliver, let url = URL(string: "http://127.0.0.1:\(self.activePort)\(target)") {
                self.didDeliver = true
                let cb = self.onCallback
                DispatchQueue.main.async {
                    cb?(url)
                }
            }
        }
    }
}
