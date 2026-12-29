import AppKit
import CoreText

// Local file references need to survive switching windows and restarting
// MuxWing. Never put a transcript in the project folder or URL.
enum HandoffPDF {
  static var root: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("MuxWing-Handoffs", isDirectory: true)
  }

  static func prune(in directory: URL = root, now: Date = Date()) {
    let fm = FileManager.default
    guard let items = try? fm.contentsOfDirectory(at: directory,
      includingPropertiesForKeys: [.isSymbolicLinkKey, .creationDateKey]) else { return }
    for folder in items where UUID(uuidString: folder.lastPathComponent) != nil {
      guard let info = try? folder.resourceValues(forKeys: [.isSymbolicLinkKey, .creationDateKey]),
            info.isSymbolicLink == false, let created = info.creationDate,
            now.timeIntervalSince(created) >= 86400 else { continue }
      try? fm.removeItem(at: folder.appendingPathComponent("会话摘要.pdf"))
      // rmdir never removes unrelated files the user may have added.
      _ = rmdir(folder.path)
    }
  }

  static func write(_ fields: [String: String], in directory: URL = root) throws -> URL {
    let fm = FileManager.default
    let data = try render(fields)
    let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let file = folder.appendingPathComponent("会话摘要.pdf")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                           attributes: [.posixPermissions: 0o700])
    try data.write(to: file, options: .withoutOverwriting)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    prune(in: directory)
    return file
  }

  static func prompt(file: URL, pending: String) -> String? {
    let path = file.path
    guard file.isFileURL, path.hasPrefix("/"), !path.contains(where: {
      $0.isWhitespace || "()[]\\#?".contains($0)
    }) else { return nil }
    return "[会话摘要.pdf](\(path))\n\(pending)"
  }

  private static func render(_ fields: [String: String]) throws -> Data {
    guard let body = fields["body"], !body.isEmpty, body.utf16.count <= 5000,
          let section = fields["section"], let from = fields["from"], let to = fields["to"]
    else { throw CocoaError(.fileWriteUnknown) }
    let ink = NSColor(srgbRed: 0.09, green: 0.13, blue: 0.22, alpha: 1)
    let blue = NSColor(srgbRed: 0.15, green: 0.32, blue: 0.85, alpha: 1)
    let gray = NSColor(srgbRed: 0.34, green: 0.39, blue: 0.48, alpha: 1)
    func text(_ value: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor)
      -> NSAttributedString {
      NSAttributedString(string: value, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color
      ])
    }
    let width: CGFloat = 510, inset: CGFloat = 38, column = width - 2 * inset
    struct Row {
      let line: CTLine
      let gap: CGFloat
      let heading: Bool
    }
    var rows = [Row]()
    func paragraph(_ value: String, heading: Bool = false) {
      let styled = text(value, heading ? 14 : 12, heading ? .semibold : .regular, heading ? blue : ink)
      let typesetter = CTTypesetterCreateWithAttributedString(styled)
      var offset = 0
      while offset < styled.length {
        let count = CTTypesetterSuggestLineBreak(typesetter, offset, column)
        guard count > 0 else { return }
        rows.append(Row(line: CTTypesetterCreateLine(typesetter, CFRangeMake(offset, count)),
                        gap: offset == 0 ? (heading ? 13 : 5) : 0, heading: heading))
        offset += count
      }
    }
    let lines = body.components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    let transcript = section != "对话摘要"
    if transcript {
      let greetings = CharacterSet.whitespaces.union(.punctuationCharacters).union(.symbols)
      let userText = lines.first?.dropFirst(3).trimmingCharacters(in: greetings).lowercased()
      if lines.count == 2, lines[0].hasPrefix("用户："), lines[1].hasPrefix("助手："),
         ["你好", "您好", "嗨", "早上好", "hello", "hi"].contains(userText ?? "") {
        paragraph("用户仅发送了问候，尚未提出具体需求。")
      }
      paragraph(section, heading: true)
    }
    for line in lines {
      if !transcript && line.hasPrefix("#") {
        paragraph(String(line.drop(while: { $0 == "#" || $0 == " " })), heading: true)
      } else if !transcript && line.hasPrefix("- ") {
        paragraph("•  " + line.dropFirst(2))
      } else {
        paragraph(line)
      }
    }
    guard !rows.isEmpty else { throw CocoaError(.fileWriteUnknown) }
    let fullHeight: CGFloat = 710, start: CGFloat = 142, foot: CGFloat = 68
    var pages = [[(CTLine, CGFloat)]](), page = [(CTLine, CGFloat)]()
    var y = start
    for row in rows {
      if !page.isEmpty && y + row.gap + (row.heading ? 28 : 0) > fullHeight - foot {
        pages.append(page)
        page.removeAll()
        y = start
      }
      if !page.isEmpty { y += row.gap }
      page.append((row.line, y))
      y += 20
    }
    pages.append(page)
    let height = pages.count == 1 ? min(fullHeight, max(280, y + foot)) : fullHeight
    var box = CGRect(x: 0, y: 0, width: width, height: height)
    let buffer = NSMutableData()
    guard let consumer = CGDataConsumer(data: buffer),
          let ctx = CGContext(consumer: consumer, mediaBox: &box,
            [kCGPDFContextTitle: "会话摘要", kCGPDFContextCreator: "MuxWing"] as CFDictionary)
    else { throw CocoaError(.fileWriteUnknown) }
    func draw(_ line: CTLine, at x: CGFloat, top: CGFloat) {
      ctx.textPosition = CGPoint(x: x, y: height - top)
      CTLineDraw(line, ctx)
    }
    func label(_ value: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor,
               _ top: CGFloat, right: Bool = false, maxWidth: CGFloat? = nil) {
      let line = CTLineCreateWithAttributedString(text(value, size, weight, color))
      let dots = CTLineCreateWithAttributedString(text("…", size, weight, color))
      let fitted = CTLineCreateTruncatedLine(line, maxWidth ?? column, .end, dots) ?? line
      let length = CTLineGetTypographicBounds(fitted, nil, nil, nil)
      draw(fitted, at: right ? width - inset - length : inset, top: top)
    }
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy.MM.dd   HH:mm"
    let date = formatter.string(from: Date())
    for (index, content) in pages.enumerated() {
      ctx.beginPDFPage(nil)
      ctx.textMatrix = .identity
      ctx.setFillColor(blue.cgColor)
      ctx.fill(CGRect(x: inset, y: height - 19, width: 28, height: 3))
      label("MuxWing", 12, .bold, blue, 40)
      label(date, 10, .medium, gray, 40, right: true)
      label("会话摘要", 24, .bold, ink, 82)
      label("\(from)   →   \(to)", 11, .medium, gray, 105)
      ctx.setFillColor(gray.withAlphaComponent(0.25).cgColor)
      for top in [119, height - 46] {
        ctx.fill(CGRect(x: inset, y: height - top, width: column, height: 0.6))
      }
      for (line, top) in content { draw(line, at: inset, top: top) }
      label("历史资料仅供参考，请以新消息中的需求为准。", 10, .regular, gray, height - 24)
      label("\(index + 1)  /  \(pages.count)", 10, .semibold, gray, height - 24, right: true)
      ctx.endPDFPage()
    }
    ctx.closePDF()
    return buffer as Data
  }
}
