import Foundation
import JavaScriptCore

/// Local sandboxed JavaScript execution powered by Apple's native JavaScriptCore (iOS 7+).
/// Features:
/// - Real cooperative loop-deadline instrumentation (`while`/`for`/`do`) that ACTUALLY terminates
///   infinite loops and frees the CPU thread on iOS 15 (preventing battery/thermal leaks)
/// - Wall-clock timeout watchdog fallback
/// - Raw uncorrupted read-only `workspace.read(path)` / `workspace.readJSON(path)` / `workspace.list()` bridges
final class JavaScriptSandbox {
    static let shared = JavaScriptSandbox()

    private let queue = DispatchQueue(label: "com.pocketgravity.jssandbox", qos: .userInitiated, attributes: .concurrent)
    private let concurrencyLimiter = DispatchSemaphore(value: 2)
    private static let maxWorkspaceReadBytes = 1_048_576 // 1 MB cap for JS file reads

    func evaluate(code: String, workspace: String = "Default", timeoutSeconds: TimeInterval = 8.0) async -> String {
        await withCheckedContinuation { continuation in
            let lock = NSLock()
            var finished = false

            let finishOnce: (String) -> Void = { output in
                lock.lock()
                let shouldResume = !finished
                finished = true
                lock.unlock()
                if shouldResume {
                    continuation.resume(returning: output)
                }
            }

            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeoutSeconds + 0.35) {
                finishOnce("执行报错:\nJS 沙盒执行超时（超过 \(Int(timeoutSeconds)) 秒），请检查是否存在死循环或过大运算量。")
            }

            queue.async {
                self.concurrencyLimiter.wait()
                defer { self.concurrencyLimiter.signal() }
                let result = self.runSync(code: code, workspace: workspace, timeoutSeconds: timeoutSeconds)
                finishOnce(result)
            }
        }
    }

    private func runSync(code: String, workspace: String, timeoutSeconds: TimeInterval) -> String {
        guard let context = JSContext() else {
            return "无法初始化 JavaScriptCore 沙盒环境"
        }

        var logs: [String] = []
        var jsError: String?

        context.exceptionHandler = { _, exception in
            jsError = exception?.toString() ?? "未知 JavaScript 异常"
        }

        let logBlock: @convention(block) (String) -> Void = { msg in
            if logs.count < 200 {
                logs.append(msg)
            }
        }
        context.setObject(logBlock, forKeyedSubscript: "__pg_log" as NSString)

        // Raw, uncorrupted read-only workspace bridge (no line-number prefixes, safe 1MB cap)
        let readBlock: @convention(block) (String) -> String = { relPath in
            do {
                guard let raw = try WorkspaceManager.shared.readRawFileIfExists(workspace: workspace, relativePath: relPath) else {
                    return "__PG_ERR__:文件不存在：\(relPath)"
                }
                if raw.utf8.count > Self.maxWorkspaceReadBytes {
                    return "__PG_ERR__:文件体积超过 1MB（\(raw.utf8.count) 字节），请改用 read_file 分段读取。"
                }
                return raw
            } catch {
                return "__PG_ERR__:\(error.localizedDescription)"
            }
        }
        let listBlock: @convention(block) () -> [String] = {
            let entries = (try? WorkspaceManager.shared.listFiles(workspace: workspace)) ?? []
            return entries.filter { !$0.isDirectory }.map { $0.relativePath }
        }
        context.setObject(readBlock, forKeyedSubscript: "__pg_read_file" as NSString)
        context.setObject(listBlock, forKeyedSubscript: "__pg_list_files" as NSString)

        let timeoutMs = Int(max(1.0, timeoutSeconds) * 1000.0)
        let bootstrap = """
        var console = {
          log: function() {
            var args = Array.prototype.slice.call(arguments).map(function(a) {
              if (typeof a === 'object' && a !== null) {
                try { return JSON.stringify(a, null, 2); } catch (e) { return String(a); }
              }
              return String(a);
            });
            __pg_log(args.join(' '));
          },
          warn: function() { console.log.apply(console, ['[WARN]'].concat(Array.prototype.slice.call(arguments))); },
          error: function() { console.log.apply(console, ['[ERROR]'].concat(Array.prototype.slice.call(arguments))); }
        };
        var workspace = {
          list: function() { return __pg_list_files(); },
          read: function(path) {
            var res = __pg_read_file(String(path || ''));
            if (typeof res === 'string' && res.indexOf('__PG_ERR__:') === 0) {
              throw new Error(res.slice(11));
            }
            return res;
          },
          readJSON: function(path) {
            return JSON.parse(workspace.read(path));
          }
        };
        """
        context.evaluateScript(bootstrap)

        let guardedCode = Self.instrumentLoopGuards(code)
        let wrapped = """
        (function() {
          const __pg_dl = Date.now() + \(timeoutMs);
          let __pg_ops = 0;
          \(guardedCode)
        })()
        """
        let value = context.evaluateScript(wrapped)

        var outputParts: [String] = []
        if !logs.isEmpty {
            outputParts.append("Console 输出:\n" + logs.joined(separator: "\n"))
        }

        if let err = jsError {
            outputParts.append("执行报错:\n\(err)")
        } else if let val = value, !val.isUndefined {
            if let jsonFunc = context.evaluateScript("function __pg_fmt(v) { if (typeof v === 'object' && v !== null) { return JSON.stringify(v, null, 2); } return String(v); } __pg_fmt"),
               let formatted = jsonFunc.call(withArguments: [val])?.toString() {
                outputParts.append("返回值:\n\(formatted)")
            } else {
                outputParts.append("返回值:\n\(val.toString() ?? "")")
            }
        }

        if outputParts.isEmpty {
            return "执行成功（无 console 输出或返回值）"
        }
        let joined = outputParts.joined(separator: "\n\n")
        return joined.count > 12000 ? String(joined.prefix(12000)) + "\n...(输出过长已截断)" : joined
    }

    // MARK: - String/Comment-Aware Loop Deadline Instrumentation

    /// Injects lightweight periodic deadline checks right after the opening `{` of `while`, `for`, and `do`
    /// loop blocks (skipping strings, template literals, and comments) so infinite loops terminate cleanly.
    static func instrumentLoopGuards(_ source: String) -> String {
        let chars = Array(source)
        let n = chars.count
        var out = ""
        out.reserveCapacity(source.count + 256)

        let guardStmt = " if(++__pg_ops%2048===0&&Date.now()>__pg_dl){throw new Error('JS 沙盒执行超时（检测到死循环或计算耗时过长）');} "

        func isIdentChar(_ c: Character) -> Bool {
            c.isLetter || c.isNumber || c == "_" || c == "$"
        }

        func skipStringOrComment(from index: Int) -> Int? {
            let c = chars[index]
            if c == "'" || c == "\"" || c == "`" {
                let quote = c
                var j = index + 1
                while j < n {
                    if chars[j] == "\\" {
                        j += 2
                        continue
                    }
                    if chars[j] == quote {
                        return j + 1
                    }
                    j += 1
                }
                return n
            }
            if c == "/" && index + 1 < n && chars[index + 1] == "/" {
                var j = index + 2
                while j < n && chars[j] != "\n" { j += 1 }
                return j
            }
            if c == "/" && index + 1 < n && chars[index + 1] == "*" {
                var j = index + 2
                while j + 1 < n {
                    if chars[j] == "*" && chars[j + 1] == "/" {
                        return j + 2
                    }
                    j += 1
                }
                return n
            }
            return nil
        }

        var i = 0
        while i < n {
            if let nextIdx = skipStringOrComment(from: i) {
                out.append(contentsOf: chars[i..<nextIdx])
                i = nextIdx
                continue
            }

            // Detect loop keywords on identifier boundaries
            if isIdentChar(chars[i]) && (i == 0 || !isIdentChar(chars[i - 1])) {
                var endWord = i
                while endWord < n && isIdentChar(chars[endWord]) { endWord += 1 }
                let word = String(chars[i..<endWord])

                if word == "do" {
                    var scan = endWord
                    while scan < n && chars[scan].isWhitespace { scan += 1 }
                    if scan < n && chars[scan] == "{" {
                        out.append(contentsOf: chars[i...scan])
                        out.append(guardStmt)
                        i = scan + 1
                        continue
                    }
                } else if word == "while" || word == "for" {
                    var scan = endWord
                    while scan < n && chars[scan].isWhitespace { scan += 1 }
                    if scan < n && chars[scan] == "(" {
                        var depth = 0
                        var k = scan
                        while k < n {
                            if let skipped = skipStringOrComment(from: k) {
                                k = skipped
                                continue
                            }
                            if chars[k] == "(" {
                                depth += 1
                            } else if chars[k] == ")" {
                                depth -= 1
                                if depth == 0 {
                                    k += 1
                                    break
                                }
                            }
                            k += 1
                        }
                        if depth == 0 {
                            var bracePos = k
                            while bracePos < n && chars[bracePos].isWhitespace { bracePos += 1 }
                            if bracePos < n && chars[bracePos] == "{" {
                                out.append(contentsOf: chars[i...bracePos])
                                out.append(guardStmt)
                                i = bracePos + 1
                                continue
                            }
                        }
                    }
                }

                out.append(contentsOf: chars[i..<endWord])
                i = endWord
                continue
            }

            out.append(chars[i])
            i += 1
        }

        return out
    }
}
