import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let menu = NSMenu()
let appItem = NSMenuItem(); menu.addItem(appItem)
appItem.submenu = NSMenu()
appItem.submenu!.addItem(withTitle: "Check for Updates…", action: #selector(AppDelegate.checkForUpdates), keyEquivalent: "")
appItem.submenu!.addItem(.separator())
appItem.submenu!.addItem(withTitle: "Hide Window", action: #selector(AppDelegate.hideWindow), keyEquivalent: "m")
appItem.submenu!.addItem(withTitle: "Quit Altimeter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
let editItem = NSMenuItem(); menu.addItem(editItem)
editItem.submenu = NSMenu(title: "Edit")
editItem.submenu!.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
editItem.submenu!.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
editItem.submenu!.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
editItem.submenu!.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
let viewItem = NSMenuItem()
viewItem.submenu = NSMenu(title: "View")
viewItem.submenu!.addItem(withTitle: "Bigger", action: #selector(AppDelegate.zoomIn), keyEquivalent: "+")
viewItem.submenu!.addItem(withTitle: "Smaller", action: #selector(AppDelegate.zoomOut), keyEquivalent: "-")
viewItem.submenu!.addItem(withTitle: "Actual Size", action: #selector(AppDelegate.zoomReset), keyEquivalent: "0")
menu.addItem(viewItem)
app.mainMenu = menu
let delegate = AppDelegate()
app.delegate = delegate
app.run()
