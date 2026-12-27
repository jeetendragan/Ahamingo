// Writes Resources/AppIcon.icns and its preview from FlamingoArt.appIcon. Run it with Scripts/make-icon.sh.
import AppKit

let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath)
let iconset = root.appendingPathComponent("build.noindex/AppIcon.iconset")
func write(_ pixels: Int, _ url: URL) throws {
    try NSBitmapImageRep(cgImage: FlamingoArt.appIcon(pixels: pixels)).representation(using: .png, properties: [:])!.write(to: url)
}
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try write(base, iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try write(base * 2, iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try write(1024, root.appendingPathComponent("Resources/AppIcon-preview.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try p.run()
p.waitUntilExit()
print(p.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
