import AppKit
import SwiftUI

struct SwitchConsentView: View {
  let fields: [String: String]
  let finish: (Bool) -> Void

  private func field(_ label: String, _ key: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Text(label).foregroundStyle(.secondary).frame(width: 30, alignment: .leading)
      Text(verbatim: fields[key] ?? "").fontWeight(key == "to" ? .semibold : .regular)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  var body: some View {
    Group {
      if let notice = fields["notice"], let detail = fields["detail"] {
        VStack(alignment: .leading, spacing: 12) {
          Text(verbatim: notice).font(.system(size: 17, weight: .semibold))
          Text(verbatim: detail).font(.system(size: 13)).foregroundStyle(.secondary)
            .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
          HStack(spacing: 10) {
            Spacer()
            Button("取消") { finish(false) }.keyboardShortcut(.cancelAction)
            Button(fields["action"] ?? "") { finish(true) }
              .buttonStyle(.borderedProminent).tint(.blue)
          }.controlSize(.large).padding(.top, 4)
        }.padding(20).frame(width: 360)
      } else if let notice = fields["notice"] {
        VStack(spacing: 18) {
          Text(verbatim: notice).font(.system(size: 14, weight: .medium))
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
          Button(fields["action"] ?? "知道了") { finish(false) }
            .keyboardShortcut(.defaultAction).controlSize(.large)
        }
        .padding(20).frame(width: 320)
      } else {
        confirmation
      }
    }
    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 18))
    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.09)))
  }

  private var confirmation: some View {
    VStack(alignment: .leading, spacing: 15) {
      HStack(spacing: 6) {
        Image(systemName: "square.3.layers.3d").foregroundStyle(.blue)
        Text("MuxWing · 聚合订阅").fontWeight(.medium)
        Spacer()
        Text("聊天 …\(fields["chat"] ?? "")").monospacedDigit()
      }.font(.system(size: 12)).foregroundStyle(.secondary)
      Text(verbatim: fields["title"] ?? "").font(.system(size: 18, weight: .semibold))
      ViewThatFits(in: .vertical) {
        information.fixedSize(horizontal: false, vertical: true)
        ScrollView { information }.frame(height: 155)
      }.frame(maxHeight: 155).fixedSize(horizontal: false, vertical: true)
      Text(verbatim: fields["detail"] ?? "").lineSpacing(3)
        .fixedSize(horizontal: false, vertical: true)
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Image(systemName: "lock")
        Text(verbatim: fields["warning"] ?? "").lineSpacing(2)
          .fixedSize(horizontal: false, vertical: true)
      }
      .font(.system(size: 12)).foregroundStyle(.secondary)
      HStack(spacing: 10) {
        Spacer()
        Button("取消") { finish(false) }.keyboardShortcut(.cancelAction)
        Button(fields["action"] ?? "") { finish(true) }
          .buttonStyle(.borderedProminent).tint(.blue)
      }.controlSize(.large)
    }
    .font(.system(size: 13))
    .padding(22).frame(width: 424)
  }

  private var information: some View {
    VStack(alignment: .leading, spacing: 7) {
      field("当前", "from")
      field("目标", "to")
      field("模型", "model")
    }
    .padding(12)
    .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
  }
}

// Keep the switcher hidden. Only inspect window geometry while a decision is pending.
@MainActor final class SwitchConsentPanel: NSPanel {
  private var pid: pid_t = 0
  private var target: CGWindowID = 0
  private var reply: CheckedContinuation<Bool, Never>?
  private var timer: Timer?
  private var deadline: TimeInterval = 0
  private var waitingToShowProgress = false
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  static func make(pid: pid_t, fields: [String: Any]) -> SwitchConsentPanel? {
    guard let values = fields as? [String: String],
          let window = frontWindow(pid: pid) else { return nil }
    let panel = SwitchConsentPanel(contentRect: .zero,
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.pid = pid
    panel.target = window.id
    panel.title = "MuxWing · 聚合订阅"
    panel.isReleasedWhenClosed = false
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    let view = NSHostingView(rootView: SwitchConsentView(fields: values) { [weak panel] accepted in
      panel?.finish(accepted)
    })
    panel.contentView = view
    panel.setContentSize(view.fittingSize)
    return panel
  }

  private static func frontWindow(pid: pid_t) -> (id: CGWindowID, rect: CGRect)? {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
          let top = NSScreen.screens.first?.frame.maxY,
          let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID) as? [[String: Any]] else { return nil }
    for row in rows {
      guard row[kCGWindowOwnerPID as String] as? pid_t == pid,
            row[kCGWindowLayer as String] as? Int == 0,
            let id = row[kCGWindowNumber as String] as? CGWindowID,
            let bounds = row[kCGWindowBounds as String] as? NSDictionary,
            var rect = CGRect(dictionaryRepresentation: bounds),
            rect.width >= 300, rect.height >= 220 else { continue }
      rect.origin.y = top - rect.maxY
      return (id, rect)
    }
    return nil
  }

  private func position() -> Bool {
    guard ProcessInfo.processInfo.systemUptime < deadline,
          let window = Self.frontWindow(pid: pid), window.id == target,
          let screen = NSScreen.screens.max(by: {
            let a = $0.frame.intersection(window.rect), b = $1.frame.intersection(window.rect)
            return a.width * a.height < b.width * b.height
          }) else { return false }
    let visible = screen.visibleFrame
    let area = visible.intersection(window.rect)
    guard !area.isEmpty else { return false }
    let x = min(max(visible.minX, area.midX - frame.width / 2), visible.maxX - frame.width)
    let y = min(max(visible.minY, area.midY - frame.height / 2), visible.maxY - frame.height)
    let origin = NSPoint(x: x.rounded(), y: y.rounded())
    if frame.origin != origin { setFrameOrigin(origin) }
    return true
  }

  func ask() async -> Bool {
    deadline = ProcessInfo.processInfo.systemUptime + 110
    guard position() else { return false }
    return await withCheckedContinuation { continuation in
      reply = continuation
      let timer = Timer(timeInterval: 0.25, target: self, selector: #selector(track),
                        userInfo: nil, repeats: true)
      self.timer = timer
      RunLoop.main.add(timer, forMode: .common)
      makeKeyAndOrderFront(nil)
    }
  }

  func showProgress() {
    let view = NSHostingView(rootView: HStack(spacing: 12) {
      ProgressView().controlSize(.small)
      Text("正在整理续聊摘要…").font(.system(size: 14, weight: .medium))
    }.padding(18).background(Color(nsColor: .windowBackgroundColor),
                             in: RoundedRectangle(cornerRadius: 16)))
    contentView = view
    setContentSize(view.fittingSize)
    deadline = ProcessInfo.processInfo.systemUptime + 100
    guard position() else { return }
    let timer = Timer(timeInterval: 0.25, target: self, selector: #selector(track),
                      userInfo: nil, repeats: true)
    self.timer = timer
    RunLoop.main.add(timer, forMode: .common)
    // Local drafts usually arrive before the first tracking tick.
    waitingToShowProgress = true
  }

  func endProgress() -> Bool {
    let valid = (waitingToShowProgress || isVisible) && position()
    waitingToShowProgress = false
    timer?.invalidate()
    timer = nil
    orderOut(nil)
    return valid
  }

  @objc private func track() {
    guard position() else { finish(false); return }
    if waitingToShowProgress {
      waitingToShowProgress = false
      orderFront(nil)
    }
  }
  override func cancelOperation(_ sender: Any?) { finish(false) }
  override func performClose(_ sender: Any?) { finish(false) }

  private func finish(_ accepted: Bool) {
    guard let pending = reply else { _ = endProgress(); return }
    reply = nil
    timer?.invalidate()
    timer = nil
    let valid = accepted && position()
    orderOut(nil)
    pending.resume(returning: valid)
  }
}

// Dispatch a Get URL event to the verified aggregate process only. A generic
// NSWorkspace.open could select another Codex profile or start another app.
enum DraftLink {
  static func url(_ draft: String, thread: String) -> String? {
    guard UUID(uuidString: thread) != nil, !draft.isEmpty,
          let encoded = draft.addingPercentEncoding(withAllowedCharacters:
            CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")),
          encoded.utf8.count <= 64000 else { return nil }
    return "codex://threads/\(thread)?prompt=\(encoded)"
  }

  static func deliver(_ draft: String, thread: String, pid: pid_t) -> Bool {
    guard let link = url(draft, thread: thread),
          NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
    let event = NSAppleEventDescriptor(eventClass: AEEventClass(kInternetEventClass),
      eventID: AEEventID(kAEGetURL), targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
      returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    event.setParam(NSAppleEventDescriptor(string: link), forKeyword: AEKeyword(keyDirectObject))
    guard let reply = try? event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 3) else {
      return false
    }
    return (reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value ?? 0) == 0
  }
}
