#if os(iOS)
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

struct PhoneHistory: View {
    @ObservedObject var model: Model
    @State private var query = ""
    @State private var found: [Summary] = []
    @State private var searching = false
    @State private var kinds: Set<HistoryKind> = []
    @State private var sources: Set<String> = []
    @State private var pinnedOnly = false
    @State private var selecting = false
    @State private var checked: Set<String> = []
    @State private var draft = ""
    @FocusState private var writing: Bool
    @FocusState private var editingSearch: Bool
    @State private var importing = false
    @State private var detail: Summary?
    @State private var shareURL: URL?
    @State private var filters = false
    @AppStorage(ClipRelayPreferences.phoneMaskSensitive, store: ClipRelayPreferences.defaults) private var sensitive: Bool
    @AppStorage(ClipRelayPreferences.phoneMaskCodes, store: ClipRelayPreferences.defaults) private var codes: Bool
    @AppStorage(ClipRelayPreferences.phoneCapture, store: ClipRelayPreferences.defaults) private var capture: Bool

    private struct Search: Equatable { let text: String; let revision: Int }
    private var peerNames: Set<String> { Set(model.peers.map(\.name)) }

    private var visible: [Summary] {
        let knownNames = peerNames
        return found.filter { row in
            row.matchesHistoryFilter(kinds: kinds, pinnedOnly: pinnedOnly)
                && (sources.isEmpty || sources.contains(row.receivedPeerName(knownPeerNames: knownNames) ?? ""))
        }
    }

    private var sourceChoices: [String] {
        let knownNames = peerNames
        let names = found.compactMap { $0.receivedPeerName(knownPeerNames: knownNames) }
        return Set(names).union(sources).union([""]).sorted()
    }
    private var eligible: Set<String> { checked.intersection(visible.filter { !$0.fromHub }.map(\.id)) }

    var body: some View {
        List {
            if !selecting {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 6) {
                            Image(systemName: "square.and.pencil").foregroundStyle(.indigo)
                                .accessibilityHidden(true)
                            TextField("New text", text: $draft)
                                .focused($writing).onSubmit(add)
                            Button { add() } label: {
                                Image(systemName: "plus.circle.fill").font(.title3)
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }.accessibilityLabel("Add item").disabled(draft.isEmpty).buttonStyle(.borderless)
                            Button {
                                Task { await model.capturePhoneClipboard(manually: true) }
                            } label: {
                                Image(systemName: "clipboard").frame(width: 44, height: 44).contentShape(Rectangle())
                            }.accessibilityLabel("Paste").buttonStyle(.borderless)
                            Button { importing = true } label: {
                                Image(systemName: "folder").frame(width: 44, height: 44).contentShape(Rectangle())
                            }.accessibilityLabel("Import file").buttonStyle(.borderless)
                        }
                        if !capture {
                            Button("Enable automatic saving") {
                                ClipRelayPreferences.setPhoneCapture(true, version: UIPasteboard.general.changeCount)
                                model.notice = ClipRelayPreferences.localized("Copy something new, then return to ClipRelay.")
                            }.font(.footnote).buttonStyle(.borderless)
                        }
                    }
                }
            }
            Section {
                if searching {
                    ProgressView("Searching…")
                } else if visible.isEmpty {
                    ContentUnavailableView {
                        Label(found.isEmpty && query.isEmpty && !pinnedOnly && kinds.isEmpty && sources.isEmpty ? "No clipboard history" : "No matching items", systemImage: "list.clipboard")
                    }
                } else {
                    ForEach(visible) { item in record(item) }
                }
            } header: {
                HStack {
                    Text(pinnedOnly ? "Pinned" : "Recent")
                    Spacer()
                    Text(visible.count, format: .number).monospacedDigit()
                }
            }
        }
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.immediately)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    Text("History").font(.headline).lineLimit(1).fixedSize()
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: 4) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        TextField("Search", text: $query)
                            .focused($editingSearch).submitLabel(.search)
                            .onSubmit { editingSearch = false }
                            .accessibilityIdentifier("history.search")
                        if !query.isEmpty {
                            Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .accessibilityLabel("Clear").buttonStyle(.plain)
                        }
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .frame(idealWidth: 140, maxWidth: 168)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { filters = true } label: {
                    Image(systemName: pinnedOnly || !kinds.isEmpty || !sources.isEmpty ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }.accessibilityLabel("Filter")
                Button(selecting ? "Done" : "Select") { selecting.toggle(); checked.removeAll() }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                HStack {
                    Text("\(eligible.count) selected").font(.footnote)
                    Spacer()
                    Button("Pin") {
                        model.operation { try model.library?.setPinned(eligible) }
                        if model.notice.isEmpty { checked.removeAll(); selecting = false }
                    }
                    Button("Delete", role: .destructive) { confirmDeletion(eligible) }
                }.disabled(eligible.isEmpty).padding().background(.bar)
            }
        }
        .task(id: Search(text: query, revision: model.phoneRevision)) {
            guard let library = model.library else { return }
            searching = !query.isEmpty
            do {
                let result: [Summary]
                if query.isEmpty { result = try library.history() }
                else {
                    try await Task.sleep(for: .milliseconds(160))
                    result = try await Library.searchHistory(in: library.root, for: query)
                }
                try Task.checkCancellation()
                found = result
                searching = false
            } catch {
                if !Task.isCancelled { found = []; searching = false; model.notice = error.localizedDescription }
            }
        }
        .sheet(isPresented: $filters) {
            NavigationStack {
                Form {
                    Toggle("Pinned", isOn: $pinnedOnly)
                    Section("Filter by type") {
                        ForEach(HistoryKind.allCases) { kind in
                            Toggle(kind.title, isOn: Binding(get: { kinds.contains(kind) }, set: { on in
                                if on { kinds.insert(kind) } else { kinds.remove(kind) }
                            }))
                        }
                    }
                    Section("Filter by source") {
                        ForEach(sourceChoices, id: \.self) { name in
                            Toggle(name.isEmpty ? ClipRelayPreferences.localized("This iPhone") : name,
                                   isOn: Binding(get: { sources.contains(name) }, set: { selected in
                                       if selected { sources.insert(name) } else { sources.remove(name) }
                                   }))
                        }
                    }
                    Button("Clear all filters") { pinnedOnly = false; kinds = []; sources = [] }
                }.navigationTitle("Filter").toolbar { Button("Done") { filters = false } }
            }.presentationDetents([.medium, .large])
        }
        .sheet(item: $detail, onDismiss: {
            if model.phoneToast?.action != nil { model.clearPhoneToast() }
        }) { item in PhoneDetail(model: model, original: item).phoneToasts(model) }
        .sheet(isPresented: Binding(get: { shareURL != nil }, set: { if !$0 { shareURL = nil } })) {
            if let shareURL { PhoneShare(url: shareURL, removeAfterSharing: true) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            do {
                var errors: [String] = []
                var saved: [String] = []
                let urls = try result.get()
                for url in urls {
                    do { saved.append(contentsOf: try model.save([fileClip(url)])) }
                    catch { errors.append(url.lastPathComponent + " · " + ClipRelayPreferences.localized(error.localizedDescription)) }
                }
                model.reload()
                let status = String(format: ClipRelayPreferences.localized("Saved %lld items"), saved.count)
                model.showPhoneToast(([status] + errors).joined(separator: "\n"), clipID: saved.last)
            } catch { if (error as NSError).code != NSUserCancelledError { model.notice = error.localizedDescription } }
        }
    }

    private func record(_ row: Summary) -> some View {
        let masked = HistoryPrivacy.masksSummary(row.name, sensitive: sensitive, codes: codes)
        let title = masked ? "••••••" : row.name.split(whereSeparator: \.isNewline).joined(separator: " ")
        let label = HStack(spacing: 7) {
            if selecting { Image(systemName: checked.contains(row.id) ? "checkmark.circle.fill" : "circle").accessibilityHidden(true) }
            PhoneTile(row: row, library: model.library)
            Text(verbatim: title).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading)
            if row.burn || row.pinned || row.sourceDevice != nil {
                HStack(spacing: 5) {
                    if row.burn { Image(systemName: "flame").accessibilityLabel("Delete after copying") }
                    if row.pinned { Image(systemName: "pin.fill").accessibilityLabel("Pinned") }
                    ClipSourceDeviceIcon(row: row)
                }.font(.caption).foregroundStyle(.secondary).fixedSize()
            }
        }.frame(minHeight: 44).contentShape(Rectangle())

        return HStack(spacing: 0) {
            if selecting {
                Button {
                    if checked.contains(row.id) { checked.remove(row.id) } else { checked.insert(row.id) }
                } label: { label }
                .disabled(row.fromHub).buttonStyle(.plain)
                .accessibilityIdentifier("history.row.\(row.id)")
                .accessibilityAddTraits(checked.contains(row.id) ? .isSelected : [])
            } else {
                label
                    .gesture(LongPressGesture().onEnded { _ in detail = row }
                        .exclusively(before: TapGesture().onEnded { model.copy(row) }))
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { model.copy(row) }
                    .accessibilityAction(named: Text("Details")) { detail = row }
                    .accessibilityIdentifier("history.row.\(row.id)")
                Menu {
                    Button("Details", systemImage: "info.circle") { detail = row }
                    if !row.fromHub {
                        Menu("Send to devices", systemImage: "paperplane") { PhoneSend(model: model, row: row) }
                            .disabled(model.peers.isEmpty || ClipRelayPreferences.paused)
                        let states = model.deliveryStates(for: row.id)
                        let pending = model.peers.filter { states[$0.id] == .pending }
                        if !pending.isEmpty {
                            Menu("Cancel delivery", systemImage: "xmark.circle") {
                                ForEach(pending) { peer in
                                    Button(peer.name) { model.cancelDelivery(row.id, to: peer) }
                                }
                            }
                        }
                    }
                    Button("Share item") {
                        Task {
                            do {
                                guard try await MacHistoryAuthentication.verify("Verify to export a clipboard item") else { return }
                                shareURL = try materialize(model.storedClip(row.id), directoryID: UUID())
                            } catch { model.notice = error.localizedDescription }
                        }
                    }
                    if !row.fromHub {
                        Button(row.pinned ? "Unpin" : "Pin") { model.operation { try model.library?.pin(row.id) } }
                        Button("Delete", role: .destructive) { confirmDeletion([row.id]) }
                    }
                } label: { Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("Item actions").accessibilityIdentifier("history.actions.\(row.id)")
            }
        }.buttonStyle(.borderless)
            .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 6))
    }

    private func add() {
        guard !draft.isEmpty else { return }
        model.operation { try model.save([.text(draft)]); draft = ""; writing = false }
    }
    private func confirmDeletion(_ ids: Set<String>) {
        let title = ids.count == 1 ? ClipRelayPreferences.localized("Delete clipboard item?") :
            String(localized: "Confirm deletion of \(ids.count) items", locale: Locale(identifier: ClipRelayPreferences.resolvedLanguage))
        model.confirmOnPhone(title, button: "Delete", destructive: true) {
            model.operation { try model.library?.deleteClips(ids) }
            if model.notice.isEmpty { checked.subtract(ids) }
        }
    }
}

private struct PhoneTile: View {
    let row: Summary
    let library: Library?
    @State private var attachment: ClipAttachment?
    var body: some View {
        Group {
            if let image = attachment?.thumbnail {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: row.historyKind.symbol).foregroundStyle(row.historyKind.color)
            }
        }.font(.subheadline).frame(width: 28, height: 28)
        .background(row.historyKind.color.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
        .clipShape(RoundedRectangle(cornerRadius: 7)).accessibilityHidden(true)
        .task(id: row.id) {
            guard row.kind == "Image", let library else { return }
            let value = await ClipAttachment.load(row.id, from: library.databaseURL)
            if !Task.isCancelled { attachment = value }
        }
    }
}

private struct PhoneSend: View {
    @ObservedObject var model: Model
    let row: Summary
    var body: some View {
        ForEach(model.peers) { peer in
            Button(peer.name) { send(to: peer) }
        }
        if model.peers.count > 1 {
            Button("Send to all paired devices") { send(to: nil) }
        }
    }

    private func send(to peer: Peer?) {
        Task {
            var feedback: String?
            await model.sendStoredClip(row.id, to: peer) { feedback = $0 }
            let recipients = peer.map { [$0] } ?? model.peers
            let states = model.deliveryStates(for: row.id)
            if let feedback, recipients.isEmpty || recipients.contains(where: { states[$0.id] == nil }) {
                model.notice = feedback
            }
        }
    }
}

struct PhoneShare: View {
    let url: URL
    var removeAfterSharing = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "doc").font(.largeTitle).foregroundStyle(.indigo)
            Text(url.lastPathComponent).font(.headline).lineLimit(2)
            ShareLink(item: url).buttonStyle(.borderedProminent)
            Button("Done") { dismiss() }
        }.padding().presentationDetents([.medium])
            .onDisappear {
                if removeAfterSharing { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            }
    }
}

private struct PhoneDetail: View {
    @ObservedObject var model: Model
    let original: Summary
    @State private var row: Summary?
    @State private var clip: Clip?
    @State private var file: URL?
    @State private var previewImage: CGImage?
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ClipRelayPreferences.phoneMaskCodes, store: ClipRelayPreferences.defaults) private var codes: Bool
    var body: some View {
        NavigationStack {
            List {
                if let row, let clip {
                    Section("Preview") {
                        if let text = clip.text {
                            if HistoryPrivacy.masksDetail(text, codes: codes) {
                                Text("••••••").accessibilityLabel("Masked")
                            } else if row.historyKind == .link, let url = URL(string: text),
                                      ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil {
                                Link(text, destination: url)
                            } else {
                                Text(text).font(row.historyKind == .code ? .body.monospaced() : .body).textSelection(.enabled)
                            }
                        } else if let image = previewImage {
                            Image(decorative: image, scale: 1).resizable().scaledToFit().accessibilityLabel("Image")
                        } else { Label(row.name, systemImage: row.historyKind.symbol) }
                        LabeledContent("Source") {
                            HStack(spacing: 5) {
                                ClipSourceDeviceIcon(row: row)
                                Text(row.source == "Local" ? ClipRelayPreferences.localized("This device") : row.source)
                            }
                        }
                        LabeledContent("Format", value: row.macFormat)
                        LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: Int64(clip.bytes.count), countStyle: .file))
                        if let date = row.date { LabeledContent("Date", value: date.formatted()) }
                        if let copied = row.lastCopied { LabeledContent("Last copied", value: copied.formatted()) }
                    }
                    Section {
                        Button("Copy") { if model.copy(row), row.burn { dismiss() } }.accessibilityIdentifier("history.detail.copy")
                        Button("Export file") {
                            Task {
                                do {
                                    guard try await MacHistoryAuthentication.verify("Verify to export a clipboard item") else { return }
                                    file = try materialize(model.storedClip(row.id), directoryID: UUID())
                                } catch { model.notice = error.localizedDescription }
                            }
                        }
                        if !row.fromHub {
                            Toggle("Pinned", isOn: Binding(get: { row.pinned }, set: { _ in model.operation { try model.library?.pin(row.id) } }))
                            Toggle("Delete after copying", isOn: Binding(get: { row.burn }, set: { on in model.operation { try model.library?.setBurn(row.id, on) } }))
                            Picker("Expiration", selection: Binding(get: { row.expirySeconds ?? 0 }, set: { seconds in
                                model.operation { try model.library?.setExpiry(row.id, after: seconds > 0 ? seconds : nil) }
                            })) {
                                Text("Never").tag(0.0); Text("5 minutes").tag(300.0); Text("24 hours").tag(86400.0)
                            }
                        }
                    }
                    if !row.fromHub {
                        Button("Delete", role: .destructive) {
                            model.confirmOnPhone(ClipRelayPreferences.localized("Delete clipboard item?"),
                                                 button: "Delete", destructive: true) {
                                model.operation { try model.library?.delete(row.id) }
                                if model.notice.isEmpty { dismiss() }
                            }
                        }
                    }
                } else { ProgressView() }
            }
            .accessibilityIdentifier("history.detail")
            .navigationTitle("Details").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .task(id: model.phoneRevision) {
            do {
                guard let current = try model.library?.history().first(where: { $0.id == original.id }) else { dismiss(); return }
                row = current
                if clip == nil {
                    let item = try model.storedClip(current.id)
                    if item.kind == "Image", let source = CGImageSourceCreateWithData(item.bytes as CFData, nil) {
                        previewImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceThumbnailMaxPixelSize: 1200
                        ] as CFDictionary)
                    }
                    clip = item
                }
            } catch { model.notice = error.localizedDescription; dismiss() }
        }
        .task(id: row?.expires) {
            guard let date = row?.expires else { return }
            do { try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow))) } catch { return }
            model.reload()
        }
        .sheet(isPresented: Binding(get: { file != nil }, set: { if !$0 { file = nil } })) { if let file { PhoneShare(url: file, removeAfterSharing: true) } }
    }
}
#endif
