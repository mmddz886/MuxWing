import AppKit
import Foundation

/// A command-line icon only pre-fills the editor. It never saves a profile or
/// passes an API key. The optional local message port also covers a second
/// invocation while the switcher is already running in the menu bar.
enum IconArgument {
    static func parse(_ arguments: [String]) -> String? {
        for (i, item) in arguments.enumerated() {
            if item == "--icon", i + 1 < arguments.count { return arguments[i + 1] }
            if item.hasPrefix("--icon=") { return String(item.dropFirst(7)) }
        }
        return nil
    }
    private static var portName: CFString {
        #if QA
            return "local.bike.chatgpt-switcher.flutter.icon.qa.\(getpid())" as CFString
        #else
            return "local.bike.chatgpt-switcher.flutter.icon.\(getuid())" as CFString
        #endif
    }
    static func submit(_ raw: String) -> Bool {
        guard let value = try? ProfileIcon.normalized(raw), let port = CFMessagePortCreateRemote(nil, portName) else {
            return false
        }
        return CFMessagePortSendRequest(port, 1, Data(value.utf8) as CFData, 1, 0, nil, nil) == kCFMessagePortSuccess
    }
    static func receive(_ handler: @escaping (String) -> Void) -> CFMessagePort? {
        var context = CFMessagePortContext(
            version: 0, info: Unmanaged.passRetained(Callback(handler)).toOpaque(), retain: nil,
            release: { ptr in
                if let ptr { Unmanaged<Callback>.fromOpaque(ptr).release() }
            }, copyDescription: nil)
        var unused = DarwinBoolean(false)
        let port = CFMessagePortCreateLocal(
            nil, portName,
            { _, id, message, ptr in
                guard id == 1, let message, let ptr, CFDataGetLength(message) < 270_000,
                    let value = String(data: message as Data, encoding: .utf8),
                    let icon = try? ProfileIcon.normalized(value, allowPath: false)
                else { return nil }
                let box = Unmanaged<Callback>.fromOpaque(ptr).takeUnretainedValue()
                box.run(icon)
                return nil
            }, &context, &unused)
        if unused.boolValue, let info = context.info { Unmanaged<Callback>.fromOpaque(info).release() }
        guard let port else { return nil }
        CFMessagePortSetDispatchQueue(port, .main)
        return port
    }
    private final class Callback {
        let run: (String) -> Void
        init(_ run: @escaping (String) -> Void) { self.run = run }
    }
}
