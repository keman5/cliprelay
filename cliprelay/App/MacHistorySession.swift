#if os(macOS)
import Foundation
import Observation

@MainActor @Observable
final class MacHistorySession {
    struct SearchRequest: Equatable {
        let query: String
        let revision: Int
    }

    var query = ""
    private(set) var rows: [Summary] = []
    private var revision = 0
    private var matches: (query: String, rows: [Summary])?

    var searchRequest: SearchRequest { SearchRequest(query: query, revision: revision) }
    var isSearching: Bool { !query.isEmpty && matches?.query != query }

    var matchingRows: [Summary] {
        if query.isEmpty { return rows }
        return matches?.query == query ? matches?.rows ?? [] : []
    }

    func update(_ latest: [Summary]) {
        rows = ordered(latest)
        revision += 1
    }

    func resetOrdering() {
        rows = []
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

    func search(_ request: SearchRequest, in root: URL?, onFailure: (Error) -> Void) async {
        guard !Task.isCancelled, request == searchRequest else { return }
        guard !request.query.isEmpty, let root else {
            matches = (request.query, [])
            return
        }
        do {
            let found = try await Library.searchHistory(in: root, for: request.query)
            guard !Task.isCancelled, request == searchRequest else { return }
            matches = (request.query, ordered(found))
        } catch {
            guard !Task.isCancelled, request == searchRequest else { return }
            matches = (request.query, [])
            onFailure(error)
        }
    }
}
#endif
