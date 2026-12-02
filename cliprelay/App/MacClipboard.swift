#if os(macOS)
import AppKit
import Carbon

@MainActor
final class MacClipboard {
    enum Change {
        case unchanged, pauseExpired, newVersion(Int)
    }

    private static var lastWrittenVersion: Int?
    private var version = 0

    func track(_ board: NSPasteboard) {
        version = board.changeCount
    }

    func observe(_ board: NSPasteboard, pausedUntil: Date?, now: Date) -> Change {
        let previous = version
        track(board)
        if let pausedUntil {
            return ClipRelayPreferences.activePauseDeadline(pausedUntil, at: now) == nil ? .pauseExpired : .unchanged
        }
        return previous == version ? .unchanged : .newVersion(version)
    }

    func startPolling(_ tick: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: 0.7, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard self != nil else { timer.invalidate(); return }
                tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    func captureSource(for version: Int, settings: UserDefaults) -> String? {
        guard ClipRelayPreferences.macCapture.isEnabled(in: settings),
              version != Self.lastWrittenVersion, !IsSecureEventInputEnabled() else { return nil }
        let source = NSWorkspace.shared.frontmostApplication
        if let bundle = source?.bundleIdentifier, ClipboardExclusions.excludes(bundle, settings: settings) {
            return nil
        }
        return source?.localizedName ?? "Local"
    }

    func read(_ board: NSPasteboard) throws -> MacClipBatch? {
        let version = board.changeCount
        let clips = try clipboardClips(in: board)
        return board.changeCount == version ? clips : nil
    }

    static func write(_ clip: Clip) throws {
        let board = NSPasteboard.general
        if clip.kind == "File" {
            let url = try materialize(clip)
            board.clearContents()
            guard board.writeObjects([url as NSURL]) else { throw RelayFailure.storage }
        } else {
            let item = NSPasteboardItem()
            item.setData(clip.bytes, forType: .init(clip.type))
            if let text = clip.text { item.setString(text, forType: .string) }
            board.clearContents()
            guard board.writeObjects([item]) else { throw RelayFailure.storage }
        }
        lastWrittenVersion = board.changeCount
    }
}
#endif
