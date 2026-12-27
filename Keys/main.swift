import CryptoKit
import Foundation
import Security

// AcchaKeys: the one program that may touch Accha's keys in the Keychain.
//
// macOS ties a Keychain item to the exact build of the program that made it (Accha has no Apple team ID), so Accha
// itself would have to ask for your password after every update. This small service never changes, so it doesn't.
// DON'T EDIT THIS FILE WITHOUT A REASON: a new build of it makes macOS ask once for each key.
//
// It lives inside Accha.app and answers only Accha: signed with the same certificate, and with the entitlement that
// only hardened builds have (older builds would let another program inject code).

@objc(AcchaKeyService) protocol AcchaKeyService {
    func get(_ name: String, reply: @escaping (Data?, Int32) -> Void)
    func set(_ name: String, value: Data?, reply: @escaping (Int32) -> Void)
}

final class Service: NSObject, AcchaKeyService, NSXPCListenerDelegate {
    static let names: Set = ["anthropic-api-key", "search-keys", "google-connection"]

    private func item(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "Accha", kSecAttrAccount: name]
    }

    func get(_ name: String, reply: @escaping (Data?, Int32) -> Void) {
        guard Self.names.contains(name) else { return reply(nil, errSecParam) }
        var q = item(name)
        q[kSecReturnData] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        reply(out as? Data, status)
    }

    func set(_ name: String, value: Data?, reply: @escaping (Int32) -> Void) {
        guard Self.names.contains(name) else { return reply(errSecParam) }
        guard let value else {
            let status = SecItemDelete(item(name) as CFDictionary)
            return reply(status == errSecItemNotFound ? errSecSuccess : status)
        }
        var status = SecItemUpdate(item(name) as CFDictionary, [kSecValueData: value] as CFDictionary)
        if status == errSecItemNotFound {
            var q = item(name)
            q[kSecValueData] = value
            q[kSecAttrLabel] = "Accha: \(name)"
            status = SecItemAdd(q as CFDictionary, nil)
        }
        reply(status)
    }

    /// "Signed with the certificate I'm signed with."
    private static let requirement: String? = {
        var me: SecCode?, still: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &still) == errSecSuccess, let still,
              SecCodeCopySigningInformation(still, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let leaf = ((info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first else { return nil }
        let print = Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
        return "identifier \"com.jeet.ContextLens\" and certificate leaf = H\"\(print)\" and entitlement[\"com.apple.security.device.audio-input\"] exists"
    }()

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        guard let r = Self.requirement else { return false }
        c.setCodeSigningRequirement(r)
        c.exportedInterface = NSXPCInterface(with: AcchaKeyService.self)
        c.exportedObject = self
        c.resume()
        return true
    }
}

let service = Service()
let listener = NSXPCListener.service()
listener.delegate = service
listener.resume()
