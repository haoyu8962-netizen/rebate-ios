import AgentCore
import DesignSystem
import SwiftUI
import UIKit

/// 几何变化只在末尾进出窗口时更新状态，不用每个像素的位置重新布局。
@MainActor
struct AgentTimeline<Content: View>: View {
    let chat: AgentChatController
    let proxy: ScrollViewProxy
    let label: String
    @Binding var follow: Bool
    @ViewBuilder let content: (AgentTimelinePosition) -> Content

    @Namespace private var space
    @GestureState private var lookingBack = false
    @State private var aboveEnd = false
    @State private var height: CGFloat = 0
    @State private var position = AgentTimelinePosition()

    var body: some View {
        let generation = chat.readingGeneration
        ScrollView {
            content(position)
                .background(AgentScrollMarker(position: position, chat: chat, generation: generation,
                                              proxy: proxy, follow: $follow)
                        .allowsHitTesting(false))
                .onGeometryChange(for: Bool?.self) { [height, space] geometry in
                    guard height > 0, geometry.size.height > 0 else { return nil }
                    let frame = geometry.frame(in: .named(space))
                    return frame.height > height && frame.maxY - CouliSpacing.s4 > height + 0.5
                } action: { hidden in
                    guard let hidden, generation == chat.readingGeneration else { return }
                    aboveEnd = hidden
                    // 加载更早消息和流式更新也会改变内容高度。不要据此结束回看。
                    if !hidden, !follow, lookingBack || position.interacting {
                        follow = true
                    }
                }
        }
        .coordinateSpace(name: space)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { updateHeight($0, generation: generation) }
        .scrollDismissesKeyboard(.interactively)
        .simultaneousGesture(DragGesture().updating($lookingBack) { drag, active, _ in
            active = drag.translation.height > 0
        })
        .onChange(of: lookingBack && aboveEnd) { reading in
            if reading {
                follow = false
            }
        }
        .onChange(of: follow) { latest in
            guard generation == chat.readingGeneration else { return }
            if latest {
                if let message = chat.messages.last {
                    chat.rememberReadingOffset(nil, for: message.id, generation: generation)
                }
            } else {
                position.save()
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !follow, aboveEnd {
                returnButton
            }
        }
    }

    private func updateHeight(_ value: CGFloat, generation: UUID) {
        let previous = height
        height = value
        // 只响应视口扩大。不把等待首帧时暂时隐藏反馈行误当作已经滚到底部。
        guard previous > 0, value > previous, !follow else { return }
        DispatchQueue.main.async {
            guard generation == chat.readingGeneration, height == value, !follow,
                  position.entireHistoryVisible else { return }
            follow = true
        }
    }

    private var returnButton: some View {
        Button {
            follow = true
            proxy.scrollTo("end", anchor: .bottom)
            position.returnToEnd()
        } label: {
            Label(label, systemImage: "arrow.down")
                .couliFont(.footnote, weight: .couliMedium)
                .padding(.horizontal, CouliSpacing.s3)
                .frame(minHeight: CouliHitTarget.minimum)
                .foregroundColor(CouliColor.textInverse)
                .background(CouliColor.brandPrimary, in: Capsule())
        }
        .padding(CouliSpacing.s3)
    }
}

/// 普通一页按实际行高布局。翻阅超过单页上限的历史时保留惰性加载。
struct AgentMessageStack<Content: View>: View {
    let lazyLoading: Bool
    let compact: Bool
    @ViewBuilder let content: Content

    var body: some View {
        let spacing = compact ? CouliSpacing.s2 : CouliSpacing.s4
        if lazyLoading {
            LazyVStack(alignment: .leading, spacing: spacing) { content }
        } else {
            VStack(alignment: .leading, spacing: spacing) { content }
        }
    }
}
