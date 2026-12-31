import Foundation

struct WebSearchResultItem {
    let title: String
    let url: String
    let snippet: String
}

/// Simple XMLParser delegate for Bing RSS search results (`https://www.bing.com/search?format=rss&q=...`).
private final class BingRSSParser: NSObject, XMLParserDelegate {
    var items: [WebSearchResultItem] = []

    private var insideItem = false
    private var currentElement = ""
    private var currentTitle = ""
    private var currentLink = ""
    private var currentDesc = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName.lowercased()
        if currentElement == "item" {
            insideItem = true
            currentTitle = ""
            currentLink = ""
            currentDesc = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard insideItem else { return }
        switch currentElement {
        case "title": currentTitle += string
        case "link": currentLink += string
        case "description": currentDesc += string
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName.lowercased() == "item" {
            insideItem = false
            let t = currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let l = currentLink.trimmingCharacters(in: .whitespacesAndNewlines)
            let d = currentDesc.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty && !l.isEmpty {
                items.append(WebSearchResultItem(title: t, url: l, snippet: d))
            }
        }
        currentElement = ""
    }
}

/// Hardened mobile web search & fetch service (iOS 15.0+ native):
/// - Genuine error-tolerant fallback between Bing RSS and DuckDuckGo HTML
/// - Streamed `fetch_url` with 1.5 MB byte cap and binary MIME rejection (zero OOM on old iPhones)
/// - Full HTML decimal/hex numeric entity decoding (`&#8217;`, `&#x4E2D;`)
/// - Clear HTTP status error reporting for Tavily / Brave / SearXNG
final class WebToolsService {
    static let shared = WebToolsService()

    private let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 15_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.4 Mobile/15E148 Safari/604.1"
    private let maxFetchBytes = 1_572_864 // 1.5 MB memory safety cap

    // MARK: - Web Search

    func webSearch(query: String, maxResults: Int = 6, settings: AppSettings) async -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "搜索关键词不能为空。" }
        let limit = min(max(1, maxResults), 10)

        do {
            let results: [WebSearchResultItem]
            switch settings.searchEngine {
            case .bingRSS:
                results = try await searchWithFallback(
                    primary: { try await self.searchBingRSS(query: trimmed, limit: limit) },
                    secondary: { try await self.searchDuckDuckGoHTML(query: trimmed, limit: limit) }
                )
            case .duckDuckGoHTML:
                results = try await searchWithFallback(
                    primary: { try await self.searchDuckDuckGoHTML(query: trimmed, limit: limit) },
                    secondary: { try await self.searchBingRSS(query: trimmed, limit: limit) }
                )
            case .searxng:
                results = try await searchSearXNG(query: trimmed, baseURL: settings.searxngURL, limit: limit)
            case .tavily:
                let key = SecureVault.shared.searchAPIKey(for: .tavily)
                results = try await searchTavily(query: trimmed, apiKey: key, limit: limit)
            case .brave:
                let key = SecureVault.shared.searchAPIKey(for: .brave)
                results = try await searchBrave(query: trimmed, apiKey: key, limit: limit)
            }

            if results.isEmpty {
                return "未检索到与「\(trimmed)」直接相关的结果，建议换个更精准的关键词重试。"
            }

            var lines: [String] = ["搜索结果（关键词：\(trimmed)）：\n"]
            for (index, item) in results.prefix(limit).enumerated() {
                lines.append("[\(index + 1)] \(item.title)")
                lines.append("URL: \(item.url)")
                if !item.snippet.isEmpty {
                    lines.append("摘要: \(item.snippet)")
                }
                lines.append("")
            }
            return lines.joined(separator: "\n")
        } catch {
            return "联网搜索失败：\(error.localizedDescription)"
        }
    }

    private func searchWithFallback(
        primary: () async throws -> [WebSearchResultItem],
        secondary: () async throws -> [WebSearchResultItem]
    ) async throws -> [WebSearchResultItem] {
        var primaryError: Error?
        do {
            let items = try await primary()
            if !items.isEmpty { return items }
        } catch {
            primaryError = error
        }

        do {
            let backup = try await secondary()
            if !backup.isEmpty { return backup }
            if let err = primaryError { throw err }
            return []
        } catch {
            throw primaryError ?? error
        }
    }

    private func searchBingRSS(query: String, limit: Int) async throws -> [WebSearchResultItem] {
        var comps = URLComponents(string: "https://www.bing.com/search")
        comps?.queryItems = [
            URLQueryItem(name: "format", value: "rss"),
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "count", value: "\(limit)")
        ]
        guard let url = comps?.url else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 18
        req.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        req.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        let (data, response) = try await URLSession.shared.data(for: req)
        try validateHTTPStatus(response, data: data, provider: "Bing")
        let delegate = BingRSSParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return Array(delegate.items.prefix(limit))
    }

    private func searchDuckDuckGoHTML(query: String, limit: Int) async throws -> [WebSearchResultItem] {
        var comps = URLComponents(string: "https://html.duckduckgo.com/html/")
        comps?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = comps?.url else { return [] }

        var req = URLRequest(url: url)
        req.timeoutInterval = 18
        req.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        try validateHTTPStatus(response, data: data, provider: "DuckDuckGo")
        let html = decodeHTMLData(data)

        let linkPattern = #"<a[^>]*class="result__a"[^>]*href="([^"]+)"[^>]*>([\s\S]*?)</a>"#
        let snippetPattern = #"<a[^>]*class="result__snippet"[^>]*>([\s\S]*?)</a>|<div[^>]*class="result__snippet"[^>]*>([\s\S]*?)</div>"#

        let linkMatches = regexMatches(pattern: linkPattern, in: html)
        let snippetMatches = regexMatches(pattern: snippetPattern, in: html)

        var items: [WebSearchResultItem] = []
        for (idx, match) in linkMatches.prefix(limit).enumerated() {
            guard match.count >= 3 else { continue }
            let rawHref = decodeHTMLEntities(match[1])
            let resolvedURL = unwrapDuckDuckGoURL(rawHref)
            let title = stripHTMLTags(decodeHTMLEntities(match[2])).trimmingCharacters(in: .whitespacesAndNewlines)
            var snippet = ""
            if idx < snippetMatches.count {
                let s1 = snippetMatches[idx].count > 1 ? snippetMatches[idx][1] : ""
                let s2 = snippetMatches[idx].count > 2 ? snippetMatches[idx][2] : ""
                snippet = stripHTMLTags(decodeHTMLEntities(s1.isEmpty ? s2 : s1)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !title.isEmpty && !resolvedURL.isEmpty {
                items.append(WebSearchResultItem(title: title, url: resolvedURL, snippet: snippet))
            }
        }
        return items
    }

    private func searchSearXNG(query: String, baseURL: String, limit: Int) async throws -> [WebSearchResultItem] {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty, var comps = URLComponents(string: trimmed + "/search") else {
            throw NSError(domain: "WebTools", code: -1, userInfo: [NSLocalizedDescriptionKey: "请先在设置中填写 SearXNG 地址"])
        }
        comps.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = comps.url else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: req)
        try validateHTTPStatus(response, data: data, provider: "SearXNG")
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else {
            return []
        }
        return results.prefix(limit).compactMap { row in
            guard let title = row["title"] as? String, let link = row["url"] as? String else { return nil }
            let content = (row["content"] as? String) ?? ""
            return WebSearchResultItem(title: title, url: link, snippet: content)
        }
    }

    private func searchTavily(query: String, apiKey: String, limit: Int) async throws -> [WebSearchResultItem] {
        guard !apiKey.isEmpty else {
            throw NSError(domain: "WebTools", code: -1, userInfo: [NSLocalizedDescriptionKey: "请先在设置中填写 Tavily API Key"])
        }
        guard let url = URL(string: "https://api.tavily.com/search") else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "api_key": apiKey,
            "query": query,
            "max_results": limit,
            "search_depth": "basic"
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: req)
        try validateHTTPStatus(response, data: data, provider: "Tavily")
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else {
            return []
        }
        return results.compactMap { row in
            guard let title = row["title"] as? String, let link = row["url"] as? String else { return nil }
            let snippet = (row["content"] as? String) ?? ""
            return WebSearchResultItem(title: title, url: link, snippet: snippet)
        }
    }

    private func searchBrave(query: String, apiKey: String, limit: Int) async throws -> [WebSearchResultItem] {
        guard !apiKey.isEmpty else {
            throw NSError(domain: "WebTools", code: -1, userInfo: [NSLocalizedDescriptionKey: "请先在设置中填写 Brave Search API Key"])
        }
        var comps = URLComponents(string: "https://api.search.brave.com/res/v1/web/search")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "count", value: "\(limit)")
        ]
        guard let url = comps?.url else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 25
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(apiKey, forHTTPHeaderField: "X-Subscription-Token")
        let (data, response) = try await URLSession.shared.data(for: req)
        try validateHTTPStatus(response, data: data, provider: "Brave")
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let web = json["web"] as? [String: Any],
              let results = web["results"] as? [[String: Any]] else {
            return []
        }
        return results.compactMap { row in
            guard let title = row["title"] as? String, let link = row["url"] as? String else { return nil }
            let desc = (row["description"] as? String) ?? ""
            return WebSearchResultItem(title: title, url: link, snippet: desc)
        }
    }

    private func validateHTTPStatus(_ response: URLResponse, data: Data, provider: String) throws {
        guard let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) else { return }
        let sample = String(decoding: data.prefix(240), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = sample.isEmpty ? "HTTP \(http.statusCode)" : "HTTP \(http.statusCode)：\(sample)"
        throw NSError(domain: "WebTools", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "\(provider) 返回错误（\(detail)）"])
    }

    // MARK: - Fetch URL Content (Memory-Capped Byte Stream)

    func fetchURL(_ urlString: String, maxChars: Int = 10000) async -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https") else {
            return "无效的 URL：\(urlString)"
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 25
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,application/json,text/plain;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        req.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        do {
            let (asyncBytes, response) = try await URLSession.shared.bytes(for: req)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 200
            let finalURL = http?.url?.absoluteString ?? trimmed
            let contentType = (http?.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()

            // Guard against large binary / media downloads causing OOM on older iPhones
            let blockedBinaryPrefixes = ["video/", "audio/", "image/", "application/pdf", "application/zip", "application/octet-stream", "application/x-gzip"]
            if blockedBinaryPrefixes.contains(where: { contentType.hasPrefix($0) }) {
                return "抓取网页失败（\(finalURL)）：目标资源为二进制媒体类型（\(contentType)），不支持正文文本抓取。"
            }

            var buffer = Data()
            buffer.reserveCapacity(min(maxFetchBytes, 65_536))
            var hitByteCap = false

            for try await byte in asyncBytes {
                buffer.append(byte)
                if buffer.count >= maxFetchBytes {
                    hitByteCap = true
                    break
                }
            }

            let rawText = decodeHTMLData(buffer)
            let limit = min(max(1000, maxChars), 24000)

            if contentType.contains("application/json") || contentType.contains("text/plain") || contentType.contains("text/markdown") {
                let body = rawText.count > limit ? String(rawText.prefix(limit)) + "\n...(已截断)" : rawText
                return "URL: \(finalURL)\nHTTP: \(status)\n\n\(body)"
            }

            let title = extractTitle(from: rawText)
            let cleanText = htmlToReadableText(rawText)
            var truncated = cleanText.count > limit
                ? String(cleanText.prefix(limit)) + "\n\n...(正文过长，已截取前 \(limit) 字符)"
                : cleanText
            if hitByteCap {
                truncated += "\n*(源页面超过 1.5MB，已安全截断下载以保护设备内存)*"
            }

            var header = "URL: \(finalURL)\nHTTP: \(status)"
            if !title.isEmpty {
                header += "\n标题: \(title)"
            }
            return "\(header)\n\n\(truncated)"
        } catch {
            return "抓取网页失败（\(trimmed)）：\(error.localizedDescription)"
        }
    }

    // MARK: - HTML Extraction & Full Entity Decoding Utilities

    private func decodeHTMLData(_ data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        let gb18030 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        if let gb = String(data: data, encoding: String.Encoding(rawValue: gb18030)) {
            return gb
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func extractTitle(from html: String) -> String {
        let matches = regexMatches(pattern: #"<title[^>]*>([\s\S]*?)</title>"#, in: html)
        if let first = matches.first, first.count > 1 {
            return stripHTMLTags(decodeHTMLEntities(first[1]))
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    private func htmlToReadableText(_ html: String) -> String {
        var text = html
        let dropBlocks = [
            #"<script[\s\S]*?</script>"#,
            #"<style[\s\S]*?</style>"#,
            #"<noscript[\s\S]*?</noscript>"#,
            #"<svg[\s\S]*?</svg>"#,
            #"<!--[\s\S]*?-->"#
        ]
        for pattern in dropBlocks {
            text = text.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }

        text = text.replacingOccurrences(of: #"<(br|hr)\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"</(p|div|section|article|h1|h2|h3|h4|h5|h6|li|tr)>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"<li[^>]*>"#, with: "• ", options: [.regularExpression, .caseInsensitive])

        text = stripHTMLTags(text)
        text = decodeHTMLEntities(text)

        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        return lines.joined(separator: "\n")
    }

    private func stripHTMLTags(_ input: String) -> String {
        input.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
    }

    private func decodeHTMLEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var s = input
        let named: [(String, String)] = [
            ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&mdash;", "—"),
            ("&ndash;", "–"), ("&hellip;", "…"), ("&copy;", "©"),
            ("&lsquo;", "‘"), ("&rsquo;", "’"), ("&ldquo;", "“"), ("&rdquo;", "”"),
            ("&middot;", "·"), ("&bull;", "•")
        ]
        for (entity, replacement) in named {
            if s.contains(entity) {
                s = s.replacingOccurrences(of: entity, with: replacement)
            }
        }

        // Decode decimal (&#20013;) and hex (&#x4E2D;) numeric entities
        if s.contains("&#"), let regex = try? NSRegularExpression(pattern: #"&#(?:x([0-9A-Fa-f]+)|(\d+));"#) {
            let ns = s as NSString
            let matches = regex.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var mutable = s
                for match in matches.reversed() {
                    let fullRange = match.range
                    var scalarValue: UInt32? = nil
                    if match.range(at: 1).location != NSNotFound {
                        let hexStr = ns.substring(with: match.range(at: 1))
                        scalarValue = UInt32(hexStr, radix: 16)
                    } else if match.range(at: 2).location != NSNotFound {
                        let decStr = ns.substring(with: match.range(at: 2))
                        scalarValue = UInt32(decStr, radix: 10)
                    }
                    if let val = scalarValue, let scalar = UnicodeScalar(val),
                       let swiftRange = Range(fullRange, in: mutable) {
                        mutable.replaceSubrange(swiftRange, with: String(Character(scalar)))
                    }
                }
                s = mutable
            }
        }
        return s
    }

    private func unwrapDuckDuckGoURL(_ href: String) -> String {
        if let comps = URLComponents(string: href.hasPrefix("//") ? "https:" + href : href),
           let uddg = comps.queryItems?.first(where: { $0.name == "uddg" })?.value {
            return uddg
        }
        if href.hasPrefix("//") {
            return "https:" + href
        }
        return href
    }

    private func regexMatches(pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let nsText = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
        return matches.map { match in
            (0..<match.numberOfRanges).map { idx in
                let range = match.range(at: idx)
                guard range.location != NSNotFound else { return "" }
                return nsText.substring(with: range)
            }
        }
    }
}
