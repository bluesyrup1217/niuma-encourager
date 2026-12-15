import AppKit
import Foundation
import SwiftUI

@main
struct PrivacyTests {
    @MainActor
    static func main() {
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
            guard condition() else { fatalError(message) }
        }

        let app = NSApplication.shared
        let suiteName = "com.niuma.privacy-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(18000.0, forKey: "salary")
        defaults.set([2, 3, 4, 5, 6], forKey: "weekdays")
        let date = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 10))!
        let store = AppStore(defaults: defaults, now: date)
        let delegate = AppDelegate(store: store)

        expect(!store.privacyMode, "默认不启用隐私模式")
        expect(store.setPrivacyMode(true) == .required && !store.privacyMode, "未设密码不能开启隐私模式")
        expect(store.setPrivacyPassword("短", confirmation: "短") == .invalidLength, "拒绝太短的密码")
        expect(store.setPrivacyPassword("测试密码", confirmation: "测试口令") == .mismatch, "两次密码必须一致")
        expect(store.setPrivacyPassword("测试密码", confirmation: "测试密码") == nil, "应保存已确认的密码")
        expect(defaults.data(forKey: "privacyPasswordV1")?.range(of: Data("测试密码".utf8)) == nil, "只保存密码校验值")
        let menu = delegate.makeContextMenu()
        guard let toggle = menu.item(withTitle: "隐私模式"), let action = toggle.action else {
            fatalError("右键菜单缺少隐私开关")
        }
        expect(toggle.state == .off, "关闭时菜单应显示未选中")
        expect(!store.contextMenuSummary.contains("••••"), "关闭时摘要应显示金额")
        expect(app.sendAction(action, to: toggle.target, from: toggle), "隐私菜单应能响应点击")
        expect(store.privacyMode, "点击菜单应开启隐私模式")
        expect(delegate.makeContextMenu().item(withTitle: "隐私模式")?.state == .on, "开启时菜单应显示选中")
        expect(store.contextMenuSummary == "今日税前 ••••", "开启时右键摘要不能显示金额")
        let unavailableBasis = delegate.makeContextMenu().item(withTitle: "金额口径 · 税前")?.submenu
        expect(unavailableBasis?.item(withTitle: "到手（请先设置扣缴）")?.isEnabled == false,
               "尚未配置扣缴时不可切换到手")
        var withPayroll = store.settings
        withPayroll.payroll.enabled = true
        withPayroll.payroll.selectCity(.beijing)
        expect(store.applySettings(withPayroll) == nil, "应能应用扣缴设置")
        let enabledBasis = delegate.makeContextMenu().item(withTitle: "金额口径 · 税前")?.submenu
        guard let net = enabledBasis?.item(withTitle: "到手"), let netAction = net.action else {
            fatalError("已配置扣缴时右键菜单应有到手选项")
        }
        expect(net.isEnabled && app.sendAction(netAction, to: net.target, from: net), "右键菜单应能切换到手")
        expect(store.contextMenuSummary == "今日到手 ••••"
               && delegate.makeContextMenu().item(withTitle: "金额口径 · 到手")?.submenu?.item(withTitle: "到手")?.state == .on,
               "切换口径应保留隐私遮罩与菜单选中状态")
        store.selectIncomeBasis(.gross)

        let amount = "🐂 ¥1,234.56"
        expect(AppStore.privacySafeTitle(amount, isPrivate: true) == "• " + String(repeating: "•", count: "¥1,234.56".count), "辅助功能和设置预览应隐藏图标和金额")
        expect(AppStore.privacySafeTitle("🐂 3:12", isPrivate: true) == "• ••••", "图标和倒计时数字均应隐藏")
        expect(AppStore.privacySafeTitle("🐂 ¥123/时", isPrivate: true) == "• " + String(repeating: "•", count: "¥123/时".count), "时薪单位应随金额一起隐藏")
        expect(AppStore.privacySafeTitle("🐂", isPrivate: true) == "•", "仅图标模式也应隐藏图标")
        expect(AppStore.privacySafeTitle("1️⃣ 3:12", isPrivate: true) == "• ••••",
               "数字键帽 Emoji 和倒计时应分别遮挡")
        expect(MenuBarTitleLayout("1️⃣ ¥101.49").prefix == "1️⃣ "
               && MenuBarTitleLayout("1️⃣").plainTitle == "1️⃣", "数字键帽不能被误认为金额")
        let positiveLedgerTitle = "🐂 ¥800.00 +¥10.00"
        let negativeLedgerTitle = "🐂 −¥1.00 −¥10.00"
        expect(MenuBarTitleLayout(positiveLedgerTitle).referenceIsPositive == true
               && MenuBarTitleLayout(negativeLedgerTitle).referenceIsPositive == false,
               "账本差额应根据自身正负号选色")
        expect(MenuBarTitleLayout(negativeLedgerTitle).prefix == "🐂 "
               && AppStore.privacySafeTitle(negativeLedgerTitle, isPrivate: true)
                   == "• " + String(repeating: "•", count: "−¥1.00 −¥10.00".count),
               "隐私模式应同时隐藏收入、差额及正负号")
        expect(AppStore.privacySafeTitle(amount, isPrivate: false) == amount, "关闭隐私后应恢复原始标题")

        func renderTitle(_ title: String, isPrivate: Bool, constrained: Bool = false, scale: CGFloat = 2) -> Data? {
            let model = MenuBarTitleModel()
            model.title = title
            model.isPrivate = isPrivate
            let renderer = ImageRenderer(content: MenuBarTitleView(model: model)
                .frame(width: constrained ? MenuBarTitleLayout(title).displayWidth : nil, height: 22))
            renderer.scale = scale
            guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
            return bitmap.representation(using: .png, properties: [:])
        }
        for scale in [CGFloat(1), CGFloat(2)] {
            let hiddenA = renderTitle("🐂 ¥101.49", isPrivate: true, constrained: true, scale: scale)
            let hiddenB = renderTitle("🐂 ¥101.50", isPrivate: true, constrained: true, scale: scale)
            expect(hiddenA != nil && hiddenB != nil && hiddenA != hiddenB,
                   "同样长度的金额变化应产生不同的模糊字形")
            let visibleA = renderTitle("🐂 ¥101.49", isPrivate: false, constrained: true, scale: scale)
            let visibleB = renderTitle("🐂 ¥101.50", isPrivate: false, constrained: true, scale: scale)
            expect(visibleA != nil && visibleB != nil && visibleA != visibleB,
                   "关闭隐私后应显示实时金额")
            for title in ["🐂", "🍱 午休中", "1️⃣"] {
                let blurred = renderTitle(title, isPrivate: true, scale: scale)
                expect(blurred != nil && blurred != renderTitle(title, isPrivate: false, scale: scale),
                       "图标独立显示或与状态组合时均应模糊")
            }
            expect(renderTitle("休息日", isPrivate: true, scale: scale)
                   == renderTitle("休息日", isPrivate: false, scale: scale), "状态文字应保持清晰")
        }
        for glyph in ["¥", "1", "8", ".", ",", ":", "/时"] {
            let mask = MenuBarBlurredText.image(glyph, width: MenuBarTitleLayout.textWidth(glyph))
            let bitmaps = mask.representations.compactMap { $0 as? NSBitmapImageRep }
            expect(bitmaps.count == 2, "遮罩应自带普通屏和 Retina 成品像素")
            expect(Set(bitmaps.map(\.pixelsHigh)) == [24, 48], "不同缩放比例应有各自的图像")
            for bitmap in bitmaps {
                var maxAlpha: CGFloat = 0
                var alphaLevels = Set<Int>()
                for y in 0..<bitmap.pixelsHigh {
                    for x in 0..<bitmap.pixelsWide {
                        let alpha = bitmap.colorAt(x: x, y: y)!.alphaComponent
                        if x == 0 || x == bitmap.pixelsWide - 1 || y == 0 || y == bitmap.pixelsHigh - 1 {
                            expect(alpha <= 0.02, "模糊图像的边缘应接近透明，避免出现裁切痕迹")
                        }
                        maxAlpha = max(maxAlpha, alpha)
                        alphaLevels.insert(Int((alpha * 255).rounded()))
                    }
                }
                expect(maxAlpha > 0 && maxAlpha < 0.95 && alphaLevels.count > 8,
                       "副屏使用的成品像素也应包含透明的柔边")
            }
        }
        for title in ["🐂 ¥101.49", "¥10.49", "🐂 ¥1,234,567.89", "🐂 3:12", "🐂 休息日", "🐂", "🍱 午休中",
                      positiveLedgerTitle, negativeLedgerTitle, "¥800.00 −¥1,234.56"] {
            let visible = renderTitle(title, isPrivate: false)
            let privateTitle = renderTitle(title, isPrivate: true)
            let visibleWidth = visible.flatMap { NSBitmapImageRep(data: $0)?.pixelsWide }
            let privateWidth = privateTitle.flatMap { NSBitmapImageRep(data: $0)?.pixelsWide }
            expect(visibleWidth != nil && visibleWidth == privateWidth, "切换隐私时顶栏宽度必须一致：" + title)
            expect(visible == renderTitle(title, isPrivate: false, constrained: true)
                   && privateTitle == renderTitle(title, isPrivate: true, constrained: true),
                   "状态栏限宽时不能挤掉货币符号或分隔符：" + title)
        }

        let reopened = AppStore(defaults: defaults, now: date)
        expect(reopened.privacyMode && reopened.hasPrivacyPassword, "重启时应保留隐私状态和密码")
        guard let onToggle = delegate.makeContextMenu().item(withTitle: "隐私模式"), let onAction = onToggle.action else {
            fatalError("开启后缺少隐私开关")
        }
        expect(app.sendAction(onAction, to: onToggle.target, from: onToggle) && store.privacyMode,
               "点击右键菜单应等待密码验证")
        expect(store.setPrivacyMode(false) == .incorrect && store.privacyMode, "没有提供密码不能解锁")
        expect(store.setPrivacyMode(false, password: "错误密码") == .incorrect && store.privacyMode, "错误密码不能解锁")
        expect(store.setPrivacyPassword("新测试密码", confirmation: "新测试密码") == .incorrect, "更改密码须验证旧密码")
        expect(store.setPrivacyPassword("新测试密码", confirmation: "新测试密码", currentPassword: "测试密码") == nil,
               "旧密码正确时可以更新")
        expect(store.setPrivacyMode(false, password: "测试密码") == .incorrect && store.privacyMode, "旧密码应失效")
        expect(AppStore(defaults: defaults, now: date).setPrivacyMode(false, password: "新测试密码") == nil,
               "重启后应能用新密码解锁")
        expect(store.setPrivacyMode(false, password: "新测试密码") == nil, "正确密码应解锁")
        expect(!store.privacyMode && !AppStore(defaults: defaults, now: date).privacyMode, "关闭隐私应立即生效并保存")
        defaults.removeObject(forKey: "privacyPasswordV1")
        defaults.set(true, forKey: "privacyMode")
        let cachedYear = WorkdayYear(year: 2026, papers: ["测试通知"], days: [.init(date: "2026-11-07", isOffDay: false)])
        defaults.set(try! JSONEncoder().encode([cachedYear]), forKey: "workdayCalendar")
        let legacy = AppStore(defaults: defaults, now: date, fetchWorkdayYear: { _ in .unavailable })
        expect(legacy.privacyMode && legacy.setPrivacyMode(false) == .required, "升级后应保留旧版遮挡")
        expect(legacy.setPrivacyPassword("升级密码", confirmation: "升级密码") == nil && legacy.privacyMode,
               "为旧版隐私模式设置密码时应继续遮挡")

        var customized = legacy.settings
        customized.monthlySalary = 26000
        customized.payday = 15
        customized.payroll = withPayroll.payroll
        customized.profile = PersonalProfile(nickname: "待清空", avatarData: Data([1, 2, 3]))
        customized.workdaySyncEnabled = true
        expect(legacy.applySettings(customized) == nil && legacy.isWorkdaySyncing && !legacy.workdayYears.isEmpty,
               "恢复测试应包含自定义数据和正在运行的同步")
        legacy.selectIncomeBasis(.takeHome)
        legacy.moyuSeconds = 360
        legacy.moyuRunning = true
        legacy.markWelcomeShown()
        defaults.set(120.0, forKey: "moyu.2026-11-05")
        defaults.set("test frame", forKey: "NSWindow Frame NiumaSettings")

        legacy.restoreFactoryDefaults(in: suiteName)
        expect(legacy.settings == AppSettings() && !legacy.hasPrivacyPassword && !legacy.privacyMode
               && legacy.incomeBasis == .gross && !legacy.isWorkdaySyncing && legacy.workdayYears.isEmpty
               && !legacy.moyuRunning && legacy.moyuSeconds == 0,
               "恢复出厂应清空当前运行数据并恢复默认设置")
        let afterReset = AppStore(defaults: defaults, now: date)
        expect((defaults.persistentDomain(forName: suiteName) ?? [:]).isEmpty
               && afterReset.settings == AppSettings() && afterReset.shouldShowWelcome && !afterReset.hasConfiguredIncome
               && !afterReset.hasPrivacyPassword && !afterReset.privacyMode,
               "恢复出厂应清空本机记录和密码，重新启动后进入首次引导")

        func assertNoRotatedGlassMisalignment<V: View>(_ content: V, size: CGSize, label: String) {
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            let hosting = NSHostingView(rootView: content.frame(width: size.width, height: size.height))
            hosting.frame = NSRect(origin: .zero, size: size)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()

            var foundRotatedLayer = false
            func inspect(_ layer: CALayer, underRotation: Bool) {
                let t = layer.transform
                let rotated = underRotation || abs(t.m12) > 0.001 || abs(t.m21) > 0.001
                if rotated { foundRotatedLayer = true }
                let className = NSStringFromClass(type(of: layer))
                if rotated {
                    expect(!className.contains("SDFLayer"),
                           "\(label) 在旋转视图内不能使用会触发 SDFLayer 错位的 .glassEffect：\(className)")
                }
                for sub in layer.sublayers ?? [] {
                    inspect(sub, underRotation: rotated)
                }
            }
            if let rootLayer = hosting.layer {
                inspect(rootLayer, underRotation: false)
            }
            expect(foundRotatedLayer, "\(label) 应已渲染出旋转图层以供布局检查")
        }
        assertNoRotatedGlassMisalignment(PrivacyStamp(animated: false), size: CGSize(width: 340, height: 320), label: "隐私印章")
        assertNoRotatedGlassMisalignment(WelcomeWorkBadge(), size: CGSize(width: 280, height: 180), label: "欢迎工牌")

        print("状态栏隐私测试通过")
    }
}
