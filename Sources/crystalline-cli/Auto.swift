import CoreGraphics
import Foundation
import CrystallineCore

/// The commands an AI drives: auto, look, develop and taste.
enum Auto {
    static let usage = """
    Let an AI develop photos:
           crystalline-cli auto PHOTO_OR_FOLDER ... -o FOLDER [--look "TEXT"] [--like PICTURE ...]
                   [--film ID ...] [--border edge|bleed|carrier] [--size LONG_EDGE] [--as jpeg|heic|png|tiff]
                   [--raw linear|macos] [--reviews 0-3] [--plan-only] [--no-taste] [--ai claude|api] [--model NAME]
           crystalline-cli taste ["A PREFERENCE TO REMEMBER"]
      Reduced copies of the photos and of --like pictures, a small full-size piece of each test print, your taste, and your
      saved films' names and descriptions go to Claude. --no-taste leaves out your taste and films.
      File names, places and other metadata are never sent.
    Let an AI agent, or a person, write the recipes:
           crystalline-cli look PHOTO_OR_FOLDER ... -o FOLDER [--look "TEXT"] [--raw linear|macos]
                   previews, instructions and a plan.json to fill in
           crystalline-cli develop PLAN.json -o FOLDER [--preview] [--raw linear|macos]
                   develop the plan; --preview makes quick comparisons only
      --raw macos lets macOS finish RAW photos before the film sees them. The plan remembers it.
    """

    struct Options {
        var inputs: [String] = [], out: URL?, look = "", likes: [URL] = [], films: [String] = [], base = DevelopSettings(), export = ExportOptions()
        var raw: RawMode?, reviews = 1, planOnly = false, taste = true, ai: String?, model: String?, preview = false
    }

    static func run(_ command: String, _ args: [String]) throws {
        if command == "taste" { return try taste(args) }
        let o = try parse(args)
        guard let out = o.out else { throw EngineError("Say where to put the results with -o FOLDER.") }
        switch command {
        case "auto": try auto(o, out)
        case "look": try look(o, out)
        default: try develop(o, out)
        }
    }

    static func parse(_ list: [String]) throws -> Options {
        var args = list, o = Options()
        while !args.isEmpty {
            let a = args.removeFirst()
            func next() throws -> String { if args.isEmpty { throw EngineError("\(a) needs a value.") }; return args.removeFirst() }
            func bad(_ v: String) -> EngineError { EngineError("\(a) can't be “\(v)”.\n\(usage)") }
            switch a {
            case "-o": o.out = URL(fileURLWithPath: try next())
            case "--look": o.look = try next()
            case "--like": o.likes.append(URL(fileURLWithPath: try next()))
            case "--film": o.films.append(try next())
            case "--border": let v = try next(); guard let b = FilmBorder(rawValue: v) else { throw bad(v) }; o.base.border = b
            case "--size": let v = try next(); guard let n = Int(v), n >= 200, n <= 20000 else { throw bad(v) }; o.base.scanSize = n
            case "--as": let v = try next(); guard let f = ExportFormat(rawValue: v) else { throw bad(v) }; o.export.format = f
            case "--raw": let v = try next(); guard let r = RawMode(rawValue: v) else { throw bad(v) }; o.raw = r
            case "--reviews": let v = try next(); guard let n = Int(v), (0...3).contains(n) else { throw bad(v) }; o.reviews = n
            case "--ai": let v = try next(); guard ["claude", "api"].contains(v) else { throw bad(v) }; o.ai = v
            case "--model": o.model = try next()
            case "--plan-only": o.planOnly = true
            case "--preview": o.preview = true
            case "--no-taste": o.taste = false
            default: if a.hasPrefix("-") { throw EngineError("Unknown option \(a).\n\(usage)") }; o.inputs.append(a)
            }
        }
        return o
    }

    static func brief(_ o: Options) throws -> Brief {
        // Saved films carry the person's own words, so --no-taste leaves them out unless asked for by name.
        var stocks = FilmStock.builtIn + Taste.customStocks().filter { o.taste || o.films.contains($0.id) }
        if let odd = o.films.first(where: { id in !stocks.contains { $0.id == id } }) { throw EngineError("There is no film called “\(odd)”. Try --list.") }
        if !o.films.isEmpty { stocks = stocks.filter { o.films.contains($0.id) } }
        return Brief(stocks: stocks, look: o.look, taste: o.taste ? Taste.notes() : "", habits: o.taste ? Taste.habits() : [])
    }

    /// Opens every photo it can; says which it couldn't.
    static func shots(_ o: Options) throws -> (shots: [AutoDevelop.Shot], failed: Int) {
        var files: [URL] = []
        for p in o.inputs {
            let u = URL(fileURLWithPath: p).standardizedFileURL
            var folder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &folder) else { throw EngineError("\(p) doesn't exist.") }
            files += folder.boolValue ? try FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: .skipsHiddenFiles).filter(PhotoLoader.isSupported)
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending } : [u]
        }
        var seen = Set<String>(); files = files.filter { seen.insert($0.path).inserted }
        if files.isEmpty { throw EngineError("Give me at least one photo.\n\(usage)") }
        if files.count > 200 { throw EngineError("That's \(files.count) photos. Do 200 or fewer at a time.") }
        var out: [AutoDevelop.Shot] = [], failed = 0
        for f in files {
            do { out.append(try AutoDevelop.Shot(number: out.count + 1, url: f, raw: o.raw ?? .linear)) } catch { failed += 1; warn("Skipped \(f.lastPathComponent): \(error.localizedDescription)") }
        }
        if out.isEmpty { throw EngineError("None of the photos could be opened.") }
        return (out, failed)
    }

    static func warn(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

    static func printer(_ o: Options) throws -> Printer {
        if o.ai != "api", let c = ClaudeCommand(model: o.model) { return c }
        if o.ai != "claude", let c = ClaudeAPI(model: o.model) { return c }
        throw EngineError(o.ai == "claude" ? "I can't find the claude command. Install Claude Code, or use --ai api."
            : "\(o.ai == nil ? "This needs an AI. Install Claude Code and sign in, or set" : "Set") ANTHROPIC_API_KEY. You can also use “look” and “develop” with any AI agent.")
    }

    static func auto(_ o: Options, _ out: URL) throws {
        var job = AutoDevelop(brief: try brief(o)); job.base = o.base; job.references = o.likes
        let ai = try printer(o), (photos, failed) = try shots(o)
        print("Sending reduced copies of \(photos.count) photo\(photos.count == 1 ? "" : "s") to \(ai.name).")
        let plan = try job.plan(photos, with: ai, reviews: o.reviews) { print($0); fflush(stdout) }
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let saved = try save(plan, in: out)
        print("\nThe look: \(plan.look.plainLine)\n")
        if o.planOnly {
            for (s, r) in zip(photos, plan.recipes) { describe(s.url, r, job.brief.stocks) }
            print("Wrote \(saved.path)"); if failed > 0 { exit(1) }
            return
        }
        try finish(plan, photos, job.brief.stocks, o, out, failed: failed)
    }

    static func save(_ plan: Plan, in out: URL) throws -> URL {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        let u = free(out, "plan", "json"); try e.encode(plan).write(to: u); return u
    }

    /// Never overwrite anything.
    static func free(_ folder: URL, _ name: String, _ ext: String) -> URL {
        var u = folder.appendingPathComponent("\(name).\(ext)"), n = 2
        while FileManager.default.fileExists(atPath: u.path) { u = folder.appendingPathComponent("\(name) \(n).\(ext)"); n += 1 }
        return u
    }

    static func describe(_ url: URL, _ r: Recipe, _ stocks: [FilmStock]) {
        print("\(url.lastPathComponent): \(stocks.first { $0.id == r.stock }?.name ?? r.stock)\(r.paper == "scan" ? "" : ", \(r.paper) paper")\(r.raw == RawMode.macos.rawValue ? ", macOS RAW" : "")\(r.summary.isEmpty ? "" : ", " + r.summary)")
        if !r.why.isEmpty { print("    \(r.why.plainLine)") }
    }

    static func finish(_ plan: Plan, _ photos: [AutoDevelop.Shot], _ stocks: [FilmStock], _ o: Options, _ out: URL, failed already: Int = 0) throws {
        var failed = already, pairs: [CGImage] = []
        let engine = FilmEngine(gpu: try GPU.shared.get())
        for (s, r) in zip(photos, plan.recipes) {
            autoreleasepool {
                defer { s.loader.forget() }
                do {
                    let look = try r.settings(stocks: stocks, base: o.base)
                    describe(s.url, r, stocks)
                    pairs.append(try Preview.comparison(s.url, s.loader, look, engine: engine, height: 700, detail: o.preview))
                    if o.preview { return }
                    let dest = free(out, "\(s.url.deletingPathExtension().lastPathComponent)-\(r.stock)".fileSafe, o.export.format.fileExtension)
                    try engine.load(s.loader.scene(look)); try engine.render(look)
                    try Exporter.save(engine, source: s.url, to: dest, options: o.export, settings: look)
                    print("    → \(dest.lastPathComponent), \(engine.size.width)×\(engine.size.height)"); fflush(stdout)
                } catch { failed += 1; warn("Couldn't develop \(s.url.lastPathComponent): \(error.localizedDescription)") }
            }
        }
        if let sheet = Preview.overview(pairs) {
            let u = free(out, o.preview ? "preview" : "before and after", "jpg"); try Preview.jpeg(sheet, quality: 0.9).write(to: u); print("\nComparison: \(u.path)")
        }
        if failed > 0 { warn("\(failed) photo\(failed == 1 ? "" : "s") failed."); exit(1) }
    }

    /// Where this program is, so the instructions work from any folder.
    static var program: String { Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? CommandLine.arguments[0] }

    static func look(_ o: Options, _ out: URL) throws {
        let b = try brief(o), (photos, failed) = try shots(o)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var text = b.instructions + "\n\n" + b.request + "\n\nPhotos:\n"
        for s in photos {
            let u = free(out, "photo \(s.number)", "jpg"); try Preview.jpeg(Preview.original(s.url, long: 1400)).write(to: u)
            text += "- \(u.lastPathComponent): \(s.reading.text)\n"
        }
        for l in o.likes { let u = free(out, "liked", "jpg"); try Preview.jpeg(Preview.original(l, long: 900)).write(to: u); text += "- \(u.lastPathComponent): a picture whose look they like. It gets no recipe.\n" }
        text += "\nControls:\n" + Recipe.controls.map { "- \($0.key): \($0.range.lowerBound) to \($0.range.upperBound), normally \($0.home). \($0.help)" }.joined(separator: "\n")
        text += "\n- format: \(FilmFormat.allCases.map(\.rawValue).joined(separator: ", ")). Smaller film shows more grain.\n"
        if photos.contains(where: { $0.raw != nil }) { text += "- raw: how a RAW photo is read, `linear` or `macos`. The measurements above were made this way, so keep it.\n" }
        let plan = try save(Plan(look: "", recipes: photos.map { var r = Recipe(photo: $0.number, stock: b.stocks[0].id); r.raw = $0.raw; return r }, files: photos.map(\.url.path)), in: out)
        text += "\nWhat to do: open every photo, then edit \(plan.lastPathComponent), keeping `files` as it is. Try it with `\"\(program)\" develop \"\(plan.path)\" -o \"\(out.path)\" --preview`, open the comparison (original, print, and a piece at full size to judge grain), and correct the recipes. Then run it without `--preview`.\n"
        let u = free(out, "brief", "md"); try text.write(to: u, atomically: true, encoding: .utf8)
        print("Read \(u.path), look at the photos beside it, then edit \(plan.path)"); if failed > 0 { exit(1) }
    }

    static func develop(_ o: Options, _ out: URL) throws {
        guard o.inputs.count == 1 else { throw EngineError("Give me one plan.json.\n\(usage)") }
        var plan: Plan
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: o.inputs[0])) else { throw EngineError("I can't open \(o.inputs[0]).") }
        do { plan = try JSONDecoder().decode(Plan.self, from: data) } catch { throw EngineError("\(o.inputs[0]) isn't a plan I can read: \(explain(error))") }
        guard let files = plan.files, !files.isEmpty else { throw EngineError("The plan has no list of files.") }
        if let r = o.raw { for i in plan.recipes.indices { plan.recipes[i].raw = r.rawValue } }
        let stocks = FilmStock.builtIn + Taste.customStocks(), good = try plan.checked(for: 1...files.count, stocks: stocks)
        let photos = try zip(files, good.recipes).map { try AutoDevelop.Shot(number: $1.photo, url: URL(fileURLWithPath: $0), raw: $1.raw.flatMap(RawMode.init) ?? .linear) }
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try finish(good, photos, stocks, o, out)
    }

    static func taste(_ args: [String]) throws {
        if let line = args.first, args.count == 1, !line.hasPrefix("-") { try Taste.remember(line); print("Saved.") }
        else if !args.isEmpty { throw EngineError("Put the preference in quotes.") }
        let notes = Taste.notes(), habits = Taste.habits()
        print("Your taste (\(Taste.file.path)):\n\(notes.isEmpty ? "  nothing written yet" : notes)")
        if !habits.isEmpty { print("\nFrom photos you developed in the app:\n" + habits.map { "- " + $0 }.joined(separator: "\n")) }
    }
}
