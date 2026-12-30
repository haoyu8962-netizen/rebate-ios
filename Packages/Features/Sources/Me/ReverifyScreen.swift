import CouliNetwork
import DesignSystem
import MeCore
import SwiftUI
import WalletCore

/// WithdrawReverifyId / Oauth / Manual。证件号只输入于本页，清空后也不写入恢复参数。
public struct ReverifyScreen: View {
    @ObservedObject private var controller: ReverifyController
    @ObservedObject private var gate: RetryAfterGate
    @Environment(\.scenePhase) private var scene
    @State private var number = ""
    @FocusState private var focused: Bool
    private let texts: MeTexts

    public init(controller: ReverifyController, texts: MeTexts) {
        self.controller = controller
        self.texts = texts
        gate = controller.gate
    }

    public var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CouliColor.backgroundCanvas.ignoresSafeArea())
            .meNavigation(texts.text("reverify.title"))
            .privacySensitive()
            .task { controller.load() }
            .onDisappear { clearInput() }
            .onChange(of: controller.step) { _ in clearInput() }
            .onChange(of: scene) { phase in
                if phase == .background {
                    clearInput()
                }
            }
    }

    private func clearInput() {
        focused = false
        number = ""
    }

    @ViewBuilder private var content: some View {
        switch controller.step {
        case .idle, .loading, .passed:
            ProgressView().accessibilityLabel(Text(verbatim: texts.text("wallet.loading")))
        case .failed:
            ErrorState(
                title: texts.text("wallet.load_failed"), message: warningText,
                retryTitle: texts.text("wallet.retry"), retry: controller.load
            )
            .disabled(gate.blocked)
            .accessibilityIdentifier("reverify.retry")
        default:
            form
        }
    }

    private var warningText: String {
        guard let message = controller.message else { return "" }
        return message.strings.isEmpty ? texts.text(message.key) : texts.format(message.key, message.strings)
    }

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CouliSpacing.s4) {
                Text(verbatim: texts.text("reverify.heading"))
                    .couliFont(.title, weight: .couliSemibold)
                    .foregroundColor(CouliColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                note(texts.text("reverify.desc"))
                if !warningText.isEmpty {
                    Text(verbatim: warningText)
                        .couliFont(.body)
                        .foregroundColor(CouliColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("reverify.notice")
                }
                switch controller.step {
                case let .identity(limit): identity(limit)
                case let .authorize(providers):
                    ForEach(providers, id: \.rawValue) { provider in
                        authorize(provider)
                    }
                case .manual: manual
                default: EmptyView()
                }
            }
            .padding(CouliSpacing.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .meContentWidth()
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func card(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            Text(verbatim: title)
                .couliFont(.body, weight: .couliSemibold)
                .foregroundColor(CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(CouliSpacing.s4)
        .couliCard()
    }

    private func note(_ value: String) -> some View {
        Text(verbatim: value)
            .couliFont(.footnote)
            .foregroundColor(CouliColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func identity(_ limit: Int) -> some View {
        card(texts.text("reverify.id.label")) {
            SecureField(texts.text("reverify.id.placeholder"), text: $number)
                .textFieldStyle(.roundedBorder)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .privacySensitive()
                .focused($focused)
                .frame(minHeight: CouliHitTarget.minimum)
                .disabled(controller.busy)
                .accessibilityLabel(Text(verbatim: texts.text("reverify.id.label")))
                .accessibilityIdentifier("reverify.number")
            note(texts.text("reverify.id.note"))
            note(texts.format("reverify.id.fail_limit", ["fail_limit": String(limit)]))
            CouliButton(
                texts.text("reverify.id.submit"), isLoading: controller.busy,
                isEnabled: !gate.blocked && !controller.busy && Reverification.validID(number), fillsWidth: true
            ) {
                focused = false
                controller.verify(number)
                number = ""
            }
            .accessibilityIdentifier("reverify.submit")
        }
    }

    private func authorize(_ provider: Reverification.Provider) -> some View {
        let name = texts.text("login.provider." + provider.rawValue)
        let fields = ["provider_name": name]
        return card(texts.format("reverify.oauth.title", fields)) {
            note(texts.format("reverify.oauth.desc", fields))
            CouliButton(texts.format("reverify.oauth.action", fields),
                        isLoading: controller.busy, isEnabled: !gate.blocked && !controller.busy, fillsWidth: true) {
                controller.authorize(provider)
            }
            .accessibilityIdentifier("reverify.authorize." + provider.rawValue)
        }
    }

    private var manual: some View {
        card(texts.text("reverify.manual.title")) {
            note(texts.text("reverify.manual.desc"))
            CouliButton(texts.text("reverify.manual.action"), fillsWidth: true) {
                controller.contact()
            }
            .accessibilityIdentifier("reverify.contact")
        }
    }
}
