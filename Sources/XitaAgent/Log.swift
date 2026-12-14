import Foundation
import os

/// 연결·오류 기록: 시스템 로그(subsystem app.xita.desktop) + `$XITA_HOME/logs/xita-app.log`.
/// 화면을 볼 수 없는 맥에서도 무엇이 막혔는지 알 수 있게.
public enum Log {
    private static let logger = Logger(subsystem: "app.xita.desktop", category: "app")

    public static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        append(message)
    }

    private static func append(_ message: String) {
        let dir = Daemon.home().appendingPathComponent("logs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("xita-app.log")
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}
