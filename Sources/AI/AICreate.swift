import Foundation
import Security

enum AIKind: String, CaseIterable, Identifiable {
    case image = "Image", video = "Video", music = "Music", sound = "Sound FX", voice = "Voice"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .image: return "photo"
        case .video: return "video"
        case .music: return "music.note"
        case .sound: return "speaker.wave.3"
        case .voice: return "person.wave.2"
        }
    }
    var hint: String {
        switch self {
        case .image: return "A neon-lit street in the rain at night, cinematic"
        case .video: return "Slow drone shot over misty mountains at sunrise"
        case .music: return "Laid-back lo-fi beat with warm piano, 80 bpm"
        case .sound: return "Heavy wooden door creaking open"
        case .voice: return "Type exactly what you want said"
        }
    }
}

struct AIModel: Identifiable, Hashable {
    var id: String
    var title: String
    var paid: Bool
    var price: String
    var voices: [String]
    static let free = AIModel(id: "", title: "Free (no key)", paid: false, price: "1 image every 45 s", voices: [])
}

/// Makes media from a prompt with Pollinations. Never touches the user's clips.
enum AIService {
    static let host = "https://gen.pollinations.ai"
    struct Wait: Error { var seconds: Double }

    private struct Model: Decodable {
        var name: String
        var title: String?
        var paid_only: Bool?
        var output_modalities: [String]?
        var input_modalities: [String]?
        var supported_endpoints: [String]?
        var voices: [String]?
        var pricing: [String: String]?
        var health: Health?
        struct Health: Decodable { var status: String? }
    }
    private struct Lossy: Decodable {
        var model: Model?
        init(from d: Decoder) throws { model = try? Model(from: d) }
    }

    static func models(_ kind: AIKind) async throws -> [AIModel] {
        let path = kind == .image || kind == .video ? "/image/models" : "/audio/models"
        let (d, _) = try await URLSession.shared.data(from: URL(string: host + path)!)
        return try parse(d, kind)
    }

    static func parse(_ d: Data, _ kind: AIKind) throws -> [AIModel] {
        let all = try JSONDecoder().decode([Lossy].self, from: d).compactMap(\.model)
        let want: [Model] = all.filter { m in
            guard !m.name.hasPrefix("community/"), m.health?.status ?? "healthy" != "down" else { return false }
            let outs = m.output_modalities ?? [], ends = m.supported_endpoints ?? [], n = m.name.lowercased()
            let fromText = m.input_modalities?.contains("text") ?? true
            let music = n.contains("music") || n.contains("lyria") || n.contains("stable-audio")
            let fx = n.contains("sfx") || n.contains("text-to-sound")
            switch kind {
            case .image: return fromText && outs.contains("image")
            case .video: return fromText && outs.contains("video") && !["edit", "lipsync", "replace", "upscale", "avatar", "sfx"].contains { n.contains($0) }
            case .music: return ends.contains("/audio/{text}") && music
            case .sound: return ends.contains("/audio/{text}") && fx
            case .voice: return ends.contains("/audio/{text}") && !(m.voices ?? []).isEmpty && !music && !fx
            }
        }
        func cost(_ m: Model) -> Double {
            for k in ["completionVideoSeconds", "completionAudioSeconds", "completionImageTokens"] { if let v = m.pricing?[k].flatMap(Double.init), v >= 0.0005 { return v } }
            return 1000
        }
        // Cheapest first, so nobody picks an expensive model by accident.
        let sorted = want.sorted { a, b in
            let pa = a.paid_only ?? false, pb = b.paid_only ?? false
            return pa != pb ? !pa : cost(a) != cost(b) ? cost(a) < cost(b) : a.name < b.name
        }
        return sorted.map { m in
            AIModel(id: m.name, title: m.title ?? m.name, paid: m.paid_only ?? false, price: price(m.pricing ?? [:]), voices: m.voices ?? [])
        }
    }

    static func price(_ p: [String: String]) -> String {
        func v(_ k: String) -> Double? { p[k].flatMap(Double.init) }
        if let s = v("completionVideoSeconds") { return String(format: "about $%.2f a second", s) }
        if let s = v("completionAudioSeconds") { return String(format: "about $%.3f a second", s) }
        if let s = v("completionImageTokens"), s >= 0.0005 { return String(format: "about $%.3f each", s) }
        return "priced by size"
    }

    static func request(_ kind: AIKind, prompt: String, model: AIModel, key: String, width: Int, height: Int, seconds: Int, voice: String, seed: Int) -> URLRequest {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_~")
        let text = prompt.addingPercentEncoding(withAllowedCharacters: allowed) ?? "image"
        let free = kind == .image && (key.isEmpty || model.id.isEmpty)
        var c = URLComponents(string: free ? "https://image.pollinations.ai" : host)!
        c.percentEncodedPath = (free ? "/prompt/" : kind == .image || kind == .video ? "/image/" : "/audio/") + text
        var q: [URLQueryItem] = []
        switch kind {
        case .image: q = [.init(name: "width", value: "\(width)"), .init(name: "height", value: "\(height)"), .init(name: "seed", value: "\(seed)")]
            if free { q.append(.init(name: "nologo", value: "true")) }
        case .video: q = [.init(name: "aspectRatio", value: width >= height ? "16:9" : "9:16"), .init(name: "duration", value: "\(seconds)"), .init(name: "seed", value: "\(seed)")]
        case .music, .sound: q = [.init(name: "duration", value: "\(seconds)")]
        case .voice: if !voice.isEmpty { q = [.init(name: "voice", value: voice)] }
        }
        if !free { q.append(.init(name: "model", value: model.id)) }
        c.queryItems = q
        var r = URLRequest(url: c.url!, timeoutInterval: kind == .video ? 600 : 180)
        if !free { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return r
    }

    /// Runs the request and returns a file ready to import.
    static func create(_ r: URLRequest) async throws -> URL {
        let (tmp, resp) = try await URLSession.shared.download(for: r)
        let http = resp as? HTTPURLResponse
        let type = http?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        guard http?.statusCode == 200, !type.contains("json") else {
            let d = (try? Data(contentsOf: tmp, options: .mappedIfSafe)) ?? Data()
            if d.range(of: Data("FREE_LIMIT".utf8)) != nil {
                throw Wait(seconds: min(120, Double(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 45))
            }
            throw EditError(message(http?.statusCode ?? 0, d))
        }
        let ext: String
        switch type {
        case let t where t.contains("png"): ext = "png"
        case let t where t.contains("webp"): ext = "webp"
        case let t where t.contains("image"): ext = "jpg"
        case let t where t.contains("video"): ext = "mp4"
        case let t where t.contains("wav"): ext = "wav"
        default: ext = "mp3"
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("AI-\(UUID().uuidString.prefix(6)).\(ext)")
        try FileManager.default.moveItem(at: tmp, to: out)
        return out
    }

    static func message(_ code: Int, _ d: Data) -> String {
        let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        let said = (j?["error"] as? [String: Any])?["message"] as? String
        switch code {
        case 401: return "That key wasn't accepted. Check it in the key settings."
        case 402: return "Your Pollinations balance is too low for this model."
        case 403: return "Your key isn't allowed to use this model."
        case 429: return "Too many requests. Wait a moment and try again."
        default: return said.map { "The AI service said: \($0.prefix(200))" } ?? "The AI service didn't answer properly (code \(code)). Try again or pick another model."
        }
    }
}

/// The API key lives in the iPhone's Keychain, never in a project file.
enum KeyStore {
    private static var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "SnoopEdit.Pollinations", kSecAttrAccount: "key"]
    }
    static func load() -> String {
        var q = query
        q[kSecReturnData] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
        return String(decoding: d, as: UTF8.self)
    }
    /// False if the Keychain refused, so the app can say the key will only last until it closes.
    static func save(_ s: String) -> Bool {
        SecItemDelete(query as CFDictionary)
        guard !s.isEmpty else { return true }
        var q = query
        q[kSecValueData] = Data(s.utf8)
        q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}
