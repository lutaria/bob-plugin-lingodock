// Render the app's own setup view with empty state, without reading any user's credentials.
import AppKit
import SwiftUI

@main struct Preview {
  @MainActor static func main() throws {
    let app = NSApplication.shared
    app.appearance = NSAppearance(named: .aqua)
    app.applicationIconImage = NSImage(contentsOfFile: CommandLine.arguments[1])!
    let account = Account()
    let bridge = Bridge(account)
    bridge.autostart = false
    bridge.ready = true
    bridge.status = "安装插件后，请在 Bob 中添加服务并点击「验证」。"
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 560, height: 565), styleMask: [.borderless],
      backing: .buffered, defer: false)
    let view = NSHostingView(rootView: SetupView(a: account, b: bridge))
    window.contentView = view
    window.layoutIfNeeded()
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: rep)
    let png = rep.representation(using: .png, properties: [:])!
    try png.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
  }
}
