import AudioToolbox
import Foundation

/// Reads an Apple Loop (CAF) at 48 kHz mono, with its beat count from the metadata chunk.
func loadLoop(_ path: String) -> (mono: [Float], beatPeriod: Double, beats: Int)? {
    guard let data = FileManager.default.contents(atPath: path) else { return nil }
    guard let r = data.range(of: Data("beat count\0".utf8)) else { return nil }
    var end = r.upperBound
    while end < data.count, data[end] != 0 { end += 1 }
    guard let beats = Int(String(decoding: data[r.upperBound..<end], as: UTF8.self)), beats > 0 else { return nil }

    var file: ExtAudioFileRef?
    guard ExtAudioFileOpenURL(URL(fileURLWithPath: path) as CFURL, &file) == noErr, let file else { return nil }
    defer { ExtAudioFileDispose(file) }
    var fmt = AudioStreamBasicDescription(mSampleRate: SR, mFormatID: kAudioFormatLinearPCM,
                                          mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                          mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                                          mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    guard ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout.size(ofValue: fmt)), &fmt) == noErr else { return nil }
    var fileFrames: Int64 = 0
    var size = UInt32(MemoryLayout<Int64>.size)
    ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileLengthFrames, &size, &fileFrames)
    var srcFmt = AudioStreamBasicDescription()
    size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &srcFmt)
    let durationSeconds = Double(fileFrames) / srcFmt.mSampleRate

    var out: [Float] = []
    var chunk = [Float](repeating: 0, count: 8192)
    while true {
        var frames = UInt32(chunk.count)
        let st = chunk.withUnsafeMutableBytes { p -> OSStatus in
            var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(p.count), mData: p.baseAddress))
            return ExtAudioFileRead(file, &frames, &abl)
        }
        if st != noErr || frames == 0 { break }
        out.append(contentsOf: chunk[0..<Int(frames)])
    }
    let n = Int((durationSeconds * SR).rounded())
    if out.count > n { out.removeLast(out.count - n) }
    return (out, durationSeconds / Double(beats), beats)
}

/// Mixes loops from one song (same tempo) tiled to `seconds`.
func loopTrack(name: String, files: [String], seconds: Double, gains: [Float]? = nil) -> Track? {
    var parts: [(mono: [Float], beatPeriod: Double, beats: Int)] = []
    for f in files { if let l = loadLoop(f) { parts.append(l) } else { print("  (could not load \(f))") } }
    guard let first = parts.first else { return nil }
    let period = first.beatPeriod
    let n = Int(seconds * SR)
    var mix = [Float](repeating: 0, count: n)
    for (k, p) in parts.enumerated() {
        guard abs(p.beatPeriod - period) / period < 0.003 else { print("  skip part \(k): tempo mismatch"); continue }
        let g = gains?[k] ?? 1
        for i in 0..<n { mix[i] += g * p.mono[i % p.mono.count] }
    }
    var peak: Float = 0
    for v in mix { peak = max(peak, abs(v)) }
    if peak > 0.98 { let g = 0.98 / peak; for i in 0..<n { mix[i] *= g } }
    var t = Track(name: name, mono: mix, bpm: 60 / period)
    var b = 0.0
    while b < seconds { t.beats.append(b); b += period }
    t.notes = "\(parts.count) loops, \(String(format: "%.2f", 60 / period)) BPM"
    return t
}
