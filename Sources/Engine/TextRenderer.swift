import CoreImage
import UIKit

/// Draws titles and captions. Results are cached, so only animated words cost anything per frame.
enum TextRenderer {
    private static let cache: NSCache<NSString, CIImage> = { let c = NSCache<NSString, CIImage>(); c.countLimit = 160; return c }()

    static func color(_ c: RGBA, _ k: Double = 1) -> UIColor { UIColor(red: c.r, green: c.g, blue: c.b, alpha: c.a * k) }

    /// `progress` is 0...1 through the caption, for word-by-word styles.
    static func image(_ s: TextStyle, canvas: CGSize, progress: Double, quality: CGFloat = 1) -> CIImage? {
        let words = CaptionTools.words(s.text)
        guard !words.isEmpty else { return nil }
        var state = -1
        switch s.wordMode {
        case .none: break
        case .typewriter: state = min(s.text.count, Int(Double(s.text.count) * min(1, progress * 1.25)) + 1)
        default: state = CaptionTools.activeWord(words, at: progress)
        }
        let key = "\(s.hashValue)|\(state)|\(Int(canvas.width))x\(Int(canvas.height))|\(quality)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let cg = draw(s, canvas: canvas, state: state, words: words, quality: quality) else { return nil }
        let ci = CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
            .transformed(by: CGAffineTransform(scaleX: 1 / quality, y: 1 / quality))
        cache.setObject(ci, forKey: key)
        return ci
    }

    private static func draw(_ s: TextStyle, canvas: CGSize, state: Int, words: [String], quality: CGFloat) -> CGImage? {
        let px = max(4, canvas.height * s.size)
        let font = UIFont(name: s.font, size: px) ?? .systemFont(ofSize: px, weight: .bold)
        var str = s.wordMode == .oneWord && state >= 0 ? words[state] : s.text
        if s.uppercase { str = str.uppercased() }
        let para = NSMutableParagraphStyle()
        para.alignment = s.align == .left ? .left : s.align == .right ? .right : .center
        para.lineSpacing = px * s.lineSpacing
        para.lineBreakMode = .byWordWrapping
        let full = NSRange(location: 0, length: (str as NSString).length)
        let base: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: para, .kern: px * s.letterSpacing, .foregroundColor: color(s.color)]
        let fill = NSMutableAttributedString(string: str, attributes: base)

        // Which characters belong to the word that is on now
        var active: NSRange?
        if state >= 0, s.wordMode != .oneWord, s.wordMode != .typewriter {
            let ns = str as NSString
            var pos = 0
            for i in 0...state where i < words.count {
                let w = s.uppercase ? words[i].uppercased() : words[i]
                let r = ns.range(of: w, range: NSRange(location: pos, length: ns.length - pos))
                guard r.location != NSNotFound else { break }
                pos = NSMaxRange(r)
                active = r
            }
        }
        var visible = full
        if s.wordMode == .reveal, let a = active { visible = NSRange(location: 0, length: NSMaxRange(a)) }
        if s.wordMode == .typewriter {
            let cut = str.index(str.startIndex, offsetBy: min(state, str.count))
            visible = NSRange(str.startIndex..<cut, in: str)
        }
        if s.wordMode == .highlight, let a = active { fill.addAttribute(.foregroundColor, value: color(s.accent), range: a) }
        let hidden = NSRange(location: NSMaxRange(visible), length: full.length - NSMaxRange(visible))
        if hidden.length > 0 { fill.addAttribute(.foregroundColor, value: UIColor.clear, range: hidden) }

        // Layout
        func manager(_ a: NSAttributedString) -> (NSTextStorage, NSLayoutManager, NSTextContainer) {
            let st = NSTextStorage(attributedString: a), lm = NSLayoutManager()
            let tc = NSTextContainer(size: CGSize(width: max(20, canvas.width * s.width), height: 100_000))
            tc.lineFragmentPadding = 0
            lm.addTextContainer(tc); st.addLayoutManager(lm)
            return (st, lm, tc)
        }
        let main = manager(fill)
        let glyphs = main.1.glyphRange(for: main.2)
        let used = main.1.usedRect(for: main.2)
        guard used.width > 0, used.height > 0 else { return nil }
        let strokeW = px * s.stroke
        let pad = px * 0.35 + strokeW + px * max(s.shadow * 0.25, s.glow * 0.7)
        let size = CGSize(width: ceil(used.width + pad * 2), height: ceil(used.height + pad * 2))
        let origin = CGPoint(x: pad - used.minX, y: pad - used.minY)

        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = quality; fmt.opaque = false; fmt.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: fmt).image { rc in
            let ctx = rc.cgContext
            if s.background.a > 0 {
                let r = used.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -px * 0.3, dy: -px * 0.16)
                color(s.background).setFill()
                UIBezierPath(roundedRect: r, cornerRadius: min(r.height, r.width) / 2 * s.corner).fill()
            }
            if s.wordMode == .box, let a = active {
                let g = main.1.glyphRange(forCharacterRange: a, actualCharacterRange: nil)
                let r = main.1.boundingRect(forGlyphRange: g, in: main.2).offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -px * 0.12, dy: -px * 0.02)
                color(s.accent).setFill()
                UIBezierPath(roundedRect: r, cornerRadius: px * 0.18).fill()
            }
            func shadowed(_ body: () -> Void) {
                ctx.saveGState()
                if s.glow > 0 { ctx.setShadow(offset: .zero, blur: px * s.glow * 0.7 * quality, color: color(s.accent).cgColor) }
                else if s.shadow > 0 { ctx.setShadow(offset: CGSize(width: 0, height: px * 0.05 * quality), blur: px * s.shadow * 0.25 * quality, color: UIColor.black.withAlphaComponent(min(1, 0.35 + s.shadow * 0.65)).cgColor) }
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                body()
                ctx.endTransparencyLayer()
                ctx.restoreGState()
            }
            shadowed {
                if strokeW > 0 {
                    let line = NSMutableAttributedString(attributedString: fill)
                    line.addAttributes([.strokeColor: color(s.strokeColor), .strokeWidth: s.stroke * 200, .foregroundColor: color(s.strokeColor)], range: full)
                    if hidden.length > 0 { line.addAttributes([.strokeColor: UIColor.clear, .foregroundColor: UIColor.clear], range: hidden) }
                    ctx.setLineJoin(.round)
                    let o = manager(line)
                    o.1.drawGlyphs(forGlyphRange: o.1.glyphRange(for: o.2), at: origin)
                }
                main.1.drawGlyphs(forGlyphRange: glyphs, at: origin)
            }
        }.cgImage
    }
}

/// Fonts: the iPhone's own plus any the user imports.
enum FontLibrary {
    static let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Fonts", isDirectory: true)
    static let builtIn: [(String, String)] = [
        ("Helvetica Bold", "HelveticaNeue-Bold"), ("Helvetica Cond", "HelveticaNeue-CondensedBlack"), ("Avenir Heavy", "AvenirNext-Heavy"),
        ("Avenir Cond", "AvenirNextCondensed-Heavy"), ("Futura", "Futura-Bold"), ("Futura Cond", "Futura-CondensedExtraBold"),
        ("Impact style", "Impact"), ("Rounded", "ArialRoundedMTBold"), ("Marker", "MarkerFelt-Wide"), ("Chalk", "Chalkduster"),
        ("Typewriter", "AmericanTypewriter-Bold"), ("Courier", "Courier-Bold"), ("Menlo", "Menlo-Bold"), ("Georgia", "Georgia-Bold"),
        ("Didot", "Didot-Bold"), ("Baskerville", "Baskerville-Bold"), ("Copperplate", "Copperplate-Bold"), ("Papyrus", "Papyrus"),
        ("Snell", "SnellRoundhand-Bold"), ("Savoye", "SavoyeLetPlain"), ("Noteworthy", "Noteworthy-Bold"), ("Phosphate", "Phosphate-Inline"),
        ("Party", "PartyLetPlain"), ("Bradley Hand", "BradleyHandITCTT-Bold"), ("Trebuchet", "TrebuchetMS-Bold"), ("Gill Sans", "GillSans-UltraBold"),
    ].filter { UIFont(name: $0.1, size: 12) != nil }
    static private(set) var imported: [(String, String)] = []

    static func loadImported() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for u in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] { register(u) }
    }

    @discardableResult
    static func register(_ url: URL) -> String? {
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        guard let ds = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor], let d = ds.first,
              let ps = CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute) as? String else { return nil }
        let shown = CTFontDescriptorCopyAttribute(d, kCTFontDisplayNameAttribute) as? String ?? ps
        if !imported.contains(where: { $0.1 == ps }) { imported.append((shown, ps)) }
        return ps
    }

    static func add(_ url: URL) throws -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = folder.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.copyItem(at: url, to: dest)
        return register(dest)
    }
}

/// Imported .cube looks, shared by all projects.
enum LUTLibrary {
    static let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("LUTs", isDirectory: true)
    private static let lock = NSLock()
    private static var loaded: [String: CubeLUT] = [:]

    static var names: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.lowercased().hasSuffix(".cube") }.sorted()
    }

    static func lut(_ look: String) -> CubeLUT? {
        guard look.hasPrefix("file:") else { return nil }
        let name = String(look.dropFirst(5))
        lock.lock(); defer { lock.unlock() }
        if let l = loaded[name] { return l }
        guard let d = try? Data(contentsOf: folder.appendingPathComponent(name)), let l = CubeLUT(String(decoding: d, as: UTF8.self)) else { return nil }
        loaded[name] = l
        return l
    }

    static func add(_ url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let d = try Data(contentsOf: url)
        guard CubeLUT(String(decoding: d, as: UTF8.self)) != nil else { throw EditError("That isn't a 3D .cube file.") }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try d.write(to: folder.appendingPathComponent(url.lastPathComponent))
        return "file:" + url.lastPathComponent
    }
}

struct EditError: LocalizedError {
    let text: String
    init(_ t: String) { text = t }
    var errorDescription: String? { text }
}
