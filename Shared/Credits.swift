import Foundation

public enum Credits {
    public static let madeBy = "Made by Bright"
    /// Telegram username without the "@" (the About page opens https://t.me/<handle>). Empty = the row is hidden.
    /// TODO: set when Bright sends it.
    public static let TELEGRAM_HANDLE = ""
    public static var telegramURL: URL? { TELEGRAM_HANDLE.isEmpty ? nil : URL(string: "https://t.me/" + TELEGRAM_HANDLE) }
}
