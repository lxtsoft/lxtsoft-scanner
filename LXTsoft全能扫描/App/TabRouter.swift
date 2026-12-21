import Foundation
import SwiftUI

/// 主导航路由，供首页快捷入口切换标签页
final class TabRouter: ObservableObject {
    @Published var selected: Int = 0
}
