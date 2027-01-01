import SwiftUI
import UIKit

@main
struct ScanWeighApp: App {
    var body: some Scene {
        WindowGroup {
            MainView()
                .toast()
        }
    }
}

/// 深浅模式动态颜色：深色 = 黑底白字，浅色 = 白底黑字
extension Color {

    /// 页面背景（深：黑 / 浅：白）
    static var appBackground: Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor.black : UIColor.white })
    }

    /// 主文字 / 前景（深：白 / 浅：黑）
    static var appForeground: Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor.white : UIColor.black })
    }

    /// 次要文字（60% 透明度）
    static var appForegroundSecondary: Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.6) : UIColor.black.withAlphaComponent(0.6) })
    }

    /// 半透明面板（深：黑 45% / 浅：白 85%）
    static var appPanel: Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor.black.withAlphaComponent(0.45) : UIColor.white.withAlphaComponent(0.85) })
    }

    /// 半透明浅面板（深：黑 35% / 浅：白 75%）
    static var appPanelLight: Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor.black.withAlphaComponent(0.35) : UIColor.white.withAlphaComponent(0.75) })
    }

    /// toast 背景（深：黑 78% / 浅：白 85%）
    static var appToastBg: Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor.black.withAlphaComponent(0.78) : UIColor.white.withAlphaComponent(0.85) })
    }
}

/// 全局 Toast 修饰符（对应 Android 端 ToastUtils）
struct ToastModifier: ViewModifier {
    @ObservedObject private var toast = ToastCenter.shared

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let message = toast.message {
                Text(message)
                    .font(.system(size: 15))
                    .foregroundColor(Color.appForeground)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.appToastBg))
                    .padding(.bottom, 60)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: toast.message)
    }
}

extension View {
    func toast() -> some View {
        modifier(ToastModifier())
    }
}
