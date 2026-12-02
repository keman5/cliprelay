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
        try Cloud(address, RelayCredential.read(address: address))
    }

    static func saveCredential(_ token: String, at address: String) throws {
        _ = try Cloud(address, token)
        try RelayCredential.save(token, address: address)
    }

    static func removeCredential() throws {
        try RelayCredential.remove()
    }

    private let base: URL
    private let token: String
    private static let session=URLSession(configuration:.ephemeral,delegate:NoRedirect(),delegateQueue:nil)
    init(_ address:String,_ token:String)throws {
        guard let u=URL(string:address),u.scheme=="https",u.host != nil,u.user==nil,u.password==nil,u.query==nil,u.fragment==nil,!token.isEmpty else {throw RelayFailure.invalid}
        self.base=u;self.token=token
    }
    private func request(_ method:String,_ box:String,_ id:String?,_ reader:String?,body:Data?=nil,cursor:String?=nil) async throws ->Data {
        var url=base.appendingPathComponent("v1/box").appendingPathComponent(box)
        if let id {url.appendPathComponent(id.lowercased())}
        if let cursor {url.append(queryItems:[URLQueryItem(name:"cursor",value:cursor)])}
        var req=URLRequest(url:url,timeoutInterval:30);req.httpMethod=method;req.httpBody=body
        req.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")
        req.setValue(reader,forHTTPHeaderField:"X-ClipRelay-Reader")
        let data: Data, response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: req)
        } catch let error as URLError where error.code == .networkConnectionLost || error.code == .timedOut {
            // Mailbox writes use immutable IDs, so repeating a request after a lost response is safe.
            try Task.checkCancellation()
            (data, response) = try await Self.session.data(for: req)
        }
        guard let http=response as? HTTPURLResponse else { throw RelayFailure.unavailable }
        if http.statusCode == 404 && method == "GET" && id != nil { throw HTTPFailure.missing }
        guard (200..<300).contains(http.statusCode) else { throw RelayFailure.unavailable }
        guard data.count<=Envelope.maxWire else {throw RelayFailure.tooLarge}
        return data
    }
    struct Page:Decodable {let ids:[String];let cursor:String?}
    func list(_ me:Identity,_ cursor:String?) async throws ->Page {try JSONDecoder().decode(Page.self,from:await request("GET",me.peer.box,nil,me.reader,cursor:cursor))}
    func read(_ me:Identity,_ id:String) async throws ->Data? {
        do { return try await request("GET",me.peer.box,id,me.reader) }
        catch HTTPFailure.missing { return nil }
        catch RelayFailure.tooLarge { return nil }
    }
    func remove(_ me:Identity,_ id:String) async throws {_ = try await request("DELETE",me.peer.box,id,me.reader)}
    func put(_ wire:Data,_ box:String,_ id:String) async throws {_ = try await request("PUT",box,id,nil,body:wire)}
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
