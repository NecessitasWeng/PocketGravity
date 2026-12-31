import Foundation

enum OpenAIClientError: LocalizedError {
    case invalidURL(String)
    case missingCredentials
    case httpError(Int, String)
    case invalidResponse(String)
    case emptyStreamResponse(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "无效的接口地址：\(raw)"
        case .missingCredentials:
            return "尚未配置 API Key 或完成 OAuth 授权，请前往「设置」填入。"
        case .httpError(let code, let body):
            let trimmed = String(body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400))
            return "接口请求失败 (HTTP \(code))：\(trimmed.isEmpty ? "服务器未返回详细说明" : trimmed)"
        case .invalidResponse(let msg):
            return "响应解析失败：\(msg)"
        case .emptyStreamResponse(let sample):
            if sample.isEmpty {
                return "连接已关闭但未收到任何模型输出（可能是中转站提前断流或 SSE 格式不兼容）"
            }
            return "未解析到有效输出，末尾原始数据：\(sample)"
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
    case usage(TokenUsageSnapshot)
    case retrying(attempt: Int, maxAttempts: Int, reason: String)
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
            if errorBody.count < 16_384 {
                errorBody.append(data.prefix(16_384 - errorBody.count))
            }
            lock.unlock()
            return
        }

        lineBuffer.append(data)
        if lineBuffer.count > 8_388_608 {
            // Hard cap malformed single SSE line without newline to protect older iPhones from OOM
            lineBuffer = Data(lineBuffer.suffix(65_536))
        }
        var completedLines: [String] = []

        while let newlineIndex = lineBuffer.firstIndex(of: 0x0A) {
            var lineData = lineBuffer[lineBuffer.startIndex..<newlineIndex]
            if lineData.last == 0x0D {
                lineData = lineData.dropLast()
            }
            let line = String(data: Data(lineData), encoding: .utf8)
                ?? String(decoding: Data(lineData), as: UTF8.self)
            completedLines.append(line)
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

        if !remaining.isEmpty {
            let tail = String(data: remaining, encoding: .utf8) ?? String(decoding: remaining, as: UTF8.self)
            if !tail.isEmpty {
                continuation.yield(tail)
            }
        }

        continuation.finish()
    }
}

private final class StreamAttemptState {
    var emittedOutput = false
}

/// OpenAI Responses API (`/v1/responses`) native streaming & tool-calling client
/// with RFC-compliant SSE framing, anti-compression headers, and automatic pre-first-token retry.
final class OpenAIClient {
    static let shared = OpenAIClient()

    /// Transport-level headers that must not be manually overridden on iOS HTTP/2 URLSession.
    static let forbiddenCustomHeaders: Set<String> = [
        "host",
        "connection",
        "content-length",
        "transfer-encoding",
        "keep-alive",
        "upgrade",
        "proxy-connection",
        "te"
    ]

    static func sanitizeHeaderName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isForbiddenHeaderName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.isEmpty || lower.hasPrefix(":") || forbiddenCustomHeaders.contains(lower)
    }

    private func makeSessionConfiguration(timeoutRequest: TimeInterval = 300, timeoutResource: TimeInterval = 900) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutRequest
        config.timeoutIntervalForResource = timeoutResource
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = true
        config.allowsCellularAccess = true
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
        config.httpShouldUsePipelining = false
        config.urlCache = nil
        return config
    }

    private func applyCustomHeaders(from profile: ProviderProfile, to request: inout URLRequest) {
        for (rawKey, rawVal) in profile.customHeaders {
            let key = Self.sanitizeHeaderName(rawKey)
            let val = rawVal.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !Self.isForbiddenHeaderName(key), !val.isEmpty else { continue }
            request.setValue(val, forHTTPHeaderField: key)
        }
    }

    func streamResponse(
        profile: ProviderProfile,
        instructions: String?,
        inputItems: [[String: Any]],
        toolsPayload: [[String: Any]]?,
        requireCompletedResponse: Bool = false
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
                    request.timeoutInterval = 300
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    if profile.streamEnabled {
                        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                        // Critical for iOS 15 SSE: prevent proxies/CDNs from gzip/brotli buffering chunks
                        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                    } else {
                        request.setValue("application/json", forHTTPHeaderField: "Accept")
                    }
                    if !bearer.isEmpty {
                        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
                    }
                    applyCustomHeaders(from: profile, to: &request)
                    request.httpBody = try JSONSerialization.data(withJSONObject: body)

                    // Pre-first-token automatic retry for flaky mobile proxies, SSE drops & transient 429/5xx
                    let maxAttempts = 3
                    var attempt = 1
                    while true {
                        try Task.checkCancellation()
                        let attemptState = StreamAttemptState()

                        do {
                            if profile.streamEnabled {
                                try await performStreamingRequest(
                                    request: request,
                                    continuation: continuation,
                                    state: attemptState,
                                    requireCompletedResponse: requireCompletedResponse
                                )
                            } else {
                                try await performNonStreamingRequest(
                                    request: request,
                                    continuation: continuation,
                                    state: attemptState,
                                    requireCompletedResponse: requireCompletedResponse
                                )
                            }
                            break
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            let canRetry = !attemptState.emittedOutput
                                && attempt < maxAttempts
                                && Self.isRetryableError(error)
                            if canRetry {
                                attempt += 1
                                let brief = Self.briefReason(for: error)
                                continuation.yield(.retrying(attempt: attempt, maxAttempts: maxAttempts, reason: brief))
                                let delaySec = UInt64(attempt == 2 ? 1 : 2)
                                try await Task.sleep(nanoseconds: delaySec * 1_000_000_000)
                                continue
                            }
                            throw error
                        }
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

    // MARK: - Responses API RFC-Compliant SSE Stream Parser

    private func performStreamingRequest(
        request: URLRequest,
        continuation: AsyncThrowingStream<LLMStreamEvent, Error>.Continuation,
        state: StreamAttemptState,
        requireCompletedResponse: Bool
    ) async throws {
        let lineStream = AsyncThrowingStream<String, Error> { lineContinuation in
            let config = makeSessionConfiguration(timeoutRequest: 300, timeoutResource: 900)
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
        var pendingDataLines: [String] = []
        var itemIDToIndex: [String: Int] = [:]
        var itemIDToCallMeta: [String: (callID: String, name: String)] = [:]
        var nextFallbackIndex: Int = 0
        var receivedAnyText = false
        var receivedAnyReasoning = false
        var receivedAnyToolCall = false
        var lastRawSnippet = ""
        var sawStreamDone = false
        var responseCompleted = false

        func parseObject(_ text: String) -> [String: Any]? {
            try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        }

        func processEventPayload(_ payloadString: String, eventName: String, parsed: [String: Any]? = nil) throws {
            let trimmedPayload = payloadString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPayload.isEmpty else { return }
            lastRawSnippet = String(trimmedPayload.prefix(240))

            if trimmedPayload == "[DONE]" {
                sawStreamDone = true
                return
            }

            guard let json = parsed ?? parseObject(trimmedPayload) else {
                return
            }

            if let errObj = json["error"] as? [String: Any] {
                let msg = (errObj["message"] as? String) ?? trimmedPayload
                let code = (errObj["code"] as? Int) ?? 400
                throw OpenAIClientError.httpError(code, msg)
            }

            let eventType = (json["type"] as? String) ?? eventName

            switch eventType {
            case "response.output_text.delta":
                if let delta = json["delta"] as? String, !delta.isEmpty {
                    receivedAnyText = true
                    state.emittedOutput = true
                    continuation.yield(.content(delta))
                }

            case "response.output_text.done":
                // Only emit if no incremental deltas were received (avoids duplicate text!)
                if !receivedAnyText, let fullText = json["text"] as? String, !fullText.isEmpty {
                    receivedAnyText = true
                    state.emittedOutput = true
                    continuation.yield(.content(fullText))
                }

            case "response.content_part.done":
                if !receivedAnyText,
                   let part = json["part"] as? [String: Any],
                   let text = part["text"] as? String, !text.isEmpty {
                    receivedAnyText = true
                    state.emittedOutput = true
                    continuation.yield(.content(text))
                }

            case "response.reasoning_summary_text.delta",
                 "response.reasoning_text.delta",
                 "response.reasoning.delta":
                if let delta = json["delta"] as? String, !delta.isEmpty {
                    receivedAnyReasoning = true
                    state.emittedOutput = true
                    continuation.yield(.reasoning(delta))
                }

            case "response.reasoning_summary_text.done",
                 "response.reasoning_text.done":
                if !receivedAnyReasoning, let fullText = json["text"] as? String, !fullText.isEmpty {
                    receivedAnyReasoning = true
                    state.emittedOutput = true
                    continuation.yield(.reasoning(fullText))
                }

            case "response.output_item.added":
                if let item = json["item"] as? [String: Any],
                   (item["type"] as? String) == "function_call" {
                    let outputIdx = (json["output_index"] as? Int) ?? nextFallbackIndex
                    nextFallbackIndex = max(nextFallbackIndex, outputIdx + 1)

                    let callID = (item["call_id"] as? String)
                        ?? (item["id"] as? String)
                        ?? "call_\(UUID().uuidString.prefix(8))"
                    let name = (item["name"] as? String) ?? ""
                    let initialArgs = item["arguments"] as? String

                    if let itemID = item["id"] as? String, !itemID.isEmpty {
                        itemIDToIndex[itemID] = outputIdx
                        itemIDToCallMeta[itemID] = (callID: callID, name: name)
                    }

                    receivedAnyToolCall = true
                    state.emittedOutput = true
                    continuation.yield(.toolCallDelta(StreamToolCallDelta(
                        index: outputIdx,
                        id: callID,
                        name: name.isEmpty ? nil : name,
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
                    state.emittedOutput = true
                    continuation.yield(.toolCallDelta(StreamToolCallDelta(
                        index: outputIdx,
                        id: nil,
                        name: nil,
                        argumentsChunk: delta
                    )))
                }

            case "response.function_call_arguments.done":
                let itemID = json["item_id"] as? String
                let outputIdx: Int
                if let idx = json["output_index"] as? Int {
                    outputIdx = idx
                } else if let iid = itemID, let mapped = itemIDToIndex[iid] {
                    outputIdx = mapped
                } else {
                    outputIdx = max(0, nextFallbackIndex - 1)
                }
                let meta = itemID.flatMap { itemIDToCallMeta[$0] }
                let callID = (json["call_id"] as? String) ?? meta?.callID ?? itemID ?? "call_\(UUID().uuidString.prefix(8))"
                let name = (json["name"] as? String) ?? meta?.name ?? ""
                let args = (json["arguments"] as? String) ?? "{}"
                if !name.isEmpty {
                    receivedAnyToolCall = true
                    state.emittedOutput = true
                    continuation.yield(.toolCallComplete(StreamToolCallComplete(
                        index: outputIdx,
                        id: callID,
                        name: name,
                        fullArguments: args
                    )))
                }

            case "response.output_item.delta":
                if let deltaObj = json["delta"] as? [String: Any] {
                    let outputIdx = (json["output_index"] as? Int) ?? max(0, nextFallbackIndex - 1)
                    if let argsDelta = deltaObj["arguments"] as? String, !argsDelta.isEmpty {
                        receivedAnyToolCall = true
                        state.emittedOutput = true
                        continuation.yield(.toolCallDelta(StreamToolCallDelta(
                            index: outputIdx,
                            id: nil,
                            name: nil,
                            argumentsChunk: argsDelta
                        )))
                    } else if let textDelta = deltaObj["text"] as? String, !textDelta.isEmpty {
                        receivedAnyText = true
                        state.emittedOutput = true
                        continuation.yield(.content(textDelta))
                    }
                }

            case "response.output_item.done":
                if let item = json["item"] as? [String: Any] {
                    let itemType = (item["type"] as? String) ?? ""
                    if itemType == "function_call" {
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
                            state.emittedOutput = true
                            continuation.yield(.toolCallComplete(StreamToolCallComplete(
                                index: outputIdx,
                                id: callID,
                                name: name,
                                fullArguments: args
                            )))
                        }
                    } else if itemType == "message" && !receivedAnyText {
                        if let contentArr = item["content"] as? [[String: Any]] {
                            for part in contentArr {
                                if let text = part["text"] as? String, !text.isEmpty {
                                    receivedAnyText = true
                                    state.emittedOutput = true
                                    continuation.yield(.content(text))
                                }
                            }
                        }
                    }
                }

            case "response.failed":
                if let resp = json["response"] as? [String: Any],
                   let err = resp["error"] as? [String: Any],
                   let msg = err["message"] as? String {
                    throw OpenAIClientError.httpError(400, msg)
                }
                throw OpenAIClientError.httpError(400, "Responses 请求失败：\(trimmedPayload)")

            case "error":
                let nestedMsg = (json["error"] as? [String: Any])?["message"] as? String
                let msg = nestedMsg ?? (json["message"] as? String) ?? trimmedPayload
                throw OpenAIClientError.httpError(400, msg)

            case "response.completed", "response.incomplete":
                responseCompleted = eventType == "response.completed"
                if let resp = json["response"] as? [String: Any] {
                    if let usageSnap = Self.parseUsageSnapshot(from: resp) {
                        continuation.yield(.usage(usageSnap))
                    }
                    if !receivedAnyText && !receivedAnyToolCall {
                        let emitted = emitEventsFromResponseObject(resp, to: continuation)
                        if emitted.text { receivedAnyText = true; state.emittedOutput = true }
                        if emitted.reasoning { receivedAnyReasoning = true; state.emittedOutput = true }
                        if emitted.toolCall { receivedAnyToolCall = true; state.emittedOutput = true }
                    }
                }

            default:
                // Fallback if server returned a full non-streamed Responses JSON directly
                if json["output"] != nil && !receivedAnyText && !receivedAnyToolCall {
                    responseCompleted = json["status"] as? String == "completed"
                    if let usageSnap = Self.parseUsageSnapshot(from: json) {
                        continuation.yield(.usage(usageSnap))
                    }
                    let emitted = emitEventsFromResponseObject(json, to: continuation)
                    if emitted.text { receivedAnyText = true; state.emittedOutput = true }
                    if emitted.reasoning { receivedAnyReasoning = true; state.emittedOutput = true }
                    if emitted.toolCall { receivedAnyToolCall = true; state.emittedOutput = true }
                }
            }
        }

        func flushPendingEvent() throws {
            guard !pendingDataLines.isEmpty else {
                currentEventName = ""
                return
            }
            let combined = pendingDataLines.joined(separator: "\n")
            let evName = currentEventName
            pendingDataLines.removeAll()
            currentEventName = ""
            try processEventPayload(combined, eventName: evName)
        }

        for try await rawLine in lineStream {
            try Task.checkCancellation()
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)

            // Blank line dispatches accumulated SSE event per RFC and resets event name
            if trimmed.isEmpty {
                try flushPendingEvent()
                if sawStreamDone { break }
                continue
            }

            // SSE comment/heartbeat line (e.g., ": keep-alive")
            if trimmed.hasPrefix(":") {
                continue
            }

            if trimmed.hasPrefix("event:") {
                if !pendingDataLines.isEmpty {
                    try flushPendingEvent()
                    if sawStreamDone { break }
                }
                currentEventName = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                continue
            }

            if trimmed.hasPrefix("data:") {
                let dataPart = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                // If this single line is already a complete JSON object or [DONE], process immediately for lowest latency
                if dataPart == "[DONE]" {
                    try flushPendingEvent()
                    sawStreamDone = true
                    break
                }
                if pendingDataLines.isEmpty && dataPart.hasPrefix("{") && dataPart.hasSuffix("}"),
                   let parsed = parseObject(dataPart) {
                    let evName = currentEventName
                    currentEventName = ""
                    try processEventPayload(dataPart, eventName: evName, parsed: parsed)
                } else {
                    pendingDataLines.append(dataPart)
                }
                continue
            }

            // Non-SSE fallback (e.g., proxy returned raw JSON without "data:" prefix)
            if trimmed.hasPrefix("{") {
                try processEventPayload(trimmed, eventName: currentEventName)
            }
        }

        // Flush any remaining buffered SSE lines on stream EOF
        try flushPendingEvent()

        if requireCompletedResponse && !responseCompleted {
            throw OpenAIClientError.invalidResponse("未收到完整的响应，已保留原对话。")
        }
        let emittedAnything = receivedAnyText || receivedAnyReasoning || receivedAnyToolCall
        if !emittedAnything {
            throw OpenAIClientError.emptyStreamResponse(lastRawSnippet)
        }
    }

    // MARK: - Non-Streaming Responses API

    private func performNonStreamingRequest(
        request: URLRequest,
        continuation: AsyncThrowingStream<LLMStreamEvent, Error>.Continuation,
        state: StreamAttemptState,
        requireCompletedResponse: Bool
    ) async throws {
        let config = makeSessionConfiguration(timeoutRequest: 300, timeoutResource: 900)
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
        if requireCompletedResponse, (json["status"] as? String) != "completed" {
            throw OpenAIClientError.invalidResponse("未收到完整的响应，已保留原对话。")
        }
        if let usageSnap = Self.parseUsageSnapshot(from: json) {
            continuation.yield(.usage(usageSnap))
        }
        let emitted = emitEventsFromResponseObject(json, to: continuation)
        let any = emitted.text || emitted.reasoning || emitted.toolCall
        if !any {
            let preview = String((String(data: data, encoding: .utf8) ?? "").prefix(240))
            throw OpenAIClientError.emptyStreamResponse(preview)
        }
        state.emittedOutput = true
    }

    @discardableResult
    private func emitEventsFromResponseObject(
        _ resp: [String: Any],
        to continuation: AsyncThrowingStream<LLMStreamEvent, Error>.Continuation
    ) -> (text: Bool, reasoning: Bool, toolCall: Bool) {
        var emittedText = false
        var emittedReasoning = false
        var emittedToolCall = false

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
                                emittedReasoning = true
                                continuation.yield(.reasoning(text))
                            }
                        }
                    } else if let contentArr = item["content"] as? [[String: Any]] {
                        for part in contentArr {
                            if let text = part["text"] as? String, !text.isEmpty {
                                emittedReasoning = true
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
                        emittedToolCall = true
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
            emittedText = true
            continuation.yield(.content(outputText))
        }

        return (emittedText, emittedReasoning, emittedToolCall)
    }

    private static func parseUsageSnapshot(from resp: [String: Any]) -> TokenUsageSnapshot? {
        guard let usage = resp["usage"] as? [String: Any] else { return nil }
        let inputTokens = (usage["input_tokens"] as? Int) ?? (usage["prompt_tokens"] as? Int) ?? 0
        let outputTokens = (usage["output_tokens"] as? Int) ?? (usage["completion_tokens"] as? Int) ?? 0
        var reasoningTokens = 0
        if let details = usage["output_tokens_details"] as? [String: Any],
           let r = details["reasoning_tokens"] as? Int {
            reasoningTokens = r
        } else if let details = usage["completion_tokens_details"] as? [String: Any],
                  let r = details["reasoning_tokens"] as? Int {
            reasoningTokens = r
        }
        guard inputTokens > 0 || outputTokens > 0 else { return nil }
        return TokenUsageSnapshot(
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            reasoningTokens: reasoningTokens
        )
    }

    // MARK: - Retry & Error Classification

    static func isRetryableError(_ error: Error) -> Bool {
        if let clientErr = error as? OpenAIClientError {
            switch clientErr {
            case .httpError(let code, _):
                return code == 408 || code == 429 || (500...599).contains(code)
            case .emptyStreamResponse:
                return true
            default:
                return false
            }
        }
        return isTransientNetworkInterruption(error)
    }

    static func isTransientNetworkInterruption(_ error: Error) -> Bool {
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain {
            let codes: Set<Int> = [
                NSURLErrorNetworkConnectionLost,   // -1005
                NSURLErrorNotConnectedToInternet,  // -1009
                NSURLErrorTimedOut,                // -1001
                NSURLErrorCannotConnectToHost,     // -1004
                NSURLErrorCannotFindHost,          // -1003
                NSURLErrorDNSLookupFailed,         // -1006
                NSURLErrorSecureConnectionFailed,  // -1200 (intermittent proxy/TLS reset)
                NSURLErrorDataNotAllowed           // -1020
            ]
            if codes.contains(nsErr.code) { return true }
        }
        if nsErr.domain == NSPOSIXErrorDomain {
            // 53 = ECONNABORTED, 54 = ECONNRESET, 57 = ENOTCONN, 60 = ETIMEDOUT
            if nsErr.code == 53 || nsErr.code == 54 || nsErr.code == 57 || nsErr.code == 60 { return true }
        }
        if let underlying = nsErr.userInfo[NSUnderlyingErrorKey] as? Error {
            return isTransientNetworkInterruption(underlying)
        }
        return false
    }

    static func briefReason(for error: Error) -> String {
        if let clientErr = error as? OpenAIClientError {
            switch clientErr {
            case .httpError(let code, _): return "HTTP \(code)"
            case .emptyStreamResponse: return "空流响应"
            default: return "接口异常"
            }
        }
        let nsErr = error as NSError
        return "\(nsErr.domain) (\(nsErr.code))"
    }

    static func detailedErrorDescription(_ error: Error) -> String {
        if let clientErr = error as? OpenAIClientError {
            return clientErr.localizedDescription
        }
        let nsErr = error as NSError
        return "\(error.localizedDescription) [\(nsErr.domain): \(nsErr.code)]"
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
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !bearer.isEmpty {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        applyCustomHeaders(from: profile, to: &request)

        let config = makeSessionConfiguration(timeoutRequest: 30, timeoutResource: 60)
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(for: request)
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
