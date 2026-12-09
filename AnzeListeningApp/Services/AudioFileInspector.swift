import Foundation
import AVFoundation

/// 一个本地音频文件的"体检结果"。
struct AudioFileFormat: Equatable {
    /// 按文件头嗅出来的真实容器扩展名（可能和磁盘上的后缀不一致）
    let ext: String
    /// 给人看的格式名，如 "MP3"、"WMA"
    let displayName: String
    /// iOS 的 AVPlayer 是否具备解码这种容器的能力（嗅探层面的判断）
    let playable: Bool
    let size: Int64
    /// 前 16 字节的十六进制，排错时一眼能看出下到的是什么
    let headHex: String

    /// "8.4 MB · MP3" —— 播放页失败卡片会显示这一行
    var summary: String {
        let mb = String(format: "%.1f", Double(size) / 1_048_576)
        return "\(mb) MB · \(displayName)"
    }
}

/// 本地音频文件"体检器"。
///
/// 存在的理由：过去两次播放事故都出在"看不出下到的是什么文件"上——
/// 文件能读出 `ID3` 三个字节、大小也够，但系统解码器一碰就 `-11800`。
/// 只看魔数（ID3 / 0xFF 帧同步 / ftyp）是不够的：
/// 中文资源站点常见的 WMA、APE 同样会在最前面套一层 ID3v2 标签，
/// 于是"看起来是 MP3、其实是 WMA"，播不了还查不出原因。
///
/// 所以这里做两件事：
/// 1. `inspect`：**跳过 ID3 标签**看里面真正的容器，给出真实格式 + 文件头 hex。
/// 2. `canDecode`：让 AVFoundation 真去打开一次（给它带正确扩展名的文件！），
///    能拿到时长才算"能播"。这是唯一有资格判定"下载到的文件能不能播"的判据。
///
/// 关键细节：**AVFoundation 判断容器类型时非常依赖文件扩展名**。
/// 旧版拿 `.part` 临时文件去做深校验，扩展名不认识 → 一律判"不可播" →
/// 好文件被删掉重下 → 下完再删，形成死循环。现在校验前先改成正确扩展名。
enum AudioFileInspector {

    /// iOS 上真能播的容器
    static let supportedExtensions: [String] = ["mp3", "m4a", "m4b", "aac", "wav", "flac", "caf", "aiff"]

    /// 找同名文件时愿意尝试的后缀（含 iOS 播不了的，用于"认出来并给出明确提示"）
    static let candidateExtensions: [String] = [
        "mp3", "m4a", "m4b", "aac", "wav", "flac", "caf", "aif", "aiff",
        "ogg", "wma", "ape", "amr", "mp4"
    ]

    // MARK: - 嗅探文件头

    static func inspect(_ url: URL) -> AudioFileFormat? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value, size > 0 else { return nil }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        guard let head = try? handle.read(upToCount: 4096), head.count >= 8 else { return nil }
        var bytes = [UInt8](head)
        let hex = bytes.prefix(16).map { String(format: "%02X", $0) }.joined(separator: " ")

        var offset = 0
        var sawID3 = false
        if bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
            sawID3 = true
            // ID3v2 标签大小是 synchsafe 整数（每字节只用低 7 位）
            let tagSize = (Int(bytes[6] & 0x7F) << 21)
                | (Int(bytes[7] & 0x7F) << 14)
                | (Int(bytes[8] & 0x7F) << 7)
                | Int(bytes[9] & 0x7F)
            let start = 10 + tagSize + ((bytes[5] & 0x10) != 0 ? 10 : 0)
            if start > 10, Int64(start) + 16 < size {
                offset = start
                if start >= bytes.count {
                    if (try? handle.seek(toOffset: UInt64(start))) != nil,
                       let more = try? handle.read(upToCount: 128) {
                        bytes = [UInt8](more)
                        offset = 0
                    }
                }
            }
        }

        if let sniffed = sniff(bytes, at: offset) {
            return AudioFileFormat(ext: sniffed.ext,
                                   displayName: sniffed.name,
                                   playable: sniffed.playable,
                                   size: size,
                                   headHex: hex)
        }

        // 有 ID3 标签、但标签后面认不出容器：绝大多数情况就是 MP3
        // （也有可能是 MP3 帧头落在 4096 字节之外）。这里不硬判死刑，
        // 交给 canDecode 用系统解码器定论。
        if sawID3 {
            return AudioFileFormat(ext: "mp3", displayName: "MP3（ID3 标签）",
                                   playable: true, size: size, headHex: hex)
        }

        let ext = url.pathExtension.lowercased()
        return AudioFileFormat(ext: ext.isEmpty ? "bin" : ext,
                               displayName: "无法识别（\(hex)）",
                               playable: false, size: size, headHex: hex)
    }

    private static func sniff(_ bytes: [UInt8], at offset: Int) -> (ext: String, name: String, playable: Bool)? {
        guard offset >= 0, bytes.count - offset >= 8 else { return nil }
        let b = Array(bytes[offset...])
        let b0 = b[0], b1 = b[1], b2 = b[2], b3 = b[3]

        if b0 == 0x66, b1 == 0x4C, b2 == 0x61, b3 == 0x43 { return ("flac", "FLAC", true) }        // fLaC
        if b0 == 0x4F, b1 == 0x67, b2 == 0x67, b3 == 0x53 { return ("ogg", "Ogg", false) }         // OggS
        if b0 == 0x52, b1 == 0x49, b2 == 0x46, b3 == 0x46 { return ("wav", "WAV", true) }          // RIFF
        if b0 == 0x63, b1 == 0x61, b2 == 0x66, b3 == 0x66 { return ("caf", "CAF", true) }          // caff
        if b0 == 0x46, b1 == 0x4F, b2 == 0x52, b3 == 0x4D { return ("aiff", "AIFF", true) }        // FORM
        if b0 == 0x30, b1 == 0x26, b2 == 0xB2, b3 == 0x75 { return ("wma", "WMA", false) }         // ASF
        if b0 == 0x4D, b1 == 0x41, b2 == 0x43, b3 == 0x20 { return ("ape", "APE", false) }         // "MAC "
        if b0 == 0x23, b1 == 0x21, b2 == 0x41, b3 == 0x4D { return ("amr", "AMR", false) }         // #!AM

        // ISO BMFF：4 字节长度 + 'ftyp'
        if b.count >= 12, b[4] == 0x66, b[5] == 0x74, b[6] == 0x79, b[7] == 0x70 {
            let brand = String(bytes: b[8..<12], encoding: .ascii) ?? ""
            if brand.hasPrefix("M4B") { return ("m4b", "M4B", true) }
            if brand == "qt  " { return ("mov", "QuickTime", true) }
            return ("m4a", "M4A", true)
        }

        // MPEG 帧同步 / ADTS
        if b0 == 0xFF, (b1 & 0xE0) == 0xE0 {
            // ADTS：0xFFF1 / 0xFFF9，layer 字段为 00
            if (b1 & 0xF6) == 0xF0 { return ("aac", "AAC", true) }
            return ("mp3", "MP3", true)
        }

        return nil
    }

    // MARK: - 能不能真播（唯一权威判据）

    struct DecodeVerdict {
        let ok: Bool
        let duration: Double
        let detail: String
    }

    /// 让系统真去打开一次：拿到时长才算能播。
    /// 传入的文件 URL 必须带正确扩展名，否则会误判（见类型注释）。
    static func canDecode(_ url: URL) async -> DecodeVerdict {
        var assetPlayable = false
        var duration: Double = 0
        var detail = ""

        let asset = AVURLAsset(url: url)
        do {
            assetPlayable = try await asset.load(.isPlayable)
            let loaded = try await asset.load(.duration)
            let seconds = loaded.seconds
            duration = seconds.isFinite ? seconds : 0
        } catch {
            let ns = error as NSError
            detail = "\(ns.domain) \(ns.code)"
        }

        if assetPlayable, duration > 0.2 {
            return DecodeVerdict(ok: true, duration: duration, detail: "")
        }

        // AVAsset 偶尔对正常文件给不出时长（无 Xing 头的 VBR、极短音频等），
        // 再用 AVAudioPlayer 兜一次：任一条路能打开就算能播，绝不误杀好文件。
        if let player = try? AVAudioPlayer(contentsOf: url), player.duration > 0.2 {
            return DecodeVerdict(ok: true, duration: player.duration, detail: "")
        }

        return DecodeVerdict(ok: false, duration: duration,
                             detail: detail.isEmpty ? "系统解码器打不开这个文件" : detail)
    }

    /// 磁盘上这份文件的"一行体检结论"，用在播放页失败卡片上。
    static func summaryLine(for url: URL) -> String {
        guard let info = inspect(url) else { return "文件读不出来（可能已被删除）" }
        return "文件 \(info.summary) · 头 \(info.headHex)"
    }
}
