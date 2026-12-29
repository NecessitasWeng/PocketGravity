import Foundation
import JavaScriptCore

/// Local sandboxed JavaScript execution powered by Apple's native JavaScriptCore (iOS 7+).
/// Features an 8-second wall-clock timeout guard and read-only `workspace.read(path)` / `workspace.list()` bridges
/// so the Agent can inspect & transform workspace JSON/CSV/text files directly without side effects.
final class JavaScriptSandbox {
    static let shared = JavaScriptSandbox()

    private let queue = DispatchQueue(label: "com.pocketgravity.jssandbox", qos: .userInitiated, attributes: .concurrent)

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

            // Wall-clock timeout watchdog so accidental infinite loops never hang the Agent turn
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeoutSeconds) {
                finishOnce("执行报错:\nJS 沙盒执行超时（超过 \(Int(timeoutSeconds)) 秒），请检查是否存在死循环或过大运算量。")
            }

            queue.async {
                let result = self.runSync(code: code, workspace: workspace)
                finishOnce(result)
            }
        }
    }

    private func runSync(code: String, workspace: String) -> String {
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

        // Read-only workspace bridge so JS can parse workspace CSV/JSON/Markdown directly
        let readBlock: @convention(block) (String) -> String = { relPath in
            do {
                return try WorkspaceManager.shared.readFile(workspace: workspace, relativePath: relPath)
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
          }
        };
        """
        context.evaluateScript(bootstrap)

        let wrapped = """
        (function() {
        \(code)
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
}
