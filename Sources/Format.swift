import Foundation

enum Fmt {

    static func isMenuBarDigit(_ character: Character) -> Bool {
        character.isNumber && !character.unicodeScalars.contains {
            $0.value == 0x20E3 || $0.value == 0xFE0F || $0.properties.isEmojiPresentation
        }
    }

    private static let decimal: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = ","
        f.usesGroupingSeparator = true
        return f
    }()

    static func money(_ value: Double, decimals: Int = 2) -> String {
        decimal.minimumFractionDigits = decimals
        decimal.maximumFractionDigits = decimals
        return decimal.string(from: NSNumber(value: max(value, 0))) ?? "0"
    }

    static func currency(_ value: Double) -> String {
        (value <= -0.005 ? "−¥" : "¥") + money(abs(value))
    }

    static func referenceAmount(_ value: Double) -> String? {
        guard abs(value) >= 0.005 else { return nil }
        return (value > 0 ? "+" : "") + currency(value)
    }

    /// "09:00"
    static func clock(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    /// "2 小时 15 分" / "43 分钟"
    static func remaining(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.up))
        let h = total / 3600
        let m = (total % 3600) / 60
        if h > 0 && m > 0 { return "\(h) 小时 \(m) 分" }
        if h > 0 { return "\(h) 小时" }
        if m > 0 { return "\(m) 分钟" }
        return "不到 1 分钟"
    }

    /// "3:12" 用于顶栏
    static func countdown(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.up))
        let h = total / 3600
        let m = (total % 3600) / 60
        if h > 0 { return "\(h):\(String(format: "%02d", m))" }
        return "\(m) 分"
    }

    /// "00:12:34"
    static func hms(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0))
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    /// 秒薪，保留四位
    static func perSecond(_ value: Double) -> String {
        String(format: "%.4f", max(value, 0))
    }
}
