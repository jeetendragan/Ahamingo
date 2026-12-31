// retime in.mp4 out.mp4 <from:to:speed> ...  (seconds in the original). Frames are copied, only their times change.
import AVFoundation
let a = CommandLine.arguments
let asset = AVURLAsset(url: URL(fileURLWithPath: a[1])), out = URL(fileURLWithPath: a[2])
try? FileManager.default.removeItem(at: out)
let parts = a.dropFirst(3).map { $0.split(separator: ":").map { Double($0)! } }
func map(_ x: Double) -> Double { x - parts.reduce(0) { $0 + max(0, min(x, $1[1]) - $1[0]) * (1 - 1 / $1[2]) } }
func m(_ t: CMTime) -> CMTime { t.isValid ? CMTime(seconds: map(t.seconds), preferredTimescale: 6000) : t }
let track = try await asset.loadTracks(withMediaType: .video)[0], total = try await asset.load(.duration)
let reader = try AVAssetReader(asset: asset), o = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
reader.add(o); reader.startReading()
let w = try AVAssetWriter(outputURL: out, fileType: .mp4)
let i = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: try await track.load(.formatDescriptions)[0])
i.expectsMediaDataInRealTime = false; w.shouldOptimizeForNetworkUse = true
w.add(i); w.startWriting(); w.startSession(atSourceTime: .zero)
var n = 0
while let b = o.copyNextSampleBuffer() {
    guard CMSampleBufferGetNumSamples(b) > 0 else { continue }
    var t = try b.sampleTimingInfos()
    for k in t.indices { let p = t[k].presentationTimeStamp, d = t[k].duration
        if d.isValid { t[k].duration = m(p + d) - m(p) }
        t[k].presentationTimeStamp = m(p); t[k].decodeTimeStamp = m(t[k].decodeTimeStamp) }
    while !i.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
    if !i.append(try CMSampleBuffer(copying: b, withNewTiming: t)) { print("failed", w.error ?? "") ; exit(1) }
    n += t.count
}
i.markAsFinished(); w.endSession(atSourceTime: m(total)); await w.finishWriting()
print(n, "frames", total.seconds, "->", try await AVURLAsset(url: out).load(.duration).seconds, w.error ?? "ok")
