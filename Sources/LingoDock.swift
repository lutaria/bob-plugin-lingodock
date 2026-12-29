import AppKit
import ServiceManagement
import SwiftUI

struct Step<Content: View>: View {
  let number: String, title: String, done: Bool
  @ViewBuilder let content: () -> Content
  var body: some View {
    HStack(alignment: .top, spacing: 14) {
      ZStack {
        Circle().fill(done ? Color.green.opacity(0.15) : Color.indigo.opacity(0.12))
        if done {
          Image(systemName: "checkmark").foregroundStyle(.green).font(.headline)
        } else {
          Text(number).font(.headline).foregroundStyle(.indigo)
        }
      }.frame(width: 29, height: 29)
      VStack(alignment: .leading, spacing: 9) {
        Text(title).font(.headline).padding(.top, 4)
        content()
      }.frame(maxWidth: .infinity, alignment: .leading)
    }.padding(16).background(.background, in: RoundedRectangle(cornerRadius: 14))
      .overlay(RoundedRectangle(cornerRadius: 14).stroke(.quaternary, lineWidth: 1))
  }
}

@MainActor struct SetupView: View {
  @Environment(\.colorScheme) private var scheme
  @ObservedObject var a: Account
  @ObservedObject var b: Bridge
  let usage = URL(string: "https://chatgpt.com/settings/usage")!
  private func registration(_ enable: Bool) {
    do {
      if enable {
        if SMAppService.mainApp.status == .requiresApproval {
          SMAppService.openSystemSettingsLoginItems()
        } else {
          try SMAppService.mainApp.register()
        }
      } else {
        try SMAppService.mainApp.unregister()
      }
      b.autostart = SMAppService.mainApp.status == .enabled
      if enable && !b.autostart { b.status = "请在系统设置的「登录项」中允许 LingoDock。" }
    } catch { b.status = "未更改登录项。请将译桥放入应用程序文件夹，再检查登录项设置。" }
  }
  @ViewBuilder var account: some View {
    Step(number: "1", title: "连接 ChatGPT", done: a.current?.granted == true) {
      if !a.secrets.profiles.isEmpty {
        Menu {
          ForEach(a.secrets.profiles, id: \.id) { p in
            Button(p.label + " · " + String(p.id.suffix(6)) + (p.signedIn ? "" : "（已退出）")) {
              a.select(p.id)
            }
          }
          Divider()
          Button("添加其他账号或工作区") { a.login() }
        } label: {
          Text((a.current?.label ?? "选择账号") + " · " + String((a.current?.id ?? "").suffix(6)))
        }
        .fixedSize().disabled(a.busy || a.checking || a.renewal != nil)
      }
      if a.busy {
        HStack {
          ProgressView().controlSize(.small)
          Text("处理中…")
          if a.canCancelLogin { Button("取消") { a.stopLogin() } }
        }
      } else if a.current?.granted != true {
        Text("使用自己的订阅额度。待译文本从本机发往 OpenAI，译桥不缓存译文。").foregroundStyle(.secondary)
        Button {
          a.login(a.current?.id ?? "")
        } label: {
          Text("Continue with ChatGPT").fontWeight(.semibold)
            .foregroundStyle(scheme == .dark ? Color.black : Color.white)
            .padding(.horizontal, 18).frame(height: 34)
            .background(scheme == .dark ? Color.white : Color.black, in: Capsule())
            .contentShape(Capsule())
        }.buttonStyle(.plain)
        if !a.secrets.pendingID.isEmpty {
          Button("重置未完成的注册") { do { try a.change { $0.pendingID = "" } } catch { a.report(error) } }
        }
      }
      if a.current?.granted == true {
        HStack {
          Text(a.state).fontWeight(.medium)
          Spacer()
          Link("管理用量", destination: usage)
          Button("刷新") { Task { await a.catalog() } }.disabled(a.busy)
        }
        if !a.models.isEmpty && !a.busy {
          HStack {
            Menu(a.selection?.name ?? "选择可用模型") {
              ForEach(a.models) { m in
                Button(m.name) { a.choose(m.id, m.menu.contains("low") ? "low" : "") }
              }
            }.frame(maxWidth: 270)
            Menu(a.current?.effort.isEmpty == false ? (a.current?.effort ?? "") : "模型默认") {
              ForEach(a.selection?.menu ?? [], id: \.self) { e in
                Button(e.isEmpty ? "模型默认" : e) { a.choose(a.selection?.id ?? "", e) }
              }
            }.disabled(a.selection == nil).frame(width: 110)
          }.disabled(a.checking || a.renewal != nil)
          Text("使用 ChatGPT 订阅 · 模型和推理强度可切换").font(.caption).foregroundStyle(.secondary)
          HStack {
            Button(a.checking ? "正在测试…" : "翻译测试短句") { Task { await a.test() } }.disabled(
              a.checking || !a.canTranslate || a.busy)
            Button("测 6 条") { Task { await a.test(batch: true) } }.disabled(
              a.checking || !a.canTranslate || a.busy
            )
            .help("连续翻译六条固定样例，消耗六次请求的订阅额度。")
            Text(a.lastTime).font(.caption).monospacedDigit()
          }
          if !a.authorizedTest.isEmpty { Text(a.authorizedTest).textSelection(.enabled) }
        }
      }
      if !a.notice.isEmpty {
        Text(a.notice).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
      }
      if a.current?.signedIn == true && !a.busy && !a.checking {
        HStack {
          Button("重新授权") { a.login(a.current?.id ?? "") }
          Button("退出当前账号") { Task { await a.logout() } }
        }.buttonStyle(.link).disabled(a.renewal != nil)
      }
    }
  }
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 54, height: 54)
        VStack(alignment: .leading, spacing: 4) {
          Text("译桥").font(.system(size: 24, weight: .bold))
          Text("LingoDock   /   Bob 文本翻译").font(.subheadline).foregroundStyle(.secondary)
        }
        Spacer()
        Text("0.1   BETA").font(.system(size: 10, weight: .bold, design: .rounded)).tracking(1)
          .foregroundStyle(.indigo)
          .padding(.horizontal, 10).padding(.vertical, 5).background(
            .indigo.opacity(0.1), in: Capsule())
      }.padding(.horizontal, 24).padding(.bottom, 14).padding(.top, 6)
      ScrollView {
        VStack(spacing: 12) {
          account
          Step(number: "2", title: "连接 Bob", done: b.paired) {
            Text(b.status).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
              if b.ready {
                Button(b.paired ? "重新配对" : "安装插件") { b.install() }.buttonStyle(.borderedProminent)
                  .tint(.indigo)
                if b.paired { Button("解除配对") { b.removal = true } }
              } else {
                Button("重试连接") { b.start() }
              }
              Spacer()
              Button("查看操作说明") {
                NSWorkspace.shared.open(
                  URL(string: "https://bobtranslate.com/guide/advance/plugin")!)
              }.buttonStyle(.link)
            }
            Text("仅首次需要在 Bob 中启用。导入凭据 30 分钟内有效，过期可重新配对。").font(.caption).foregroundStyle(.secondary)
          }
          Step(number: "3", title: "保持后台运行", done: b.autostart) {
            Toggle("登录 Mac 时启动译桥", isOn: Binding(get: { b.autostart }, set: { registration($0) }))
              .toggleStyle(.switch).controlSize(.small)
            Text("关闭窗口后可继续翻译。重新打开 LingoDock 即可调整设置。").font(.caption).foregroundStyle(.secondary)
          }
        }.padding(.horizontal, 24).padding(.bottom, 18)
      }
      Divider()
      HStack {
        Button("卸载说明") { b.uninstall = true }.buttonStyle(.link).disabled(a.busy || a.checking)
        Spacer()
        Button("退出助手") { NSApp.terminate(nil) }
        Button("后台运行") { NSApp.hide(nil) }.keyboardShortcut(.defaultAction)
      }.padding(.horizontal, 24).padding(.vertical, 14)
    }.frame(width: 560, height: 565)
      .background(Color(nsColor: .windowBackgroundColor))
      .alert("正在使用 ChatGPT 订阅", isPresented: $a.firstUse) {
        Button("知道了") {}
        Button("管理用量") { NSWorkspace.shared.open(usage) }
      } message: {
        Text("翻译和测试请求会消耗你授权的 ChatGPT 额度。你可以在 ChatGPT 设置中调整用量限制。")
      }
      .alert("解除与 Bob 的配对？", isPresented: $b.removal) {
        Button("取消", role: .cancel) {}
        Button("解除配对", role: .destructive) { do { try b.revoke() } catch { a.report(error) } }
      } message: {
        Text("旧插件将失去调用权限。需要时请重新配对。")
      }
      .alert("卸载译桥", isPresented: $b.uninstall) {
        Button("取消", role: .cancel) {}
        Button("清除本机数据并退出", role: .destructive) {
          do {
            if a.secrets.profiles.contains(where: { $0.signedIn }) {
              throw Problem("请先逐个退出已连接的账号，然后再清理本机数据。")
            }
            if b.autostart { try SMAppService.mainApp.unregister() }
            try Vault().clear()
            UserDefaults.standard.removeObject(forKey: "hasShownUsage")
            NSApp.terminate(nil)
          } catch { a.report(error) }
        }
      } message: {
        Text("先逐个退出账号，在 Bob 移除译桥服务和插件。清理后将 LingoDock.app 移到废纸篓即可。")
      }
  }
}
@MainActor final class Delegate: NSObject, NSApplicationDelegate {
  let account = Account()
  lazy var bridge = Bridge(account)
  private var window: NSWindow?
  func applicationDidFinishLaunching(_ notification: Notification) {
    account.restore()
    bridge.start()
    if NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: keyAEPropData)?
      .enumCodeValue != keyAELaunchedAsLogInItem
    {
      show()
    }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show()
    return true
  }
  func show() {
    if window == nil {
      let win = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 560, height: 565),
        styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
      win.title = "LingoDock · 译桥"
      win.titlebarAppearsTransparent = true
      win.isReleasedWhenClosed = false
      win.contentView = NSHostingView(rootView: SetupView(a: account, b: bridge))
      win.center()
      window = win
    }
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }
  func applicationWillTerminate(_ notification: Notification) {
    bridge.cleanup()
    bridge.server.stop()
    account.stopLogin()
  }
}
#if !PREVIEW
  @main struct LingoDock {
    @MainActor static func main() {
      let app = NSApplication.shared
      let delegate = Delegate()
      app.delegate = delegate
      app.setActivationPolicy(.accessory)
      withExtendedLifetime(delegate) { app.run() }
    }
  }
#endif
