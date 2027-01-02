import Foundation

// Checks for NexPlay/Core (run by tools/ci/check.sh and the build's check job).
var failures = 0
var passed = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if ok { passed += 1 } else { failures += 1; print("FAIL line \(line): \(what)") }
}

var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "Europe/Vienna")!
cal.firstWeekday = 2
func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
    cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}
let a = UUID(), b = UUID()
func s(_ g: UUID, _ start: Date, _ seconds: Double) -> PlaySession {
    PlaySession(gameID: g, name: g == a ? "A" : "B", engine: "web", start: start, seconds: seconds)
}
let now = day(2026, 12, 22, 18)

// joining
let pieces = [s(a, day(2026, 12, 22, 10), 600), s(a, day(2026, 12, 22, 10, 12), 600), s(b, day(2026, 12, 22, 10, 23), 60),
              s(a, day(2026, 12, 22, 12), 60)]
let joined = JournalMath.joined(pieces.shuffled())
check(joined.count == 3, "joined \(joined.count)")
check(joined[0].seconds == 1200, "gap isn't counted")
check(JournalMath.joined([s(a, now, .nan), s(a, now, -5), s(a, now, 0)]).isEmpty, "bad pieces dropped")

// midnight split
let split = JournalMath.perDay([s(a, day(2026, 12, 21, 23), 7200)], calendar: cal)
check(split[day(2026, 12, 21)] == 3600 && split[day(2026, 12, 22)] == 3600, "midnight split")
// daylight saving days (23 and 25 hours) add up
for d in [day(2026, 3, 28, 12), day(2026, 10, 24, 12)] {
    let sum = JournalMath.perDay([s(a, d, 172_800)], calendar: cal).values.reduce(0, +)
    check(abs(sum - 172_800) < 1, "dst sum")
}

// streaks
var per: [Date: Double] = [:]
for d in 18...21 { per[day(2026, 12, d)] = 600 }
for d in 1...6 { per[day(2026, 12, d)] = 600 }
check(JournalMath.streak(perDay: per, now: now, calendar: cal) == (4, 6), "today not played yet keeps the streak")
per[day(2026, 12, 22)] = 30
check(JournalMath.streak(perDay: per, now: now, calendar: cal).current == 4, "30 s isn't a day")
per[day(2026, 12, 22)] = 90
check(JournalMath.streak(perDay: per, now: now, calendar: cal).current == 5, "today counts")
check(JournalMath.streak(perDay: per, now: day(2026, 12, 25), calendar: cal).current == 0, "broken")
check(JournalMath.streak(perDay: [:], now: now, calendar: cal) == (0, 0), "empty")

// days, heat
let week = JournalMath.lastDays(7, perDay: per, now: now, calendar: cal)
check(week.count == 7 && week.last?.date == day(2026, 12, 22) && week.first?.date == day(2026, 12, 16), "last 7 days")
let heat = JournalMath.heatWeeks(3, perDay: per, now: now, calendar: cal)
check(heat.count == 3 && heat.allSatisfy { $0.count == 7 }, "heat size")
check(heat[2][0]?.date == day(2026, 12, 21) && heat[2][1]?.seconds == 90 && heat[2][2] == nil, "week starts Monday, future empty")
check([0, 59, 60, 1800, 3600, 10800].map { JournalMath.heat($0) } == [0, 0, 1, 2, 3, 4], "heat levels")

// ranges, shares, hours
let many = [s(a, day(2026, 12, 20), 100), s(b, day(2026, 11, 30), 500), s(b, day(2025, 1, 1), 50)]
check(JournalMath.within(many, range: .week, now: now, calendar: cal).count == 1, "week")
check(JournalMath.within(many, range: .month, now: now, calendar: cal).count == 2, "month")
check(JournalMath.within(many, range: .all, now: now, calendar: cal).count == 3, "all")
let shares = JournalMath.shares(many)
check(shares.first?.id == b && shares.first?.seconds == 550 && shares.first?.sessions == 2, "shares")
let hours = JournalMath.perHour([s(a, day(2026, 12, 20, 9, 30), 3600)], calendar: cal)
check(hours[9] == 1800 && hours[10] == 1800, "per hour")

// search
let kp = SearchFields(title: "Karryn's Prison", developer: "Remtairy", engine: ["MV", "RPG Maker MV"], status: "Playing",
                      tags: ["visual novel", "RPG"], notes: "", rating: 4, flags: ["favorite", "played"])
let pk = SearchFields(title: "Pokémon Clone", engine: ["Ace", "RPG Maker VX Ace"], status: "On Hold", flags: ["unplayed", "new"])
func q(_ t: String, _ f: SearchFields) -> Bool { SearchQuery(t).matches(f) }
check(q("prison", kp) && q("KARRYN remtairy", kp) && !q("prison godot", kp), "words")
check(q("pokemon", pk), "accents")
check(q("engine:mv", kp) && !q("engine:mz", kp) && q("engine:ace", pk) && q("engine:rpgmaker", pk), "engine")
check(q("status:onhold", pk) && q("status:hold", pk) == false && q("status:play", kp), "status")
check(q("tag:\"visual novel\"", kp) && q("tag:rpg", kp) && !q("tag:rpg", pk), "tag")
check(q("rating:4", kp) && !q("rating:5", kp) && !q("stars:1", pk), "rating")
check(q("is:fav", kp) && q("is:unplayed", pk) && !q("is:new", kp), "flags")
check(!q("-prison", kp) && q("-prison", pk) && q("-is:favorite", pk), "excluded")
check(q("status:", kp) && q("", kp) && q("   ", kp), "half-typed filters keep the list")
check(q("maker: ", kp) == false, "a colon in a word")

// fuzzy
check(FuzzyMatch.score("kpr", in: "Karryn's Prison") != nil, "initials")
check(FuzzyMatch.score("xyz", in: "Karryn's Prison") == nil, "no match")
check((FuzzyMatch.score("play", in: "Play Stats") ?? 0) > (FuzzyMatch.score("play", in: "Continue Playing Card") ?? 0), "prefix wins")
check(FuzzyMatch.score("aaa", in: "a long sentence that has letters and more of a") == nil, "scattered letters")

// trophies
var facts = TrophyFacts()
check(TrophyRules.all(facts).allSatisfy { !$0.isUnlocked && $0.fraction == 0 }, "nothing at the start")
facts.hours = 10.04; facts.started = 1
let unlocked = Set(TrophyRules.all(facts).filter(\.isUnlocked).map(\.id))
check(unlocked == ["first", "hours10"], "\(unlocked)")
check(Set(TrophyRules.all(facts).map(\.id)).count == TrophyRules.all(facts).count, "unique ids")
check(TrophyRules.all(facts).first { $0.id == "hours50" }?.progressText == "10 / 50", "progress text")

// macros
var r = MacroRecorder()
r.add(keyCode: 13, down: false, time: 5)          // released before anything was pressed
r.add(keyCode: 90, down: true, time: 10)
r.add(keyCode: 90, down: true, time: 10.1)        // repeat
r.add(keyCode: 90, down: false, time: 10.5)
r.add(keyCode: 37, down: true, time: 11)
let steps = r.finish(time: 12)
check(steps.count == 4 && steps[0].at == 0 && steps[3].keyCode == 37 && !steps[3].down && abs(steps[3].at - 2) < 0.001, "macro \(steps)")
var none = MacroRecorder()
check(none.finish(time: 3).isEmpty, "empty macro")
let macro = GameMacro(name: "m", steps: steps)
check(macro.presses == 2 && abs(macro.duration - 2) < 0.001, "macro numbers")
check((try? JSONDecoder().decode(GameMacro.self, from: JSONEncoder().encode(macro))) == macro, "macro round trip")

// save lists (made with lz-string 1.5.0's compressToBase64: tools/tests/logic/lz.json)
let lz = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "tools/tests/logic/lz.json"))) as! [[String]]
for pair in lz { check(LZString.decompressFromBase64(pair[1]) == pair[0], "lz-string \(pair[0].prefix(30))") }
check(LZString.decompressFromBase64("not base64 !") == nil && LZString.decompressFromBase64("") == nil, "lz-string garbage")
for length in 1..<200 { _ = LZString.decompressFromBase64(String(lz.last![1].prefix(length))) }   // cut files must not crash
let slots = SaveReader.slots(json: "[null,{\"title\":\"Demo\",\"playtime\":\"01:02:03\",\"timestamp\":1700000000000,\"characters\":[[\"a\",0],[\"b\",1]]}]")
check(slots.count == 1 && slots[1]?.playtime == "01:02:03" && slots[1]?.party == 2, "slots")
check(SaveReader.mzDeflate(Data("x\u{9C}abcdefgh".utf8)) == Data("abcd".utf8), "mz wrapper")

// paths: the new lookup against the old one
let fm = FileManager.default
let base = PathResolver.realPath(fm.temporaryDirectory.path)! + "/nexpaths-\(UUID().uuidString)"
let game = base + "/game"
for dir in ["www/img/Pictures", "www/data", "www/save", "caf\u{E9}", "big"] { try! fm.createDirectory(atPath: game + "/" + dir, withIntermediateDirectories: true) }
for file in ["www/index.html", "www/img/Pictures/Hero_A.png", "www/data/Map001.json", "caf\u{E9}/x.txt"] { fm.createFile(atPath: game + "/" + file, contents: Data("x".utf8)) }
fm.createFile(atPath: base + "/secret.txt", contents: Data())
try! fm.createSymbolicLink(atPath: game + "/out", withDestinationPath: base)
try! fm.createSymbolicLink(atPath: game + "/in", withDestinationPath: game + "/www")
func old(_ urlPath: String, _ rootPath: String) -> String? {
    var path = rootPath
    for part in urlPath.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init) {
        if part == "." || part == ".." { return nil }
        var next = (path as NSString).appendingPathComponent(part)
        if !fm.fileExists(atPath: next), let names = try? fm.contentsOfDirectory(atPath: path) {
            let wanted = part.precomposedStringWithCanonicalMapping
            if let match = names.first(where: { $0.caseInsensitiveCompare(part) == .orderedSame })
                ?? names.first(where: { $0.precomposedStringWithCanonicalMapping.caseInsensitiveCompare(wanted) == .orderedSame }) {
                next = (path as NSString).appendingPathComponent(match)
            }
        }
        if fm.fileExists(atPath: next) {
            guard let real = PathResolver.realPath(next), real == rootPath || real.hasPrefix(rootPath + "/") else { return nil }
        }
        path = next
    }
    return path
}
let resolver = PathResolver(root: game)
let asks = ["", "/", "/www/index.html", "/WWW/Index.HTML", "/www/img/pictures/hero_a.PNG", "\\www\\IMG\\Pictures\\hero_a.png", "/www/data/missing.json",
            "/www/new/folder/file.txt", "/../secret.txt", "/www/../../secret.txt", "/out/secret.txt", "/out", "/OUT/secret.txt", "/in/index.html", "/in/data/map001.json",
            "/cafe\u{301}/X.txt", "/CAF\u{C9}/x.txt", "/www/./index.html", "/www//index.html", "/www/save"]
for round in 1...2 { for ask in asks { check(resolver.resolve(ask) == old(ask, game), "path \(ask) round \(round): \(resolver.resolve(ask) ?? "nil") / \(old(ask, game) ?? "nil")") } }
fm.createFile(atPath: game + "/www/data/Late.json", contents: Data())
check(resolver.resolve("/www/data/late.json")?.hasSuffix("Late.json") == true, "a new file is found without a reset")
try! fm.removeItem(atPath: game + "/www/img")
resolver.reset()
check(resolver.resolve("/www/IMG/Pictures/hero_a.png") == old("/www/IMG/Pictures/hero_a.png", game), "after a delete")
for i in 0..<15_000 { fm.createFile(atPath: game + "/big/Pose_\(i).png", contents: nil) }
func time(_ n: Int, _ body: (Int) -> Void) -> Double { let t = Date(); for i in 0..<n { body(i) }; return Date().timeIntervalSince(t) / Double(n) * 1e6 }
_ = resolver.resolve("/big/x")
print(String(format: "path lookup, 15 000 files, other capitals: %.0f µs before, %.1f µs now; right capitals: %.1f µs before, %.1f µs now",
             time(40) { _ = old("/big/pose_\($0 * 300).png", game) }, time(4000) { _ = resolver.resolve("/big/pose_\($0).png") },
             time(4000) { _ = old("/big/Pose_\($0).png", game) }, time(4000) { _ = resolver.resolve("/big/Pose_\($0).png") }))
try? fm.removeItem(atPath: base)

// 12.0.0: NexPlay's JIT connection swaps the addresses; both checksums must stay right.
func sum16(_ b: [UInt8]) -> UInt32 { var t: UInt32 = 0; for i in stride(from: 0, to: b.count - 1, by: 2) { t += UInt32(b[i]) << 8 | UInt32(b[i + 1]) }; if b.count % 2 == 1 { t += UInt32(b[b.count - 1]) << 8 }; while t >> 16 != 0 { t = (t & 0xffff) + (t >> 16) }; return t }
var ip: [UInt8] = [0x45, 0, 0, 43, 1, 2, 0x40, 0, 64, 6, 0, 0, 10, 7, 1, 1, 10, 7, 0, 1]
let ipSum = ~UInt16(sum16(ip)); ip[10] = UInt8(ipSum >> 8); ip[11] = UInt8(ipSum & 0xff)
var tcp: [UInt8] = [0xc0, 1, 0xf2, 0x7e, 0, 0, 0, 1, 0, 0, 0, 0, 0x50, 2, 0xff, 0xff, 0, 0, 0, 0, 7, 8, 9]
let tcpSum = ~UInt16(sum16(Array(ip[12..<20]) + [0, 6, 0, 23] + tcp)); tcp[16] = UInt8(tcpSum >> 8); tcp[17] = UInt8(tcpSum & 0xff)
let turned = [UInt8](LoopbackPacket.turnedAround(Data([9]) .dropFirst() + Data(ip + tcp)) ?? Data())
check(turned.count == 43 && Array(turned[12..<20]) == [10, 7, 0, 1, 10, 7, 1, 1], "sender and receiver swapped")
check(sum16(Array(turned[0..<20])) == 0xffff && sum16(Array(turned[12..<20]) + [0, 6, 0, 23] + Array(turned[20...])) == 0xffff, "checksums still right")
check(LoopbackPacket.turnedAround(Data([0x60] + [UInt8](repeating: 0, count: 39))) == nil && LoopbackPacket.turnedAround(Data([0x45])) == nil, "only whole IPv4 packets")

// 11.2.0: Test Link.
func link(_ text: String) -> LinkRequest? { if case .done(let r) = LinkRequest.parse(Data(text.utf8)) { return r }; return nil }
let asked = link("POST /api/keys?find=a%20b+c&x HTTP/1.1\r\nHost: 10.0.0.9:8300\r\nContent-Length: 4\r\nX-Nex-Key: abc\r\n\r\nbodyX")
check(asked?.path == "/api/keys" && asked?.query["find"] == "a b c" && asked?.query["x"] == "" && asked?.headers["x-nex-key"] == "abc" && asked?.body == Data("body".utf8), "request read")
check(asked?.hostIsDevice == true && link("GET / HTTP/1.1\r\nHost: evil.example:8300\r\n\r\n")?.hostIsDevice == false && link("GET / HTTP/1.1\r\n\r\n")?.hostIsDevice == false, "only the device's own address")
if case .more = LinkRequest.parse(Data("POST / HTTP/1.1\r\nContent-Length: 9\r\n\r\nabc".utf8)) { check(true, "waits for the body") } else { check(false, "waits for the body") }
for bad in ["nonsense\r\n\r\n", "POST / HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n", "POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n", "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n", String(repeating: "a", count: 20_000)] {
    if case .bad = LinkRequest.parse(Data(bad.utf8)) { check(true, "refused") } else { check(false, "refused: \(bad.prefix(40))") }
}
check(["10.0.0.4", "192.168.1.2", "172.20.0.1", "169.254.3.3", "127.0.0.1", "fe80::1%en0", "fd12::3", "::ffff:10.0.0.4", "::1"].allSatisfy(LinkRequest.isLocalAddress), "home network")
check(!["8.8.8.8", "172.32.0.1", "192.169.1.1", "2001:db8::1", "::ffff:8.8.8.8", "", "fdhost"].contains(where: LinkRequest.isLocalAddress), "nobody else")
check(LinkRequest.steps(["z", "LEFT:500", "wait:1000", "f12", "5"]) == [.init(code: 90, milliseconds: 80), .init(code: 37, milliseconds: 500), .init(code: 0, milliseconds: 1000), .init(code: 123, milliseconds: 80), .init(code: 53, milliseconds: 80)], "keys")
check([[], ["zz"], ["left:0"], ["left:99999"], ["ü"], ["f13"], ["a:1:2"]].allSatisfy { LinkRequest.steps($0) == nil }, "wrong keys")
check(LinkRequest.same("ab", "ab") && !LinkRequest.same("ab", "ac") && !LinkRequest.same("", ""), "keys compared")
check(LinkRequest.isEnvironmentName("MADEIRA_D3D9_X64") && !LinkRequest.isEnvironmentName("A B") && !LinkRequest.isEnvironmentName(""), "environment names")

// 12.0.1: which Windows games get the engine's OpenGL driver.
func gl(_ imports: Set<String>, _ words: Set<String> = [], names: Set<String> = [], engine: String? = nil) -> String? { WindowsPE.openGLReason(imports: imports, names: names, engine: engine, words: words) }
check(gl(["opengl32.dll", "sdl2.dll"], ["SDL_GL_CreateContext"]) == "opengl32.dll" && gl(["sdl2.dll"], ["SDL_GL_CreateContext"]) != nil && gl(["glfw3.dll"]) != nil && gl([], names: ["love.dll"]) == "LÖVE", "OpenGL games")
check(gl(["sdl2.dll"], ["SDL_CreateRenderer"]) == nil && gl(["sdl2.dll"], ["SDL_GL_CreateContext", "SDL_CreateRenderer"]) == nil && gl(["sdl2.dll"]) == nil, "SDL's own renderer")
check(gl(["opengl32.dll"], engine: "Unity") == nil && gl(["opengl32.dll", "d3d9.dll"]) == nil && gl(["opengl32.dll"], ["Direct3DCreate9"]) == nil && gl(["gdi32.dll"]) == nil, "Direct3D games")
check(gl(["opengl32.dll"], ["Direct3DCreate9", "D3D11CreateDevice", "SDL_RENDER_DRIVER"]) == "opengl32.dll", "SDL built into the program")

// 12.1.0: the name in a program's version information.
var version = Data([1, 2, 3]) + "ProductName\0".data(using: .utf16LittleEndian)! + Data([0, 0]) + "Otto Matic\0".data(using: .utf16LittleEndian)! + Data([9, 9])
check(WindowsPE.versionText("ProductName", in: version) == "Otto Matic" && WindowsPE.versionText("ProductName", in: version.dropFirst()) == "Otto Matic" && WindowsPE.versionText("FileDescription", in: version) == nil, "version text")
check(WindowsPE.isGameName("Chop Chop") && WindowsPE.isGameName("LÖVE") && !WindowsPE.isGameName("Unity") && !WindowsPE.isGameName("Microsoft Visual C++") && !WindowsPE.isGameName("Game") && WindowsPE.isGameName("Gamedec"), "names of games")
check(!WindowsPE.isGameName("Microsoft® .NET") && !WindowsPE.isGameName("Microsoft® Windows® Operating System"), "Microsoft's names")
check(gl(["opengl32.dll"], ["Direct3DCreate9", "#version"]) == "opengl32.dll" && gl(["opengl32.dll"], ["Direct3DCreate9", "D3D11CreateDevice", "#version"]) == nil, "Allegro games")
func net(_ names: Set<String>, _ words: Set<String> = []) -> String? { WindowsPE.dotNetOpenGLReason(names: names, words: words) }
check(net(["fosterplatform.dll"], ["glBindVertexArray"]) != nil && net(["monogame.framework.dll", "sdl2.dll"]) != nil && net(["opentk.dll"]) != nil, ".NET games with OpenGL")
check(net(["fna.dll", "fna3d.dll", "sdl2.dll"], ["glBindVertexArray"]) == nil && net(["monogame.framework.dll", "sharpdx.dll"]) == nil && net(["game.dll"]) == nil, ".NET games without")
func tfm(_ text: String) -> Int? { WindowsPE.dotNetVersion(in: Data(text.utf8)) }
check(tfm("{ \"tfm\": \"net6.0\",") == 6 && tfm("\"tfm\":\"net10.0\"") == 10 && tfm("\"tfm\": \"netcoreapp3.1\"") == 3 && tfm("{}") == nil && tfm("\"tfm\"") == nil, ".NET versions")

// 12.5.3: assets of a Rust project whose program is started out of its target folder.
do {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("nex-cargo-\(UUID().uuidString)")
    func make(_ path: String) { try? fm.createDirectory(at: base.appendingPathComponent(path), withIntermediateDirectories: true) }
    func assets(_ program: String) -> String? { WindowsPE.cargoAssetFolder(program: program, in: base) }
    make("One Game/assets"); make("One Game/target/debug/build/x/out")
    check(assets("One Game/target/debug/one.exe") == "One Game" && assets("One Game/target/debug/build/x/out/one.exe") == "One Game", "assets in the project")
    make("ws/crates/my-game/assets"); make("ws/crates/tool/assets"); make("ws/target/release/assets-old")
    check(assets("ws/target/release/my_game.exe") == "ws/crates/my-game" && assets("ws/target/release/other.exe") == nil, "assets in a crate")
    make("solo/game/assets"); make("solo/target/debug")
    check(assets("solo/target/debug/other.exe") == "solo/game", "the only assets folder")
    make("done/assets"); make("done/target/release/assets")
    check(assets("done/target/release/g.exe") == nil && assets("done/g.exe") == nil && assets("target/g.exe") == nil, "assets beside the program")
    make("assets")
    check(assets("target/debug/g.exe") == "", "project at the top")
    try? fm.removeItem(at: base)
}

// 12.1.0: names of games from their files.
for (file, name) in [("Marble-windows-v1.6.1", "Marble"), ("ChopChop_0.6_Win64", "ChopChop"), ("Spider-Quest-x86_64", "Spider-Quest"),
                     ("Portal 2", "Portal 2"), ("Cyber 2077", "Cyber 2077"), ("love-11.5-win32", "love"), ("windows", "windows"),
                     ("My_Game (PC)", "My Game"), ("v1.0", "v1.0"), ("Test-Test-win", "Test-Test")] {
    check(GameNaming.clean(file) == name, "name of \(file): \(GameNaming.clean(file))")
}
let godotNameKey = Data([9, 9, 0x17, 0, 0, 0]) + Data("application/config/name".utf8)
check(GameNaming.godotName(in: godotNameKey + Data([0x10, 0, 0, 0, 4, 0, 0, 0, 6, 0, 0, 0]) + Data("Marble".utf8) + Data([0, 0, 1])) == "Marble", "Godot name")
check(GameNaming.godotName(in: godotNameKey + Data([0x10, 0, 0, 0, 4, 0, 0, 0, 200, 0, 0, 0]) + Data("Mar".utf8)) == nil, "cut Godot name")

// Full screen of Windows games (12.2.0)
do {
    func run(_ rules: inout FullScreenRules, _ seconds: ClosedRange<Int>, _ windowed: (Int) -> Bool?) -> [Int] {
        seconds.filter { rules.step(windowed: windowed($0), now: Double($0)) == .press }
    }
    var late = FullScreenRules(maxPresses: 14)
    check(run(&late, 1...60) { $0 < 10 ? nil : $0 < 31 } == [15, 20, 25, 30], "F4 until the game answers, then never again")
    var never = FullScreenRules(maxPresses: 3)
    check(run(&never, 1...110) { _ in true }.count == 3, "a game without the key gets three tries")
    var full = FullScreenRules(maxPresses: 14)
    check(run(&full, 1...110) { _ in false }.isEmpty, "a game in full screen is left alone")
    var reload = FullScreenRules(maxPresses: 14)
    check(run(&reload, 1...110) { $0 < 7 || (20..<26).contains($0) || $0 > 60 } == [6, 25], "one return is a reload, the second the player's wish")
    var patience = FullScreenRules(maxPresses: 14)
    check(run(&patience, 1...300) { $0 < 125 ? nil : true }.isEmpty, "no key after two minutes")
    func window(_ w: Int, _ h: Int, _ program: String, bar: Bool = true, visible: Bool = true) -> FullScreenRules.Window {
        FullScreenRules.Window(hasTitleBar: bar, width: w, height: h, visible: visible, program: program)
    }
    let game = "c:\\nexplay\\id\\game.exe"
    let list = [window(1160, 800, "c:\\windows\\explorer.exe", bar: false), window(200, 100, game, bar: false), window(1100, 780, game), window(1160, 800, game, bar: false, visible: false)]
    check(FullScreenRules.main(of: list, screenWidth: 1160, screenHeight: 800)?.hasTitleBar == true, "the game's own main window")
    check(FullScreenRules.main(of: [window(300, 200, game)], screenWidth: 1160, screenHeight: 800) == nil, "a small message is no game window")
}

// Test Link's script in NW.js games (12.2.2)
do {
    let html = "<html><head><title>x</title></head><body><script src=\"js/libs/pixi.js\"></script></body></html>"
    check(GameLinkScript.page(html, script: "nexplay-link.js")?.contains("<script src=\"nexplay-link.js\"></script>\n<script src=\"js/libs/pixi.js\">") == true, "script goes first")
    check(GameLinkScript.page("<p>no scripts</p>", script: "nexplay-link.js") == nil, "a page without scripts is left alone")
    if CommandLine.arguments.count > 1 { try? GameLinkScript.source(folder: "C:/NexPlay/x").write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8) }
}

// The icon of a Windows program (12.4.0): a resource section with one group of two sizes
do {
    func le(_ value: Int, _ size: Int) -> [UInt8] { (0..<size).map { UInt8((value >> ($0 * 8)) & 0xff) } }
    func table(_ entries: [(Int, Int)]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 14)
        out += le(entries.count, 2)
        for entry in entries { out += le(entry.0, 4); out += le(entry.1, 4) }
        return out
    }
    let folder = 0x8000_0000, address = 0x5000
    let small = [UInt8](repeating: 1, count: 50), large = [UInt8](repeating: 2, count: 90)
    var group: [UInt8] = [0, 0, 1, 0, 2, 0]
    group += [16, 16, 0, 0, 1, 0, 32, 0, 50, 0, 0, 0, 1, 0]
    group += [0, 0, 0, 0, 1, 0, 32, 0, 90, 0, 0, 0, 2, 0]
    // 0: types, 32: icons, 64 and 88: languages of icon 1 and 2, 112: groups, 136: its languages, 160...: three places, then the data
    var data = table([(3, folder | 32), (14, folder | 112)]) + table([(1, folder | 64), (2, folder | 88)])
    data += table([(1033, 160)]) + table([(1033, 176)]) + table([(7, folder | 136)]) + table([(1033, 192)])
    for (place, size) in [(208, 50), (258, 90), (348, group.count)] {
        data += le(address + place, 4)
        data += le(size, 4)
        data += le(0, 8)
    }
    data += small + large + group
    let ico = WindowsIcon.ico(resources: data, address: address)
    check(ico?.count == 22 + 90 && ico?.last == 2, "the largest icon of the group")
    check(WindowsIcon.ico(resources: Array(data.prefix(150)), address: address) == nil, "a cut-off section gives no icon")
}

// Translation (12.5.0): how texts are cut, and which language a game is in
do {
    check(GameText.language(of: ["剣を手に入れた", "攻撃", "防御"]) == "ja", "Japanese")
    check(GameText.language(of: ["获得了一把剑，我们走吧。这是什么・东西", "你说什么？没有时间了，对吧。", "攻击力上升，防御力下降，勇者大人已经来到这个国家", "ゲ"]) == "zh-Hans", "Chinese with a forgotten kana")
    check(GameText.language(of: ["我們走吧，這個國家沒有時間了"]) == "zh-Hant", "traditional Chinese")
    check(GameText.language(of: ["공격"]) == "ko" && GameText.language(of: ["Атака"]) == "ru" && GameText.language(of: ["Attack・"]) == nil, "Korean, Russian, none")
    let names = [1: "アリス"]
    check(GameText.pieces("\\V[3]円", message: true, names: names) == nil, "a value only the game knows")
    let texts = ["こんにちは", "\\C[2]アリス\\C[0]\n「今日は\\C[1]剣\\C[0]を\n買おう。\\!」", "【村人】\nやあ、\nHello 世界", "\\N[1]は\\.\\.眠った\\^", "・剣\n・盾\n\n終わり",
                 "\\r[漢字,かんじ]を\\I[64]読む", "\\n<アリス>\\{大声\\}だ", "  　空白　\n次 ", "アリス\n今日は晴れ。", "\\foo[1]\\$お金", "ＨＰ回復\n全体に効く"]
    var list: [[Any]] = []
    for text in texts {
        for message in [true, false] {
            let cut = GameText.pieces(text, message: message, names: names) ?? []
            list.append([text, message, cut.map { [$0.before, $0.key, $0.after] }])
        }
    }
    check((list[2][2] as? [[String]])?.map { $0[1] } == ["アリス", "「今日は剣を買おう。」"], "speaker and sentence")
    if CommandLine.arguments.count > 2, let data = try? JSONSerialization.data(withJSONObject: list) { try? data.write(to: URL(fileURLWithPath: CommandLine.arguments[2])) }
}

// 12.6.0: LogDigest
let gameLogText = """
19:00:00  console.log: error: this is only the game talking
19:00:01  failed to load: img/a.png
19:00:02  error: x is undefined at main.js:1
19:00:03  webgl: context lost on the game screen
19:00:04  error: y at main.js:2
19:00:05  console.warn: careful
19:00:06  jit: helper prepare: ok
"""
let digest = LogDigest(text: gameLogText)
check(digest.entries.count == 7, "log entries \(digest.entries.count)")
check(digest.entries[0].level == .info && digest.entries[5].level == .warning && digest.entries[6].level == .info, "plain levels")
check(digest.problems.map(\.kind) == ["script", "graphicsLost", "missing"], "problems \(digest.problems.map(\.kind))")
check(digest.problems[0].count == 2 && digest.problems[0].lastTime == "19:00:04", "script count")
check(digest.filtered(level: .warning).count == 5, "warnings and up \(digest.filtered(level: .warning).count)")
check(digest.filtered(search: "IMG/A").count == 1, "search")
check(digest.filtered(limit: 2).first?.id == 5, "newest lines kept")
let crashed = LogDigest(text: "2027-01-02 10:00:00  CRASH: uncaught NSRange: x\n    0 NexPlay\n    1 UIKit\n2027-01-02 10:00:01  launch NexPlay")
check(crashed.entries.count == 2 && crashed.entries[0].text.contains("1 UIKit"), "stack stays with its line")
check(crashed.problems.first?.kind == "crash" && crashed.entries[0].time == "2027-01-02 10:00:00", "crash")
check(LogDigest.report([("app.log", "launch")]) == "No known problems in the logs.", "empty report")

print("\(passed) checks passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
