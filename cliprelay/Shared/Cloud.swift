import Foundation
import Security

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void) {completionHandler(nil)}
}
struct Cloud {
    private enum HTTPFailure: Error { case missing }
    static let enabledKey = "relay.enabled"
    static let addressKey = "relay.url"
    static let defaultAddress = "https://cliprelay-test.macseek.cc"

    static func configured(in settings: UserDefaults = ClipRelayPreferences.defaults) throws -> Cloud? {
        guard settings.bool(forKey: enabledKey) else { return nil }
        return try saved(at: settings.string(forKey: addressKey) ?? defaultAddress)
    }

    static func saved(at address: String) throws -> Cloud {
        let normalized = address.trimmingCharacters(in: .whitespacesAndNewlines)
        return try Cloud(normalized, RelayCredential.read(address: normalized))
    }

    static func saveCredential(_ token: String, at address: String) throws {
        let normalizedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try Cloud(normalizedAddress, normalizedToken)
        try RelayCredential.save(normalizedToken, address: normalizedAddress)
    }

    static func removeCredential() throws {
        try RelayCredential.remove()
    }

    struct GatewayStatus: Decodable, Equatable {
        let version: Int
        let mode: String
        let storage: String
        let retentionDays: Int
        let forwarding: Bool
        let maxWireBytes: Int
    }

    struct HubConfiguration: Codable, Equatable {
        static let prefix = "cliprelay-hub:"
        let address: String
        let token: String

        func encoded() throws -> String {
            _ = try Cloud(address, token)
            let data = try JSONEncoder().encode(self)
            let base64 = data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            return Self.prefix + base64
        }

        static func parse(_ raw: String) throws -> HubConfiguration {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix(prefix) else { throw RelayFailure.invalid }
            var body = String(trimmed.dropFirst(prefix.count))
                .replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            let remainder = body.count % 4
            if remainder != 0 { body += String(repeating: "=", count: 4 - remainder) }
            guard let data = Data(base64Encoded: body),
                  let config = try? JSONDecoder().decode(HubConfiguration.self, from: data) else {
                throw RelayFailure.invalid
            }
            _ = try Cloud(config.address, config.token)
            return config
        }
    }

    static func exportHubConfiguration(at address: String) throws -> String {
        let token = try RelayCredential.read(address: address)
        return try HubConfiguration(address: address, token: token).encoded()
    }

    static func importHubConfiguration(_ raw: String, settings: UserDefaults = ClipRelayPreferences.defaults) throws -> String {
        let config = try HubConfiguration.parse(raw)
        try saveCredential(config.token, at: config.address)
        settings.set(config.address, forKey: addressKey)
        settings.set(true, forKey: enabledKey)
        return config.address
    }

    private let base: URL
    private let token: String
    private static let session=URLSession(configuration:.ephemeral,delegate:NoRedirect(),delegateQueue:nil)
    init(_ address:String,_ token:String)throws {
        let cleanAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u=URL(string:cleanAddress),u.scheme=="https",u.host != nil,u.user==nil,u.password==nil,u.query==nil,u.fragment==nil,!cleanToken.isEmpty else {throw RelayFailure.invalid}
        self.base=u;self.token=cleanToken
    }
    private func perform(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: req)
        } catch let error as URLError where error.code == .networkConnectionLost || error.code == .timedOut {
            // Mailbox writes use immutable IDs, so repeating a request after a lost response is safe.
            try Task.checkCancellation()
            (data, response) = try await Self.session.data(for: req)
        }
        guard let http = response as? HTTPURLResponse else { throw RelayFailure.unavailable }
        return (data, http)
    }
    private func request(_ method:String,_ namespace:String,_ box:String,_ id:String?,_ reader:String?,body:Data?=nil,cursor:String?=nil) async throws ->Data {
        var url=base.appendingPathComponent(namespace).appendingPathComponent(box)
        if let id {url.appendPathComponent(id.lowercased())}
        if let cursor {url.append(queryItems:[URLQueryItem(name:"cursor",value:cursor)])}
        var req=URLRequest(url:url,timeoutInterval:30);req.httpMethod=method;req.httpBody=body
        req.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")
        req.setValue(reader,forHTTPHeaderField:"X-ClipRelay-Reader")
        let (data, http) = try await perform(req)
        if http.statusCode == 404 && method == "GET" { throw HTTPFailure.missing }
        if http.statusCode == 401 || http.statusCode == 403 { throw RelayFailure.unauthorized }
        guard (200..<300).contains(http.statusCode) else { throw RelayFailure.unavailable }
        guard data.count<=Envelope.maxWire else {throw RelayFailure.tooLarge}
        return data
    }
    func gatewayStatus() async throws -> GatewayStatus? {
        var req = URLRequest(url: base.appendingPathComponent("v1/gateway"), timeoutInterval: 15)
        req.httpMethod = "GET"
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (data, http) = try await perform(req)
        if http.statusCode == 404 { return nil }
        if http.statusCode == 401 || http.statusCode == 403 { throw RelayFailure.unauthorized }
        guard (200..<300).contains(http.statusCode) else { throw RelayFailure.unavailable }
        return try JSONDecoder().decode(GatewayStatus.self, from: data)
    }
    struct Page:Decodable {let ids:[String];let cursor:String?}
    func list(_ me:Identity,_ cursor:String?) async throws ->Page {try JSONDecoder().decode(Page.self,from:await request("GET","v1/box",me.peer.box,nil,me.reader,cursor:cursor))}
    func read(_ me:Identity,_ id:String) async throws ->Data? {
        do { return try await request("GET","v1/box",me.peer.box,id,me.reader) }
        catch HTTPFailure.missing { return nil }
        catch RelayFailure.tooLarge { return nil }
    }
    func remove(_ me:Identity,_ id:String) async throws {_ = try await request("DELETE","v1/box",me.peer.box,id,me.reader)}
    func put(_ wire:Data,_ box:String,_ id:String) async throws {_ = try await request("PUT","v1/box",box,id,nil,body:wire)}

    func storeList(_ me: Identity, _ cursor: String?) async throws -> Page {
        do {
            return try JSONDecoder().decode(Page.self, from: await request("GET", "v1/store", me.peer.box, nil, me.reader, cursor: cursor))
        } catch HTTPFailure.missing {
            return Page(ids: [], cursor: nil)
        }
    }
    func storeRead(_ me: Identity, _ id: String) async throws -> Data? {
        do { return try await request("GET", "v1/store", me.peer.box, id, me.reader) }
        catch HTTPFailure.missing { return nil }
        catch RelayFailure.tooLarge { return nil }
    }
    func storeRemove(_ me: Identity, _ id: String) async throws {
        _ = try await request("DELETE", "v1/store", me.peer.box, id, me.reader)
    }
    func storePut(_ wire: Data, _ box: String, _ id: String) async throws {
        _ = try await request("PUT", "v1/store", box, id, nil, body: wire)
    }
}

private enum RelayCredential {
    private static func credentialQuery() throws -> [String: Any] {
        var values: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "cc.macseek.cliprelay.relay",
            kSecAttrAccount as String: "authorization",
        ]
        #if os(iOS)
        values[kSecUseDataProtectionKeychain as String] = true
        guard let group = AppGroup.identifier else { throw RelayFailure.storage }
        values[kSecAttrAccessGroup as String] = group
        #endif
        return values
    }

    static func read(address: String) throws -> String {
        var result: CFTypeRef?
        let read = try credentialQuery().merging([kSecReturnData as String: true]) { _, new in new }
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        guard status == errSecSuccess, let bytes = result as? Data,
              let pair = try? Codec.read([String].self, bytes),
              pair.count == 2, pair[0] == address else { throw RelayFailure.unauthorized }
        return pair[1]
    }

    static func save(_ token: String, address: String) throws {
        let query = try credentialQuery()
        let value = [kSecValueData as String: try Codec.pack([address, token])]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var item = query.merging(value) { _, new in new }
            #if os(iOS)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            #endif
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw RelayFailure.storage }
    }

    static func remove() throws {
        let status = SecItemDelete(try credentialQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw RelayFailure.storage }
    }
}
