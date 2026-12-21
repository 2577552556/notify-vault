import SwiftUI

public enum VaultTheme {
    // WeChat-inspired brand palette
    public static let green = Color(red: 7 / 255, green: 193 / 255, blue: 96 / 255)
    public static let greenDark = Color(red: 6 / 255, green: 173 / 255, blue: 86 / 255)
    public static let userBubble = Color(red: 149 / 255, green: 236 / 255, blue: 105 / 255)
    public static let danger = Color(red: 250 / 255, green: 81 / 255, blue: 81 / 255)
    public static let linkBlue = Color(red: 87 / 255, green: 107 / 255, blue: 149 / 255)

    public static let avatarPalette: [Color] = [
        Color(red: 7 / 255, green: 193 / 255, blue: 96 / 255),
        Color(red: 43 / 255, green: 127 / 255, blue: 255 / 255),
        Color(red: 250 / 255, green: 157 / 255, blue: 59 / 255),
        Color(red: 124 / 255, green: 92 / 255, blue: 255 / 255),
        Color(red: 20 / 255, green: 184 / 255, blue: 166 / 255),
        Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255),
        Color(red: 14 / 255, green: 165 / 255, blue: 233 / 255),
        Color(red: 100 / 255, green: 116 / 255, blue: 139 / 255),
    ]

    /// Stable hash color matching web UI's `colorFor(name)`.
    public static func avatarColor(for name: String, isAllGroup: Bool = false) -> Color {
        if isAllGroup { return green }
        var hash: UInt32 = 0
        for scalar in name.unicodeScalars {
            hash = hash &* 31 &+ scalar.value
        }
        return avatarPalette[Int(hash) % avatarPalette.count]
    }
}
