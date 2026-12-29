import Foundation
import PDFKit

@main
struct DraftLinkCheck {
  static func main() throws {
    let thread = UUID().uuidString.lowercased()
    let root = CommandLine.arguments.count > 1
      ? URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
      : FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let pending = "下一步 + % # &?/\n继续 🧑‍💻"
    var doc = ["from": "星驰", "to": "官方订阅", "section": "上次对话",
               "body": "用户：你好\n助手：你好！有什么我可以帮你的吗？", "pending": pending]
    let file = try HandoffPDF.write(doc, in: root)
    let message = HandoffPDF.prompt(file: file, pending: pending)!
    precondition(message == "[会话摘要.pdf](\(file.path))\n\(pending)")
    precondition(!message.contains("用户："))
    let pdf = PDFDocument(url: file)!
    precondition(pdf.pageCount == 1 && pdf.string!.contains("用户") && !pdf.string!.contains("下一步"))
    print(file.path)
    doc["section"] = "对话摘要"
    doc["body"] = "### 目标与约束\n- 在一个窗口切换服务商，保留原聊天。\n### 当前进展\n- 已验证第三方之间的切换，待发送的文字会单独保留。\n### 待解决问题\n- 确认不同长度的文档都能正常显示。"
    let sample = try HandoffPDF.write(doc, in: root)
    print(sample.path)
    doc["body"] = "### 目标与约束\n" + String(repeating: "请核对编号与文件名，换行后继续。ABC 123 /测试路径/文档\n", count: 40) + "文档末尾"
    let multi = try HandoffPDF.write(doc, in: root)
    let pages = PDFDocument(url: multi)!
    precondition(pages.pageCount > 1 && pages.string!.contains("文档末尾"))
    print(multi.path)
    let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
    precondition(attrs[.posixPermissions] as? Int == 0o600)
    precondition(HandoffPDF.prompt(file: URL(fileURLWithPath: "/tmp/x)bad"), pending: "") == nil)
    precondition(HandoffPDF.prompt(file: file, pending: "") == "[会话摘要.pdf](\(file.path))\n")
    let url = URLComponents(string: DraftLink.url(message, thread: thread)!)!
    precondition(url.scheme == "codex" && url.host == "threads" && url.path == "/\(thread)")
    precondition(url.queryItems == [URLQueryItem(name: "prompt", value: message)])
    precondition(DraftLink.url(message, thread: "new?prompt=other") == nil)
    precondition(DraftLink.url("", thread: thread) == nil)
    precondition(DraftLink.url(String(repeating: "中", count: 10000), thread: thread) == nil)
    let expiring = root.appendingPathComponent("expiration")
    let old = try HandoffPDF.write(doc, in: expiring)
    HandoffPDF.prune(in: expiring, now: Date().addingTimeInterval(86401))
    precondition(!FileManager.default.fileExists(atPath: old.path))
    precondition(FileManager.default.fileExists(atPath: file.path))
    print("PASS: PDF text, pagination, permissions, expiry, addressed URL and separate message.")
  }
}
