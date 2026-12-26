import HomeCore
import Lottie
import SwiftUI
import UIKit

/// 属于当前候选的静态兜底图。即使服务端要求 no-store，出现和播放失败时也无需二次下载。
public struct HomePopupBitmap: HomePopupImage {
    public let url: String
    let image: UIImage

    public init(url: String, image: UIImage) {
        self.url = url
        self.image = image
    }
}

/// 每个展示票据只采样一次。等待网络和解析都不阻挡关闭，迟到的动效留到下次。
@MainActor
final class HomePopupArtwork: ObservableObject {
    @Published private(set) var file: HomeAnimationFile?
    let aspect: CGFloat
    let engine: RenderingEngineOption
    private weak var player: LottieAnimationView?
    private var cutoff: Task<Void, Never>?
    private var playing = false
    private var presented = false

    init(popup: HomePopupUi, store: HomePopupAnimations = .shared,
         reducedMotion: Bool = UIAccessibility.isReduceMotionEnabled,
         engine: RenderingEngineOption = .automatic) {
        self.engine = engine
        let source = popup.animation
        if source != nil, let size = (popup.fallback as? HomePopupBitmap)?.image.size,
           size.width > 0, size.height > 0 {
            aspect = size.height / size.width
        } else {
            aspect = HomePopupView.aspect
        }
        file = Self.selection(source, in: store, reducedMotion: reducedMotion)
    }

    static func selection(_ source: HomePopupAnimation?, in store: HomePopupAnimations,
                          reducedMotion: Bool) -> HomeAnimationFile? {
        guard !reducedMotion, let source else { return nil }
        return store.take(for: source)
    }

    func play(in view: LottieAnimationView) {
        guard !presented, let file else { return }
        presented = true
        playing = true
        player = view
        view.play(fromProgress: 0, toProgress: 1, loopMode: .playOnce) { [weak self] completed in
            Task { @MainActor [weak self] in self?.finished(completed) }
        }
        cutoff = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(min(3, file.animation.duration)))
            guard !Task.isCancelled, let self, playing else { return }
            playing = false
            player?.pause()
        }
    }

    private func finished(_ completed: Bool) {
        guard playing else { return }
        playing = false
        cutoff?.cancel()
        if !completed {
            file = nil
        }
    }

    func stop() {
        playing = false
        cutoff?.cancel()
        cutoff = nil
        player?.stop()
        player?.animation = nil
        player = nil
    }
}

struct HomePopupMotionView: UIViewRepresentable {
    let file: HomeAnimationFile
    let owner: HomePopupArtwork

    func makeCoordinator() -> HomePopupArtwork {
        owner
    }

    func makeUIView(context _: Context) -> LottieAnimationView {
        let view = Self.makePlayer(file, engine: owner.engine)
        owner.play(in: view)
        return view
    }

    static func makePlayer(_ file: HomeAnimationFile,
                           engine: RenderingEngineOption = .automatic) -> LottieAnimationView {
        let view = LottieAnimationView(
            animation: file.animation, imageProvider: HomeInlineImageProvider(images: file.images),
            configuration: LottieConfiguration(renderingEngine: engine, reducedMotionOption: .standardMotion)
        )
        view.contentMode = .scaleAspectFit
        view.backgroundBehavior = .pause
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.loopMode = .playOnce
        view.currentProgress = 0
        view.forceDisplayUpdate()
        return view
    }

    func updateUIView(_: LottieAnimationView, context _: Context) {}

    static func dismantleUIView(_: LottieAnimationView, coordinator: HomePopupArtwork) {
        coordinator.stop()
    }
}
