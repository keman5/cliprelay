#if DEBUG
import Foundation
import Network
import CryptoKit
import SQLite3
#if os(macOS)
import AppKit
import LocalAuthentication
#endif

enum QA {
    static var active:Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--relay-qa") || arguments.contains("--view-qa") || arguments.contains("--network-qa")
    }
    static func run() async {
        #if os(macOS)
        guard let path=ProcessInfo.processInfo.environment["CLIPRELAY_QA_DIR"] else{return}
        let dir=URL(fileURLWithPath:path)
        let sender=true
        #else
        let dir=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("relay-qa")
        let sender=false
        #endif
        func write(_ name:String,_ text:String)throws {try Data(text.utf8).write(to:dir.appendingPathComponent(name),options:.atomic)}
        func wait(_ condition:()throws->Bool) async throws {
            for _ in 0..<480 {if try condition(){return};try await Task.sleep(nanoseconds:250_000_000)}
            throw RelayFailure.unavailable
        }
        var stage = "archive and history"
        do {
            #if os(macOS)
            try await testHistoryAuthentication()
            #endif
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            let me=try Identity(secret:Curve25519.KeyAgreement.PrivateKey().rawRepresentation,name:sender ? "QA Mac":"QA iPhone")
            try testStorage(in: dir.appendingPathComponent("storage"))
            #if os(iOS)
            try testAppGroup()
            try await testPhoneHistoryRevision(in: dir.appendingPathComponent("history-revision"))
            #endif
            try testCloudConfiguration()
            try testSyncSchedule()
            try await testAttachmentReads(in: dir.appendingPathComponent("attachment-reads"))
            let lib=try Library(dir.appendingPathComponent("vault"))
            let backup = dir.appendingPathComponent("phone.clipnote")
            let backupPass = "fixture " + "archive"
            #if os(iOS)
            let address = "https://example.com/path?q=browser#section"
            let urlProvider = NSItemProvider()
            urlProvider.registerDataRepresentation(forTypeIdentifier: "public.url", visibility: .all) { complete in
                complete(Data(address.utf8), nil)
                return nil
            }
            let textProvider = NSItemProvider(object: "Copied text" as NSString)
            let fileProvider = NSItemProvider(object: URL(fileURLWithPath: "/fixture") as NSURL)
            guard try await ClipboardPaste.keyboardText([urlProvider]) == address,
                  try await ClipboardPaste.keyboardText([textProvider]) == "Copied text",
                  try await ClipboardPaste.keyboardText([fileProvider]) == nil else { throw RelayFailure.invalid }
            let suite = "cliprelay.qa.pause." + UUID().uuidString
            guard let store = UserDefaults(suiteName: suite) else { throw RelayFailure.storage }
            defer { store.removePersistentDomain(forName: suite) }
            let pauseStart = Date.now
            ClipRelayPreferences.setPhoneClipboardPaused(true, version: 1, in: store, at: pauseStart)
            let captureClients = ClipRelayPreferences.ClipboardCapture.allCases
            guard store.double(forKey: ClipRelayPreferences.clipboardPauseKey) == pauseStart.timeIntervalSince1970 + 900,
                  ClipRelayPreferences.ClipboardCapture.phone.skipAutomaticCopy(version: 2, in: store) else { throw RelayFailure.invalid }
            store.set(1.0, forKey: ClipRelayPreferences.clipboardPauseKey)
            for capture in captureClients {
                guard capture.skipAutomaticCopy(version: 3, in: store),
                      store.integer(forKey: capture.rawValue) == 3,
                      capture.skipAutomaticCopy(version: 3, in: store),
                      !capture.skipAutomaticCopy(version: 4, in: store) else { throw RelayFailure.invalid }
            }
            ClipRelayPreferences.setPhoneClipboardPaused(true, version: 5, in: store)
            ClipRelayPreferences.setPhoneClipboardPaused(false, version: 6, in: store)
            for capture in captureClients {
                guard store.double(forKey: ClipRelayPreferences.clipboardPauseKey) == 0,
                      store.integer(forKey: capture.rawValue) == 6,
                      capture.skipAutomaticCopy(version: 6, in: store),
                      !capture.skipAutomaticCopy(version: 7, in: store) else { throw RelayFailure.invalid }
            }
            let source = try Library(dir.appendingPathComponent("exports"))
            let styled = Clip(name: "Styled", type: "public.rtf", bytes: Data(#"{\rtf1 Sample}"#.utf8), plain: "Sample")
            try source.save(styled, source: "iPhone")
            try source.pin(styled.id.uuidString)
            try source.save(Clip(name: "sample.bin", type: "public.data", bytes: Data([1, 2, 3])), source: "iPhone")
            try ClipArchive.export(source, password: backupPass, to: backup)
            #endif
            stage = "local connection"
            let localOnly = ProcessInfo.processInfo.environment["CLIPRELAY_QA_LOCAL_ONLY"] == "1"
            let mode: Exchange.Mode = localOnly ? (sender ? .hub : .client) : .legacy
            let ex = Exchange(lib, me, mode: mode)
            try ex.start(port:sender ? 48231:48232)
            try write("card",me.peer.code())
            try await wait {FileManager.default.fileExists(atPath:dir.appendingPathComponent("peer").path)}
            let peer=try Peer.parse(String(contentsOf:dir.appendingPathComponent("peer"),encoding:.utf8))
            try lib.devices.pair(peer)
            try write("ready","paired")
            try await wait {FileManager.default.fileExists(atPath:dir.appendingPathComponent("go").path)}
            #if os(macOS)
            let contents = try ClipArchive.read(backup, password: backupPass)
            let imported = try Library(dir.appendingPathComponent("imports"))
            guard try contents.restore(into: imported) == 2,
                  let pinned = try imported.historyPage(filter: .pinned).rows.first,
                  pinned.sourceDevice == .iPhone || pinned.sourceDevice == .iPad,
                  try imported.clip(pinned.id).plain == "Sample",
                  let file = try imported.historyPage(filter: .file).rows.first,
                  try imported.clip(file.id).bytes == Data([1, 2, 3]) else { throw RelayFailure.invalid }
            #endif
            stage = "LAN text"
            let text=sender ? "Mac to simulator via LAN" : "Simulator to Mac via LAN"
            let opposite=sender ? "Simulator to Mac via LAN":"Mac to simulator via LAN"
            for _ in 0..<12 { if ex.discovery.services.contains(peer.service) { break }; try await Task.sleep(nanoseconds:250_000_000) }
            let bonjour = ex.discovery.services.contains(peer.service)
            if !bonjour {
                try lib.devices.setLANAddress(sender ? "127.0.0.1:48232" : "127.0.0.1:48231", peer: peer)
            }
            try write("discovery",bonjour ? "Bonjour" : "simulator loopback")
            if localOnly {
                stage = "Mac hub history"
                let fixture = HubHistoryFixture()
                if sender {
                    #if os(macOS)
                    let pinnedID = try await fixture.populate(ex, in: dir)
                    try write("hub-history", pinnedID)
                    try await wait { FileManager.default.fileExists(atPath: dir.appendingPathComponent("verified-first").path) }
                    try fixture.replacePinned(in: lib, id: pinnedID)
                    try write("hub-updated", "ready")
                    try await wait { FileManager.default.fileExists(atPath: dir.appendingPathComponent("verified-update").path) }
                    try fixture.verifyHub(lib)
                    #endif
                } else {
                    let localID = try fixture.saveLocalHistory(in: lib)
                    try await wait { FileManager.default.fileExists(atPath: dir.appendingPathComponent("hub-history").path) }
                    let pinnedID = try String(contentsOf: dir.appendingPathComponent("hub-history"), encoding: .utf8)
                    try await ex.pullHistory(from: peer)
                    try fixture.verifyInitial(in: lib, pinnedID: pinnedID)
                    try write("verified-first", "ready")
                    try await wait { FileManager.default.fileExists(atPath: dir.appendingPathComponent("hub-updated").path) }
                    try await ex.pullHistory(from: peer)
                    try await ex.pullHistory(from: peer)
                    try fixture.verifyUpdated(in: lib, pinnedID: pinnedID, localID: localID)
                    try write("verified-update", "ready")
                }
                try testIntegrity(from: me, to: peer)
                try write("result", "PASS Mac history pull, saved attachments, pinning, deletions, retries, integrity and archive")
                return
            }
            try ex.queue(.text(text), to: [peer])
            guard try await ex.flush(to: peer, cloud: nil) == [.lan] else { throw RelayFailure.invalid }
            try await wait {
                guard let row = try lib.history().first(where: { $0.name == opposite && $0.source == peer.name }) else { return false }
                let origins: [SourceDevice] = sender ? [.iPhone, .iPad] : [.macBook, .macMini, .mac]
                guard let origin = row.sourceDevice, origins.contains(origin) else { throw RelayFailure.invalid }
                let clip = try lib.clip(row.id)
                return clip.text == opposite && clip.sourceDevice == origin.rawValue
            }
            if ProcessInfo.processInfo.environment["CLIPRELAY_QA_DUPLEX_ONLY"] == "1" {
                stage = "repeat send refreshes existing history"
                if sender {
                    let clip = Clip.text("Repeated clipboard text")
                    try ex.queue(clip, to: [peer])
                    guard try await ex.flush(to: peer, cloud: nil, only: clip.id.uuidString) == [.lan] else {
                        throw RelayFailure.invalid
                    }
                    try ex.queue(.text("Newer intervening text"), to: [peer])
                    guard try await ex.flush(to: peer, cloud: nil) == [.lan] else { throw RelayFailure.invalid }
                    try ex.queue(clip, to: [peer])
                    let event = try lib.deliveries.deliveryEvent(clip.id.uuidString, to: peer)
                    guard event != clip.id.uuidString, try lib.deliveries.deliveryStates(clip.id.uuidString)[peer.id] == .pending,
                          try await ex.flush(to: peer, cloud: nil, only: clip.id.uuidString) == [.lan],
                          try lib.deliveries.deliveryStates(clip.id.uuidString)[peer.id] == .received else { throw RelayFailure.invalid }
                } else {
                    try await wait {
                        let rows = try lib.history()
                        guard let newest = rows.first, newest.name == "Repeated clipboard text", let date = newest.date,
                              let intervening = rows.first(where: { $0.name == "Newer intervening text" })?.date else { return false }
                        let origin = newest.sourceDevice
                        return date >= intervening && rows.count(where: { $0.name == "Repeated clipboard text" }) == 1
                            && (origin == .macBook || origin == .macMini || origin == .mac)
                    }
                }
                stage = "queued LAN catch-up before browser discovery"
                let queued = "Queued while the iPhone was offline"
                if sender {
                    let clip = Clip.text(queued)
                    try lib.saveCopies([clip], source: "QA", mode: .sendToPeers)
                    try await wait { try lib.deliveries.deliveryStates(clip.id.uuidString)[peer.id] == .received }
                } else {
                    let client = Exchange(lib, me)
                    guard client.discovery.services.isEmpty else { throw RelayFailure.invalid }
                    try await wait {
                        try lib.history().contains { $0.name == opposite }
                    }
                    let deadline = ContinuousClock.now + .seconds(6)
                    repeat {
                        if try await client.pullLAN(from: peer) > 0 { break }
                        try await Task.sleep(for: .milliseconds(250))
                    } while ContinuousClock.now < deadline
                    guard try lib.history().contains(where: { $0.name == queued && $0.source == peer.name }) else {
                        throw RelayFailure.invalid
                    }
                }
                stage = "new iPhone copy bypasses the sync in progress"
                let freshText = "New iPhone copy during an existing sync"
                #if os(iOS)
                let phone = try await MainActor.run {
                    let model = Model()
                    model.transfer = ex
                    guard model.beginSync(retryWhenBusy: false) else { throw RelayFailure.invalid }
                    model.reload()
                    return model
                }
                try await MainActor.run {
                    let defaults = ClipRelayPreferences.defaults
                    let name = UserDefaults.argumentDomain
                    let original = defaults.volatileDomain(forName: name)
                    defaults.setVolatileDomain(original.merging([ClipRelayPreferences.phoneAutoSend.key: true, Cloud.enabledKey: false,
                                                                 ClipRelayPreferences.clipboardPauseKey: 0]) { _, value in value }, forName: name)
                    defer { defaults.setVolatileDomain(original, forName: name) }
                    try phone.save([.text(freshText)])
                }
                #else
                let cutoff = ContinuousClock.now + .seconds(5)
                while try !lib.history().contains(where: { $0.name == freshText }) {
                    guard ContinuousClock.now < cutoff else { throw RelayFailure.unavailable }
                    try await Task.sleep(for: .milliseconds(25))
                }
                #endif
                try testIntegrity(from: me, to: peer)
                try write("result", "PASS direct duplex, repeat send, queued LAN catch-up, immediate phone sends, integrity and archive")
                return
            }
            stage = "cloud configuration"
            let token=try String(contentsOf:dir.appendingPathComponent("credential"),encoding:.utf8)
            let cloud=try Cloud(Cloud.defaultAddress, token)
            let attachment=Clip(name:sender ? "mac.bin":"ios.bin",type:"public.data",bytes:Data(repeating:sender ? 65:66,count:Clip.limit))
            stage = "cloud upload and delivery"
            try ex.queue(attachment, to: [peer])
            let disconnected=NWEndpoint.hostPort(host:"127.0.0.1",port:1)
            let attachmentID = attachment.id.uuidString
            guard try await ex.flush(to:peer,cloud:cloud,address:disconnected) == [.cloud],
                  try Library(lib.root).deliveries.deliveryStates(attachmentID) == [peer.id: .relayed] else {
                throw RelayFailure.invalid
            }
            stage = "cloud terminal receipt"
            let expected=sender ? "ios.bin":"mac.bin"
            let receiptDeadline = ContinuousClock.now + .seconds(120)
            repeat {
                _ = try await ex.pull(cloud)
                try await ex.flushTerminalReceipts(to: peer, cloud: cloud, address: disconnected)
                if try lib.deliveries.deliveryStates(attachmentID) == [peer.id: .received],
                   try lib.history().contains(where: { $0.name == expected && $0.source == peer.name }) { break }
                try await Task.sleep(nanoseconds:500_000_000)
            } while ContinuousClock.now < receiptDeadline
            stage = "cloud incoming file integrity"
            guard let row=try lib.history().first(where:{$0.name==expected && $0.source==peer.name}),
                  try lib.clip(row.id).bytes==Data(repeating:sender ? 66:65,count:Clip.limit) else {throw RelayFailure.invalid}
            stage = "persistent cloud terminal receipt"
            guard try Library(lib.root).deliveries.deliveryStates(attachmentID) == [peer.id: .received] else { throw RelayFailure.invalid }
            stage = "cloud return receipt queue cleanup"
            guard try lib.deliveries.terminalReceipts(to: peer).isEmpty else { throw RelayFailure.invalid }
            stage = "cloud inbox cleanup"
            guard try await cloud.list(me,nil).ids.isEmpty else {throw RelayFailure.invalid}
            let poison = "00000000-0000-0000-0000-000000000000"
            stage = "mailbox isolation"
            let afterPoison = Clip.text("Valid item after malformed cloud entry")
            try await cloud.put(Data([0]), me.peer.box, poison)
            let valid = try Envelope.seal(Codec.pack(afterPoison), from: me, to: me.peer)
            try lib.devices.pair(me.peer)
            try await cloud.put(valid, me.peer.box, afterPoison.id.uuidString)
            guard try await ex.pull(cloud) == 1,
                  try lib.clip(afterPoison.id.uuidString).bytes == afterPoison.bytes else { throw RelayFailure.invalid }
            try lib.unpair(me.peer)
            try await cloud.remove(me, poison)
            stage = "integrity"
            try testIntegrity(from: me, to: peer)
            #if os(macOS)
            stage = "three-node relay and pairing"
            try await testForwarding(in: dir.appendingPathComponent("forwarding"))
            #endif
            try write("result","PASS direct duplex, 10 MB cloud duplex and terminal receipts, inbox cleanup, integrity, pagination and archive")
        } catch {try? write("result","FAIL "+stage+" · "+String(describing:error))}
    }
    #if os(macOS)
    @MainActor private static func testHistoryAuthentication() async throws {
        let reason = "Verify to export clipboard history"
        guard try await MacHistoryAuthentication.verify(reason, required: false, evaluate: { _ in throw RelayFailure.invalid }),
              try await MacHistoryAuthentication.verify(reason, required: true, evaluate: { _ in true }),
              try await !MacHistoryAuthentication.verify(reason, required: true, evaluate: { _ in false }),
              try await !MacHistoryAuthentication.verify(reason, required: true, evaluate: { _ in throw LAError(.userCancel) })
        else { throw RelayFailure.invalid }
    }

    @MainActor private static func recordClipboardFixtures(file: Data, image: Data, from exchange: Exchange, in dir: URL) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let fileURL = dir.appendingPathComponent("Copied.txt")
        try file.write(to: fileURL)
        let item = NSPasteboardItem()
        item.setData(image, forType: .png)
        guard board.writeObjects([fileURL as NSURL, item]) else { throw RelayFailure.invalid }
        let model = Model()
        model.transfer = exchange
        try model.recordClipboardCopies(in: board, source: "QA")
    }
    #endif
    private static func testIntegrity(from identity: Identity, to peer: Peer) throws {
        let sample = try Envelope.seal(Codec.pack(Clip.text("check")), from: identity, to: identity.peer)
        let envelope = try Codec.read(Envelope.self, sample)
        let damaged = Envelope(sender: envelope.sender, recipient: envelope.recipient, enc: envelope.enc,
                               ciphertext: envelope.ciphertext + Data([0]))
        let oversized = Clip(name: "over", type: "public.data", bytes: Data(count: Clip.limit + 1))
        guard (try? envelope.open(identity, peers: [identity.peer])) != nil,
              (try? envelope.open(identity, peers: [peer])) == nil,
              (try? damaged.open(identity, peers: [identity.peer])) == nil,
              (try? oversized.validate()) == nil else { throw RelayFailure.invalid }
    }
    private static let tinyPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aGZ0AAAAASUVORK5CYII=")!

    private static func lanFixtures(origin: String) -> [Clip] {
        [
            Clip(name: "\(origin).rtf", type: "public.rtf", bytes: Data(#"{\rtf1 ClipRelay}"#.utf8), plain: "ClipRelay"),
            Clip(name: "\(origin).png", type: "public.png", bytes: tinyPNG),
            Clip(name: "\(origin).bin", type: "public.data", bytes: Data(repeating: origin == "Mac" ? 65 : 66, count: Clip.limit)),
        ]
    }

    private static func testAttachmentReads(in dir: URL) async throws {
        let library = try Library(dir)
        let image = Clip(name: "Preview.png", type: "public.png", bytes: tinyPNG)
        let id = image.id.uuidString
        try library.save(image, source: "QA")
        guard let attachment = await ClipAttachment.load(id, from: library.databaseURL),
              attachment.thumbnail != nil, attachment.byteCount == image.bytes.count else {
            throw RelayFailure.invalid
        }
        let writer = try Library(dir)
        try writer.setExpiry(id, after: 0, now: .distantPast)
        guard (try? library.clip(id)) == nil,
              await ClipAttachment.load(id, from: library.databaseURL) == nil else {
            throw RelayFailure.invalid
        }
        print("PASS read-only attachment previews respect expiry from another library connection")
    }
    private struct HubHistoryFixture {
        private let newest = "History before the client opened"
        private let local = Clip.text("Local phone history")
        private let burn = Clip.text("Burn after copy")
        private let attachments = lanFixtures(origin: "Mac")

        #if os(macOS)
        func populate(_ hub: Exchange, in dir: URL) async throws -> String {
            let file = Data("Copied file contents".utf8)
            let image = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgiPr/HwAEEAJZs1E1mQAAAABJRU5ErkJggg==")!
            try await recordClipboardFixtures(file: file, image: image, from: hub, in: dir)
            let library = hub.library
            let captures = try library.history()
            guard let copied = captures.first(where: { $0.name == "Copied.txt" }),
                  let screenshot = captures.first(where: { $0.name == "public.png" }),
                  try library.clip(copied.id).bytes == file, try library.clip(screenshot.id).bytes == image
            else { throw RelayFailure.invalid }
            let pinned = Clip.text(newest)
            try library.save(pinned, source: "QA")
            try library.pin(pinned.id.uuidString)
            try library.save(burn, source: "QA")
            try library.setBurn(burn.id.uuidString, true)
            for clip in attachments { try library.save(clip, source: "QA") }
            for index in 0..<32 { try library.save(.text("Old history \(index)"), source: "QA") }
            guard try library.usage().jobs == 0 else { throw RelayFailure.invalid }
            return pinned.id.uuidString
        }

        func replacePinned(in library: Library, id: String) throws {
            try library.delete(id)
            try library.save(.text("New history"), source: "QA")
        }

        func verifyHub(_ library: Library) throws {
            guard try library.usage().jobs == 0, try library.history().count == 39 else {
                throw RelayFailure.invalid
            }
        }
        #endif

        func saveLocalHistory(in library: Library) throws -> String {
            try library.save(local, source: "QA")
            return local.id.uuidString
        }

        func verifyInitial(in library: Library, pinnedID: String) throws {
            let rows = try library.historyPage().rows + library.historyPage(index: 1).rows
            guard rows.count == 37, rows.first?.id == pinnedID, rows.first?.fromHub == true,
                  let origin = rows.first?.sourceDevice, [.macBook, .macMini, .mac].contains(origin),
                  !rows.contains(where: { $0.name == burn.name }),
                  !rows.contains(where: { $0.name == "Copied.txt" || $0.name == "public.png" }),
                  let screenshot = rows.first(where: { $0.name == "Mac.png" }),
                  try library.clip(screenshot.id).bytes == attachments[1].bytes,
                  let binary = rows.first(where: { $0.name == "Mac.bin" }),
                  try library.clip(binary.id).bytes == attachments.last?.bytes else { throw RelayFailure.invalid }
        }

        func verifyUpdated(in library: Library, pinnedID: String, localID: String) throws {
            let page = try library.historyPage()
            guard page.count == 37, page.rows.first?.name == "New history",
                  (try? library.clip(pinnedID)) == nil, try library.clip(localID).text == local.text,
                  try library.usage().jobs == 0 else { throw RelayFailure.invalid }
        }
    }

    #if os(macOS)
    static func testHubHistoryRefresh(in dir: URL) async throws {
        let hub = Exchange(try Library(dir.appendingPathComponent("hub")),
                           try Identity(secret: Curve25519.KeyAgreement.PrivateKey().rawRepresentation, name: "History hub"),
                           mode: .hub)
        let client = Exchange(try Library(dir.appendingPathComponent("client")),
                              try Identity(secret: Curve25519.KeyAgreement.PrivateKey().rawRepresentation, name: "History client"),
                              mode: .client)
        try hub.library.devices.pair(client.me.peer)
        try client.library.devices.pair(hub.me.peer)
        try hub.start(port: 48241)
        for _ in 0..<100 where hub.listeningPort == nil { try await Task.sleep(for: .milliseconds(10)) }
        guard let number = hub.listeningPort, let port = NWEndpoint.Port(rawValue: number) else {
            throw RelayFailure.unavailable
        }
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port)

        let fixture = HubHistoryFixture()
        let pinnedID = try await fixture.populate(hub, in: dir)
        let localID = try fixture.saveLocalHistory(in: client.library)
        print("QA refreshing hub history from the local listener on port \(number)")
        try await client.pullHistory(from: hub.me.peer, at: endpoint)
        try fixture.verifyInitial(in: client.library, pinnedID: pinnedID)
        print("QA refreshing hub history after the hub replaces its pinned item")
        try fixture.replacePinned(in: hub.library, id: pinnedID)
        try await client.pullHistory(from: hub.me.peer, at: endpoint)
        try await client.pullHistory(from: hub.me.peer, at: endpoint)
        try fixture.verifyUpdated(in: client.library, pinnedID: pinnedID, localID: localID)
        try fixture.verifyHub(hub.library)
        print("PASS hub history full refresh, private clips, attachments, transmitted source, and repeat refresh")

        let secondHub = try Identity(secret: Curve25519.KeyAgreement.PrivateKey().rawRepresentation, name: "Other hub").peer
        try client.library.devices.pair(secondHub)
        guard let retained = try hub.library.hubHistory().first else { throw RelayFailure.invalid }
        try client.library.applyHubHistory([retained], from: secondHub)
        let thirdConnection = try Library(client.library.root)
        let fixtureDatabase = try SQLiteConnection(client.library.root.appendingPathComponent(Library.databaseFilename), readOnly: false)
        try fixtureDatabase.run("""
            CREATE TRIGGER reject_unpair BEFORE DELETE ON peers
            BEGIN SELECT RAISE(ABORT, 'test rejection'); END
            """)
        do {
            try client.library.unpair(hub.me.peer)
            throw RelayFailure.invalid
        } catch RelayFailure.storage {
            try fixture.verifyUpdated(in: thirdConnection, pinnedID: pinnedID, localID: localID)
            guard try thirdConnection.devices.directPeers().contains(hub.me.peer) else { throw RelayFailure.invalid }
        }
        try fixtureDatabase.run("DROP TRIGGER reject_unpair")
        try client.library.unpair(hub.me.peer)
        guard try thirdConnection.existingHistoryIDs() == [retained.id.uuidString, localID],
              try thirdConnection.devices.directPeers() == [secondHub] else { throw RelayFailure.invalid }
        try client.library.unpair(secondHub)
        guard try thirdConnection.existingHistoryIDs() == [localID],
              try thirdConnection.devices.directPeers().isEmpty else { throw RelayFailure.invalid }
        print("PASS hub cache rolls back a failed unpair and retains a clip until the last hub is removed")
    }
    #endif

    static func testStorage(in dir: URL) throws {
        let services = Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String]
        guard services == [LANDiscovery.serviceType] else { throw RelayFailure.invalid }
        print("PASS the packaged Bonjour permission and discovery service agree")
        try ClipArchive.selfCheck(in: dir.appendingPathComponent("archive"))
        try testArchiveSnapshot(in: dir.appendingPathComponent("archive-snapshot"))
        print("PASS encrypted archives restore and replay, reject damage, and decode the legacy format")
        try testOldLibraryMigration(in: dir.appendingPathComponent("original-library"))
        try testHistoryDuplicates(in: dir.appendingPathComponent("duplicates"))
        try testPrivateRecopy(in: dir.appendingPathComponent("private-recopy"))
        try testLibraryRollback(in: dir.appendingPathComponent("rollback"))
        try testExpiryCleanup(in: dir.appendingPathComponent("expiry-cleanup"))
        try testHistoryCapacity(in: dir.appendingPathComponent("capacity"))
        try testPhraseStore(in: dir.appendingPathComponent("phrases"))
        try testSourceDevices(in: dir.appendingPathComponent("source-devices"))
        try testPages(in: dir.appendingPathComponent("pages"))
    }

    private static func testArchiveSnapshot(in dir: URL) throws {
        let library = try Library(dir)
        let writer = try Library(dir)
        let original = Clip.text("Original content")
        let other = Clip.text("Later content")
        let phrase = SavedPhrase(text: "Original phrase")
        try library.save(original, source: "QA")
        try library.pin(original.id.uuidString)
        try library.phrases.save(phrase)
        try library.withArchiveSnapshot(includePhrases: true) { entries, phrases, loadClip in
            try writer.delete(original.id.uuidString)
            try writer.phrases.delete(phrase.id)
            try writer.save(other, source: "QA")
            guard entries.count == 1, let entry = entries.first, entry.pinned, phrases == [phrase],
                  try loadClip(entry).text == original.text, try loadClip(entry).date == entry.captured
            else { throw RelayFailure.invalid }
        }
        guard try library.history().map(\.id) == [other.id.uuidString], try library.phrases.count() == 0
        else { throw RelayFailure.invalid }
        print("PASS history export has a consistent snapshot across a concurrent deletion")

        let secret = Clip.text("password: export-qa")
        try library.save(secret, source: "QA")
        let textURL = dir.appendingPathComponent("history.txt")
        try library.exportText(to: textURL, sensitive: true, codes: true)
        let exported = try String(contentsOf: textURL, encoding: .utf8)
        guard exported.contains("Later content"), exported.contains("******"),
              !exported.contains("export-qa"), !exported.contains("Original content") else { throw RelayFailure.invalid }
        print("PASS plaintext export reads current history and masks sensitive entries")
    }

    private static func testPages(in dir: URL) throws {
        let library = try Library(dir)
        let pinned = Clip.text("keep")
        try library.save(pinned, source: "QA")
        try library.pin(pinned.id.uuidString)
        for index in 0..<30 { try library.save(.text("fixture \(index)"), source: "QA") }
        let stats = try library.usage()
        let pinnedPage = try library.historyPage(filter: .pinned)
        guard pinnedPage.count == 1, pinnedPage.rows.map(\.id) == [pinned.id.uuidString],
              stats.entries == 31, stats.historyBytes > 0, stats.jobs == 0 else { throw RelayFailure.invalid }
        let firstPage = try library.historyPage(filter: .text, index: -1)
        let lastPage = try library.historyPage(filter: .text, index: Int.max)
        guard firstPage.count == 31, firstPage.index == 0, firstPage.rows.count == 30,
              firstPage.rows.first?.id == pinned.id.uuidString,
              lastPage.count == 31, lastPage.index == 1, lastPage.rows.count == 1 else { throw RelayFailure.invalid }
        var conflict = pinned
        conflict.bytes = Data("different".utf8)
        guard (try? library.save(conflict, source: "QA")) == nil,
              try library.clip(pinned.id.uuidString).bytes == pinned.bytes else { throw RelayFailure.invalid }
        let extensionConnection = try Library(dir)
        guard let initial = try library.changedHistory(since: nil), initial.rows.count == 31,
              try library.changedHistory(since: initial.version) == nil else { throw RelayFailure.invalid }
        let snapshotConnection = try SQLiteConnection(dir.appendingPathComponent(Library.databaseFilename), readOnly: true)
        let pinnedQuery = "SELECT COUNT(*) FROM clipboard_history WHERE history_pinned=1"
        try snapshotConnection.readSnapshot {
            let version = try snapshotConnection.changeVersion()
            try extensionConnection.delete(pinned.id.uuidString)
            let countAfterDelete = try snapshotConnection.query(pinnedQuery) { sqlite3_column_int($0, 0) }.first
            guard countAfterDelete == 1,
                  try snapshotConnection.changeVersion() == version else { throw RelayFailure.invalid }
        }
        let resized = try library.historyPage(filter: .text, index: lastPage.index)
        let emptied = try library.historyPage(filter: .pinned)
        guard let updated = try library.changedHistory(since: initial.version), updated.rows.count == 30,
              !updated.rows.contains(where: { $0.id == pinned.id.uuidString }),
              try library.changedHistory(since: updated.version) == nil else { throw RelayFailure.invalid }
        guard emptied.count == 0, emptied.rows.isEmpty,
              resized.count == 30, resized.index == 0, resized.rows.count == 30,
              !resized.rows.contains(where: { $0.id == pinned.id.uuidString }) else { throw RelayFailure.invalid }
        print("PASS keyboard history snapshot and external deletion clamp the cached last page")
    }

    #if os(iOS)
    @MainActor private static func testPhoneHistoryRevision(in dir: URL) throws {
        let first = try Library(dir.appendingPathComponent("first"))
        let second = try Library(dir.appendingPathComponent("second"))
        try first.save(.text("First library"), source: "QA")
        try second.save(.text("Second library"), source: "QA")
        guard try first.changeVersion() == second.changeVersion() else { throw RelayFailure.invalid }

        let identity = try Identity(secret: Data(repeating: 36, count: 32), name: "History revision QA")
        let model = Model()
        model.transfer = Exchange(first, identity)
        model.reload()
        let revision = model.phoneRevision
        model.reload()
        guard revision > 0, model.phoneRevision == revision else { throw RelayFailure.invalid }
        model.transfer = Exchange(second, identity)
        model.reload()
        guard model.phoneRevision == revision + 1 else { throw RelayFailure.invalid }
        print("PASS iOS history refreshes after switching libraries with the same database version")
    }

    static func testAppGroup() throws {
        guard let identifier = AppGroup.identifier, !identifier.isEmpty, AppGroup.container != nil,
              let plugins = Bundle.main.builtInPlugInsURL else { throw RelayFailure.storage }
        for name in ["ClipRelayKeyboard", "ClipRelayShare"] {
            let bundle = Bundle(url: plugins.appendingPathComponent(name + ".appex"))
            guard bundle?.object(forInfoDictionaryKey: "ClipRelayAppGroup") as? String == identifier,
                  bundle?.object(forInfoDictionaryKey: LANDiscovery.serviceInfoKey) as? String == LANDiscovery.serviceType
            else { throw RelayFailure.storage }
        }
        print("PASS main app and extensions share the installed App Group and Bonjour service")
    }
    #endif

    static func testCloudConfiguration() throws {
        let suite = "ClipRelay.QA.\(UUID().uuidString)"
        guard let settings = UserDefaults(suiteName: suite) else { throw RelayFailure.storage }
        defer { settings.removePersistentDomain(forName: suite) }
        settings.set("http://invalid.example", forKey: Cloud.addressKey)
        guard try Cloud.configured(in: settings) == nil else { throw RelayFailure.invalid }

        let encoded = try Cloud.HubConfiguration(address: Cloud.defaultAddress, token: "qa-hub-token-123").encoded()
        let parsed = try Cloud.HubConfiguration.parse(encoded)
        guard parsed.address == Cloud.defaultAddress, parsed.token == "qa-hub-token-123" else {
            throw RelayFailure.invalid
        }
        do {
            _ = try Cloud.HubConfiguration.parse("invalid-config")
            throw RelayFailure.invalid
        } catch RelayFailure.invalid {}

        do {
            try Cloud.saveCredential("qa-token", at: "http://invalid.example")
        } catch RelayFailure.invalid {
            print("PASS disabled relay skips credentials and credential saves reject non-HTTPS addresses")
            return
        }
        throw RelayFailure.invalid
    }

    static func testSyncSchedule() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var desktop = SyncSchedule()
        guard !desktop.desktopSyncIsDue(at: start, canSync: true, retriesEnabled: false) else {
            throw RelayFailure.invalid
        }
        desktop.deferSync()
        guard !desktop.desktopSyncIsDue(at: start, canSync: false, retriesEnabled: true),
              desktop.desktopSyncIsDue(at: start, canSync: true, retriesEnabled: false),
              !desktop.desktopSyncIsDue(at: start.addingTimeInterval(11), canSync: true, retriesEnabled: true),
              desktop.desktopSyncIsDue(at: start.addingTimeInterval(12), canSync: true, retriesEnabled: true)
        else { throw RelayFailure.invalid }

        var phone = SyncSchedule()
        guard phone.scheduleAutomatic(), !phone.scheduleAutomatic(), !phone.takeDeferredSync()
        else { throw RelayFailure.invalid }
        phone.takeScheduledAutomatic()
        guard phone.begin(retryWhenBusy: false), phone.isRunning,
              !phone.scheduleAutomatic(), !phone.scheduleAutomatic(),
              !phone.begin(retryWhenBusy: false) else { throw RelayFailure.invalid }
        phone.finish()
        guard !phone.isRunning, phone.takeDeferredSync(), !phone.takeDeferredSync() else { throw RelayFailure.invalid }

        var overlapping = SyncSchedule()
        overlapping.deferSync()
        guard overlapping.desktopSyncIsDue(at: start, canSync: true, retriesEnabled: false),
              overlapping.begin(retryWhenBusy: false),
              !overlapping.begin(retryWhenBusy: true),
              !overlapping.desktopSyncIsDue(at: start, canSync: true, retriesEnabled: false)
        else { throw RelayFailure.invalid }
        overlapping.finish()
        guard overlapping.desktopSyncIsDue(at: start.addingTimeInterval(1), canSync: true, retriesEnabled: false),
              overlapping.begin(retryWhenBusy: false),
              !overlapping.begin(retryWhenBusy: false)
        else { throw RelayFailure.invalid }
        overlapping.finish()
        guard !overlapping.desktopSyncIsDue(at: start.addingTimeInterval(2), canSync: true, retriesEnabled: false)
        else { throw RelayFailure.invalid }
        print("PASS desktop retry timing, automatic requests coalesce before and during an active sync")
    }

    static func testSyncRequest() throws {
        let selected = try Identity(secret: Data(repeating: 51, count: 32), name: "Selected").peer
        let other = try Identity(secret: Data(repeating: 52, count: 32), name: "Other").peer
        let peers = [selected, other]
        let clip = Clip.text("Sync request")
        let result = Exchange.SyncResult()
        let offline = Exchange.SyncResult(unavailable: [selected.name])
        let failed = Exchange.SyncResult(failures: [other.name], unavailable: [selected.name])
        let delivered = Exchange.SyncResult(routes: [.relay, .lan, .cloud, .lan], received: 1)
        let routeNames = ["Cloud", "LAN", "LAN Relay"].map(ClipRelayPreferences.localized)
        guard SyncRequest.item(clip, to: selected).recipients(in: peers) == [selected],
              SyncRequest.item(clip, to: selected).recipients(in: [other]).isEmpty,
              SyncRequest.item(clip, to: nil).recipients(in: peers) == peers,
              SyncRequest.manual.recipients(in: peers) == peers,
              result.feedback(for: .automatic) == nil, offline.feedback(for: .automatic) == nil,
              offline.feedback(for: .manual) == ClipRelayPreferences.localized("Device or relay unavailable") + " · " + selected.name,
              failed.feedback(for: .manual) == ClipRelayPreferences.localized("Pending") + " · " + other.name,
              delivered.feedback(for: .manual) == "↑ 4  ↓ 1  " + routeNames.joined(separator: ", ")
        else { throw RelayFailure.invalid }
        print("PASS sync request scope and explicit feedback for unavailable recipients")
    }

    static func testAppearancePreferences() throws {
        let suite = "ClipRelay.QA.Appearance.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw RelayFailure.storage }
        defer { defaults.removePersistentDomain(forName: suite) }
        let themeKey = "ui.theme"
        guard ClipRelayPreferences.Theme.read(from: defaults) == .system else { throw RelayFailure.invalid }
        for (raw, appearance) in [("light", ClipRelayPreferences.Theme.light), ("dark", .dark),
                                  ("system", .system), ("unknown", .system)] {
            defaults.set(raw, forKey: themeKey)
            guard ClipRelayPreferences.Theme.read(from: defaults) == appearance else { throw RelayFailure.invalid }
        }
        guard ClipRelayPreferences.interfaceLocale(for: "fr-CA").identifier == Locale(identifier: "fr-CA").identifier,
              ClipRelayPreferences.match(["fr-CA"]) == "fr",
              ClipRelayPreferences.match(["zh_Hant_TW"]) == "zh-Hant",
              ClipRelayPreferences.match(["zh-CN"]) == "zh-Hans",
              ClipRelayPreferences.match(["pl-PL"]) == "en" else { throw RelayFailure.invalid }
        print("PASS stored appearance values and regional language matching")
    }

    private static func testSourceDevices(in dir: URL) throws {
        guard SourceDevice.macModel("Mac16,10", hasInternalBattery: false) == .macMini,
              SourceDevice.macModel("Mac16,8", hasInternalBattery: true) == .macBook,
              SourceDevice.mobileModel("iPad17,4") == .iPad, SourceDevice.mobileModel("iPhone18,3") == .iPhone,
              let local = SourceDevice.current else { throw RelayFailure.invalid }
        let library = try Library(dir)
        let capture = Clip.text("Locally captured device")
        try library.saveCopies([capture], source: "QA")
        var remote = Clip.text("Received with source metadata")
        remote.sourceDevice = local == .iPad ? SourceDevice.macMini.rawValue : SourceDevice.iPad.rawValue
        try library.receive(remote, source: "Renamed peer")
        let legacy = Clip.text("Received without source metadata")
        try library.receive(legacy, source: "MacBook")
        let oldLocal = Clip.text("Local history from before source metadata")
        _ = try library.importArchive([(oldLocal, "Local", false)])
        do {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            guard sqlite3_open_v2(dir.appendingPathComponent(Library.databaseFilename).path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
                  sqlite3_exec(db, """
                      UPDATE clips SET received=0, source_device='\(local.rawValue)' WHERE id='\(oldLocal.id.uuidString)';
                      PRAGMA user_version=8;
                      """, nil, nil, nil) == SQLITE_OK
            else { throw RelayFailure.storage }
        }
        let migrated = try Library(dir)
        let rows = try migrated.history()
        guard rows.first(where: { $0.id == capture.id.uuidString })?.sourceDevice == local,
              rows.first(where: { $0.id == legacy.id.uuidString })?.sourceDevice == nil,
              let oldRow = rows.first(where: { $0.id == oldLocal.id.uuidString }),
              oldRow.sourceDevice == nil,
              try migrated.clip(oldLocal.id.uuidString).sourceDevice == nil,
              rows.first(where: { $0.id == remote.id.uuidString })?.sourceDevice?.rawValue == remote.sourceDevice,
              try migrated.hubClip(remote.id).sourceDevice == remote.sourceDevice else { throw RelayFailure.invalid }
        let copied = try migrated.saveCopies([Clip.text(oldLocal.name)], source: "QA")
        guard copied == [oldLocal.id.uuidString],
              try migrated.clip(oldLocal.id.uuidString).sourceDevice == local.rawValue else { throw RelayFailure.invalid }
        print("PASS source device persistence and removal of inferred legacy metadata")

        let hub = try Identity(secret: Data(repeating: 29, count: 32), name: "MacBook").peer
        try migrated.devices.pair(hub)
        let firstCapture = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970) - 120)
        var original = Clip.text("Cached history without source metadata")
        original.date = firstCapture
        let entry = HubHistoryEntry(id: original.id, pinned: true, expires: nil)
        try migrated.cacheHubClip(original, entry: entry, from: hub)
        var replay = original
        replay.sourceDevice = SourceDevice.macBook.rawValue
        try migrated.cacheHubClip(replay, entry: entry, from: hub)
        guard let cached = try migrated.history().first(where: { $0.id == original.id.uuidString }),
              cached.fromHub, cached.received == true, cached.source == hub.name, cached.pinned,
              cached.date == firstCapture, cached.sourceDevice == nil,
              try migrated.clip(original.id.uuidString).sourceDevice == nil else { throw RelayFailure.invalid }
        print("PASS hub cache preserves capture metadata and the recorded source on repeated fetches")
    }

    private static func testOldLibraryMigration(in dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let old = Clip.text("Pinned text from the original database")
        do {
            let database = try SQLiteConnection(dir.appendingPathComponent(Library.databaseFilename), readOnly: false)
            try database.run("""
                CREATE TABLE clips(id TEXT PRIMARY KEY, name TEXT, kind TEXT, source TEXT,
                                   pinned INTEGER DEFAULT 0, data BLOB NOT NULL)
                """)
            try database.run("INSERT INTO clips VALUES(?,?,?,?,1,?)",
                             [.text(old.id.uuidString), .text(old.name), .text(old.kind), .text("Legacy"), .bytes(try Codec.pack(old))])
        }
        for _ in 0..<2 {
            let library = try Library(dir)
            let history = try library.history()
            guard history.count == 1, let row = history.first,
                  row.id == old.id.uuidString, row.name == old.name, row.pinned,
                  row.source == "Legacy", row.sourceDevice == nil,
                  try library.clip(row.id).bytes == old.bytes,
                  try library.phrases.list().map(\.text) == [old.name] else { throw RelayFailure.invalid }
        }
        print("PASS original database migrates clip and phrase once without assigning an unrecorded source")
    }

    private static func testExpiryCleanup(in dir: URL) throws {
        let library = try Library(dir)
        let hub = try Identity(secret: Data(repeating: 25, count: 32), name: "History hub").peer
        try library.devices.pair(hub)
        let pending = Clip.text("Expired queued copy")
        let cached = Clip.text("Expired cached copy")
        let future = Clip.text("Expired queued copy")
        try library.save(pending, source: "QA", mode: .sendToPeers)
        try library.setExpiry(pending.id.uuidString, after: 0, now: .distantPast)
        try library.cacheHubClip(cached, entry: HubHistoryEntry(id: cached.id, pinned: true, expires: .distantPast), from: hub)
        // A newer local record can share the content of an expired row.
        try library.save(future, source: "QA")
        let receipt = TerminalReceipt(id: UUID(), clip: cached.id, digest: "qa")
        try library.deliveries.enqueueReceipt(receipt, to: hub, wire: Data([1, 2, 3]))
        let fixture = try SQLiteConnection(library.databaseURL, readOnly: false)
        try fixture.run("""
            CREATE TRIGGER reject_expiry_cleanup BEFORE DELETE ON share_send
            BEGIN SELECT RAISE(ABORT, 'test rejection'); END
            """)
        func cachedIDs() throws -> [String] {
            try fixture.query("SELECT id FROM hub_history") { SQLiteColumn.text($0, 0) }
        }
        let stored = Set([pending.id, cached.id, future.id].map(\.uuidString))
        do {
            try library.purgeExpired()
            throw RelayFailure.invalid
        } catch RelayFailure.storage {
            guard try library.existingHistoryIDs() == stored,
                  try cachedIDs() == [cached.id.uuidString],
                  try library.deliveries.sharedSends(hub) == [pending.id.uuidString] else { throw RelayFailure.invalid }
        }
        try fixture.run("DROP TRIGGER reject_expiry_cleanup")
        try library.purgeExpired()
        guard try library.existingHistoryIDs() == [future.id.uuidString], try cachedIDs().isEmpty,
              try library.deliveries.sharedSends(hub).isEmpty,
              try library.deliveries.terminalReceipts(to: hub).map(\.id) == [receipt.id.uuidString]
        else { throw RelayFailure.invalid }
        print("PASS expiry cleanup rolls back on failure and preserves unexpired copies and outgoing receipts")
    }

    private static func testLibraryRollback(in dir: URL) throws {
        let writer = try Library(dir)
        let reader = try Library(dir)
        let valid = Clip.text("Valid copy in a batch")
        let invalid = Clip.text("")
        do {
            try writer.saveCopies([valid, invalid], source: "QA")
            throw RelayFailure.storage
        } catch RelayFailure.invalid {
            guard try reader.history().isEmpty else { throw RelayFailure.storage }
        }
        try writer.saveCopies([valid], source: "QA")
        guard try reader.history().map(\.id) == [valid.id.uuidString] else { throw RelayFailure.storage }
        print("PASS failed copy batch rolls back and the next transaction commits")

        let sender = try Identity(secret: Data(repeating: 21, count: 32), name: "Sender")
        let first = try Identity(secret: Data(repeating: 22, count: 32), name: "First").peer
        let second = try Identity(secret: Data(repeating: 23, count: 32), name: "Second").peer
        let unpaired = Clip.text("Copy after removing the last peer")
        try writer.devices.pair(first)
        guard try writer.devices.hasPeers() else { throw RelayFailure.invalid }
        try reader.unpair(first)
        do {
            try writer.saveCopies([unpaired], source: "Share", mode: .sendToPeersOrFail)
            throw RelayFailure.invalid
        } catch RelayFailure.unauthorized {
            guard try !reader.existingHistoryIDs().contains(unpaired.id.uuidString),
                  try reader.usage().jobs == 0 else { throw RelayFailure.invalid }
        }
        try writer.saveCopies([unpaired], source: "QA", mode: .sendToPeers)
        guard try reader.existingHistoryIDs().contains(unpaired.id.uuidString),
              try reader.usage().jobs == 0 else { throw RelayFailure.invalid }
        try writer.delete(unpaired.id.uuidString)
        print("PASS explicit sharing requires an available recipient and automatic capture still saves offline")

        try writer.devices.pair(first)
        try writer.devices.pair(second)
        let target = Clip.text("Targeted delivery in a batch")
        let targetID = target.id.uuidString
        let fixture = try SQLiteConnection(dir.appendingPathComponent(Library.databaseFilename), readOnly: false)
        try fixture.run("""
            CREATE TRIGGER reject_second_delivery BEFORE INSERT ON pending
            WHEN EXISTS(SELECT 1 FROM pending)
            BEGIN SELECT RAISE(ABORT, 'test rejection'); END
            """)
        do {
            try writer.queueTargeted(target, source: "QA", from: sender, to: [first, second])
            throw RelayFailure.invalid
        } catch RelayFailure.storage {
            guard try !reader.history().contains(where: { $0.id == targetID }),
                  try reader.deliveries.deliveryStates(targetID).isEmpty else { throw RelayFailure.invalid }
        }
        try fixture.run("DROP TRIGGER reject_second_delivery")
        try writer.queueTargeted(target, source: "QA", from: sender, to: [first, second])
        guard try reader.deliveries.deliveryStates(targetID) == [first.id: .pending, second.id: .pending],
              try writer.deliveries.claimPending(targetID, to: first) != nil,
              try !writer.deliveries.cancelPendingDelivery(targetID, to: first) else { throw RelayFailure.invalid }
        writer.deliveries.releasePending(targetID, to: first)
        guard try writer.deliveries.cancelPendingDelivery(targetID, to: first),
              try reader.deliveries.deliveryStates(targetID) == [second.id: .pending] else { throw RelayFailure.invalid }
        print("PASS targeted history and queue roll back together, and an active send cannot be cancelled")

        let shared = Clip.text("Shared copy to prepare")
        let sharedID = shared.id.uuidString
        try writer.saveCopies([shared], source: "Share", mode: .sendToPeersOrFail)
        try fixture.run("""
            CREATE TRIGGER reject_shared_completion BEFORE DELETE ON share_send
            BEGIN SELECT RAISE(ABORT, 'test rejection'); END
            """)
        do {
            _ = try writer.deliveries.prepareSharedCopy(sharedID, from: sender, to: first)
            throw RelayFailure.invalid
        } catch RelayFailure.storage {
            guard try reader.deliveries.pending(sharedID, peer: first) == nil,
                  try reader.deliveries.sharedSends(first) == [sharedID] else { throw RelayFailure.invalid }
        }
        try fixture.run("DROP TRIGGER reject_shared_completion")
        guard try writer.deliveries.prepareSharedCopy(sharedID, from: sender, to: first),
              try reader.deliveries.pending(sharedID, peer: first) != nil,
              try reader.deliveries.sharedSends(first).isEmpty,
              try reader.deliveries.sharedSends(second) == [sharedID] else { throw RelayFailure.invalid }
        try writer.delete(sharedID)
        print("PASS preparing a shared copy moves just that recipient's queue entry and rolls back on failure")

        let hub = try Identity(secret: Data(repeating: 24, count: 32), name: "Hub").peer
        let member = try Identity(secret: Data(repeating: 25, count: 32), name: "Member").peer
        try writer.devices.pair(hub)
        try writer.devices.setDirectoryTrust(true, for: hub.id)
        let initial = MemberDirectory(nonce: UUID(), revision: 1, members: [sender.peer, member])
        try writer.devices.applyDirectory(initial, from: hub, selfID: sender.peer.id)
        try writer.queueTargeted(target, source: "QA", from: sender, to: [member])
        let update = MemberDirectory(nonce: UUID(), revision: 2, members: [sender.peer])
        try fixture.run("""
            CREATE TRIGGER reject_job_prune BEFORE DELETE ON pending
            BEGIN SELECT RAISE(ABORT, 'test rejection'); END
            """)
        do {
            try writer.devices.applyDirectory(update, from: hub, selfID: sender.peer.id)
            throw RelayFailure.invalid
        } catch RelayFailure.storage {
            guard try reader.devices.peers().contains(member),
                  try reader.deliveries.deliveryStates(targetID)[member.id] == .pending else { throw RelayFailure.invalid }
        }
        try fixture.run("DROP TRIGGER reject_job_prune")
        try writer.devices.applyDirectory(update, from: hub, selfID: sender.peer.id)
        guard try !reader.devices.peers().contains(member),
              try reader.deliveries.deliveryStates(targetID)[member.id] == nil,
              try reader.deliveries.deliveryStates(targetID)[second.id] == .pending else { throw RelayFailure.invalid }
        print("PASS directory changes and job pruning commit or roll back together")
    }

    private static func testHistoryCapacity(in dir: URL) throws {
        let library = try Library(dir)
        let hub = try Identity(secret: Data(repeating: 63, count: 32), name: "Capacity hub").peer
        try library.devices.pair(hub)
        let fixture = try SQLiteConnection(dir.appendingPathComponent(Library.databaseFilename), readOnly: false)
        try fixture.write {
            for index in 0..<18 {
                let id = "capacity-\(index)"
                let cached = index >= 16
                try fixture.run("""
                    INSERT INTO clips(id,name,kind,source,pinned,data,content_key,captured)
                    VALUES(?,?,'File','QA',CAST(? AS INTEGER),zeroblob(CAST(? AS INTEGER)),?,unixepoch())
                    """, [.text(id), .text(id), .text(index == 1 || index == 2 || cached ? "0" : "1"),
                          .text(cached ? "6000000" : "10000000"), .text(id)])
                if cached {
                    try fixture.run("INSERT INTO hub_history VALUES(?,?,0)", [.text(hub.id), .text(id)])
                }
            }
            try fixture.run("INSERT INTO share_send VALUES(?,?)", [.text("capacity-1"), .text(hub.id)])
        }
        let newCopy = Clip.text("Keep this new copy")
        try library.saveCopies([newCopy], source: "QA")
        let ids = try library.existingHistoryIDs()
        let usage = try library.usage()
        guard !ids.contains("capacity-2"),
              ["capacity-0", "capacity-1", "capacity-16", "capacity-17", newCopy.id.uuidString].allSatisfy(ids.contains),
              usage.historyBytes > 162_000_000, usage.historyBytes < 163_000_000,
              try library.deliveries.sharedSends(hub).contains("capacity-1")
        else { throw RelayFailure.invalid }

        var phrase = SavedPhrase()
        phrase.text = "Archive phrase should roll back"
        do {
            _ = try library.importArchive([(Clip.text("Archive clip should roll back"), "QA", false)], phrases: [phrase])
            throw RelayFailure.invalid
        } catch RelayFailure.storage {
            guard try library.existingHistoryIDs() == ids,
                  try library.phrases.count() == 0,
                  try library.usage().historyBytes == usage.historyBytes else { throw RelayFailure.invalid }
        }
        print("PASS history capacity protects pinned, queued, and cached clips and rolls back oversized archives")
    }

    private static func testPhraseStore(in dir: URL) throws {
        let writer = try Library(dir)
        let reader = try Library(dir)
        let fixture = try SQLiteConnection(dir.appendingPathComponent(Library.databaseFilename), readOnly: false)
        try fixture.run("""
            WITH RECURSIVE slots(rank) AS (
                SELECT 1 UNION ALL SELECT rank + 1 FROM slots WHERE rank < 1000
            )
            INSERT INTO phrases(id,body,code,folder,rank)
            SELECT printf('00000000-0000-0000-0000-%012x', rank), 'Phrase ' || rank, '', '', rank FROM slots
            """)
        let last = try reader.phrases.page(index: Int.max, pageSize: 30)
        guard last.count == 1000, last.index == 33, last.rows.count == 10,
              var edited = last.rows.last else { throw RelayFailure.invalid }
        do {
            try writer.phrases.save(SavedPhrase(text: "No remaining slot"))
            throw RelayFailure.invalid
        } catch RelayFailure.storage {}
        edited.text = "Edited at capacity"
        edited.code = "cap"
        try writer.phrases.save(edited)
        try writer.phrases.moveToFirst(edited.id)
        guard try reader.phrases.list().first == edited, try reader.phrases.list(code: "cap") == [edited],
              try writer.importArchive([], phrases: [edited]) == 0 else { throw RelayFailure.invalid }
        try writer.phrases.delete(edited.id)
        let updated = try reader.phrases.page(index: last.index, pageSize: 30)
        guard updated.count == 999, updated.index == 33, updated.rows.count == 9 else { throw RelayFailure.invalid }
        print("PASS phrase page snapshots, capacity, editing, ordering and archive replay")
    }

    private static func testPrivateRecopy(in dir: URL) throws {
        let library = try Library(dir.appendingPathComponent("source"))
        let receiver = try Identity(secret: Data(repeating: 23, count: 32), name: "Receiver").peer
        try library.devices.pair(receiver)
        let timestamp = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970))
        var shared = Clip.text("Previously shared text")
        shared.date = timestamp
        try library.saveCopies([shared], source: "Shared source", mode: .sendToPeers)
        let sharedHistory = try library.hubHistory()
        guard sharedHistory.map(\.id) == [shared.id] else { throw RelayFailure.invalid }

        var local = Clip.text("Previously shared text")
        local.date = timestamp.addingTimeInterval(1)
        let saved = try library.saveCopies([local], source: "Private source", mode: .privateToDevice)
        let visible = try library.history()
        guard saved == [local.id.uuidString], visible.map(\.id) == [local.id.uuidString],
              visible.first?.source == "Private source", visible.first?.date == local.date,
              try library.hubHistory() == sharedHistory,
              try library.hubClip(shared.id).date == timestamp,
              (try? library.hubClip(local.id)) == nil,
              try library.deliveries.sharedSends(receiver) == [shared.id.uuidString] else {
            print("FAIL a private recopy changed the published copy or was eligible for delivery")
            throw RelayFailure.invalid
        }

        var recopy = Clip.text("Previously shared text")
        recopy.date = timestamp.addingTimeInterval(2)
        guard try library.saveCopies([recopy], source: "Second private source", mode: .privateToDevice)
                == [local.id.uuidString],
              try library.hubHistory() == sharedHistory else { throw RelayFailure.invalid }

        let backup = dir.appendingPathComponent("private-copy.clipnote")
        try ClipArchive.export(library, password: "private-copy-QA", to: backup)
        let archive = try ClipArchive.read(backup, password: "private-copy-QA")
        let restored = try Library(dir.appendingPathComponent("restored"))
        guard try archive.restore(into: restored) == 1,
              try restored.history().map(\.id) == [local.id.uuidString],
              try restored.hubHistory().isEmpty,
              (try? restored.hubClip(local.id)) == nil else {
            print("FAIL archive restore published the private copy")
            throw RelayFailure.invalid
        }
        print("PASS a private recopy preserves the shared copy, stays off the queue and remains private after restore")
    }

    private static func testHistoryDuplicates(in dir: URL) throws {
        let library = try Library(dir)
        let device = try Identity(secret: Data(repeating: 42, count: 32), name: "Mac")
        var original = Clip.text("Same content")
        original.date = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970))
        var newer = Clip(name: "Same content", type: "public.rtf", bytes: Data(#"{\rtf1 Same content}"#.utf8), plain: original.text)
        newer.date = original.date.addingTimeInterval(1)
        try library.saveCopies([original], source: "Notes")
        try library.pin(original.id.uuidString)
        try library.receive(newer, source: device.peer.name)
        try library.receive(original, source: "Old retry")
        let reopened = try Library(dir)
        let visible = try reopened.history()
        guard visible.count == 1, visible.first?.id == newer.id.uuidString,
              visible.first?.source == device.peer.name, visible.first?.pinned == true,
              try reopened.historyPage(filter: .text).rows.isEmpty else {
            print("FAIL duplicate clipboard content should show only the latest source")
            throw RelayFailure.invalid
        }
        var recopy = Clip.text("Same content")
        recopy.date = newer.date.addingTimeInterval(1)
        try reopened.saveCopies([recopy], source: "Safari")
        guard let row = try library.history().first, row.source == "Safari", row.pinned,
              try library.history().count == 1, try library.hubHistory().first?.captured == recopy.date,
              try library.withArchiveSnapshot({ entries, _, _ in entries.first?.captured }) == recopy.date, try library.usage().entries == 1 else {
            print("FAIL recopy should update the source and timestamp in history and exports")
            throw RelayFailure.invalid
        }
        try reopened.pin(row.id)
        guard try library.historyPage(filter: .pinned).rows.isEmpty else { throw RelayFailure.invalid }
        try reopened.delete(row.id)
        guard try library.history().isEmpty else { throw RelayFailure.invalid }
        let copiedAfterDeletion = Clip.text("Same content")
        try reopened.saveCopies([copiedAfterDeletion], source: "Safari")
        let restored = try library.history()
        guard restored.count == 1, restored.first?.id == copiedAfterDeletion.id.uuidString else { throw RelayFailure.invalid }
        print("PASS clipboard history deduplicates content, preserves pinning and accepts a new copy after deletion")

        let id = copiedAfterDeletion.id.uuidString
        var replay = copiedAfterDeletion
        replay.name = "A different name for the same payload"
        guard try library.importArchive([(replay, "Archive", true)]) == 0,
              try library.clip(id).name == copiedAfterDeletion.name else { throw RelayFailure.invalid }
        let invalidBatchEntry = Clip.text("Should roll back if the next archive entry conflicts")
        var conflict = replay
        conflict.bytes = Data("Different payload with the same ID".utf8)
        try library.devices.pair(device.peer)
        let phrase = SavedPhrase(text: "Roll back this phrase with the backup")
        do {
            try library.receive(conflict, source: device.peer.name)
            throw RelayFailure.storage
        } catch RelayFailure.invalid {
            guard try library.clip(id).bytes == copiedAfterDeletion.bytes else { throw RelayFailure.storage }
        }
        do {
            _ = try library.importArchive([(invalidBatchEntry, "Archive", false), (conflict, "Archive", false)],
                                          phrases: [phrase])
            throw RelayFailure.storage
        } catch RelayFailure.invalid {
            guard try !library.existingHistoryIDs().contains(invalidBatchEntry.id.uuidString),
                  try library.clip(id).bytes == copiedAfterDeletion.bytes, try library.phrases.count() == 0,
                  try library.deliveries.sharedSends(device.peer).isEmpty else { throw RelayFailure.storage }
        }

        let now = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970))
        try library.setExpiry(id, after: 120, now: now)
        let richCopy = Clip(name: "Same content", type: "public.rtf",
                            bytes: Data(#"{\rtf1 Same content}"#.utf8), plain: copiedAfterDeletion.text)
        try library.saveCopies([richCopy], source: "Notes")
        let remoteCopy = Clip.text("Same content")
        try library.receive(remoteCopy, source: device.peer.name)
        let connection = try SQLiteConnection(dir.appendingPathComponent(Library.databaseFilename), readOnly: true)
        let inherited = try connection.query("SELECT expires,expiry_seconds FROM clips WHERE id IN (?,?)",
                                             [.text(richCopy.id.uuidString), .text(remoteCopy.id.uuidString)]) {
            (sqlite3_column_double($0, 0), sqlite3_column_double($0, 1))
        }
        guard inherited.count == 2, inherited.allSatisfy({ $0 == (now.timeIntervalSince1970 + 120, 120) })
        else { throw RelayFailure.invalid }
        print("PASS archive replays preserve the original payload and duplicate copies inherit expiry")

        let matchingIDs = Set([id, richCopy.id.uuidString, remoteCopy.id.uuidString])
        try library.setPinned([id, richCopy.id.uuidString])
        try library.setBurn(remoteCopy.id.uuidString, true)
        let protected = try connection.query("SELECT id FROM clips WHERE pinned=1 AND burn=1") { SQLiteColumn.text($0, 0) }
        guard Set(protected) == matchingIDs else { throw RelayFailure.invalid }

        do {
            try library.useClip(id) { _ in throw RelayFailure.unavailable }
            throw RelayFailure.invalid
        } catch RelayFailure.unavailable {}
        guard try library.existingHistoryIDs() == matchingIDs else { throw RelayFailure.invalid }
        try library.useClip(id) { _ in }
        guard try library.existingHistoryIDs().isEmpty else { throw RelayFailure.invalid }
        print("PASS pin and burn affect all formats of the same content, and a failed copy preserves them")
    }
    #if os(macOS)
    @MainActor private static func testListenerRecovery(_ exchange: Exchange, occupiedPort: UInt16, visiblePeer: Peer) async throws {
        let model = Model()
        model.transfer = exchange
        model.startNetworking(port: occupiedPort)
        for _ in 0..<100 where model.listenerIssue == nil { try await Task.sleep(for: .milliseconds(30)) }
        guard model.listenerIssue != nil, !exchange.hasListener else {
            print("FAIL listener recovery fixture did not observe the occupied-port error")
            throw RelayFailure.invalid
        }
        let clip = Clip.text("Available offline")
        try model.save([clip])
        model.reload()
        guard model.macHistoryRows.first?.id == clip.id.uuidString else { throw RelayFailure.invalid }
        model.startNetworking(port: 48243)
        guard try !exchange.start(port: occupiedPort) else { throw RelayFailure.invalid }
        for _ in 0..<100 where exchange.listeningPort != 48243 { try await Task.sleep(for: .milliseconds(30)) }
        guard try !exchange.start(port: occupiedPort), exchange.listeningPort == 48243, model.listenerIssue == nil else {
            print("FAIL listener recovery fixture did not keep the active port across repeated starts")
            throw RelayFailure.invalid
        }
        print("PASS listener failure preserves local history, retry restores listening, and repeated starts preserve the active port")

        exchange.discovery.stop()
        model.startNetworking(port: occupiedPort, refreshingDiscovery: true)
        for _ in 0..<100 where !exchange.discovery.services.contains(visiblePeer.service) {
            try await Task.sleep(for: .milliseconds(30))
        }
        guard exchange.listeningPort == 48243, model.listenerIssue == nil,
              exchange.discovery.services.contains(visiblePeer.service) else { throw RelayFailure.invalid }
        print("PASS refreshing discovery finds live peers without restarting the listener")
    }

    @MainActor static func testForwarding(in dir: URL) async throws {
        func device(_ name: String, forwarding: Bool = false) throws -> Exchange {
            let key = Curve25519.KeyAgreement.PrivateKey().rawRepresentation
            return Exchange(try Library(dir.appendingPathComponent(name)), try Identity(secret: key, name: name),
                            forwardingAllowed: { forwarding }, directoryAllowed: { forwarding })
        }
        let sender = try device("Sender")
        let destination = try device("Destination")
        let foreground = try device("Foreground discovery")
        let observer = try device("Foreground observer")
        try await testForegroundDiscovery(from: foreground, observedBy: observer)
        let hub = try device("Hub", forwarding: true)
        let disabled = try device("Disabled")
        let now = Date.now
        let invitation = try PairingCard(sender.me.peer, now: now)
        let card = try invitation.code()
        let imported = try PairingCard.parse(card, now: now)
        let request = try PairingRequest(from: destination.me, card: imported)
        let verified = try PairingRequest.parse(request.code())
        let receipt = try verified.approve(at: sender.me, card: invitation)
        let alternate = try PairingRequest(from: destination.me, card: imported)
        guard try verified.verify(at: sender.me, card: invitation) == destination.me.peer,
              try request.accept(receipt, at: destination.me, card: imported) == sender.me.peer,
              (try? alternate.accept(receipt, at: destination.me, card: imported)) == nil,
              (try? verified.verify(at: sender.me, card: PairingCard(sender.me.peer))) == nil,
              (try? PairingCard.parse(card, now: now.addingTimeInterval(121))) == nil else { throw RelayFailure.invalid }
        try hub.library.devices.pair(sender.me.peer)
        try hub.library.devices.pair(destination.me.peer)
        try disabled.library.devices.pair(sender.me.peer)
        try disabled.library.devices.pair(destination.me.peer)
        try destination.library.devices.pair(sender.me.peer)
        try destination.library.devices.pair(hub.me.peer)
        try hub.start(port: 48233)
        try destination.start(port: 48234)
        try disabled.start(port: 48235)
        try await Task.sleep(nanoseconds: 350_000_000)
        try await testListenerRecovery(device("Listener recovery"), occupiedPort: 48233, visiblePeer: hub.me.peer)
        let lanCard = try PairingCard(hub.me.peer, addresses: ["127.0.0.1:48233"])
        hub.offerPairing(lanCard)
        let lanAddress = NWEndpoint.hostPort(host: "127.0.0.1", port: 48233)
        let offered = try await disabled.pairingMessage("invite", service: hub.me.peer.service, at: lanAddress)
        print("QA received invitation")
        let lanInvite = try PairingCard.parse(offered)
        let pin = lanCard.shortCode
        let wrongPin = pin == "000000" ? "000001" : "000000"
        let lookup = try device("Delayed discovery")
        async let discoveredInvitation = lookup.findPairing(pin)
        try await Task.sleep(for: .seconds(1))
        lookup.discovery.start()
        guard try await discoveredInvitation.challenge == lanCard.challenge else { throw RelayFailure.invalid }
        print("QA found the six-digit invitation after Bonjour became available")
        let found = try await sender.findPairing(pin, address: "127.0.0.1:48233")
        guard PairingCard.isShortCode(pin), found.challenge == lanInvite.challenge,
              (try? await sender.findPairing(wrongPin, address: "127.0.0.1:48233")) == nil,
              !PairingCard.isShortCode("12345"), !PairingCard.isShortCode("１２３４５６") else {
            throw RelayFailure.invalid
        }
        let lanRequest = try PairingRequest(from: disabled.me, card: lanInvite)
        let lanCode = try lanRequest.code()
        // The sender has no browser, as on a network that blocks Bonjour.
        let pending = try await sender.sendPairingRequest(lanCode, card: lanInvite)
        guard imported.addresses == nil, pending.code == "pending", pending.address == "127.0.0.1:48233",
              hub.pendingPairing() == disabled.me.peer,
              try !hub.library.devices.peers().contains(disabled.me.peer) else { throw RelayFailure.invalid }
        let copiedApproval = try hub.approvePairing(disabled.me.peer, requestCode: lanCode)
        print("QA approved request")
        let lanReceipt = try await sender.sendPairingRequest(lanCode, card: lanInvite)
        let pairedHub = try lanRequest.accept(lanReceipt.code, at: disabled.me, card: lanInvite)
        try disabled.library.devices.pair(pairedHub, address: lanReceipt.address)
        guard lanReceipt.code == copiedApproval,
              pairedHub == hub.me.peer,
              try disabled.library.devices.lanAddress(pairedHub) == "127.0.0.1:48233",
              try hub.library.devices.peers().contains(disabled.me.peer) else { throw RelayFailure.invalid }
        print("QA verified receipt")
        var receivedEvents: [Exchange.Event] = []
        var sentEvents: [Exchange.Event] = []
        hub.onEvent = { receivedEvents.append($0) }
        disabled.onEvent = { sentEvents.append($0) }
        let intended = Clip.text("Manual synchronization item")
        let waiting = Clip.text("Unrelated automatic backlog")
        try disabled.library.save(waiting, source: "QA", mode: .sendToPeers)
        try disabled.queue(intended, to: [pairedHub])
        let pausedExchange = Exchange(disabled.library, disabled.me, transferAllowed: { false })
        let paused = try await pausedExchange.synchronize([pairedHub], sending: intended.id, cloud: nil, lanPull: .none)
        let pausedPull = try await pausedExchange.synchronize([], sending: nil, cloud: nil, lanPull: .beforeDelivery)
        guard paused == nil, pausedPull == nil,
              try disabled.library.deliveries.deliveryStates(intended.id.uuidString)[pairedHub.id] == .pending,
              (try? hub.library.clip(intended.id.uuidString)) == nil else { throw RelayFailure.invalid }
        let sent = try await disabled.synchronize([pairedHub], sending: intended.id, cloud: nil, lanPull: .none)
        guard sent?.routes == [.lan], sent?.failures.isEmpty == true,
              try hub.library.clip(intended.id.uuidString).text == intended.text,
              (try? hub.library.clip(waiting.id.uuidString)) == nil else { throw RelayFailure.invalid }
        let received = Exchange.Event.received(route: .lan, clipID: intended.id.uuidString)
        let eventDeadline = ContinuousClock.now + .seconds(2)
        while receivedEvents.isEmpty || sentEvents.isEmpty {
            guard ContinuousClock.now < eventDeadline else { throw RelayFailure.unavailable }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard receivedEvents == [received], sentEvents == [.sent(.lan)] else { throw RelayFailure.invalid }
        disabled.onEvent = nil
        let backlog = try await disabled.synchronize(
            [pairedHub], sending: nil, cloud: nil, lanPull: .none
        )
        guard backlog?.routes == [.lan], backlog?.failures.isEmpty == true,
              try hub.library.clip(waiting.id.uuidString).text == waiting.text else { throw RelayFailure.invalid }
        try hub.library.deleteClips([intended.id.uuidString, waiting.id.uuidString])
        print("PASS synchronization preserves pause, targeted delivery, and separate backlog delivery")

        let pullClient = try device("Pull client")
        try pullClient.library.devices.pair(hub.me.peer, address: "127.0.0.1:48233")
        guard (try? await pullClient.pullLAN(from: hub.me.peer)) == nil else { throw RelayFailure.invalid }
        try hub.library.devices.pair(pullClient.me.peer)
        let outgoing = Clip.text("Queued clipboard item")
        try hub.library.save(outgoing, source: "QA", mode: .sendToPeers)
        let localOnly = Clip.text("Local clipboard history")
        try hub.library.save(localOnly, source: "QA")
        let pulled = try await pullClient.pullLAN(from: hub.me.peer)
        let remaining = try await pullClient.pullLAN(from: hub.me.peer)
        guard pulled == 1, remaining == 0, try pullClient.library.history().map(\.id) == [outgoing.id.uuidString],
              try hub.library.deliveries.pendingIDs(pullClient.me.peer).isEmpty,
              try hub.library.deliveries.sharedSends(pullClient.me.peer).isEmpty else { throw RelayFailure.invalid }
        try hub.library.unpair(pullClient.me.peer)
        try hub.library.delete(outgoing.id.uuidString)
        try hub.library.delete(localOnly.id.uuidString)
        try hub.library.unpair(disabled.me.peer)
        let manualCard = try PairingCard(hub.me.peer)
        hub.offerPairing(manualCard)
        let manualRequest = try PairingRequest(from: disabled.me, card: manualCard)
        let manualCode = try manualRequest.code()
        let manualReceipt = try hub.approvePairing(disabled.me.peer, requestCode: manualCode)
        guard try manualRequest.accept(manualReceipt, at: disabled.me, card: manualCard) == hub.me.peer,
              try hub.library.devices.peers().contains(disabled.me.peer) else { throw RelayFailure.invalid }
        hub.offerPairing(nil)
        try hub.library.unpair(disabled.me.peer)
        try disabled.library.unpair(hub.me.peer)
        var autoPairedPeer: Peer?
        let previousHubEvent = hub.onEvent
        hub.onEvent = {
            if case .paired(let peer) = $0 { autoPairedPeer = peer }
            previousHubEvent?($0)
        }
        let broadcastCard = try PairingCard(hub.me.peer, addresses: ["127.0.0.1:48233"])
        hub.offerPairing(broadcastCard, autoApprove: true)
        let broadcastRequest = try PairingRequest(from: disabled.me, card: broadcastCard)
        let broadcastReply = try await disabled.sendPairingRequest(try broadcastRequest.code(), card: broadcastCard)
        let autoPairedHub = try broadcastRequest.accept(broadcastReply.code, at: disabled.me, card: broadcastCard)
        let pairEventDeadline = ContinuousClock.now + .seconds(2)
        while autoPairedPeer == nil {
            guard ContinuousClock.now < pairEventDeadline else { throw RelayFailure.unavailable }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard autoPairedHub == hub.me.peer,
              autoPairedPeer == disabled.me.peer,
              try hub.library.devices.peers().contains(disabled.me.peer) else { throw RelayFailure.invalid }
        hub.onEvent = previousHubEvent
        try hub.library.unpair(disabled.me.peer)
        print("PASS broadcast pairing auto-approves on accept and emits paired event")
        let clip = Clip(name: "10 MB across hub.bin", type: "public.data", bytes: Data(repeating: 73, count: Clip.limit))
        let id = clip.id.uuidString
        let wire = try Envelope.seal(Codec.pack(clip), from: sender.me, to: destination.me.peer)
        let denied = await (try? sender.sendRelay(wire, id: id, via: disabled.me.peer, at: .hostPort(host: "127.0.0.1", port: 48235)))
        guard denied == nil, try disabled.library.deliveries.forwards(to: destination.me.peer).isEmpty else { throw RelayFailure.invalid }
        try await sender.sendRelay(wire, id: id, via: hub.me.peer, at: .hostPort(host: "127.0.0.1", port: 48233))
        let forwardEventDeadline = ContinuousClock.now + .seconds(2)
        while !receivedEvents.contains(.deliveryChanged) {
            guard ContinuousClock.now < forwardEventDeadline else { throw RelayFailure.unavailable }
            try await Task.sleep(for: .milliseconds(10))
        }
        hub.onEvent = nil
        print("PASS transfer events report sent, received, and delivery changes on the main actor")
        print("QA accepted forwarding job")
        let persisted = try Library(hub.library.root)
        guard try persisted.deliveries.forwards(to: destination.me.peer).first?.id == id, try persisted.history().isEmpty,
              try destination.library.history().isEmpty else { throw RelayFailure.invalid }
        guard try await hub.flushForwarded(to: destination.me.peer, cloud: nil, address: .hostPort(host: "127.0.0.1", port: 48234)) == [.lan],
              try destination.library.clip(id).bytes == clip.bytes,
              try persisted.deliveries.forwards(to: destination.me.peer).isEmpty,
              try destination.library.deliveries.terminalReceipts(to: sender.me.peer).isEmpty else { throw RelayFailure.invalid }
        try sender.library.devices.pair(hub.me.peer, address: "127.0.0.1:48233")
        try sender.library.devices.pair(destination.me.peer)
        try await testInterruptedDelivery(from: sender, to: destination, through: hub)
        let confirmedClip = Clip.text("Terminal receipt through offline LAN origin")
        let confirmedID = confirmedClip.id.uuidString
        try sender.queue(confirmedClip, to: [destination.me.peer])
        guard let confirmedWire = try sender.library.deliveries.pending(confirmedID, peer: destination.me.peer) else { throw RelayFailure.invalid }
        guard try await sender.flush(to: destination.me.peer, cloud: nil, only: confirmedID) == [.relay],
              try sender.library.deliveries.deliveryStates(confirmedID) == [destination.me.peer.id: .relayed] else { throw RelayFailure.invalid }
        let wrongDigest = TerminalReceipt(id: UUID(), clip: confirmedClip.id, digest: String(repeating: "0", count: 64))
        let wrongPeer = TerminalReceipt(id: UUID(), clip: confirmedClip.id, digest: Codec.hash(confirmedWire))
        guard try !sender.library.deliveries.acceptTerminalReceipt(wrongDigest, from: destination.me.peer),
              try !sender.library.deliveries.acceptTerminalReceipt(wrongPeer, from: hub.me.peer),
              try sender.library.deliveries.deliveryStates(confirmedID) == [destination.me.peer.id: .relayed],
              try await hub.flushForwarded(to: destination.me.peer, cloud: nil,
                                          address: .hostPort(host: "127.0.0.1", port: 48234)) == [.lan] else { throw RelayFailure.invalid }
        let resumed = Exchange(try Library(destination.library.root), destination.me)
        guard let savedReceipt = try resumed.library.deliveries.terminalReceipts(to: sender.me.peer).first,
              try sender.library.deliveries.deliveryStates(confirmedID) == [destination.me.peer.id: .relayed] else { throw RelayFailure.invalid }
        let originAddress = NWEndpoint.hostPort(host: "127.0.0.1", port: 48236)
        let failed: Void? = try? await resumed.flushTerminalReceipts(to: sender.me.peer, cloud: nil, address: originAddress)
        guard failed == nil, try resumed.library.deliveries.terminalReceipts(to: sender.me.peer).count == 1 else { throw RelayFailure.invalid }
        try resumed.library.devices.setLANAddress("127.0.0.1:48233", peer: hub.me.peer)
        try await resumed.flushTerminalReceipts(to: sender.me.peer, cloud: nil)
        guard try resumed.library.deliveries.terminalReceipts(to: sender.me.peer).isEmpty,
              try persisted.deliveries.forwards(to: sender.me.peer).map(\.id) == [savedReceipt.id],
              try sender.library.deliveries.deliveryStates(confirmedID) == [destination.me.peer.id: .relayed] else { throw RelayFailure.invalid }
        try sender.start(port: 48236)
        for replay in [false, true] {
            if replay { try await resumed.sendRelay(savedReceipt.wire, id: savedReceipt.id, via: hub.me.peer, at: lanAddress) }
            guard try await hub.flushForwarded(to: sender.me.peer, cloud: nil, address: originAddress) == [.lan],
                  try Library(sender.library.root).deliveries.deliveryStates(confirmedID) == [destination.me.peer.id: .received],
                  try persisted.deliveries.forwards(to: sender.me.peer).isEmpty else { throw RelayFailure.invalid }
        }
        print("QA delivered through hub")
        try sender.library.unpair(destination.me.peer)
        try destination.library.unpair(sender.me.peer)
        for client in [sender, destination] {
            try client.library.devices.setDirectoryTrust(true, for: hub.me.peer.id)
            try await client.refreshDirectory(from: hub.me.peer, at: lanAddress)
        }
        guard try sender.library.devices.peers().contains(destination.me.peer),
              try destination.library.devices.peers().contains(sender.me.peer) else { throw RelayFailure.invalid }
        let groupClip = Clip.text("Directory-introduced peer delivery")
        print("QA synchronized directory")
        try sender.library.saveCopies([groupClip], source: "QA", mode: .sendToPeers)
        try sender.prepareCopies(to: destination.me.peer)
        guard try await sender.flush(to: destination.me.peer, cloud: nil, address: .hostPort(host: "127.0.0.1", port: 48234)) == [.lan],
              try destination.library.clip(groupClip.id.uuidString).bytes == groupClip.bytes else { throw RelayFailure.invalid }
        try await testCopyDelivery(from: sender, to: destination)
        let targeted = Clip.text("Only the selected device")
        try sender.library.devices.pair(disabled.me.peer)
        try disabled.library.devices.pair(sender.me.peer, address: "127.0.0.1:48236")
        try sender.queue(targeted, to: [destination.me.peer])
        let targetedID = targeted.id.uuidString
        guard try sender.library.deliveries.deliveryStates(targetedID) == [destination.me.peer.id: .pending],
              try await disabled.pullLAN(from: sender.me.peer) == 0 else {
            throw RelayFailure.invalid
        }
        // Cancel a separate item while its device is offline.
        let offline = try device("Offline")
        try sender.library.devices.pair(offline.me.peer)
        let offlineClip = Clip.text("Offline device cancellation")
        let offlineID = offlineClip.id.uuidString
        try sender.queue(offlineClip, to: [offline.me.peer])
        guard try sender.library.deliveries.cancelPendingDelivery(offlineID, to: offline.me.peer),
              try Library(sender.library.root).deliveries.deliveryStates(offlineID).isEmpty,
              try await sender.flush(to: destination.me.peer, cloud: nil,
                                     address: .hostPort(host: "127.0.0.1", port: 48234), only: targetedID) == [.lan],
              try sender.library.deliveries.deliveryStates(targetedID) == [destination.me.peer.id: .received],
              try destination.library.clip(targetedID).text == targeted.text,
              (try? disabled.library.clip(targetedID)) == nil,
              !((try destination.library.hubHistory()).contains { $0.id == targeted.id }) else { throw RelayFailure.invalid }

        // The history listener shares the sender's persistent library and applies the same visibility rules.
        let historyAddress = NWEndpoint.hostPort(host: "127.0.0.1", port: 48237)
        let historyServer = Exchange(try Library(sender.library.root), sender.me, mode: .hub)
        try historyServer.start(port: 48237)
        let pausedServer = Exchange(historyServer.library, sender.me, mode: .hub, transferAllowed: { false })
        let pausedAddress = NWEndpoint.hostPort(host: "127.0.0.1", port: 48238)
        try pausedServer.start(port: 48238)
        try await Task.sleep(for: .milliseconds(350))
        let visible = try await disabled.requestHistory([HubHistoryEntry].self, from: sender.me.peer, at: historyAddress)
        guard visible.contains(where: { $0.id == groupClip.id }),
              !visible.contains(where: { $0.id == targeted.id || $0.id == offlineClip.id }),
              (try? await disabled.requestHistory(Clip.self, from: sender.me.peer, at: historyAddress, id: targeted.id)) == nil,
              (try? await disabled.requestHistory(Clip.self, from: sender.me.peer, at: historyAddress, id: offlineClip.id)) == nil,
              (try? await disabled.requestHistory([HubHistoryEntry].self, from: sender.me.peer, at: pausedAddress)) == nil,
              (try? await disabled.requestHistory(Clip.self, from: sender.me.peer, at: pausedAddress, id: groupClip.id)) == nil else {
            throw RelayFailure.invalid
        }
        let old = try hub.library.devices.publishedDirectory(UUID(), requester: sender.me.peer.id)
        try hub.library.unpair(destination.me.peer)
        try await sender.refreshDirectory(from: hub.me.peer, at: lanAddress)
        guard try !sender.library.devices.peers().contains(destination.me.peer),
              (try? sender.library.devices.applyDirectory(old, from: hub.me.peer, selfID: sender.me.peer.id)) == nil,
              (try? await destination.refreshDirectory(from: hub.me.peer, at: lanAddress)) == nil else { throw RelayFailure.invalid }

        let secondHub = try device("Second hub", forwarding: true)
        let offlineHub = try device("Offline hub")
        let unique = try device("Second hub member")
        try secondHub.library.devices.pair(sender.me.peer)
        try secondHub.library.devices.pair(destination.me.peer)
        try secondHub.library.devices.pair(unique.me.peer)
        try hub.library.devices.pair(destination.me.peer)
        try sender.library.devices.pair(hub.me.peer, address: "127.0.0.1:48233")
        try sender.library.devices.pair(secondHub.me.peer, address: "127.0.0.1:48239")
        try sender.library.devices.pair(offlineHub.me.peer, address: "127.0.0.1:48240")
        try sender.library.devices.setDirectoryTrust(true, for: secondHub.me.peer.id)
        try sender.library.devices.setDirectoryTrust(true, for: offlineHub.me.peer.id)
        try secondHub.start(port: 48239)
        try await sender.refreshDirectory()
        let trustedIDs = try Library(sender.library.root).devices.trustedDirectoryDevices().map(\.id)
        guard Set(trustedIDs) == [hub.me.peer.id, secondHub.me.peer.id, offlineHub.me.peer.id],
              try sender.library.devices.peers().filter({ $0.id == destination.me.peer.id }).count == 1,
              try sender.library.devices.peers().contains(unique.me.peer),
              (try? sender.library.devices.setDirectoryTrust(true, for: unique.me.peer.id)) == nil
        else { throw RelayFailure.invalid }
        let directoryOnlyClip = Clip.text("History from a directory-only peer")
        let entry = HubHistoryEntry(id: directoryOnlyClip.id, pinned: false, expires: nil)
        do {
            try sender.library.cacheHubClip(directoryOnlyClip, entry: entry, from: unique.me.peer)
            throw RelayFailure.invalid
        } catch RelayFailure.unauthorized {}
        do {
            _ = try await sender.requestHistory([HubHistoryEntry].self, from: unique.me.peer, at: lanAddress)
            throw RelayFailure.invalid
        } catch RelayFailure.unauthorized {}
        guard try !sender.library.existingHistoryIDs().contains(entry.id.uuidString) else { throw RelayFailure.invalid }
        print("PASS directory-only peers cannot read or cache device history")
        try sender.library.devices.setDirectoryTrust(false, for: secondHub.me.peer.id)
        guard try sender.library.devices.peers().contains(destination.me.peer),
              try !sender.library.devices.peers().contains(unique.me.peer),
              try sender.library.devices.directPeers().contains(secondHub.me.peer)
        else { throw RelayFailure.invalid }
        try sender.library.unpair(hub.me.peer)
        guard try !sender.library.devices.peers().contains(destination.me.peer),
              try sender.library.devices.trustedDirectoryDevices() == [offlineHub.me.peer]
        else { throw RelayFailure.invalid }
        print("PASS multiple trusted devices, overlapping members, and independent removal")
    }

    private static func testInterruptedDelivery(from sender: Exchange, to destination: Exchange, through hub: Exchange) async throws {
        let listener = try NWListener(using: .tcp)
        let queue = DispatchQueue(label: "cc.macseek.cliprelay.qa.unresponsive")
        let (ports, ready) = AsyncStream<NWEndpoint.Port>.makeStream()
        let (requests, events) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready:
                if let port = listener?.port { ready.yield(port) }
                ready.finish()
            case .failed, .cancelled: ready.finish()
            default: break
            }
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            LANFrame.read(from: connection) { body, _ in
                guard body != nil else { connection.cancel(); return }
                events.yield(())
                // Keep the socket open without acknowledging the request.
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in connection.cancel() }
            }
        }
        listener.start(queue: queue)
        defer { listener.cancel(); events.finish() }
        queue.asyncAfter(deadline: .now() + 3) { ready.finish() }
        var portIterator = ports.makeAsyncIterator()
        guard let port = await portIterator.next(), port != .any else {
            print("FAIL unresponsive LAN fixture did not open a port")
            throw RelayFailure.unavailable
        }
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: port)
        let payload = Data([1])

        let alreadyCancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await LANFrame.exchange(payload, endpoint: endpoint, pairing: false, timeout: 1, on: queue)
        }
        do {
            _ = try await alreadyCancelled.value
            throw RelayFailure.invalid
        } catch is CancellationError {}

        let peer = destination.me.peer
        let savedAddress = try sender.library.devices.lanAddress(peer)
        try sender.library.devices.setLANAddress("127.0.0.1:\(port.rawValue)", peer: peer)
        defer { try? sender.library.devices.setLANAddress(savedAddress, peer: peer) }
        let clip = Clip.text("Retry after cancelling an in-flight delivery")
        let id = clip.id.uuidString
        try sender.queue(clip, to: [peer])
        let delivery = Task { try await sender.flush(to: peer, cloud: nil, only: id) }
        defer { delivery.cancel() }
        queue.asyncAfter(deadline: .now() + 3) { events.finish() }
        var iterator = requests.makeAsyncIterator()
        guard await iterator.next() != nil else {
            print("FAIL unresponsive LAN fixture did not receive the queued item")
            _ = try await delivery.value
            throw RelayFailure.unavailable
        }
        delivery.cancel()
        do {
            _ = try await delivery.value
            throw RelayFailure.invalid
        } catch is CancellationError {}
        guard try sender.library.deliveries.deliveryStates(id) == [peer.id: .pending],
              try hub.library.deliveries.forwards(to: peer).isEmpty,
              try await sender.flush(to: peer, cloud: nil, address: .hostPort(host: "127.0.0.1", port: 48234), only: id) == [.lan],
              try destination.library.clip(id).text == clip.text else { throw RelayFailure.invalid }

        let timeoutStarted = ContinuousClock.now
        do {
            _ = try await LANFrame.exchange(payload, endpoint: endpoint, pairing: false, timeout: 0.2, on: queue)
            throw RelayFailure.invalid
        } catch RelayFailure.unavailable {}
        guard timeoutStarted.duration(to: .now) >= .milliseconds(190) else { throw RelayFailure.invalid }
        try sender.library.delete(id)
        try destination.library.delete(id)
        print("PASS LAN cancellation preserves in-flight delivery for retry and timeout still closes stalled requests")
    }

    private static func testCopyDelivery(from sender: Exchange, to destination: Exchange) async throws {
        let peer = destination.me.peer
        let address = try sender.library.devices.lanAddress(peer)
        try sender.library.devices.setLANAddress("127.0.0.1:48234", peer: peer)
        defer { try? sender.library.devices.setLANAddress(address, peer: peer) }
        let clip = Clip.text("Queued copy with a preparation limit")
        let id = clip.id.uuidString
        try sender.library.saveCopies([clip], source: "QA", mode: .sendToPeers)

        try await sender.flushCopy(id, to: peer, cloud: nil, preparingAtMost: 0)
        guard try sender.library.deliveries.sharedSends(peer).contains(id),
              try sender.library.deliveries.pending(id, peer: peer) == nil,
              (try? destination.library.clip(id)) == nil else { throw RelayFailure.invalid }

        guard try sender.library.deliveries.prepareSharedCopy(id, from: sender.me, to: peer) else { throw RelayFailure.invalid }
        try await sender.flushCopy(id, to: peer, cloud: nil, preparingAtMost: 1_000_000)
        guard try sender.library.deliveries.pending(id, peer: peer) != nil,
              (try? destination.library.clip(id)) == nil else { throw RelayFailure.invalid }

        try await sender.flushCopy(id, to: peer, cloud: nil)
        guard try sender.library.deliveries.deliveryStates(id)[peer.id] == .received,
              try destination.library.clip(id).bytes == clip.bytes else { throw RelayFailure.invalid }
        try sender.library.delete(id)
        print("PASS extension copy limits preserve queued work and the main app can retry sealed copies")
    }

    @MainActor private static func testForegroundDiscovery(from phone: Exchange, observedBy mac: Exchange) async throws {
        for (exchange, peer) in [(phone, mac.me.peer), (mac, phone.me.peer)] {
            try exchange.library.devices.pair(peer)
        }
        let initial = Clip.text("Waiting before the phone publishes its service")
        try mac.library.saveCopies([initial], source: "QA", mode: .sendToPeers)
        var seen: Set<Peer> = []
        mac.observeOnlinePeers { [weak mac] online in
            seen.formUnion(online)
            Task { [weak mac] in await mac?.flushLANBacklog(to: online) }
        }
        mac.discovery.start()
        let guestIdentity = try Identity(secret: Curve25519.KeyAgreement.PrivateKey().rawRepresentation, name: "Unpaired discovery device")
        let guest = Exchange(try Library(mac.library.root.appendingPathComponent("unpaired")), guestIdentity)
        try guest.start(port: 48244)
        let immediateCard = try guest.makePairingCard()
        guest.offerPairing(immediateCard, autoApprove: true)
        let pairingDeadline = ContinuousClock.now + .seconds(10)
        while !mac.discovery.pairingBroadcasts.contains(where: { $0.service == guest.me.peer.service && $0.challenge == immediateCard.challenge.uuidString }) {
            guard ContinuousClock.now < pairingDeadline else { throw RelayFailure.unavailable }
            try await Task.sleep(for: .milliseconds(25))
        }
        let discoveredCard = try PairingCard.parse(await mac.fetchPairing(guest.me.peer.service))
        guard discoveredCard.challenge == immediateCard.challenge else { throw RelayFailure.invalid }
        guest.offerPairing(nil, replacing: immediateCard.challenge)
        print("PASS pairing broadcast sent immediately after starting the listener")
        let discoveryDeadline = ContinuousClock.now + .seconds(5)
        while !mac.discovery.services.contains(guest.me.peer.service) {
            guard ContinuousClock.now < discoveryDeadline else { throw RelayFailure.unavailable }
            try await Task.sleep(for: .milliseconds(25))
        }
        try phone.start(port: 48242)
        func waitForDelivery(_ clip: Clip) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while try mac.library.deliveries.deliveryStates(clip.id.uuidString)[phone.me.peer.id] != .received {
                guard ContinuousClock.now < deadline else {
                    let discovered = mac.discovery.services.contains(phone.me.peer.service)
                    print("FAIL foreground discovery fixture · \(clip.name) · service visible: \(discovered)")
                    throw RelayFailure.unavailable
                }
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        try await waitForDelivery(initial)
        guard seen == [phone.me.peer] else { throw RelayFailure.invalid }
        print("PASS online peer notification reports authorized devices only")
        let reopened = Clip.text("Waiting while the phone service remains visible")
        try mac.library.saveCopies([reopened], source: "QA", mode: .sendToPeers)
        phone.announceForeground()
        try await waitForDelivery(reopened)
        print("PASS paired device foreground announcement triggers queued delivery without rediscovery")

        mac.discovery.stop()
        guard mac.discovery.services.isEmpty, mac.discovery.routes(for: phone.me.peer.service).isEmpty,
              mac.discovery.invitations().isEmpty else { throw RelayFailure.invalid }
        let restarted = Clip.text("Waiting while local discovery is turned off")
        try mac.library.saveCopies([restarted], source: "QA", mode: .sendToPeers)
        mac.discovery.restart()
        try await waitForDelivery(restarted)
        print("PASS Bonjour restart clears cached routes and rediscovers a paired device")
    }
    #endif
}
#endif
