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

struct StreamToolCallComplete {
    let index: Int
    let id: String
    let name: String
    let fullArguments: String
}

enum LLMStreamEvent {
    case content(String)
    case reasoning(String)
    case toolCallDelta(StreamToolCallDelta)
    case toolCallComplete(StreamToolCallComplete)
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

/// OpenAI Responses API (`/v1/responses`) native streaming & tool-calling client.
final class OpenAIClient {
    static let shared = OpenAIClient()

    func streamResponse(
        profile: ProviderProfile,
        instructions: String?,
        inputItems: [[String: Any]],
        toolsPayload: [[String: Any]]?
    ) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let url = profile.responsesURL else {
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

                    let modelName = profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
                    var body: [String: Any] = [
                        "model": modelName,
                        "input": inputItems,
                        "stream": profile.streamEnabled,
                        "store": false
                    ]

                    if let inst = instructions?.trimmingCharacters(in: .whitespacesAndNewlines), !inst.isEmpty {
                        body["instructions"] = inst
                    }

                    if profile.reasoningEffort != .off {
                        var reasoningObj: [String: Any] = [
                            "effort": profile.reasoningEffort.rawValue
                        ]
                        if profile.reasoningEffort != .none && profile.reasoningSummary != .none {
                            reasoningObj["summary"] = profile.reasoningSummary.rawValue
                        }
                        body["reasoning"] = reasoningObj
                    }

                    // Avoid passing temperature to reasoning models (GPT-5 / o-series) when reasoning is active
                    let lowerModel = modelName.lowercased()
                    let isReasoningFamily = lowerModel.hasPrefix("o1")
                        || lowerModel.hasPrefix("o3")
                        || lowerModel.hasPrefix("o4")
                        || lowerModel.hasPrefix("gpt-5")
                    let reasoningActive = profile.reasoningEffort != .off && profile.reasoningEffort != .none
                    if !isReasoningFamily && !reasoningActive {
                        body["temperature"] = profile.temperature
                    }

                    if profile.maxTokens > 0 {
                        body["max_output_tokens"] = profile.maxTokens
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

    // MARK: - Responses API SSE Stream Parser

    private func performStreamingRequest(
        request: URLRequest,
        continuation: AsyncThrowingStream<LLMStreamEvent, Error>.Continuation
    ) async throws {
        let lineStream = AsyncThrowingStream<String, Error> { lineContinuation in
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 180
            config.timeoutIntervalForResource = 600
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.waitsForConnectivity = true
            config.allowsCellularAccess = true
            config.allowsExpensiveNetworkAccess = true
            config.allowsConstrainedNetworkAccess = true

            let delegate = ByteBufferedSSEDelegate(continuation: lineContinuation)
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            let dataTask = session.dataTask(with: request)
            dataTask.resume()

            lineContinuation.onTermination = { _ in
                dataTask.cancel()
                session.invalidateAndCancel()
            }
        }

        var currentEventName: String = ""
        var itemIDToIndex: [String: Int] = [:]
        var nextFallbackIndex: Int = 0
        var receivedAnyText = false
        var receivedAnyToolCall = false

        for try await rawLine in lineStream {
            try Task.checkCancellation()
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix(":") {
                continue
            }

            if trimmed.hasPrefix("event:") {
                currentEventName = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                continue
            }

            let payloadString: String
            if trimmed.hasPrefix("data:") {
                payloadString = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            } else if trimmed.hasPrefix("{") {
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

            let eventType = (json["type"] as? String) ?? currentEventName

            switch eventType {
            case "response.output_text.delta":
                if let delta = json["delta"] as? String, !delta.isEmpty {
                    receivedAnyText = true
                    continuation.yield(.content(delta))
                }

            case "response.reasoning_summary_text.delta",
                 "response.reasoning_text.delta",
                 "response.reasoning.delta":
                if let delta = json["delta"] as? String, !delta.isEmpty {
                    continuation.yield(.reasoning(delta))
                }

            case "response.output_item.added":
                if let item = json["item"] as? [String: Any],
                   (item["type"] as? String) == "function_call" {
                    let outputIdx = (json["output_index"] as? Int) ?? nextFallbackIndex
                    nextFallbackIndex = max(nextFallbackIndex, outputIdx + 1)

                    if let itemID = item["id"] as? String, !itemID.isEmpty {
                        itemIDToIndex[itemID] = outputIdx
                    }
                    let callID = (item["call_id"] as? String)
                        ?? (item["id"] as? String)
                        ?? "call_\(UUID().uuidString.prefix(8))"
                    let name = item["name"] as? String
                    let initialArgs = item["arguments"] as? String

                    receivedAnyToolCall = true
                    continuation.yield(.toolCallDelta(StreamToolCallDelta(
                        index: outputIdx,
                        id: callID,
                        name: name,
                        argumentsChunk: (initialArgs?.isEmpty == false) ? initialArgs : nil
                    )))
                }

            case "response.function_call_arguments.delta":
                let itemID = json["item_id"] as? String
                let outputIdx: Int
                if let idx = json["output_index"] as? Int {
                    outputIdx = idx
                } else if let iid = itemID, let mapped = itemIDToIndex[iid] {
                    outputIdx = mapped
                } else {
                    outputIdx = max(0, nextFallbackIndex - 1)
                }
                if let iid = itemID, !iid.isEmpty {
                    itemIDToIndex[iid] = outputIdx
                }
                if let delta = json["delta"] as? String, !delta.isEmpty {
                    receivedAnyToolCall = true
                    continuation.yield(.toolCallDelta(StreamToolCallDelta(
                        index: outputIdx,
                        id: nil,
                        name: nil,
                        argumentsChunk: delta
                    )))
                }

            case "response.output_item.delta":
                // Handle alternate Responses relay delta envelopes
                if let deltaObj = json["delta"] as? [String: Any] {
                    let outputIdx = (json["output_index"] as? Int) ?? max(0, nextFallbackIndex - 1)
                    if let argsDelta = deltaObj["arguments"] as? String, !argsDelta.isEmpty {
                        receivedAnyToolCall = true
                        continuation.yield(.toolCallDelta(StreamToolCallDelta(
                            index: outputIdx,
                            id: nil,
                            name: nil,
                            argumentsChunk: argsDelta
                        )))
                    } else if let textDelta = deltaObj["text"] as? String, !textDelta.isEmpty {
                        receivedAnyText = true
                        continuation.yield(.content(textDelta))
                    }
                }

            case "response.output_item.done":
                if let item = json["item"] as? [String: Any],
                   (item["type"] as? String) == "function_call" {
                    let outputIdx: Int
                    if let idx = json["output_index"] as? Int {
                        outputIdx = idx
                    } else if let iid = item["id"] as? String, let mapped = itemIDToIndex[iid] {
                        outputIdx = mapped
                    } else {
                        outputIdx = nextFallbackIndex
                        nextFallbackIndex += 1
                    }
                    let callID = (item["call_id"] as? String)
                        ?? (item["id"] as? String)
                        ?? "call_\(UUID().uuidString.prefix(8))"
                    let name = (item["name"] as? String) ?? ""
                    let args = (item["arguments"] as? String) ?? "{}"
                    if !name.isEmpty {
                        receivedAnyToolCall = true
                        continuation.yield(.toolCallComplete(StreamToolCallComplete(
                            index: outputIdx,
                            id: callID,
                            name: name,
                            fullArguments: args
                        )))
                    }
                }

            case "response.failed":
                if let resp = json["response"] as? [String: Any],
                   let err = resp["error"] as? [String: Any],
                   let msg = err["message"] as? String {
                    throw OpenAIClientError.httpError(400, msg)
                }
                throw OpenAIClientError.httpError(400, "Responses 请求失败：\(payloadString)")

            case "error":
                let msg = (json["message"] as? String) ?? payloadString
                throw OpenAIClientError.httpError(400, msg)

            case "response.completed", "response.incomplete":
                // Fallback if a relay skipped delta events and only returned the completed response object
                if !receivedAnyText && !receivedAnyToolCall,
                   let resp = json["response"] as? [String: Any] {
                    emitEventsFromResponseObject(resp, to: continuation)
                }

            default:
                // Fallback if server returned a full non-streamed Responses JSON directly
                if json["output"] != nil && !receivedAnyText && !receivedAnyToolCall {
                    emitEventsFromResponseObject(json, to: continuation)
                }
            }
        }
    }

    // MARK: - Non-Streaming Responses API

    private func performNonStreamingRequest(
        request: URLRequest,
        continuation: AsyncThrowingStream<LLMStreamEvent, Error>.Continuation
    ) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 180
        config.timeoutIntervalForResource = 600
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = true
        config.allowsCellularAccess = true
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw OpenAIClientError.invalidResponse("无有效 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw OpenAIClientError.httpError(http.statusCode, body)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw OpenAIClientError.invalidResponse(String(body.prefix(300)))
        }
        if let err = json["error"] as? [String: Any], let msg = err["message"] as? String {
            throw OpenAIClientError.httpError(400, msg)
        }
        emitEventsFromResponseObject(json, to: continuation)
    }

    private func emitEventsFromResponseObject(
        _ resp: [String: Any],
        to continuation: AsyncThrowingStream<LLMStreamEvent, Error>.Continuation
    ) {
        var emittedText = false
        if let outputItems = resp["output"] as? [[String: Any]] {
            for (idx, item) in outputItems.enumerated() {
                let itemType = (item["type"] as? String) ?? ""
                switch itemType {
                case "message":
                    if let contentArr = item["content"] as? [[String: Any]] {
                        for part in contentArr {
                            let pType = (part["type"] as? String) ?? ""
                            if (pType == "output_text" || pType == "text"),
                               let text = part["text"] as? String, !text.isEmpty {
                                emittedText = true
                                continuation.yield(.content(text))
                            }
                        }
                    }

                case "reasoning":
                    if let summaryArr = item["summary"] as? [[String: Any]] {
                        for part in summaryArr {
                            if let text = part["text"] as? String, !text.isEmpty {
                                continuation.yield(.reasoning(text))
                            }
                        }
                    } else if let contentArr = item["content"] as? [[String: Any]] {
                        for part in contentArr {
                            if let text = part["text"] as? String, !text.isEmpty {
                                continuation.yield(.reasoning(text))
                            }
                        }
                    }

                case "function_call":
                    let callID = (item["call_id"] as? String)
                        ?? (item["id"] as? String)
                        ?? "call_\(UUID().uuidString.prefix(8))"
                    let name = (item["name"] as? String) ?? ""
                    let args = (item["arguments"] as? String) ?? "{}"
                    if !name.isEmpty {
                        continuation.yield(.toolCallComplete(StreamToolCallComplete(
                            index: idx,
                            id: callID,
                            name: name,
                            fullArguments: args
                        )))
                    }

                default:
                    break
                }
            }
        }

        if !emittedText, let outputText = resp["output_text"] as? String, !outputText.isEmpty {
            continuation.yield(.content(outputText))
        }
    }

    // MARK: - Transient Network Drop Detection

    static func isTransientNetworkInterruption(_ error: Error) -> Bool {
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain {
            let codes: Set<Int> = [
                NSURLErrorNetworkConnectionLost,   // -1005
                NSURLErrorNotConnectedToInternet,  // -1009
                NSURLErrorTimedOut,                // -1001
                NSURLErrorCannotConnectToHost,     // -1004
                NSURLErrorDataNotAllowed           // -1020
            ]
            if codes.contains(nsErr.code) { return true }
        }
        if nsErr.domain == NSPOSIXErrorDomain {
            // 53 = ECONNABORTED (iOS background suspension), 54 = ECONNRESET, 57 = ENOTCONN
            if nsErr.code == 53 || nsErr.code == 54 || nsErr.code == 57 { return true }
        }
        if let underlying = nsErr.userInfo[NSUnderlyingErrorKey] as? Error {
            return isTransientNetworkInterruption(underlying)
        }
        return false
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

        return list.compactMap { $0["id"] as? String }.sorted()
    }

    func testConnection(profile: ProviderProfile) async throws -> String {
        let testInput: [[String: Any]] = [
            [
                "type": "message",
                "role": "user",
                "content": [
                    ["type": "input_text", "text": "Reply with just OK."]
                ]
            ]
        ]
        var reply = ""
        for try await event in streamResponse(
            profile: profile,
            instructions: nil,
            inputItems: testInput,
            toolsPayload: nil
        ) {
            if case .content(let chunk) = event {
                reply += chunk
            }
        }
        let cleaned = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "连接成功（Responses 接口已响应）" : "连接成功：\(cleaned)"
    }
}
