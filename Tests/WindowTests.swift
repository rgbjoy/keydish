#if KEYDISH_TESTS && KEYDISH_WINDOW_TESTS
import AppKit

@MainActor enum WindowTests {
    static let board = NSPasteboard.withUniqueName()

    static func start(_ app: AppDelegate) {
        Task { @MainActor in
            @MainActor func waitFor(_ label: String, _ condition: @MainActor () -> Bool) async {
                for _ in 0..<80 {
                    if condition() { return }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                print("Failed window check: " + label)
                print("Policy:", NSApp.activationPolicy().rawValue, "tracked:", app.vaultWindow != nil,
                      "visible:", NSApp.windows.filter(\.isVisible).count, "display:", app.display != nil)
                exit(1)
            }
            @MainActor func hasVault() -> Bool {
                app.vaultWindow?.isVisible == true && app.display != nil && NSApp.activationPolicy() == .regular
            }
            @MainActor func hasAboutLinks(_ view: NSView) -> Bool {
                if let text = (view as? NSTextView)?.textStorage,
                   text.string == "keydish.app\nrgbjoy.com" {
                    return ["keydish.app", "rgbjoy.com"].allSatisfy { site in
                        let range = (text.string as NSString).range(of: site)
                        let url = text.attribute(.link, at: range.location, effectiveRange: nil) as? URL
                        return url?.absoluteString == "https://\(site)"
                    }
                }
                return view.subviews.contains(where: hasAboutLinks)
            }
            @MainActor func checkAbout(_ menu: NSMenu) async {
                menu.update()
                guard menu.items.filter({ $0.title == "About Keydish" }).count == 1 else { exit(1) }
                menu.performActionForItem(at: menu.indexOfItem(withTitle: "About Keydish"))
                var panel: NSWindow?
                await waitFor("About panel links") {
                    panel = NSApp.windows.first { $0.isVisible && $0.contentView.map(hasAboutLinks) == true }
                    return panel != nil
                }
                panel?.close()
                await waitFor("About dismissal") { panel?.isVisible != true }
            }
            await waitFor("launch", hasVault)
            guard let item = app.statusItem, let menu = item.menu, item.button?.image != nil,
                  let window = app.vaultWindow, let display = app.display else { exit(1) }
            menu.update()
            await waitFor("Open and Quit menu items") {
                menu.item(withTitle: "Open Keydish") != nil && menu.item(withTitle: "Quit Keydish") != nil
            }
            guard let appMenu = NSApp.mainMenu?.items.first?.submenu else { exit(1) }
            appMenu.update()
            await waitFor("Settings and Activity menu items") {
                [menu, appMenu].allSatisfy {
                    $0.item(withTitle: "Settings…") != nil && $0.item(withTitle: "Activity…") != nil
                }
            }
            guard let settings = appMenu.item(withTitle: "Settings…"),
                  settings.keyEquivalent == ",", settings.keyEquivalentModifierMask.contains(.command) else { exit(1) }
            await checkAbout(appMenu)
            guard hasVault() else { exit(1) }
            do { try display.clipboard.write("disposable") } catch { exit(1) }
            guard board.string(forType: .string) == "disposable" else { exit(1) }
            window.performClose(nil)
            await waitFor("close to menu bar") {
                !window.isVisible && NSApp.activationPolicy() == .accessory
            }
            guard board.string(forType: .string) == nil else { exit(1) }
            board.releaseGlobally()
            try? await Task.sleep(for: .milliseconds(350))
            await checkAbout(menu)
            guard !window.isVisible && NSApp.activationPolicy() == .accessory else { exit(1) }
            print("Verified both About links from the app and menu bar with the vault open and closed.")
            menu.update()
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Open Keydish"))
            await waitFor("open from status menu", hasVault)
            app.showVault()
            guard NSApp.windows.filter({ $0.isVisible && $0.title == window.title }).count == 1 else { exit(1) }
            app.vaultWindow?.performClose(nil)
            await waitFor("second close") { app.vaultWindow?.isVisible != true && NSApp.activationPolicy() == .accessory }
            _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
            await waitFor("reopen from Finder", hasVault)
            appMenu.performActionForItem(at: appMenu.indexOfItem(withTitle: "Settings…"))
            await waitFor("Settings sheet") { app.panel == .settings && app.vaultWindow?.attachedSheet?.isVisible == true }
            app.present(.activity)
            guard app.panel == .settings else { exit(1) }
            app.panel = nil
            await waitFor("Settings dismissal") { app.vaultWindow?.attachedSheet == nil }
            app.vaultWindow?.performClose(nil)
            await waitFor("close before Activity") { NSApp.activationPolicy() == .accessory }
            try? await Task.sleep(for: .milliseconds(350))
            menu.update()
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Activity…"))
            await waitFor("Activity from the menu bar") {
                hasVault() && app.panel == .activity && app.vaultWindow?.attachedSheet?.isVisible == true
            }
            app.panel = nil
            await waitFor("Activity dismissal") { app.vaultWindow?.attachedSheet == nil }
            print("Verified Settings shortcut, sheet protection and Activity from the menu bar.")
            print("Verified close, owned clipboard cleanup, menu, single window and Finder reopen.")
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Quit Keydish"))
            try? await Task.sleep(for: .seconds(2))
            exit(1)
        }
    }
}
#endif
