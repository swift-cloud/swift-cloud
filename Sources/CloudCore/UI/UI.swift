import ConsoleKitTerminal
import Foundation

public enum UI {}

extension UI {
    public static let cli = Terminal()
}

extension UI {
    /// Whether stdout is an interactive terminal. When false (CI, pipes, cron,
    /// unsized PTYs, agent shells) the animated spinner UI is disabled: off a TTY
    /// it would emit raw ANSI frames into logs and, worse, crash when the reported
    /// terminal width is 0 (`prefix(width - 10)` traps on a negative length).
    /// Uses `STDOUT_FILENO` because Glibc's `stdout` is a mutable global that
    /// Swift 6 strict concurrency rejects on Linux.
    public static let isInteractive: Bool = isatty(STDOUT_FILENO) != 0
}
