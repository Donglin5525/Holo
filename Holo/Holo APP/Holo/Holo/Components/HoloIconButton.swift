import SwiftUI

/// 图标操作共用 44pt 触控热区、可访问名称与业务色；
/// 带圆底时视觉圆径遵循 HoloPageHeaderMetrics.backDiameter（36pt），相邻按钮自然留白 8pt+。
struct HoloIconButton: View {
    let systemName: String
    let title: LocalizedStringKey
    var showsSurface = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.holoToolText)
                .frame(
                    width: showsSurface ? HoloPageHeaderMetrics.backDiameter : 44,
                    height: showsSurface ? HoloPageHeaderMetrics.backDiameter : 44
                )
                .background(showsSurface ? Color.holoToolSurface : Color.clear, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(HoloPressStyle())
        .accessibilityLabel(Text(title))
        #if os(macOS)
        // 桌面光标悬停才有的提示：纯图标按钮没有文字，鼠标停一下要能知道它是干什么的
        .help(Text(title))
        #endif
    }
}
