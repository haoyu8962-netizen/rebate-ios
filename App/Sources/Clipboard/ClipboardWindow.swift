import Clipboard
import Combine
import Foundation
import SwiftUI
import UIKit

extension AppClipboard {
    func installAutomaticReader(_ configuration: AppConfig) {
        guard let reader = system as? any AutomaticClipboardReader else { return }
        #if DEBUG
        // Xcode 托管测试、假网络和截图演示不能读取运行设备的真实剪贴板。
        if ProcessInfo.processInfo.arguments.contains(DebugFakeLoginServer.launchArgument)
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            automatic.reader = DebugAutomaticClipboardReader.fixture()
        } else {
            automatic.reader = reader
        }
        #else
        automatic.reader = reader
        #endif
        configuration.$snapshotJson.dropFirst().sink { [weak self] value in
            MainActor.assumeIsolated { self?.clipboardConfigChanged(value) }
        }.store(in: &subscriptionsForWiring)
    }

    func windowAttached(_ id: UUID, focused: Bool, interactive: Bool) {
        guard automatic.reader != nil, path.isEmpty, id == tab.id else { return }
        if automatic.page != id {
            cancelAutomatic(hideResult: true)
        }
        automatic.page = id
        automatic.focused = focused
        automatic.interactive = interactive
        watcher.pageReady()
        resumeAutomaticRead()
    }

    func windowDetached(_ id: UUID) {
        guard automatic.page == id else { return }
        automatic.page = nil
        automatic.focused = false
        automatic.interactive = false
        cancelAutomatic(hideResult: true)
    }

    func modalChanged(_ showing: Bool, home: Bool = false) {
        guard automatic.reader != nil else { return }
        if home {
            automatic.homePopup = showing
        } else {
            automatic.modal = showing
        }
        watcher.pageReady()
    }
}

/// 只观察承载当前页的窗口。不遍历别的场景，也不通过轮询判断是否可以读取。
struct ClipboardWindow: UIViewRepresentable {
    let app: AppClipboard?
    let page: UUID

    func makeUIView(context _: Context) -> ClipboardWindowObserver {
        ClipboardWindowObserver()
    }

    func updateUIView(_ view: ClipboardWindowObserver, context _: Context) {
        view.attach(app, page: page)
    }

    static func dismantleUIView(_ view: ClipboardWindowObserver, coordinator _: ()) {
        view.detach()
    }
}

final class ClipboardWindowObserver: UIView {
    private weak var app: AppClipboard?
    private var page: UUID?
    private var observing: Set<AnyCancellable> = []

    func attach(_ app: AppClipboard?, page: UUID) {
        if self.page != page, self.page != nil {
            detach()
        }
        self.app = app
        self.page = page
        refresh()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        observing.removeAll()
        guard let window else {
            // SwiftUI 复用同一个 UIView 挂回窗口时不一定再调 updateUIView，保留实例标识。
            if let page {
                app?.windowDetached(page)
            }
            return
        }
        for name in [UIWindow.didBecomeKeyNotification, UIWindow.didResignKeyNotification,
                     UIWindow.didBecomeVisibleNotification, UIWindow.didBecomeHiddenNotification] {
            NotificationCenter.default.publisher(for: name, object: window)
                .sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
                .store(in: &observing)
        }
        refresh()
    }

    private func refresh() {
        Task { @MainActor [weak self] in
            guard let self, let window, let page else { return }
            app?.windowAttached(page, focused: window.isKeyWindow,
                                interactive: window.isUserInteractionEnabled && !window.isHidden)
        }
    }

    func detach() {
        guard let page else { return }
        app?.windowDetached(page)
        self.page = nil
    }
}

struct ClipboardModalObserver: ViewModifier {
    let blocked: Bool

    @EnvironmentObject private var home: AppHome
    @EnvironmentObject private var permissions: AppPermissions
    @EnvironmentObject private var clipboard: AppClipboard

    private var obscured: Bool {
        blocked || permissions.rationale != nil || permissions.settingsGuide != nil || home.lesson != nil
    }

    func body(content: Content) -> some View {
        content
            .onAppear { clipboard.modalChanged(obscured) }
            .onChange(of: obscured) { clipboard.modalChanged($0) }
            .onReceive(home.popupShowing) { clipboard.modalChanged($0, home: true) }
    }
}
