// USB Installer Creator
//  Copyright (c) 2026 chris1111. All rights reserved.

import Cocoa
import UniformTypeIdentifiers

// MARK: - Localization

func L(_ key: String) -> String {
    return NSLocalizedString(key, comment: "")
}

func LF(_ key: String, _ args: CVarArg...) -> String {
    return String(format: L(key), arguments: args)
}

// MARK: - Shell helpers

struct ShellResult {
    let status: Int32
    let output: String
}

func shell(_ tool: String, _ args: [String], mergeStderr: Bool = true) -> ShellResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    if mergeStderr {
        p.standardError = out
    } else {
        p.standardError = FileHandle.nullDevice
    }
    do { try p.run() } catch {
        return ShellResult(status: -1, output: error.localizedDescription)
    }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return ShellResult(status: p.terminationStatus, output: String(decoding: data, as: UTF8.self))
}

func diskutilPlist(_ args: [String]) -> [String: Any]? {
    let r = shell("/usr/sbin/diskutil", args, mergeStderr: false)
    guard r.status == 0, let data = r.output.data(using: .utf8) else { return nil }
    return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
}

func shellQuote(_ s: String) -> String {
    return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

func appleScriptString(_ s: String) -> String {
    return s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
}

func formatBytes(_ n: Int64) -> String {
    return ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
}

func bundleImage(_ name: String) -> NSImage? {
    guard let url = Bundle.main.url(forResource: name, withExtension: "png") else { return nil }
    return NSImage(contentsOf: url)
}

// MARK: - Disks

struct USBDisk {
    let identifier: String   // e.g. disk4
    let mediaName: String
    let size: Int64
    var label: String { "\(mediaName) — \(formatBytes(size)) (\(identifier))" }
}

/// Whole disks that hold the running system (never offered for erase).
func bootWholeDisks() -> Set<String> {
    var result = Set<String>()
    guard let root = diskutilPlist(["info", "-plist", "/"]) else { return result }
    if let parent = root["ParentWholeDisk"] as? String { result.insert(parent) }
    if let stores = root["APFSPhysicalStores"] as? [Any] {
        for entry in stores {
            var storeID: String?
            if let d = entry as? [String: Any] { storeID = d["APFSPhysicalStore"] as? String }
            if let s = entry as? String { storeID = s }
            if let id = storeID,
               let info = diskutilPlist(["info", "-plist", id]),
               let parent = info["ParentWholeDisk"] as? String {
                result.insert(parent)
            }
        }
    }
    return result
}

func externalDisks() -> [USBDisk] {
    guard let list = diskutilPlist(["list", "-plist", "external", "physical"]),
          let whole = list["WholeDisks"] as? [String] else { return [] }
    let boot = bootWholeDisks()
    var disks: [USBDisk] = []
    for id in whole where id != "disk0" && !boot.contains(id) {
        guard let info = diskutilPlist(["info", "-plist", id]) else { continue }
        if (info["Internal"] as? Bool) == true { continue }
        var name = (info["MediaName"] as? String) ?? ""
        if name.isEmpty { name = id }
        let size = (info["TotalSize"] as? NSNumber)?.int64Value
            ?? (info["Size"] as? NSNumber)?.int64Value ?? 0
        disks.append(USBDisk(identifier: id, mediaName: name, size: size))
    }
    return disks
}

/// Identifier of the HFS+ partition (e.g. disk4s2) on a disk erased as JHFS+/GPT.
func hfsPartition(of disk: String) -> String? {
    guard let list = diskutilPlist(["list", "-plist", disk]),
          let all = list["AllDisksAndPartitions"] as? [[String: Any]],
          let parts = all.first?["Partitions"] as? [[String: Any]] else { return nil }
    for p in parts where (p["Content"] as? String) == "Apple_HFS" {
        if let id = p["DeviceIdentifier"] as? String { return id }
    }
    return nil
}

func mountPoint(of partition: String) -> String? {
    guard let info = diskutilPlist(["info", "-plist", partition]),
          let mp = info["MountPoint"] as? String, !mp.isEmpty else { return nil }
    return mp
}

func volumeCapacity(_ mountPoint: String) -> Int64? {
    guard let a = try? FileManager.default.attributesOfFileSystem(forPath: mountPoint) else { return nil }
    return (a[.systemSize] as? NSNumber)?.int64Value
}

/// Mount points of the whole disk and its partitions (e.g. disk4 -> ["/Volumes/USB"]).
func mountPoints(onDisk disk: String) -> [String] {
    guard let list = diskutilPlist(["list", "-plist", disk]),
          let all = list["AllDisksAndPartitions"] as? [[String: Any]],
          let whole = all.first else { return [] }
    var result: [String] = []
    if let m = whole["MountPoint"] as? String, !m.isEmpty { result.append(m) }
    for p in (whole["Partitions"] as? [[String: Any]]) ?? [] {
        if let m = p["MountPoint"] as? String, !m.isEmpty { result.append(m) }
    }
    return result
}

/// createinstallmedia leaves disk images attached (e.g. "/Volumes/Shared Support").
/// They keep the USB disk busy, so the next erase fails with "in use".
/// Detaches images stored under one of `prefixes` (installer app, USB volume)
/// and any "Shared Support" volume. Returns lines for the session log.
func detachInstallerImages(under prefixes: [String]) -> [String] {
    var log: [String] = []
    let r = shell("/usr/bin/hdiutil", ["info", "-plist"], mergeStderr: false)
    guard r.status == 0, let data = r.output.data(using: .utf8),
          let info = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
          let images = info["images"] as? [[String: Any]] else { return log }
    for image in images {
        let path = (image["image-path"] as? String) ?? ""
        let entities = (image["system-entities"] as? [[String: Any]]) ?? []
        let devs = entities.compactMap { $0["dev-entry"] as? String }
        let mounts = entities.compactMap { $0["mount-point"] as? String }
        let underTarget = prefixes.contains { p in
            !p.isEmpty && p != "/" && (path == p || path.hasPrefix(p.hasSuffix("/") ? p : p + "/"))
        }
        let sharedSupport = mounts.contains { ($0 as NSString).lastPathComponent.hasPrefix("Shared Support") }
        guard underTarget || sharedSupport,
              let dev = devs.min(by: { $0.count < $1.count }) else { continue }
        let d = shell("/usr/bin/hdiutil", ["detach", "-force", dev])
        log.append("$ hdiutil detach -force \(dev)   [\(path)]")
        log.append(d.output.trimmingCharacters(in: .whitespacesAndNewlines))
        if d.status != 0 {
            // Fallback: unmount the volumes (works without root).
            for m in mounts {
                let u = shell("/usr/bin/hdiutil", ["unmount", "-force", m])
                log.append("$ hdiutil unmount -force \"\(m)\"")
                log.append(u.output.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }
    return log
}

func allocatedSize(of url: URL) -> Int64 {
    let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
    guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys,
                                                 options: [], errorHandler: nil) else { return 0 }
    var total: Int64 = 0
    for case let f as URL in e {
        guard let v = try? f.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
        total += Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
    }
    return total
}

// MARK: - createinstallmedia progress (read from its own output)

struct MediaProgress {
    let overall: Double      // 0...99 for the whole job
    let phaseKey: String     // localization key of the current step
    let stepPercent: Int?    // percentage printed by createinstallmedia for this step
}

/// createinstallmedia (Big Sur 11 and later) prints, in this order:
///   Erasing disk: 0%... 10%... 20%... 30%... 100%
///   Copying essential files...
///   Copying the macOS RecoveryOS...
///   Making disk bootable...
///   Copying to disk: 0%... 10%... ... 100%
///   Install media now available at "/Volumes/Install macOS ..."
/// The current step is the marker that appears last in the log.
func parseMediaProgress(_ log: String) -> MediaProgress? {
    // (text in log, localization key, overall % at step start, overall % at step end)
    let steps: [(String, String, Double, Double)] = [
        ("Erasing disk:", "Erasing USB volume…", 0, 10),
        ("Copying essential files", "Copying essential files…", 12, 12),
        ("Copying the macOS RecoveryOS", "Copying the macOS RecoveryOS…", 15, 15),
        ("Making disk bootable", "Making disk bootable…", 18, 18),
        ("Copying to disk:", "Copying to disk…", 20, 99),
    ]
    var current: (range: Range<String.Index>, index: Int)?
    for (i, step) in steps.enumerated() {
        if let r = log.range(of: step.0, options: .backwards) {
            if current == nil || r.lowerBound > current!.range.lowerBound {
                current = (r, i)
            }
        }
    }
    guard let c = current else { return nil }
    let step = steps[c.index]

    // Last "NN%" on the line of the current step.
    let line = String(log[c.range.upperBound...].prefix { $0 != "\n" && $0 != "\r" })
    var stepPercent: Int?
    if let regex = try? NSRegularExpression(pattern: "(\\d{1,3})%") {
        let matches = regex.matches(in: line, range: NSRange(line.startIndex..., in: line))
        if let last = matches.last, let r = Range(last.range(at: 1), in: line) {
            stepPercent = min(100, Int(line[r]) ?? 0)
        }
    }
    let overall = step.2 + (step.3 - step.2) * Double(stepPercent ?? 0) / 100
    return MediaProgress(overall: overall, phaseKey: step.1, stepPercent: stepPercent)
}

// MARK: - Installer

struct Installer {
    let url: URL
    var name: String { url.deletingPathExtension().lastPathComponent }
    var createInstallMedia: String { url.appendingPathComponent("Contents/Resources/createinstallmedia").path }
    var version: String {
        (Bundle(url: url)?.infoDictionary?["CFBundleShortVersionString"] as? String) ?? ""
    }

    /// nil when valid, otherwise an error message.
    func validate() -> String? {
        let fm = FileManager.default
        if !fm.isExecutableFile(atPath: createInstallMedia) {
            return LF("%@ is not a macOS installer (createinstallmedia not found).", url.lastPathComponent)
        }
        // Big Sur 11 and later ship the full installer in SharedSupport/SharedSupport.dmg.
        if !fm.fileExists(atPath: url.appendingPathComponent("Contents/SharedSupport/SharedSupport.dmg").path) {
            return LF("%@ is not a full macOS Big Sur 11 to Tahoe 26 installer (SharedSupport.dmg missing).", url.lastPathComponent)
        }
        return nil
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var window: NSWindow!
    private let logoView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let progressBar = NSProgressIndicator()
    private let percentLabel = NSTextField(labelWithString: "0 %")
    private let quitButton = NSButton()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton(title: "", target: nil, action: nil)

    private var busy = false
    private var activity: NSObjectProtocol?
    private var timer: DispatchSourceTimer?
    private let monitorQueue = DispatchQueue(label: "com.chris1111.USBInstallerCreator.monitor")

    // Current job
    private var disk: USBDisk?
    private var partition: String?
    private var installer: Installer?
    private var logPath = ""
    private var copyVolume: String?   // mount point after createinstallmedia renamed the volume

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildWindow()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard busy else { return .terminateNow }
        let a = NSAlert()
        a.messageText = L("The USB installer is being created.")
        a.informativeText = L("Quitting the app does not stop createinstallmedia, but the progress will no longer be shown. Quit anyway?")
        a.addButton(withTitle: L("Cancel"))
        a.addButton(withTitle: L("Quit"))
        return a.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    // MARK: Menus

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        let about = NSMenuItem(title: L("About USB Installer Creator"), action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        appMenu.addItem(about)
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: L("Quit USB Installer Creator"),
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem()
        main.addItem(fileItem)
        let fileMenu = NSMenu(title: L("File"))
        let save = NSMenuItem(title: L("Save Log…"), action: #selector(saveLog), keyEquivalent: "s")
        save.target = self
        fileMenu.addItem(save)
        fileItem.submenu = fileMenu

        NSApp.mainMenu = main
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(saveLog) {
            return !logPath.isEmpty && FileManager.default.fileExists(atPath: logPath)
        }
        return true
    }

    @objc private func showAbout() {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [:]
        if let logo = bundleImage("LogoIcon") { options[.applicationIcon] = logo }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        options[.credits] = NSAttributedString(string: "github.com/chris1111/USB-Installer-Creator", attributes: [
            .link: URL(string: "https://github.com/chris1111/USB-Installer-Creator")!,
            .font: NSFont.systemFont(ofSize: 11),
            .paragraphStyle: paragraph,
        ])
        NSApp.orderFrontStandardAboutPanel(options: options)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func saveLog() {
        guard !logPath.isEmpty, let text = try? String(contentsOfFile: logPath, encoding: .utf8) else { return }
        // Replace the internal exit marker with a readable line.
        let cleaned = text.components(separatedBy: "\n").map { line -> String in
            if line.hasPrefix("__EXIT__=") {
                return "createinstallmedia exit code: " + line.dropFirst("__EXIT__=".count)
            }
            return line
        }.joined(separator: "\n")

        let panel = NSSavePanel()
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        panel.nameFieldStringValue = "USB Installer Creator \(stamp.string(from: Date())).txt"
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.allowedContentTypes = [.plainText]
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try cleaned.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                self.showError(L("Failed."), error.localizedDescription)
            }
        }
    }

    // MARK: Window (500 x 500)

    private func buildWindow() {
        let w: CGFloat = 500, h: CGFloat = 500
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                          styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "USB Installer Creator"
        window.center()
        let v = window.contentView!

        // Logo, top center (the 1024 px logo has the macOS icon grid margin built in)
        logoView.frame = NSRect(x: (w - 210) / 2, y: h - 15 - 210, width: 210, height: 210)
        logoView.imageScaling = .scaleProportionallyUpOrDown
        logoView.image = bundleImage("LogoIcon")
        v.addSubview(logoView)

        // Installer name, above the progress bar
        nameLabel.stringValue = L("No installer selected")
        nameLabel.frame = NSRect(x: 30, y: 245, width: w - 60, height: 22)
        nameLabel.alignment = .center
        nameLabel.font = NSFont.boldSystemFont(ofSize: 15)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        v.addSubview(nameLabel)

        // Progress bar, percentage, Quit button on the right
        progressBar.frame = NSRect(x: 30, y: 206, width: 340, height: 20)
        progressBar.style = .bar
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 100
        progressBar.doubleValue = 0
        v.addSubview(progressBar)

        percentLabel.frame = NSRect(x: 375, y: 206, width: 52, height: 20)
        percentLabel.alignment = .right
        percentLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        v.addSubview(percentLabel)

        quitButton.frame = NSRect(x: 434, y: 196, width: 40, height: 40)
        quitButton.isBordered = false
        quitButton.title = ""
        quitButton.image = bundleImage("Quit")
        quitButton.imageScaling = .scaleProportionallyUpOrDown
        quitButton.toolTip = L("Quit")
        quitButton.target = NSApp
        quitButton.action = #selector(NSApplication.terminate(_:))
        v.addSubview(quitButton)

        // Status, below the progress bar (up to 2 lines)
        statusLabel.stringValue = L("Click the button and choose your USB key.")
        statusLabel.frame = NSRect(x: 30, y: 150, width: w - 60, height: 36)
        statusLabel.alignment = .center
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 2
        v.addSubview(statusLabel)

        // Main button
        button.title = L("Create USB Installer…")
        button.frame = NSRect(x: (w - 280) / 2, y: 40, width: 280, height: 32)
        button.bezelStyle = .rounded
        button.keyEquivalent = "\r"
        button.target = self
        button.action = #selector(start)
        v.addSubview(button)

        window.makeKeyAndOrderFront(nil)
    }

    private func setProgress(_ percent: Double) {
        let p = max(0, min(100, percent))
        progressBar.isIndeterminate = false
        progressBar.doubleValue = p
        percentLabel.stringValue = "\(Int(p)) %"
    }

    private func setBusy(_ b: Bool) {
        busy = b
        button.isEnabled = !b
        if b {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Creating macOS USB installer")
        } else if let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
    }

    private func showError(_ title: String, _ text: String) {
        let a = NSAlert()
        a.alertStyle = .critical
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    // MARK: Session log (English, technical)

    private func appendLog(_ text: String) {
        guard !logPath.isEmpty, let h = FileHandle(forWritingAtPath: logPath) else { return }
        h.seekToEndOfFile()
        h.write((text.hasSuffix("\n") ? text : text + "\n").data(using: .utf8) ?? Data())
        h.closeFile()
    }

    private func startLog() {
        logPath = "/private/tmp/USBInstallerCreator-\(UUID().uuidString).log"
        FileManager.default.createFile(atPath: logPath, contents: nil)
        let info = Bundle.main.infoDictionary
        let appVersion = (info?["CFBundleShortVersionString"] as? String) ?? "?"
        let date = ISO8601DateFormatter().string(from: Date())
        appendLog("USB Installer Creator \(appVersion)")
        appendLog("Date: \(date)")
        appendLog("macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
        appendLog("")
    }

    // MARK: Step 1 — choose the USB key

    @objc private func start() {
        setBusy(true)
        setProgress(0)
        partition = nil
        installer = nil
        nameLabel.stringValue = L("No installer selected")
        statusLabel.stringValue = L("Looking for USB disks…")
        startLog()
        DispatchQueue.global(qos: .userInitiated).async {
            let disks = externalDisks()
            DispatchQueue.main.async { self.chooseDisk(disks) }
        }
    }

    private func chooseDisk(_ disks: [USBDisk]) {
        appendLog("External physical disks found: \(disks.count)")
        disks.forEach { appendLog("  \($0.label)") }
        guard !disks.isEmpty else {
            showError(L("No USB key found"), L("Connect a USB key (32 GB or more) and try again."))
            statusLabel.stringValue = L("No USB key found")
            setBusy(false)
            return
        }
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 380, height: 26), pullsDown: false)
        disks.forEach { popup.addItem(withTitle: $0.label) }

        let a = NSAlert()
        a.messageText = L("Choose the USB key")
        a.informativeText = L("The whole disk will be erased as Mac OS Extended (Journaled), GUID Partition Map.")
        a.accessoryView = popup
        a.addButton(withTitle: L("Continue"))
        a.addButton(withTitle: L("Cancel"))
        guard a.runModal() == .alertFirstButtonReturn else { cancelled(); return }
        let d = disks[popup.indexOfSelectedItem]

        let c = NSAlert()
        c.alertStyle = .warning
        c.messageText = LF("Erase %@?", d.mediaName)
        c.informativeText = LF("All data on %@ will be permanently erased.", d.label)
        c.addButton(withTitle: L("Erase"))
        c.addButton(withTitle: L("Cancel"))
        guard c.runModal() == .alertFirstButtonReturn else { cancelled(); return }

        disk = d
        appendLog("Selected disk: \(d.label)")
        format(d)
    }

    private func cancelled() {
        appendLog("Cancelled by user.")
        statusLabel.stringValue = L("Cancelled.")
        setBusy(false)
    }

    // MARK: Step 2 — erase the whole disk (JHFS+, GPT)

    private func format(_ d: USBDisk) {
        statusLabel.stringValue = LF("Erasing %@ (Mac OS Extended Journaled, GUID)…", d.identifier)
        progressBar.isIndeterminate = true
        progressBar.startAnimation(nil)
        percentLabel.stringValue = ""
        appendLog("")
        appendLog("$ diskutil eraseDisk JHFS+ USB GPT /dev/\(d.identifier)")
        DispatchQueue.global(qos: .userInitiated).async {
            // Release disk images left by a previous createinstallmedia run on this disk.
            let cleanup = detachInstallerImages(under: mountPoints(onDisk: d.identifier))
            let r = shell("/usr/sbin/diskutil", ["eraseDisk", "JHFS+", "USB", "GPT", "/dev/\(d.identifier)"])
            var part: String?
            var mp: String?
            if r.status == 0 {
                for _ in 0..<15 {
                    part = hfsPartition(of: d.identifier)
                    if let p = part, let m = mountPoint(of: p) { mp = m; break }
                    Thread.sleep(forTimeInterval: 1)
                }
            }
            DispatchQueue.main.async {
                cleanup.forEach { self.appendLog($0) }
                self.appendLog(r.output)
                self.appendLog("diskutil exit code: \(r.status)")
                self.progressBar.stopAnimation(nil)
                self.setProgress(0)
                guard r.status == 0 else {
                    self.showError(L("Erase failed"), r.output.trimmingCharacters(in: .whitespacesAndNewlines))
                    self.statusLabel.stringValue = L("Erase failed")
                    self.setBusy(false)
                    return
                }
                guard let p = part, let m = mp else {
                    self.appendLog("Erased HFS+ volume not found or not mounted.")
                    self.showError(L("Erase failed"), L("The erased USB volume could not be found or is not mounted."))
                    self.statusLabel.stringValue = L("Erase failed")
                    self.setBusy(false)
                    return
                }
                self.partition = p
                self.appendLog("USB volume: \(p) mounted at \(m)")
                self.statusLabel.stringValue = L("USB key ready. Choose the macOS installer.")
                self.chooseInstaller(volume: m)
            }
        }
    }

    // MARK: Step 3 — choose the installer (default /Applications)

    private func chooseInstaller(volume: String) {
        let panel = NSOpenPanel()
        panel.title = L("Choose a macOS installer")
        panel.message = L("Choose Install macOS Big Sur 11 to Tahoe 26")
        panel.prompt = L("Choose")
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { cancelled(); return }

        let inst = Installer(url: url)
        if let err = inst.validate() {
            appendLog("Rejected installer: \(url.path)")
            showError(L("Invalid installer"), err)
            chooseInstaller(volume: volume)
            return
        }
        installer = inst
        nameLabel.stringValue = inst.version.isEmpty ? inst.name : "\(inst.name) (\(inst.version))"
        statusLabel.stringValue = L("Checking installer size…")
        appendLog("Installer: \(url.path) (version \(inst.version))")

        DispatchQueue.global(qos: .userInitiated).async {
            let size = allocatedSize(of: url)
            let capacity = volumeCapacity(volume) ?? 0
            DispatchQueue.main.async {
                self.appendLog("Installer size: \(formatBytes(size)), USB volume capacity: \(formatBytes(capacity))")
                if capacity > 0 && size > capacity {
                    self.showError(L("USB key too small"),
                                   LF("%1$@ needs about %2$@, the USB volume holds %3$@.",
                                      inst.name, formatBytes(size), formatBytes(capacity)))
                    self.statusLabel.stringValue = L("USB key too small")
                    self.setBusy(false)
                    return
                }
                self.runCreateInstallMedia(inst, volume: volume)
            }
        }
    }

    // MARK: Step 4 — createinstallmedia (as root)

    private func runCreateInstallMedia(_ inst: Installer, volume: String) {
        copyVolume = nil
        appendLog("")
        appendLog("$ sudo \"\(inst.createInstallMedia)\" --volume \"\(volume)\" --nointeraction")

        let job = "\(shellQuote(inst.createInstallMedia)) --volume \(shellQuote(volume)) --nointeraction >> \(shellQuote(logPath)) 2>&1; echo \"__EXIT__=$?\" >> \(shellQuote(logPath))"
        let command = "/bin/sh -c \(shellQuote(job)) > /dev/null 2>&1 < /dev/null &"
        let source = "do shell script \"\(appleScriptString(command))\" with administrator privileges"

        statusLabel.stringValue = L("Authorization required…")
        var err: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&err)
        if let e = err {
            let code = (e[NSAppleScript.errorNumber] as? Int) ?? 0
            if code == -128 { cancelled(); return }
            let message = (e[NSAppleScript.errorMessage] as? String) ?? "Unknown error"
            appendLog("Could not start createinstallmedia: \(message)")
            showError(L("createinstallmedia could not start"), message)
            statusLabel.stringValue = L("Failed.")
            setBusy(false)
            return
        }
        statusLabel.stringValue = L("Erasing USB volume…")
        startMonitoring()
    }

    private func startMonitoring() {
        let t = DispatchSource.makeTimerSource(queue: monitorQueue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.poll() }
        timer = t
        t.resume()
    }

    /// Runs on monitorQueue.
    private func poll() {
        let full = (try? String(contentsOfFile: logPath, encoding: .utf8)) ?? ""
        // Only the createinstallmedia part of the session log.
        let log: String
        if let r = full.range(of: "--nointeraction\n", options: .backwards) {
            log = String(full[r.upperBound...])
        } else {
            log = full
        }

        if let r = log.range(of: "__EXIT__=") {
            let code = Int(log[r.upperBound...].prefix { $0.isNumber }) ?? -1
            let mp = partition.flatMap { mountPoint(of: $0) }
            timer?.cancel()
            timer = nil
            // Eject "Shared Support" and other images left attached by createinstallmedia.
            var prefixes: [String] = []
            if let inst = installer { prefixes.append(inst.url.path) }
            if let m = mp { prefixes.append(m) }
            let cleanup = detachInstallerImages(under: prefixes)
            DispatchQueue.main.async {
                self.appendLog("")
                cleanup.forEach { self.appendLog($0) }
                self.finish(exitCode: code, log: log, mountPoint: mp)
            }
            return
        }

        guard let p = parseMediaProgress(log) else { return }
        var status = L(p.phaseKey)
        if p.phaseKey == "Copying to disk…", let name = installer?.name {
            // createinstallmedia has renamed the volume to the installer name by now,
            // e.g. "Copying Install macOS Tahoe to ➤ /Volumes/Install macOS Tahoe"
            if copyVolume == nil, let part = partition { copyVolume = mountPoint(of: part) }
            status = LF("Copying %1$@ to ➤ %2$@", name, copyVolume ?? "/Volumes/\(name)")
        }
        DispatchQueue.main.async {
            // Never move the bar backwards.
            self.setProgress(max(self.progressBar.doubleValue, p.overall))
            self.statusLabel.stringValue = status
        }
    }

    private func finish(exitCode: Int, log: String, mountPoint mp: String?) {
        let name = installer?.name ?? "macOS"
        if exitCode == 0 && log.contains("now available") {
            setProgress(100)
            statusLabel.stringValue = LF("Done — %1$@ is ready on %2$@.", name, mp ?? L("the USB key"))
            NSSound(named: "Glass")?.play()
        } else {
            let lines = log.components(separatedBy: CharacterSet.newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("__EXIT__") }
            let tail = lines.suffix(8).joined(separator: "\n")
            showError(LF("createinstallmedia failed (exit code %ld)", exitCode),
                      tail.isEmpty ? L("No output.") : tail)
            statusLabel.stringValue = L("Failed — use File > Save Log… to keep the log.")
        }
        setBusy(false)
    }
}

// MARK: - Entry point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
