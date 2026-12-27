import AppKit
import DiskPilotCore
import SwiftUI
import Combine

@main
struct DiskPilotApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

enum Destination: String, CaseIterable, Identifiable {
    case overview = "空间占用"
    case apps = "应用缓存"
    case shared = "开发缓存"
    case agents = "AI Agent"
    case progress = "清理进度"
    case history = "清理记录"
    case safety = "保留的内容"
    case settings = "设置"
    static let categories: [Self] = [.apps, .shared, .agents]
    var isCategory: Bool { Self.categories.contains(self) }
    var id: Self { self }
    var title: String { tr(rawValue) }
}

@MainActor
final class Navigation: ObservableObject {
    @Published var destination = Destination.overview {
        didSet {
            if destination == .overview || destination.isCategory { storage = destination }
        }
    }
    private(set) var storage = Destination.overview
    let canReadOrca: Bool

    init(canReadOrca: Bool = false) {
        self.canReadOrca = canReadOrca
    }

    func show(_ page: Destination) {
        destination = page
    }

    func returnToStorage() { destination = storage }

}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let model = AppModel(defaults: ProcessInfo.processInfo.environment["DISKPILOT_HOME"] == nil ? .standard : nil)
    private let navigation = Navigation(canReadOrca: ProcessInfo.processInfo.environment["DISKPILOT_HOME"] == nil)
    private var mainWindow: PilotWindow?
    private var pendingPage: Destination?

    private var status: NSStatusItem?
    private let popover = NSPopover()
    private var panel: NSHostingController<StatusPanel>?
    private var updates: AnyCancellable?
    private var acknowledge: UUID?

    func applicationDidFinishLaunching(_ notification: Notification) {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let button = status?.button
        button?.image = PuzzMark.menuImage()
        button?.target = self
        button?.action = #selector(togglePanel)
        button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        popover.behavior = .transient
        popover.delegate = self
        let content = StatusPanel(model: model, onDone: { [weak self] id, animate in
            self?.acknowledge = id
            if animate {
                DispatchQueue.main.asyncAfter(deadline: .now() + TearOff.duration) { [weak self] in
                    guard self?.acknowledge == id else { return }
                    self?.popover.performClose(nil)
                }
            } else { self?.popover.performClose(nil) }
        }, open: { [weak self] destination in
            self?.pendingPage = destination
            self?.popover.performClose(nil)
        })
        panel = NSHostingController(rootView: content)
        panel?.sizingOptions = [.preferredContentSize]
        popover.contentViewController = panel
        updates = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.updateStatus()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(activityChanged(_:)),
                              name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        workspace.addObserver(self, selector: #selector(activityChanged(_:)),
                              name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        workspace.addObserver(self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)
        updateStatus()
        model.start()
    }

    @objc private func activityChanged(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        if notification.name == NSWorkspace.didLaunchApplicationNotification {
            guard let name = app.executableURL?.lastPathComponent else { return }
            model.applicationActivityChanged(pid: app.processIdentifier, launchedName: name)
        } else {
            model.applicationActivityChanged(pid: app.processIdentifier)
        }
    }

    @objc private func woke() { model.didWake() }

    private func updateStatus() {
        guard let button = status?.button else { return }
        let title = model.menuBarText
        button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        button.title = title
        let description = title.isEmpty ? "Puzz" : "Puzz · " + title
        button.setAccessibilityLabel(description)
        button.toolTip = description
    }

    @objc private func togglePanel() {
        guard let button = status?.button, let panel else { return }
        if popover.isShown { popover.performClose(nil); return }
        mainWindow?.orderOut(nil)
        model.panelWillOpen()
        popover.contentSize = panel.sizeThatFits(in: NSSize(width: 356, height: 520))
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        model.panelDidClose()
        if let id = acknowledge {
            acknowledge = nil
            model.dismissReceipt(id: id)
        }
        if let page = pendingPage {
            pendingPage = nil
            open(page)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.isCleaning ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        model.stop()
    }

    private func open(_ destination: Destination) {
        navigation.show(destination)
        if mainWindow == nil {
            let content = DetailView(model: model, navigation: navigation)
            mainWindow = PilotWindow(model: model, root: content) { [weak self] in self?.open($0) }
        }
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
        mainWindow?.deminiaturize(nil)
        mainWindow?.makeKeyAndOrderFront(nil)
    }
}

/// A menu-only app must never create or restore a document window at launch.
@MainActor
private final class PilotWindow: NSWindow {
    private let model: AppModel
    private let showPage: (Destination) -> Void

    init<Root: View>(model: AppModel, root: Root, open: @escaping (Destination) -> Void) {
        self.model = model
        showPage = open
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        let visible = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1024, height: 768)
        let size = NSSize(width: min(636, visible.width - 40),
                          height: min(572, visible.height - 84))
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: true
        )
        title = "Puzz"
        isReleasedWhenClosed = false
        contentViewController = host
        contentMinSize = NSSize(width: 530, height: 380)
        setContentSize(size)
        center()
        setFrameAutosaveName("DiskPilotDetails")
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            switch event.charactersIgnoringModifiers {
            case "w": performClose(nil)
            case ",": showPage(.settings)
            case "o": showPage(.overview)
            case "r":
                if !model.isWorking && !model.surveying { Task { await model.scan() } }
            case "q": NSApp.terminate(nil)
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
