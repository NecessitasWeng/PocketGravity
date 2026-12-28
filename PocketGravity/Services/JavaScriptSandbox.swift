import Foundation
import JavaScriptCore

/// Local sandboxed JavaScript execution powered by Apple's native JavaScriptCore (iOS 7+).
/// Enables math, JSON/CSV transformation, algorithm checks, and data formatting directly on iPhone.
final class JavaScriptSandbox {
    static let shared = JavaScriptSandbox()

    private let queue = DispatchQueue(label: "com.pocketgravity.jssandbox", qos: .userInitiated)

    func evaluate(code: String) async -> String {
        await withCheckedContinuation { continuation in
            queue.async {
                let result = self.runSync(code: code)
                continuation.resume(returning: result)
            }
        }
    }

    private func runSync(code: String) -> String {
        guard let context = JSContext() else {
            return "无法初始化 JavaScriptCore 沙盒环境"
        }

        var logs: [String] = []
        var jsError: String?

        context.exceptionHandler = { _, exception in
            jsError = exception?.toString() ?? "未知 JavaScript 异常"
        }

        let logBlock: @convention(block) (String) -> Void = { msg in
            logs.append(msg)
        }
        context.setObject(logBlock, forKeyedSubscript: "__pg_log" as NSString)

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
