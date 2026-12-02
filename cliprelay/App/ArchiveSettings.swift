import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

struct ArchiveSettings: View {
    @ObservedObject var model: Model
    @State private var password = ""
    @State private var picking = false
    @State private var working = false
    #if os(macOS)
    @State private var confirm = false
    @State private var contents: ClipArchive.Contents?
    #endif
    @State private var exportURL: URL?
    #if os(iOS)
    @State private var sharingBackup = false
    #endif

    var body: some View {
        #if os(macOS)
        settings.alert("Import clipboard backup?", isPresented: $confirm) {
            importActions
        } message: {
            importMessage
        }
        #else
        settings
        #endif
    }

    private var settings: some View {
        Group {
            #if os(macOS)
            MacSettingsCard(title: "Backup") {
                HStack {
                    passwordField.frame(maxWidth: 170)
                    Spacer()
                    backupActions
                }.padding(.vertical, 9)
                if let exportURL {
                    Divider()
                    shareBackup(exportURL).padding(.top, 9)
                }
            }
            #else
            Section("Backup") {
                passwordField
                backupActions
                if let exportURL { shareBackup(exportURL) }
            }
            #endif
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
            do {
                let url = try result.get()
                guard ["clipnote", "rayonclip"].contains(url.pathExtension.lowercased()) else {
                    throw ClipArchive.Failure.invalid
                }
                let secret = password
                password = ""
                working = true
                Task { @MainActor in
                    defer { working = false }
                    do {
                        let loaded = try await Task.detached { try ClipArchive.read(url, password: secret) }.value
                        #if os(macOS)
                        contents = loaded
                        confirm = true
                        #else
                        let message = String(localized: "\(loaded.count) records to check for duplicates. \(loaded.skipped) private or unavailable records skipped.",
                                             locale: Locale(identifier: ClipRelayPreferences.resolvedLanguage))
                        if loaded.count == 0 { report(message, creating: false) }
                        else {
                            model.confirmOnPhone(ClipRelayPreferences.localized("Import clipboard backup?"),
                                                 message: message, button: "Import") { commit(loaded) }
                        }
                        #endif
                    } catch { report(error.localizedDescription, creating: false) }
                }
            } catch { report(error.localizedDescription, creating: false) }
        }
    }

    private var passwordField: some View {
        SecureField("Archive password", text: $password).modifier(SettingsInputFocus())
    }

    @ViewBuilder private var backupActions: some View {
        Button("Create encrypted backup", action: export).disabled(working || password.isEmpty)
            #if os(macOS)
            .macFeedbackTarget("backup.export")
            #endif
        Button("Import encrypted backup") { picking = true }.disabled(working || password.isEmpty)
            #if os(macOS)
            .macFeedbackTarget("backup.import")
            #endif
    }

    private func shareBackup(_ url: URL) -> some View {
        #if os(macOS)
        Button {
            shareOnMac(url)
        } label: {
            Label("Share encrypted backup", systemImage: "square.and.arrow.up")
        }
        .disabled(working)
        .macFeedbackTarget("backup.share")
        #else
        Button {
            Task {
                do {
                    guard try await MacHistoryAuthentication.verify("Verify to share an encrypted backup") else { return }
                    sharingBackup = true
                } catch { model.notice = error.localizedDescription }
            }
        } label: { Label("Share encrypted backup", systemImage: "square.and.arrow.up") }
        .sheet(isPresented: $sharingBackup) { PhoneShare(url: url) }
        #endif
    }

    #if os(macOS)
    private func shareOnMac(_ url: URL) {
        working = true
        let origin = NSApp.keyWindow
        Task { @MainActor in
            defer { working = false }
            do {
                guard try await MacHistoryAuthentication.verify("Verify to share an encrypted backup"),
                      exportURL == url, let view = origin?.contentView, origin?.isVisible == true else { return }
                guard FileManager.default.fileExists(atPath: url.path) else { throw RelayFailure.unavailable }
                NSSharingServicePicker(items: [url]).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
            } catch { model.showMacFeedback(error.localizedDescription, at: "backup.share") }
        }
    }
    #endif

    #if os(macOS)
    @ViewBuilder private var importActions: some View {
        Button("Import") {
            guard let contents else { return }
            self.contents = nil
            commit(contents)
        }.disabled((contents?.count ?? 0) == 0)
        Button("Cancel", role: .cancel) { contents = nil }
    }

    @ViewBuilder private var importMessage: some View {
        if let contents {
            Text("\(contents.count) records to check for duplicates. \(contents.skipped) private or unavailable records skipped.")
        }
    }
    #endif

    private func export() {
        guard let library = model.library else { return }
        let secret = password
        #if os(iOS)
        password = ""
        #endif
        working = true
        Task { @MainActor in
            defer { working = false }
            do {
                guard try await MacHistoryAuthentication.verify("Verify to create an encrypted backup") else { return }
                #if os(macOS)
                if password == secret { password = "" }
                #endif
                let newURL = try await Task.detached {
                    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                            attributes: [.posixPermissions: 0o700])
                    let url = folder.appendingPathComponent("ClipRelay.clipnote")
                    do { try ClipArchive.export(library, password: secret, to: url); return url }
                    catch { try? FileManager.default.removeItem(at: folder); throw error }
                }.value
                if let exportURL { try? FileManager.default.removeItem(at: exportURL.deletingLastPathComponent()) }
                exportURL = newURL
            } catch { report(error.localizedDescription, creating: true) }
        }
    }

    private func report(_ message: String, creating: Bool) {
        #if os(macOS)
        model.showMacFeedback(message, at: creating ? "backup.export" : "backup.import")
        #else
        model.notice = message
        #endif
    }

    private func commit(_ contents: ClipArchive.Contents) {
        guard let library = model.library else { return }
        working = true
        Task { @MainActor in
            defer { working = false }
            do {
                let count = try await Task.detached {
                    try library.importArchive(contents.records.map { ($0.clip, $0.source, $0.pinned) }, phrases: contents.phrases)
                }.value
                report(String(localized: "Imported \(count) records"), creating: false)
                model.reload()
            } catch { report(error.localizedDescription, creating: false) }
        }
    }
}
