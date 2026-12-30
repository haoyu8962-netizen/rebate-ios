import DesignSystem
import ProductSearch
import SwiftUI
import UIKit

extension SearchView {
    struct PagingFailure: Equatable {
        let round: Int
        let attempt: Int
        let error: SearchResultView
    }

    struct PagingAnnouncement: Equatable {
        let id = UUID()
        let failure: PagingFailure
        let text: String
    }

    var canReadPaging: Bool {
        listOnScreen && !fieldFocused && !page.showsPriceSheet && disclaimer == nil
    }

    var pagingFailure: PagingFailure? {
        guard let error = snapshot.loadMoreError else { return nil }
        return PagingFailure(round: snapshot.queryRound, attempt: snapshot.pagingAttempt, error: error)
    }

    /// 翻页只改通用错误的标题，沿用专用提示、平台名称与追踪编号尾号。首屏错误不受影响。
    func pagingMessage(_ error: SearchResultView) -> String {
        let generic = (error.textKey ?? SearchErrorText.genericKey) == SearchErrorText.genericKey
        let display = generic ? SearchResultView(
            stateRaw: error.stateRaw, textKey: "state.load_failed.title", code: error.code,
            platform: error.platform, traceId: error.traceId
        ) : error
        return SearchErrorText.text(display, texts: texts, currentPlatform: snapshot.platform)
    }

    func pagingErrorChanged(_ failure: PagingFailure?) {
        pendingAnnouncement = nil
        guard let failure, canReadPaging, failure == pagingFailure else { return }
        let message = pagingMessage(failure.error)
        let pending = PagingAnnouncement(failure: failure, text: message)
        pendingAnnouncement = pending
        guard UIAccessibility.isVoiceOverRunning else {
            focusRetryIfPending(pending)
            return
        }
        // 系统只回传文案和成功标志。同文案必须等全部结束，少回传时仅本次等待有兜底。
        announcements.begin(message)
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    func finishAnnouncement(_ note: Notification) {
        guard let outcome = announcements.receive(note), let pending = pendingAnnouncement,
              pending.text == outcome.text else { return }
        guard outcome.completed else {
            pendingAnnouncement = nil
            return
        }
        focusRetryIfPending(pending)
    }

    func waitForPagingAnnouncement() async {
        guard let pending = pendingAnnouncement else { return }
        do {
            try await Task.sleep(nanoseconds: 8_000_000_000)
        } catch {
            return
        }
        focusRetryIfPending(pending)
    }

    private func focusRetryIfPending(_ pending: PagingAnnouncement) {
        guard pending == pendingAnnouncement else { return }
        pendingAnnouncement = nil
        guard pending.failure == pagingFailure, canReadPaging else { return }
        loadMoreRetryFocused = true
        retryFocusRequests += 1
    }
}
