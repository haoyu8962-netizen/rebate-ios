#if DEBUG && targetEnvironment(simulator)
import Product
import SwiftUI

/// 专用 UI 夹具只在模拟器假登录、假商品和禁止外跳同时生效时安装。
/// 仅记录本次页面里的本机样例，既不写系统剪贴板也不调用微信。
@MainActor
final class DebugShareCopy: ObservableObject {
    private enum Mode: String {
        case installed, unknown, notInstalled, disabled, failed, writeFailed
    }

    private static let flag = "-CouliFakeShareCopy"
    static var requested: Bool {
        ProcessInfo.processInfo.arguments.contains(flag)
    }

    @Published private(set) var written = ""
    @Published private(set) var opened = false
    @Published private(set) var connected = false

    func attach(_ page: ProductSharePageConfig) {
        #if !STAGING
        let args = ProcessInfo.processInfo.arguments
        guard args.contains(DebugFakeLoginServer.launchArgument), args.contains("-CouliFakeTradeLoggedIn"),
              args.contains("-CouliFakeTradeNoExternal"),
              let index = args.firstIndex(of: Self.flag), args.indices.contains(index + 1),
              let mode = Mode(rawValue: args[index + 1]) else { return }
        page.onCopy = { [weak self] value in
            guard let self, mode != .writeFailed else { return false }
            written = value
            return true
        }
        page.wechatStatus = {
            switch mode {
            case .installed, .failed, .writeFailed: .installed
            case .unknown: .unknown
            case .notInstalled: .notInstalled
            case .disabled: .disabled
            }
        }
        page.onOpenWechat = { [weak self, weak page] in
            guard let self, let page else { return false }
            return page.performWechatLaunch { valid in
                guard valid(), mode == .installed || mode == .unknown else { return false }
                self.opened = true
                return true
            }
        }
        connected = true
        #endif
    }
}

struct DebugShareCopyProbe: View {
    @StateObject private var stub = DebugShareCopy()
    let config: ProductSharePageConfig

    var body: some View {
        ZStack {
            if stub.connected {
                readout("share.localCopyFixture", stub.written)
                if stub.opened {
                    readout("share.localWechatOpened", "1")
                }
            }
        }
        .allowsHitTesting(false)
        .onAppear { stub.attach(config) }
    }

    private func readout(_ id: String, _ value: String) -> some View {
        Color.clear
            .frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: id))
            .accessibilityValue(Text(verbatim: value))
            .accessibilityIdentifier(id)
    }
}
#endif
