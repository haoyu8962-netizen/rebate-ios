import Foundation

/// 仅提升无附加参数的标准平台与新手入口。活动、带商品词的搜索、带文章参数的帮助仍保留原位和原动作。
public extension HomeItemUi {
    var lessonPlatform: String? {
        guard let tap, tap.target.route == "Search", tap.target.params?.count == 1,
              let platform = tap.target.params?["platform"]?.stringValue,
              ["taobao", "jd", "pdd"].contains(platform), image == "builtin:platform." + platform else { return nil }
        return platform
    }

    var isBeginnerGuide: Bool {
        image == "builtin:guide" && tap?.target.route == "Help" && tap?.target.params?.isEmpty != false
    }
}

public extension HomeUiState {
    var homeShortcuts: [HomeItemUi] {
        sections.filter { $0.type == "icon_grid" }.flatMap(\.items)
    }
}

extension RouteTarget {
    var homeDestination: RouteTarget {
        route == "FindOrder" ? RouteTarget(route: "Help") : self
    }
}
