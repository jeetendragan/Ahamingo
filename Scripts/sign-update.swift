// Makes and checks update.json. Used by Scripts/update.sh, which hands it the private key on standard input.
//   new                                        a new private key, base64
//   public                       < private     its public half, for Updater.key
//   make <zip> <address> <notes> < private     update.json for that zip (notes: a text file, one line each)
import CryptoKit
import Foundation

func stop(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }
func secret() -> Curve25519.Signing.PrivateKey {
    guard let line = readLine(), let raw = Data(base64Encoded: line.trimmingCharacters(in: .whitespaces)),
          let k = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { stop("No update key given.") }
    return k
}
struct Update: Encodable {
    var version: String, build: Int, minOS: String, url: String, size: Int, sha256: String, notes: [String], signer: String?
}
struct Envelope: Encodable { var update: Data, signature: Data }

let a = Array(CommandLine.arguments.dropFirst())
switch a.first {
case "new": print(Curve25519.Signing.PrivateKey().rawRepresentation.base64EncodedString())
case "public": print(secret().publicKey.rawRepresentation.base64EncodedString())
case "make" where a.count == 4:
    let key = secret()
    guard let zip = FileManager.default.contents(atPath: a[1]) else { stop("Can't read \(a[1])") }
    // The version comes from the app in the zip, so the two can't disagree.
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    p.arguments = ["-p", a[1], "*.app/Contents/Info.plist"]
    p.standardOutput = pipe
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          let version = info["CFBundleShortVersionString"] as? String, let build = Int(info["CFBundleVersion"] as? String ?? ""),
          let min = info["LSMinimumSystemVersion"] as? String else { stop("No app with a version in that zip.") }
    let notes = ((try? String(contentsOfFile: a[3], encoding: .utf8)) ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    let u = Update(version: version, build: build, minOS: min, url: a[2], size: zip.count,
                   sha256: SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined(), notes: notes,
                   signer: ProcessInfo.processInfo.environment["NEW_SIGNER"])
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let words = try enc.encode(u)
    print(String(decoding: try enc.encode(Envelope(update: words, signature: key.signature(for: words))), as: UTF8.self))
default: stop("new | public | make <zip> <address> <notes>")
}
