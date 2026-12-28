import Foundation

enum OpenAIClientError: LocalizedError {
    case invalidURL(String)
    case missingCredentials
    case httpError(Int, String)
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let raw): return "无效的接口地址：\(raw)"
        case .missingCredentials: return "尚未配置 API Key 或完成 OAuth 授权，请前往「设置」填入。"
        case .httpError(let code, let body):
            let trimmed = String(body.prefix(400))
            return "接口请求失败 (HTTP \(code))：\(trimmed)"
        case .invalidResponse(let msg): return "响应解析失败：\(msg)"
        }
    }
}

struct StreamToolCallDelta {
    let index: Int
    let id: String?
    let name: String?
    let argumentsChunk: String?
}

enum LLMStreamEvent {
    case content(String)
    case reasoning(String)
    case toolCallDelta(StreamToolCallDelta)
    case finished
}

/// iOS 15.0–15.4 UTF-8 byte-safe SSE streaming delegate.
/// Buffers raw bytes until `\n` (0x0A) so multi-byte Chinese UTF-8 characters split across TCP frames never corrupt.
private final class ByteBufferedSSEDelegate: NSObject, URLSessionDataDelegate {
    private let lock = NSLock()
    private var lineBuffer = Data()
    private var errorBody = Data()
    private var statusCode: Int = 200
    private var isErrorStatus = false
    private let continuation: AsyncThrowingStream<String, Error>.Continuation

    init(continuation: AsyncThrowingStream<String, Error>.Continuation) {
        self.continuation = continuation
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse {
            lock.lock()
            statusCode = http.statusCode
            isErrorStatus = !(200...299).contains(http.statusCode)
            lock.unlock()
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if isErrorStatus {
            errorBody.append(data)
            lock.unlock()
            return
        }

        lineBuffer.append(data)
        var completedLines: [String] = []

        while let newlineIndex = lineBuffer.firstIndex(of: 0x0A) {
            var lineData = lineBuffer[lineBuffer.startIndex..<newlineIndex]
            if lineData.last == 0x0D {
                lineData = lineData.dropLast()
            }
            if let line = String(data: Data(lineData), encoding: .utf8) {
                completedLines.append(line)
            }
            lineBuffer.removeSubrange(lineBuffer.startIndex...newlineIndex)
        }
        lock.unlock()

        for line in completedLines {
            continuation.yield(line)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { session.finishTasksAndInvalidate() }
        lock.lock()
        let errFlag = isErrorStatus
        let code = statusCode
        let errText = String(data: errorBody, encoding: .utf8) ?? ""
        let remaining = lineBuffer
        lineBuffer.removeAll()
        lock.unlock()

        if let error = error {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                continuation.finish(throwing: CancellationError())
            } else {
                continuation.finish(throwing: error)
            }
            return
        }

        if errFlag {
            continuation.finish(throwing: OpenAIClientError.httpError(code, errText))
            return
        }

        if !remaining.isEmpty, let tail = String(data: remaining, encoding: .utf8), !tail.isEmpty {
            continuation.yield(tail)
        }

        continuation.finish()
    }
}

final class OpenAIClient {
    static let shared = OpenAIClient()

    func streamChatCompletion(
        profile: ProviderProfile,
        messagesPayload: [[String: Any]],
        toolsPayload: [[String: Any]]?
    ) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let url = profile.chatCompletionsURL else {
                        throw OpenAIClientError.invalidURL(profile.baseURL)
                    }

                    let bearer = try await OAuthService.shared.resolveBearerToken(for: profile)
                    let isLocalhost = profile.normalizedBaseURL.contains("127.0.0.1")
                        || profile.normalizedBaseURL.contains("localhost")
                        || profile.normalizedBaseURL.contains("192.168.")
                        || profile.normalizedBaseURL.contains("10.")
                    if bearer.isEmpty && !isLocalhost {
                        throw OpenAIClientError.missingCredentials
                    }

                    var body: [String: Any] = [
                        "model": profile.model.trimmingCharacters(in: .whitespacesAndNewlines),
                        "messages": messagesPayload,
                        "temperature": profile.temperature,
                        "stream": profile.streamEnabled
                    ]
                    if profile.maxTokens > 0 {
                        body["max_tokens"] = profile.maxTokens
                    }
                    if let tools = toolsPayload, !tools.isEmpty, profile.supportsTools {
                        body["tools"] = tools
                        body["tool_choice"] = "auto"
                    }

                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.timeoutInterval = 180
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    if profile.streamEnabled {
                        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    } else {
                        request.setValue("application/json", forHTTPHeaderField: "Accept")
                    }
                    if !bearer.isEmpty {
                        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
                    }
                    for (header, value) in profile.customHeaders where !header.isEmpty {
                        request.setValue(value, forHTTPHeaderField: header)
                    }
                    request.httpBody = try JSONSerialization.data(withJSONObject: body)

                    if profile.streamEnabled {
                        try await performStreamingRequest(request: request, continuation: continuation)
                    } else {
                        try await performNonStreamingRequest(request: request, continuation: continuation)
                    }
                    continuation.yield(.finished)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func performStreamingRequest(
        request: URLRequest,
        continuation: AsyncThrowingStream<LLMStreamEvent, Error>.Continuation
    ) async throws {
        let lineStream = AsyncThrowingStream<String, Error> { lineContinuation in
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 180
            config.timeoutIntervalForResource = 600
            config.requestCachePolicy = .reloadIgnoringLocalCacheData

            let delegate = ByteBufferedSSEDelegate(continuation: lineContinuation)
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            let dataTask = session.dataTask(with: request)
            dataTask.resume()

            lineContinuation.onTermination = { _ in
                dataTask.cancel()
                session.invalidateAndCancel()
            }
        }

        for try await rawLine in lineStream {
            try Task.checkCancellation()
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix(":") {
                continue
            }

            let payloadString: String
            if trimmed.hasPrefix("data:") {
                payloadString = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            } else if trimmed.hasPrefix("{") {
                // Some relays return a single JSON object even when stream=true
                payloadString = trimmed
            } else {
                continue
            }

            if payloadString == "[DONE]" {
                break
            }

            guard let jsonData = payloadString.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                continue
            }

            if let errObj = json["error"] as? [String: Any] {
                let msg = (errObj["message"] as? String) ?? payloadString
                throw OpenAIClientError.httpError(400, msg)
            }

            guard let choices = json["choices"] as? [[String: Any]], let first = choices.first else {
                continue
            }

            if let delta = first["delta"] as? [String: Any] {
                emitEvents(from: delta, to: continuation)
            } else if let message = first["message"] as? [String: Any] {
                emitEvents(from: message, to: continuation)
            }
        }
    }

    private func performNonStreamingRequest(
        request: URLRequest,
        continuation: AsyncThrowingStream<LLMStreamEvent, Error>.Continuation
    ) async throws {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw OpenAIClientError.invalidResponse("无有效 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw OpenAIClientError.httpError(http.statusCode, body)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw OpenAIClientError.invalidResponse(String(body.prefix(300)))
        }
        emitEvents(from: message, to: continuation)
    }

    private func emitEvents(
        from dict: [String: Any],
        to continuation: AsyncThrowingStream<LLMStreamEvent, Error>.Continuation
    ) {
        if let reasoning = (dict["reasoning_content"] as? String) ?? (dict["reasoning"] as? String), !reasoning.isEmpty {
            continuation.yield(.reasoning(reasoning))
        }
        if let content = dict["content"] as? String, !content.isEmpty {
            continuation.yield(.content(content))
        }
        if let toolCalls = dict["tool_calls"] as? [[String: Any]] {
            for (fallbackIdx, tc) in toolCalls.enumerated() {
                let idx = (tc["index"] as? Int) ?? fallbackIdx
                let id = tc["id"] as? String
                let fn = tc["function"] as? [String: Any]
                let name = fn?["name"] as? String
                let args = fn?["arguments"] as? String
                continuation.yield(.toolCallDelta(StreamToolCallDelta(index: idx, id: id, name: name, argumentsChunk: args)))
            }
        }
    }

    // MARK: - Models Discovery & Health Check

    func fetchModels(profile: ProviderProfile) async throws -> [String] {
        guard let url = profile.modelsURL else {
            throw OpenAIClientError.invalidURL(profile.baseURL)
        }
        let bearer = try await OAuthService.shared.resolveBearerToken(for: profile)

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !bearer.isEmpty {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        for (header, value) in profile.customHeaders where !header.isEmpty {
            request.setValue(value, forHTTPHeaderField: header)
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw OpenAIClientError.invalidResponse("无响应")
        }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw OpenAIClientError.httpError(http.statusCode, body)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else {
            throw OpenAIClientError.invalidResponse("接口未返回标准 OpenAI models 列表")
        }

        let ids = list.compactMap { $0["id"] as? String }.sorted()
        return ids
    }

    func testConnection(profile: ProviderProfile) async throws -> String {
        let testMessages: [[String: Any]] = [
            ["role": "user", "content": "Reply with just OK."]
        ]
        var reply = ""
        for try await event in streamChatCompletion(profile: profile, messagesPayload: testMessages, toolsPayload: nil) {
            if case .content(let chunk) = event {
                reply += chunk
            }
        }
        let cleaned = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "连接成功（模型已响应）" : "连接成功：\(cleaned)"
    }
}
