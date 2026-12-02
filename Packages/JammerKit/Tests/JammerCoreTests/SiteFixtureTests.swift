import Foundation
import Testing
@testable import JammerCore

/// Material for the site's picture of File › Storage… (scripts/site-shots.sh, storage): a data folder whose media folder
/// has a file of each of the window's groups. Off by default; asked for with
///
///     JAMMER_SITE_FIXTURE=…   the folder to write (data/ and Projects/ go in it; what was there is replaced)
///     JAMMER_SITE_MATERIAL=…  the site material's folder (Kitchen take.wav, Music bed.wav, …)
///
/// The guest is then started with `-dataFolder <fixture>/data`.
@Suite("Site fixtures", .enabled(if: ProcessInfo.processInfo.environment["JAMMER_SITE_FIXTURE"] != nil))
struct SiteFixtureTests {
    @Test("Writes the Storage window's data: a file a project uses, one it no longer does, one whose project can't be read, and two that aren't Jämmer's")
    func storage() throws {
        let env = ProcessInfo.processInfo.environment
        let out = URL(fileURLWithPath: try #require(env["JAMMER_SITE_FIXTURE"]))
        let material = URL(fileURLWithPath: try #require(env["JAMMER_SITE_MATERIAL"]))
        let fm = FileManager.default
        try? fm.removeItem(at: out)
        let media = out.appending(path: "data/Media"), projects = out.appending(path: "Projects")
        try fm.createDirectory(at: media, withIntermediateDirectories: true)
        try fm.createDirectory(at: projects, withIntermediateDirectories: true)
        func put(_ from: String, _ name: String) throws -> URL {
            let to = media.appending(path: name)
            try fm.copyItem(at: material.appending(path: from), to: to)
            return to
        }
        // Named as Jämmer names what it makes: eight hex digits and what it is.
        let echo = try put("Kitchen take.wav", "3F9A21C0 echo.wav")
        _ = try put("Music bed.wav", "B71E0D44 duck.wav")
        _ = try put("Phone rang.wav", "5C2A9E17 limit.wav")
        _ = try put("Daniel.wav", "Interview raw.wav")
        _ = try put("Flo.wav", "Field recording.wav")
        // The project that uses the echo, saved where the register says it is.
        let package = projects.appending(path: "Kitchen.jammer")
        try fm.createDirectory(at: package, withIntermediateDirectories: true)
        let info = try AudioFileReader.info(at: echo)
        let source = SourceRef(name: echo.lastPathComponent, path: echo.path, info: info)
        let project = Project(sampleRate: info.sampleRate, channels: info.channels,
                              tracks: [Track(name: "Kitchen take", clips: [Clip(sourceID: source.id, start: 0, length: info.frames)])],
                              sources: [source])
        try ProjectPackage.encode(project).write(to: package.appending(path: ProjectPackage.manifestName))
        // The register: the echo used by the project, the duck once by it and no longer, the limit by a project on a
        // disk that isn't here; the two others never made by Jämmer, so not in it.
        let day: TimeInterval = 86_400, now = Date()
        var register = MediaRegister()
        register.files["3F9A21C0 echo.wav"] = .init(kind: "echo", created: now - 3 * day, projects: [package.path: now])
        register.files["B71E0D44 duck.wav"] = .init(kind: "duck", created: now - 9 * day, projects: [package.path: now - 8 * day])
        register.files["5C2A9E17 limit.wav"] = .init(kind: "limit", created: now - 20 * day, projects: ["/Volumes/Archive/Old show.jammer": now - 19 * day])
        try register.save(media)
        // Read back as the window reads it: the package is the one project that can be read.
        let back = try ProjectPackage.decode(Data(contentsOf: package.appending(path: ProjectPackage.manifestName)))
        let report = MediaStorage.report(media: media, known: [.init(name: "Kitchen", location: package.path, states: [back])])
        let groups = Dictionary(uniqueKeysWithValues: report.files.map { ($0.name, $0.group) })
        #expect(groups["3F9A21C0 echo.wav"] == .inUse && groups["B71E0D44 duck.wav"] == .canBeFreed && groups["5C2A9E17 limit.wav"] == .unknown,
                "\(groups)")
        #expect(groups["Interview raw.wav"] == .unregistered && groups["Field recording.wav"] == .unregistered)
    }
}
