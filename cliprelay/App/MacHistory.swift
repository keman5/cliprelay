#if os(macOS)
import AppKit
import Carbon
import SwiftUI
import UniformTypeIdentifiers

struct MacHistorySession {
    private(set) var rows: [Summary] = []

    mutating func update(_ latest: [Summary]) {
        rows = ordered(latest)
    }

    func ordered(_ latest: [Summary]) -> [Summary] {
        let previous = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        return latest.map { latestRow in
            guard let old = previous[latestRow.id] else { return latestRow }
            var row = latestRow
            row.historyRank = old.historyRank
            row.lastCopied = old.lastCopied
            return row
        }.sorted { first, second in
            if first.pinned != second.pinned { return first.pinned }
            return first.historyRank > second.historyRank
        }
    }
}

struct MacHistorySearch: Equatable {
    var query = ""
    var revision = 0
}

enum MacHistorySource: Hashable {
    case thisMac
    case peer(String, SourceDevice?)
    case imported(SourceDevice)

    var title: String {
        switch self {
        case .thisMac: Host.current().localizedName ?? ClipRelayPreferences.localized("This Mac")
        case .peer(let name, _): name
        case .imported(let device): device.title
        }
    }

    var device: SourceDevice? {
        switch self {
        case .thisMac: nil
        case .peer(_, let device): device
        case .imported(let device): device
        }
    }

    func application(for row: Summary) -> String? {
        if case .peer = self { return nil }
        return row.source == "Local" ? nil : row.source
    }
}

struct MacHistorySources {
    private let pairedNames: Set<String>
    private let reportedDevices: [String: Set<SourceDevice>]

    init(rows: [Summary], peers: [Peer]) {
        let pairedNames = Set(peers.map(\.name))
        self.pairedNames = pairedNames
        var reported: [String: Set<SourceDevice>] = [:]
        for row in rows where !row.fromHub && (row.received ?? pairedNames.contains(row.source)) {
            if let device = row.sourceDevice { reported[row.source, default: []].insert(device) }
        }
        reportedDevices = reported
    }

    func source(for row: Summary) -> MacHistorySource {
        if row.received ?? pairedNames.contains(row.source) {
            if let device = row.sourceDevice { return .peer(row.source, device) }
            if row.fromHub { return .peer(row.source, nil) }
            if let reported = reportedDevices[row.source] {
                return .peer(row.source, reported.count == 1 ? reported.first : nil)
            }
            return .peer(row.source, nil)
        }
        if let device = row.sourceDevice, device != SourceDevice.current { return .imported(device) }
        return .thisMac
    }

    static func confirmedDevice(in rows: [Summary]) -> SourceDevice? {
        guard let device = rows.first?.sourceDevice,
              rows.allSatisfy({ $0.sourceDevice == device }) else { return nil }
        return device
    }
}

struct MacHistory: View {
    @ObservedObject var model: Model
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Field?
    @AppStorage(ClipRelayPreferences.macMaskSensitive) private var maskSensitive: Bool
    @AppStorage(ClipRelayPreferences.macMaskCodes) private var maskCodes: Bool
    @State private var history = MacHistorySession()
    @State private var matches: (request: MacHistorySearch, rows: [Summary])?
    @State private var search = MacHistorySearch()
    @State private var kinds: Set<MacClipKind> = []
    @State private var pinnedOnly = false
    @State private var sources: Set<MacHistorySource> = []
    @State private var selection: String?
    @State private var batch = false
    @State private var checked: Set<String> = []
    @State private var confirming = false
    @State private var deletionIDs: Set<String> = []
    @State private var filter: Filter?

    private enum Field { case search, list }
    private enum Filter { case kind, source }
    private var palette: MacPalette { MacPalette(scheme) }
    private var all: [Summary] { history.rows }
    private var query: String { search.query }
    private func rows(using origins: MacHistorySources) -> [Summary] {
        let found = matches?.request.query == query ? matches?.rows ?? [] : []
        return (query.isEmpty ? all : found).filter {
            matchesKind($0) && (sources.isEmpty || sources.contains(origins.source(for: $0)))
        }
    }
    private func matchesKind(_ row: Summary) -> Bool {
        (kinds.isEmpty || kinds.contains(row.macKind)) && (!pinnedOnly || row.pinned)
    }
    var body: some View {
        let origins = MacHistorySources(rows: all, peers: model.peers)
        let visible = rows(using: origins)
        let selected = visible.first { $0.id == selection } ?? visible.first
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                toolbar(origins)
                Divider()
                if batch { batchBar(visible) }
                historyList(visible, selected: selected)
                    .macClipboardToast(model.macClipboardToast)
                Divider()
                MacClipComposer(model: model)
            }
            .background(palette.surface)
            Divider()
            Group {
                if let selected {
                    MacClipDetail(model: model, row: selected, source: origins.source(for: selected), showsCopy: false,
                                  deleteShortcutEnabled: !batch && filter == nil && focused != .search)
                        .id(selected.id)
                } else {
                    Text("Select an item to view its details").foregroundStyle(palette.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: 318)
            .background(palette.surface)
        }
        .onReceive(model.$macHistoryRows) { reload($0) }
        .onDisappear { history = MacHistorySession() }
        .task(id: search) { [search] in await findMatches(for: search) }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            if all.contains(where: { $0.expires.map { $0 <= .now } ?? false }) { model.reload() }
        }
        .onExitCommand {
            if filter != nil { filter = nil }
            else if focused != nil { focused = nil }
            else if batch { finishBatch() }
        }
    }

    private func toolbar(_ origins: MacHistorySources) -> some View {
        HStack(spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(palette.muted)
                TextField("Search history…", text: $search.query)
                    .textFieldStyle(.plain)
                    .focused($focused, equals: .search)
                    .accessibilityIdentifier("mac.history.search")
                    .macFeedbackTarget("history.search")
                if !query.isEmpty {
                    Button { search.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(palette.muted).accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 9)
            .frame(width: 166, height: 32)
            .background(palette.raised, in: Capsule())
            .overlay { Capsule().strokeBorder(palette.line) }
            Button {
                if batch { finishBatch() } else { batch = true }
            } label: {
                Image(systemName: "checkmark")
                    .frame(width: 33, height: 32)
                    .background(batch ? palette.accentSoft : palette.raised, in: Circle())
                    .overlay { Circle().strokeBorder(batch ? palette.accent : palette.line) }
            }
            .buttonStyle(.plain)
            .help("Batch manage")
            .accessibilityLabel("Batch manage")
            filterButton(.kind, title: "Filter by type", symbol: "square.grid.2x2",
                         active: !kinds.isEmpty || pinnedOnly, origins: origins)
            filterButton(.source, title: "Filter by source", symbol: "laptopcomputer.and.iphone",
                         active: !sources.isEmpty, origins: origins)
            if pinnedOnly || !kinds.isEmpty || !sources.isEmpty {
                Button(action: clearFilters) { Image(systemName: "xmark.circle") }
                    .buttonStyle(.plain).help("Clear all filters").accessibilityLabel("Clear all filters")
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .foregroundStyle(palette.text)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func filterButton(_ target: Filter, title: String, symbol: String, active: Bool,
                              origins: MacHistorySources) -> some View {
        Button {
            filter = filter == target ? nil : target
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(active ? palette.accentSoft : palette.raised, in: Capsule())
            .overlay { Capsule().strokeBorder(active ? palette.accent : palette.line) }
        }
        .buttonStyle(.plain)
        .help(Text(LocalizedStringKey(title)))
        .accessibilityLabel(Text(LocalizedStringKey(title)))
        .popover(isPresented: Binding(get: { filter == target }, set: { if !$0 && filter == target { filter = nil } }), arrowEdge: .bottom) {
            filterPanel(target, title: title, origins: origins)
        }
    }

    private func filterPanel(_ target: Filter, title: String, origins: MacHistorySources) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(LocalizedStringKey(title)).font(.headline)
                Spacer()
                Button("Reset") {
                    if target == .kind { kinds.removeAll(); pinnedOnly = false } else { sources.removeAll() }
                }.buttonStyle(.plain).foregroundStyle(palette.accent)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if target == .kind {
                        ForEach(MacClipKind.allCases) { kind in
                            filterOption(kind.title, symbol: kind.symbol, value: kind, picks: $kinds)
                        }
                        Toggle(isOn: $pinnedOnly) {
                            HStack {
                                Image(systemName: "pin").frame(width: 16)
                                Text("Pinned")
                            }
                        }.toggleStyle(.checkbox)
                    } else {
                        let groups = Dictionary(grouping: all, by: origins.source(for:))
                        ForEach(groups.keys.sorted(by: sourceOrder), id: \.self) { source in
                            let device = MacHistorySources.confirmedDevice(in: groups[source, default: []])
                            filterOption(source.title, symbol: device?.symbol,
                                         value: source, picks: $sources)
                        }
                    }
                }
            }
            .frame(maxHeight: 250)
        }
        .padding(12)
        .frame(width: 232)
        .onExitCommand { filter = nil }
    }

    private func sourceOrder(_ first: MacHistorySource, _ second: MacHistorySource) -> Bool {
        let order = first.title.localizedStandardCompare(second.title)
        if order != .orderedSame { return order == .orderedAscending }
        return (first.device?.rawValue ?? "") < (second.device?.rawValue ?? "")
    }

    private func filterOption<Value: Hashable>(_ title: String, symbol: String?, value: Value,
                                                picks: Binding<Set<Value>>) -> some View {
        Toggle(isOn: Binding(get: { picks.wrappedValue.contains(value) }, set: { selected in
            if selected { picks.wrappedValue.insert(value) } else { picks.wrappedValue.remove(value) }
        })) {
            HStack {
                if let symbol { Image(systemName: symbol).frame(width: 16) }
                Text(title).lineLimit(1)
            }
        }
        .toggleStyle(.checkbox)
    }

    private func historyList(_ visible: [Summary], selected: Summary?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if visible.isEmpty && (query.isEmpty || matches?.request.query == query) {
                        Text(query.isEmpty && kinds.isEmpty && !pinnedOnly && sources.isEmpty ? "No clipboard history" : "No matching items")
                            .font(.system(size: 13)).foregroundStyle(palette.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 36)
                    }
                    if !query.isEmpty && matches?.request.query != query {
                        ProgressView("Searching…").controlSize(.small).padding()
                    }
                    ForEach(visible) { row in
                        let isSelected = selected?.id == row.id
                        Button { activate(row) } label: {
                            rowLabel(row, selected: isSelected)
                        }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("mac.history.row.\(row.id)")
                            .macFeedbackTarget("history.row.\(row.id)")
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .contextMenu {
                                Button("View details") { selection = row.id }
                                Button("Copy") { model.macCopy(row, at: "history.row.\(row.id)") }
                            }
                            .id(row.id)
                    }
                }
                .padding(8)
            }
            .scrollIndicators(.never)
            .focusable()
            .focused($focused, equals: .list)
            .onKeyPress(.downArrow) { move(1, in: visible, from: selected, proxy: proxy) }
            .onKeyPress(.upArrow) { move(-1, in: visible, from: selected, proxy: proxy) }
            .onKeyPress(.return) {
                guard let selected else { return .ignored }
                activate(selected)
                return .handled
            }
        }
    }

    private func rowLabel(_ row: Summary, selected: Bool) -> some View {
        let masked = MacHistoryPrivacy.isMasked(row.name, sensitive: maskSensitive, codes: maskCodes, forDetail: false)
        return HStack(spacing: 10) {
            if batch {
                Image(systemName: checked.contains(row.id) ? "checkmark.square.fill" : "square")
                    .foregroundStyle(checked.contains(row.id) ? palette.accent : palette.muted)
            }
            MacClipTile(row: row)
            VStack(alignment: .leading, spacing: 4) {
                Text(masked ? "••••••••" : row.name)
                    .font(.system(size: 13, design: row.macKind == .code ? .monospaced : .default))
                    .foregroundStyle(palette.text).lineLimit(1)
                HStack(spacing: 5) {
                    ClipSourceDeviceIcon(row: row)
                    if let date = row.macDisplayDate { Text(date, format: .dateTime.hour().minute()) }
                }
                .font(.system(size: 11)).foregroundStyle(palette.secondary).lineLimit(1)
            }
            Spacer(minLength: 2)
            MacClipStatus(row: row)
        }
        .padding(.horizontal, 9)
        .frame(height: 56)
        .contentShape(Rectangle())
        .background(selected ? palette.selection : .clear, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(selected ? palette.accent : .clear)
                .allowsHitTesting(false)
        }
    }

    private func batchBar(_ rows: [Summary]) -> some View {
        let visibleSelection = checked.intersection(rows.map(\.id))
        return HStack(spacing: 8) {
            Text("\(visibleSelection.count) selected").foregroundStyle(palette.secondary)
            Button("Pin") {
                let pinned = model.macOperation(at: "history.batch.pin") { try model.library?.setPinned(visibleSelection) }
                if pinned { finishBatch() }
            }.disabled(visibleSelection.isEmpty).macFeedbackTarget("history.batch.pin")
            Button("Delete", role: .destructive) { deletionIDs = visibleSelection; confirming = true }
                .foregroundStyle(.red)
                .disabled(visibleSelection.isEmpty)
                .macFeedbackTarget("history.batch.delete")
            Button("Done") { finishBatch() }
            Spacer()
        }
        .font(.system(size: 12)).padding(8)
        .background(palette.accentSoft)
        .background(MacDeleteShortcut(enabled: !visibleSelection.isEmpty && filter == nil && focused != .search) { deletionIDs = visibleSelection; confirming = true })
        .alert("Confirm deletion of \(deletionIDs.count) items", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.cancelAction)
            Button("Delete", role: .destructive) {
                let deleted = model.macOperation(at: "history.batch.delete") { try model.library?.deleteClips(deletionIDs) }
                if deleted { finishBatch() }
            }
        }
    }

    private func clearFilters() {
        kinds.removeAll()
        pinnedOnly = false
        sources.removeAll()
    }

    private func activate(_ row: Summary) {
        selection = row.id
        if batch {
            if !checked.insert(row.id).inserted { checked.remove(row.id) }
        } else { model.macCopy(row, at: "history.row.\(row.id)") }
    }

    private func finishBatch() {
        batch = false
        checked.removeAll()
        confirming = false
    }

    private func move(_ amount: Int, in visible: [Summary], from selected: Summary?, proxy: ScrollViewProxy) -> KeyPress.Result {
        guard let index = visible.firstIndex(where: { $0.id == selected?.id }) else { return .ignored }
        let id = visible[min(max(index + amount, 0), visible.count - 1)].id
        selection = id
        proxy.scrollTo(id)
        return .handled
    }

    private func reload(_ latest: [Summary]) {
        history.update(latest)
        checked.formIntersection(Set(latest.map(\.id)))
        if !sources.isEmpty {
            let origins = MacHistorySources(rows: latest, peers: model.peers)
            sources.formIntersection(Set(latest.map(origins.source(for:))))
        }
        search.revision += 1
    }

    private func findMatches(for request: MacHistorySearch) async {
        guard !Task.isCancelled, search == request else { return }
        guard !request.query.isEmpty, let root = model.library?.root else {
            matches = (request, [])
            return
        }
        do {
            let rows = try await Library.searchHistory(in: root, for: request.query)
            guard !Task.isCancelled, search == request else { return }
            matches = (request, history.ordered(rows))
        } catch {
            guard !Task.isCancelled, search == request else { return }
            matches = (request, [])
            model.showMacFeedback(error.localizedDescription, at: "history.search")
        }
    }
}

struct MacClipTile: View {
    let row: Summary
    var imageLibrary: Library? = nil
    var compact = false
    @State private var preview: (id: String, image: CGImage)?

    private var previewID: String? { row.macKind == .image && imageLibrary != nil ? row.id : nil }

    var body: some View {
        let kind = row.macKind
        Group {
            if let preview, preview.id == previewID {
                Image(decorative: preview.image, scale: 1)
                    .resizable()
                    .scaledToFit()
            } else {
                Text(row.macFormat)
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(kind.color)
                    .lineLimit(1).minimumScaleFactor(0.68)
                    .padding(.horizontal, 3)
            }
        }
        .frame(width: compact ? 38 : 42, height: compact ? 28 : 34)
        .background(kind.color.opacity(0.14))
        .clipShape(RoundedRectangle(cornerRadius: compact ? 7 : 9))
        .task(id: previewID) {
            guard let id = previewID, let imageLibrary, preview?.id != id else { return }
            guard let image = await ClipAttachment.load(id, from: imageLibrary.databaseURL)?.thumbnail, !Task.isCancelled else { return }
            preview = (id, image)
        }
    }
}

struct MacClipStatus: View {
    let row: Summary
    var body: some View {
        HStack(spacing: 4) {
            if row.pinned { status("pin", color: .orange, label: "Pinned") }
            if row.burn { status("flame", color: .red, label: "Delete from this Mac after copying") }
        }
    }

    private func status(_ symbol: String, color: Color, label: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 10, weight: .semibold)).foregroundStyle(color)
            .frame(width: 19, height: 19)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
            .accessibilityLabel(Text(LocalizedStringKey(label)))
    }
}

struct MacCopyToast: View {
    var animateCheck = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bounce = false

    var body: some View {
        Label {
            Text("Copied")
        } icon: {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                .symbolEffect(.bounce.up, value: bounce)
        }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(MacPalette(scheme).text)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(MacPalette(scheme).toast, in: Capsule())
            .overlay { Capsule().strokeBorder(.secondary.opacity(0.25)) }
            .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
            .allowsHitTesting(false)
            .accessibilityIdentifier("mac.history.copy-toast")
            .task {
                guard animateCheck, !reduceMotion else { return }
                // Let the symbol render once before triggering its discrete effect.
                do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
                bounce = true
            }
    }
}

struct MacClipComposer: View {
    @ObservedObject var model: Model
    var compact = false
    @Environment(\.colorScheme) private var scheme
    @State private var focused = false
    @State private var draft = ""
    @State private var pastedClips: [Clip] = []
    @State private var importing = false
    private var palette: MacPalette { MacPalette(scheme) }
    private var hasContent: Bool { !draft.isEmpty || !pastedClips.isEmpty }
    private var controlHeight: CGFloat { compact ? 30 : 38 }

    var body: some View {
        composer
            .background(palette.raised)
    }

    private var composer: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                if !pastedClips.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 5) {
                            ForEach(pastedClips) { clip in
                                let title = clip.name == clip.type ? UTType(clip.type)?.localizedDescription ?? clip.name : clip.name
                                HStack(spacing: 5) {
                                    Image(systemName: ClipAttachment.symbol(for: clip)).accessibilityHidden(true)
                                    Text(title).lineLimit(1).truncationMode(.middle).frame(maxWidth: 150)
                                    Button {
                                        pastedClips.removeAll { $0.id == clip.id }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(Text("Remove"))
                                    .accessibilityValue(Text(title))
                                }
                                .padding(.horizontal, 7).padding(.vertical, 4)
                                .background(palette.raised, in: Capsule())
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
                MacComposerEditor(text: $draft, focused: $focused, paste: stagePaste, submit: add)
                    .overlay(alignment: .topLeading) {
                        if draft.isEmpty && pastedClips.isEmpty {
                            Text("Type or paste content and press Return…")
                                .foregroundStyle(palette.muted).lineLimit(1)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
            }
            .padding(.horizontal, 11).padding(.vertical, compact ? 4 : 7)
            .frame(minHeight: controlHeight)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 11))
            .overlay {
                RoundedRectangle(cornerRadius: 11).strokeBorder(focused ? palette.accent : palette.line)
                    .allowsHitTesting(false)
            }
            Button { add(draft) } label: {
                Image(systemName: "plus").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white).frame(width: controlHeight, height: controlHeight)
                    .background(palette.accent, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .opacity(hasContent ? 1 : 0.55)
            .accessibilityLabel("Add to clipboard history")
            .macFeedbackTarget("history.add")
            .help("Add to clipboard history")
            .contextMenu {
                Button("Add from system clipboard") {
                    Self.pasteClipboard(.general, into: model)
                }
                Button("Import file") { importing = true }
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, compact ? 10 : 12).padding(.vertical, compact ? 5 : 10)
        .background(palette.raised)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            do {
                var batch = MacClipBatch()
                for url in try result.get() {
                    batch.read(url.lastPathComponent) { try fileClip(url) }
                }
                Self.save(batch, to: model)
            } catch { Self.report(error, to: model) }
        }
    }

    private func stagePaste(_ pasteboard: NSPasteboard) {
        do {
            let batch = try clipboardClips(in: pasteboard)
            pastedClips.append(contentsOf: batch.clips)
            if !batch.failures.isEmpty { model.macClipboardToast.show(batch.report("Added %lld items to the draft")) }
        } catch { Self.report(error, to: model) }
    }

    private func add(_ text: String) {
        guard !text.isEmpty || !pastedClips.isEmpty else { return }
        let textClip: Clip? = text.isEmpty ? nil : .text(text)
        let saved = Self.save(MacClipBatch(clips: pastedClips + [textClip].compactMap { $0 }), to: model)
        let savedIDs = Set(saved.clips.map(\.id))
        pastedClips.removeAll { savedIDs.contains($0.id) }
        if let textClip, savedIDs.contains(textClip.id) { draft = "" }
    }

    @discardableResult static func pasteClipboard(_ pasteboard: NSPasteboard, into model: Model) -> Bool {
        do {
            return !save(try clipboardClips(in: pasteboard), to: model).clips.isEmpty
        } catch {
            report(error, to: model)
            return false
        }
    }

    @discardableResult private static func save(_ batch: MacClipBatch, to model: Model) -> MacClipBatch {
        let saved = batch.save { try model.save([$0]) }
        if !saved.clips.isEmpty { model.reload() }
        if !saved.failures.isEmpty { model.macClipboardToast.show(saved.report("Saved %lld items")) }
        return saved
    }

    private static func report(_ error: Error, to model: Model) {
        let message = (error as? RelayFailure) == .unauthorized
            ? ClipRelayPreferences.localized("Private clipboard content was skipped")
            : error.localizedDescription
        model.showMacFeedback(message, at: "history.add")
    }
}

struct MacSendClip: View {
    @ObservedObject var model: Model
    let id: String
    let feedbackTarget: String

    var body: some View {
        Group {
            if model.macPauseUntil != nil {
                Button("Sending paused") {}.disabled(true)
            } else if let peer = model.peers.first, model.peers.count == 1 {
                Button("Send to \(peer.name)") { send(to: peer) }
            } else if !model.peers.isEmpty {
                Menu("Send to…") {
                    ForEach(model.peers) { peer in
                        Button(peer.name) { send(to: peer) }
                    }
                    Divider()
                    Button("Send to all devices (\(model.peers.count))") { send(to: nil) }
                }
            }
        }
    }

    private func send(to peer: Peer?) {
        Task {
            await model.sendStoredClip(id, to: peer) { model.showMacFeedback($0, at: feedbackTarget) }
        }
    }
}

struct MacClipDetail: View {
    @ObservedObject var model: Model
    let row: Summary
    let source: MacHistorySource
    let showsCopy: Bool
    let deleteShortcutEnabled: Bool
    let copy: (() -> Void)?

    init(model: Model, row: Summary, source: MacHistorySource? = nil, showsCopy: Bool = true,
         deleteShortcutEnabled: Bool = true, copy: (() -> Void)? = nil) {
        self.model = model
        self.row = row
        self.source = source ?? MacHistorySources(rows: model.macHistoryRows, peers: model.peers).source(for: row)
        self.showsCopy = showsCopy
        self.deleteShortcutEnabled = deleteShortcutEnabled
        self.copy = copy
    }

    @State private var clip: Clip?
    @State private var thumbnail: CGImage?
    @State private var confirming = false
    @AppStorage(ClipRelayPreferences.macMaskSensitive) private var maskSensitive: Bool
    @AppStorage(ClipRelayPreferences.macMaskCodes) private var maskCodes: Bool
    @Environment(\.colorScheme) private var scheme
    private var palette: MacPalette { MacPalette(scheme) }
    private var masked: Bool {
        MacHistoryPrivacy.isMasked(clip?.text ?? clip?.name ?? row.name, sensitive: maskSensitive, codes: maskCodes, forDetail: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 6) {
                        Text(row.macFormat)
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.accent)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 6))
                        MacClipStatus(row: row)
                    }
                    contentPreview
                    VStack(spacing: 0) {
                        metadata("Source device", source.title, showsDevice: true)
                        if let application = source.application(for: row) { metadata("Source application", application) }
                        if let date = row.date { metadata("Time", date.formatted(date: .abbreviated, time: .shortened)) }
                        if let date = row.lastCopied { metadata("Last copied", date.formatted(date: .abbreviated, time: .shortened)) }
                        if let clip {
                            metadata("Size", clip.text.map { String(localized: "\($0.count) characters") }
                                     ?? ByteCountFormatter.string(fromByteCount: Int64(clip.bytes.count), countStyle: .file))
                        }
                    }
                    deliveryResults
                }
            }
            // A legacy scroller takes space from the text and changes its wrapping.
            .scrollIndicators(.never)
            .frame(maxHeight: .infinity, alignment: .top)
            .accessibilityIdentifier("mac.history.detail.preview")
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                if !model.peers.isEmpty {
                    MacSendClip(model: model, id: row.id, feedbackTarget: "detail.send")
                        .macFeedbackTarget("detail.send")
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Expiration").font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.secondary)
                    HStack(spacing: 4) {
                        expiry("Never", seconds: nil)
                        expiry("5 minutes", seconds: 300)
                        expiry("24 hours", seconds: 86_400)
                    }
                }
                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        detailButton(row.pinned ? "Unpin" : "Pin", symbol: row.pinned ? "pin.slash" : "pin") {
                            model.macOperation(at: "detail.pin") { try model.library?.pin(row.id) }
                        }.macFeedbackTarget("detail.pin")
                        detailButton("Export file", symbol: "square.and.arrow.down", action: export)
                            .macFeedbackTarget("detail.export")
                        detailButton("Delete", symbol: "trash", destructive: true) { confirming = true }
                            .accessibilityIdentifier("mac.history.detail.delete")
                            .macFeedbackTarget("detail.delete")
                    }
                }
                Toggle("Delete from this Mac after copying", isOn: Binding(get: { row.burn }, set: { value in
                    model.macOperation(at: "detail.burn") { try model.library?.setBurn(row.id, value) }
                }))
                .font(.system(size: 12))
                .macFeedbackTarget("detail.burn")
                if showsCopy {
                    detailButton("Copy", symbol: "doc.on.doc") {
                        if let copy { copy() } else { model.macCopy(row, at: "detail.copy") }
                    }.macFeedbackTarget("detail.copy")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(palette.surface)
        .background(MacDeleteShortcut(enabled: deleteShortcutEnabled) { confirming = true })
        .task(id: row.id) {
            thumbnail = nil
            clip = try? model.storedClip(row.id)
            if let library = model.library, row.macKind == .image {
                thumbnail = await ClipAttachment.load(row.id, from: library.databaseURL)?.thumbnail
            }
        }
        .alert("Confirm deletion", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.cancelAction)
            Button("Delete", role: .destructive) { model.macOperation(at: "detail.delete") { try model.library?.delete(row.id) } }
        }
    }

    @ViewBuilder private var deliveryResults: some View {
        if !model.peers.isEmpty {
            let delivery = model.deliveryStates(for: row.id)
            VStack(alignment: .leading, spacing: 8) {
                Text("Delivery status").fontWeight(.semibold)
                ForEach(model.peers) { peer in
                    let state = delivery[peer.id]
                    HStack {
                        Text(peer.name).lineLimit(1)
                        Spacer()
                        switch state {
                        case .pending:
                            Text("Pending").foregroundStyle(palette.secondary)
                            Button("Cancel delivery") { model.cancelDelivery(row.id, to: peer) }
                        case .received:
                            Text("Received").foregroundStyle(palette.secondary)
                        case .relayed:
                            Text("Handed to relay · Delivery unconfirmed").foregroundStyle(palette.secondary)
                        case nil:
                            Text("Not sent").foregroundStyle(palette.secondary)
                        }
                    }
                }
            }
            .font(.system(size: 12))
        }
    }

    private var contentPreview: some View {
        Group {
            if masked {
                Text("••••••••").accessibilityLabel("Masked")
            } else if let thumbnail {
                Image(decorative: thumbnail, scale: 1).resizable().scaledToFit().accessibilityLabel(row.name)
            } else if row.macKind == .link, let url = URL(string: clip?.text ?? row.name),
                      ["https", "http"].contains(url.scheme ?? ""), url.host != nil {
                Link(clip?.text ?? row.name, destination: url).foregroundStyle(palette.accent).textSelection(.enabled)
            } else {
                Text(clip?.text ?? row.name)
                    .font(.system(size: 13, design: row.macKind == .code ? .monospaced : .default)).textSelection(.enabled)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.raised, in: RoundedRectangle(cornerRadius: 10))
    }

    private func metadata(_ label: String, _ value: String, showsDevice: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(LocalizedStringKey(label)).foregroundStyle(palette.secondary).fixedSize()
                Spacer()
                if showsDevice {
                    ClipSourceDeviceIcon(row: row).foregroundStyle(palette.secondary)
                }
                Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 12)).padding(.vertical, 7)
            Divider()
        }
    }

    private func expiry(_ title: String, seconds: TimeInterval?) -> some View {
        let selected = row.expirySeconds == seconds
        let target = "detail.expiry.\(title)"
        return Button {
            model.macOperation(at: target) { try model.library?.setExpiry(row.id, after: seconds) }
        } label: {
            Text(LocalizedStringKey(title)).font(.system(size: 11, weight: selected ? .semibold : .regular))
                .frame(maxWidth: .infinity).padding(.vertical, 6)
                .foregroundStyle(selected ? palette.accent : palette.secondary)
                .background(selected ? palette.accentSoft : palette.raised, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? palette.accent : palette.line) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .macFeedbackTarget(target)
    }

    private func detailButton(_ title: String, symbol: String, destructive: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(role: destructive ? .destructive : nil, action: action) {
            Label(LocalizedStringKey(title), systemImage: symbol)
                .font(.system(size: 12, weight: .medium)).lineLimit(1)
                .foregroundStyle(destructive ? Color.red : palette.text)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(destructive ? Color.red.opacity(0.09) : palette.raised, in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(destructive ? Color.red.opacity(0.3) : palette.line) }
        }
        .buttonStyle(.plain)
    }

    private func export() {
        Task { @MainActor in
            do {
                guard try await MacHistoryAuthentication.verify("Verify to export a clipboard item") else { return }
                let value = try model.storedClip(row.id)
                let panel = NSSavePanel()
                let name = URL(fileURLWithPath: value.name).lastPathComponent
                panel.nameFieldStringValue = value.isFile == true && !masked ? name : "ClipRelay"
                if let type = UTType(value.type) { panel.allowedContentTypes = [type] }
                guard await panel.begin() == .OK, let destination = panel.url else { return }
                try value.bytes.write(to: destination, options: .atomic)
            } catch { model.showMacFeedback(error.localizedDescription, at: "detail.export") }
        }
    }
}

private struct MacDeleteShortcut: NSViewRepresentable {
    let enabled: Bool
    let confirm: () -> Void

    func makeNSView(context: Context) -> KeyMonitor { KeyMonitor() }

    func updateNSView(_ view: KeyMonitor, context: Context) {
        view.confirm = enabled ? confirm : nil
    }

    static func dismantleNSView(_ view: KeyMonitor, coordinator: ()) { view.stop() }

    final class KeyMonitor: NSView {
        var confirm: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      window.attachedSheet == nil, let confirm = self.confirm,
                      event.keyCode == kVK_Delete || event.keyCode == kVK_ForwardDelete,
                      event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
                      (window.firstResponder as? NSTextView)?.isEditable != true else { return event }
                if !event.isARepeat { confirm() }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
#endif
