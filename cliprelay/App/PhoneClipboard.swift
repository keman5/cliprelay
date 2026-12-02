#if os(iOS)
import UIKit

@MainActor
final class PhoneClipboard {
    struct CaptureResult {
        enum Feedback {
            case notice(String)
            case toast(String, clipID: String?)
        }

        var savedAny = false
        var feedback: Feedback?
    }

    private var reading = false

    func capture(manually: Bool, save: (Clip) throws -> Set<String>) async -> CaptureResult {
        let capture = ClipRelayPreferences.ClipboardCapture.phone
        let state = UIApplication.shared.applicationState
        guard manually || ClipRelayPreferences.phoneCapture.isEnabled(), !reading,
              manually ? state != .background : state == .active else { return CaptureResult() }

        let board = UIPasteboard.general
        let version = board.changeCount
        if !manually, capture.skipAutomaticCopy(version: version) { return CaptureResult() }
        guard board.numberOfItems > 0 else {
            capture.recordVersion(version)
            return CaptureResult(feedback: manually ? .notice(ClipRelayPreferences.localized("No clipboard content could be read.")) : nil)
        }
        guard ClipboardPaste.privateTypes.isDisjoint(with: board.types) else {
            capture.recordVersion(version)
            return privateContentFeedback(manually: manually)
        }

        reading = true
        defer { reading = false }
        let providers = board.itemProviders
        guard !Task.isCancelled, board.changeCount == version else { return CaptureResult() }
        if ClipboardPaste.isPrivate(providers) {
            capture.recordVersion(version)
            return privateContentFeedback(manually: manually)
        }
        if providers.isEmpty {
            guard UIApplication.shared.applicationState == .active else { return CaptureResult() }
            capture.recordVersion(version)
            let message = manually ? "No clipboard content could be read." :
                "Clipboard could not be read. Tap Paste to add it manually."
            return CaptureResult(feedback: .notice(ClipRelayPreferences.localized(message)))
        }

        var failures: [String] = []
        var saved: [String] = []
        for (index, provider) in providers.enumerated() {
            let loaded: Result<Clip, Error>
            do { loaded = .success(try await ClipboardPaste.load(provider)) }
            catch { loaded = .failure(error) }
            guard !Task.isCancelled, board.changeCount == version,
                  manually || (!ClipRelayPreferences.paused && ClipRelayPreferences.phoneCapture.isEnabled())
            else { return CaptureResult(savedAny: !saved.isEmpty) }
            do {
                saved.append(contentsOf: try save(loaded.get()))
            } catch {
                let name = provider.suggestedName ?? String(format: ClipRelayPreferences.localized("Item %lld"), index + 1)
                failures.append(name + " · " + ClipRelayPreferences.localized(error.localizedDescription))
            }
        }
        capture.recordVersion(version)

        let savedCount = String(format: ClipRelayPreferences.localized("Saved %lld items"), saved.count)
        if manually || !failures.isEmpty {
            let message = ([savedCount] + failures).joined(separator: "\n")
            return CaptureResult(savedAny: !saved.isEmpty, feedback: .toast(message, clipID: saved.last))
        }
        guard let id = saved.last else { return CaptureResult() }
        return CaptureResult(savedAny: true, feedback: .toast(savedCount, clipID: id))
    }

    private func privateContentFeedback(manually: Bool) -> CaptureResult {
        CaptureResult(feedback: manually ? .notice(ClipRelayPreferences.localized("Private clipboard content was skipped")) : nil)
    }
}
#endif
