import AppKit

// Test modes, no UI:
//   JumpKey --dump <app> [query]     menu items JumpKey sees (ranked if a query is given)
//   JumpKey --windows [query]        open windows
//   JumpKey --extras                 menu bar icons
//   JumpKey --files [words…]         file and folder search (zoxide + Spotlight)
//   JumpKey --folders [words…]       folders only (the "z " mode)
//   JumpKey --clipboard-selftest     clipboard history on a private pasteboard (never the real one)
//   JumpKey --ask <app> <request>    plain-English fallback
let args = CommandLine.arguments

@MainActor func printItems(_ items: [SearchItem], _ query: String?, limit: Int = 40) {
    let list = query.map { Matcher.rank(items, query: $0).map(\.item) } ?? items
    for e in list.prefix(limit) {
        print("  \(e.checked ? "✓ " : "")\(e.title)  —  \(e.subtitle)  \(e.shortcut)")
    }
}

@MainActor func runCLI() -> Bool {
    guard args.count >= 2 else { return false }
    let start = Date()
    func ms() -> Int { Int(Date().timeIntervalSince(start) * 1000) }
    func app(_ name: String) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first {
            $0.localizedName?.lowercased() == name.lowercased() || $0.bundleIdentifier?.lowercased() == name.lowercased()
        }
    }

    switch args[1] {
    case "--dump" where args.count >= 3:
        guard let a = app(args[2]) else { print("No running app named \(args[2])"); exit(1) }
        let items = MenuScanner.scan(pid: a.processIdentifier, bundleID: a.bundleIdentifier ?? "", includeAppleMenu: false)
        print("\(items.count) items in \(ms()) ms (AX trusted: \(AXIsProcessTrusted()))")
        printItems(items, args.count >= 4 ? args[3] : nil)
    case "--windows":
        let items = WindowSource.scan(excluding: ProcessInfo.processInfo.processIdentifier)
        print("\(items.count) windows in \(ms()) ms")
        printItems(items, args.count >= 3 ? args[2] : nil)
    case "--extras":
        let items = MenuExtraSource.scan()
        print("\(items.count) menu bar icons in \(ms()) ms")
        printItems(items, nil)
    case "--files", "--folders":
        let items = FolderSource.search(tokens: Array(args.dropFirst(2)), foldersOnly: args[1] == "--folders")
        print("\(items.count) results in \(ms()) ms (zoxide: \(FolderSource.zoxide ?? "none"))")
        printItems(items, nil, limit: 15)
    case "--clipboard-selftest":
        let pb = NSPasteboard(name: NSPasteboard.Name("JumpKeySelfTest-\(UUID().uuidString)"))
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("jumpkey-selftest-\(UUID().uuidString)")
        let h = ClipboardHistory(pasteboard: pb, directory: tmp)
        var failures = 0
        func check(_ ok: Bool, _ what: String) { print(ok ? "  ok   \(what)" : "  FAIL \(what)"); if !ok { failures += 1 } }
        func copy(_ write: (NSPasteboard) -> Void) { pb.clearContents(); write(pb); h.poll() }

        copy { $0.setString("Quarterly invoice 2026 for Acme", forType: .string) }
        copy { $0.setString("https://jumpkey.patrickfreyer.com/guides/", forType: .string) }
        copy { $0.writeObjects([URL(fileURLWithPath: "/Applications/JumpKey.app") as NSURL]) }
        let png = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            .representation(using: .png, properties: [:])!
        copy { $0.setData(png, forType: .png) }
        check(h.entries.map(\.kind) == [.image, .files, .link, .text], "records image, files, link and text, newest first")
        check(h.entries.first?.imageSize == [40, 20], "image size read")

        copy { $0.setString("hunter2-secret", forType: .string); $0.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) }
        check(!h.entries.contains { $0.text == "hunter2-secret" }, "skips concealed items (password managers)")

        copy { $0.setString("Quarterly invoice 2026 for Acme", forType: .string) }
        check(h.entries.count == 4 && h.entries.first?.text == "Quarterly invoice 2026 for Acme", "copying again moves to top, no duplicate")

        let items = h.searchItems()
        check(Matcher.containing(items, query: "acme invoice").count == 1, "search finds text by words in any order")
        check(Matcher.containing(items, query: "zzz").isEmpty, "search ignores non-matches")
        check(Matcher.containing(items, query: "jumpkey").count == 2, "search matches links and file paths")

        if let link = h.entries.first(where: { $0.kind == .link }) {
            h.use(link.id, paste: false)
            check(pb.string(forType: .string) == "https://jumpkey.patrickfreyer.com/guides/", "using an entry puts it back on the pasteboard")
            h.poll()
            check(h.entries.first?.kind == .link, "a used entry moves to the top")
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: tmp.appendingPathComponent("clipboard.json").path)
        check((attrs?[.posixPermissions] as? NSNumber)?.intValue == 0o600, "history file readable by the user only (0600)")
        let reloaded = ClipboardHistory(pasteboard: pb, directory: tmp)
        reloaded.start()
        check(reloaded.entries.count == 4, "history survives a restart")

        h.clear()
        check(h.entries.isEmpty && !FileManager.default.fileExists(atPath: tmp.appendingPathComponent("clipboard-images").path), "clear removes items and images")
        pb.releaseGlobally()
        try? FileManager.default.removeItem(at: tmp)
        print(failures == 0 ? "All clipboard checks passed" : "\(failures) clipboard check(s) failed")
        exit(failures == 0 ? 0 : 1)
    case "--ask" where args.count >= 4:
        guard let a = app(args[2]) else { print("No running app named \(args[2])"); exit(1) }
        let items = MenuScanner.scan(pid: a.processIdentifier, bundleID: a.bundleIdentifier ?? "", includeAppleMenu: false)
        let request = args[3...].joined(separator: " ")
        print("AI available: \(Assistant.isAvailable) \(Assistant.unavailableReason)")
        let sem = DispatchSemaphore(value: 0)
        var commands: [String] = []
        Task.detached {
            commands = await Assistant.guessCommands(for: request, app: a.localizedName ?? "", menus: MenuScanner.topLevelTitles(items))
            sem.signal()
        }
        while sem.wait(timeout: .now() + 0.05) == .timedOut { RunLoop.current.run(until: Date() + 0.05) }
        print("model said (\(ms()) ms): \(commands)")
        printItems(Matcher.phraseMatches(commands, in: items), nil)
    default:
        return false
    }
    return true
}

MainActor.assumeIsolated {
    if runCLI() { exit(0) }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
