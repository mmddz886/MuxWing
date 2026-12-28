import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationDidFinishLaunching(_ notification: Notification) {
    if let id = Bundle.main.bundleIdentifier,
      let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: {
        $0.processIdentifier != getpid() && !$0.isTerminated
      })
    {
      if let raw = IconArgument.parse(CommandLine.arguments) { _ = IconArgument.submit(raw) }
      other.activate(options: [.activateAllWindows])
      exit(0)
    }
    super.applicationDidFinishLaunching(notification)
  }
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }
  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool)
    -> Bool
  {
    (mainFlutterWindow as? MainFlutterWindow)?.reveal()
    return true
  }
  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply
  {
    (mainFlutterWindow as? MainFlutterWindow)?.requestQuit() ?? .terminateNow
  }
  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}
