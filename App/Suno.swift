import AppKit
import Foundation
import JammerCore
import JammerSuno
import UniformTypeIdentifiers

/// The user's Suno account, signed in through Suno's own page in the default browser (docs/plans/SUNO.md, "Connection").
/// The sign-in is kept in the Keychain under the slug "suno" (the refresh token with it); nothing of it reaches the
/// agent API, which only learns whether Jämmer is signed in.
@MainActor
enum SunoConnection {
    static let slug = "suno"
    private static var account: SunoAccount?
    private static var signingIn: Task<Void, Error>?

    static var isSignedIn: Bool { Keychain.get(slug) != nil }

    /// The account, made from the Keychain on first use. nil when Jämmer isn't signed in.
    static func current() -> SunoAccount? {
        if let account { return account }
        guard let saved = SunoCredential.decoded(Keychain.get(slug)) else { return nil }
        let a = SunoAccount(oauth: SunoOAuth(), credential: saved, saved: { c in
            // A refreshed sign-in replaces the saved one; one Suno ended is taken away.
            Task { @MainActor in
                Keychain.set(slug, c?.encoded)
                if c == nil { account = nil }
                NotificationCenter.default.post(name: changed, object: nil)
            }
        })
        account = a
        return a
    }

    static let changed = Notification.Name("SunoConnection.changed")

    /// The service over the current account. Throws `SunoError.notSignedIn` without one.
    static func service() throws -> SunoService {
        guard let a = current() else { throw SunoError.notSignedIn }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        return SunoService(mcp: MCPClient(endpoint: SunoOAuth.defaultResource, clientVersion: version) { [a] rejected in
            try await a.bearer(rejected: rejected)
        })
    }

    /// Opens Suno's sign-in page in the default browser and waits for the person to approve there (or not).
    static func signIn() async throws {
        if let signingIn { return try await signingIn.value }
        let t = Task { @MainActor in
            let c = try await SunoOAuth().signIn(page: L10n.text("suno.signIn.page")) { url in
                await MainActor.run { _ = NSWorkspace.shared.open(url) }
            }
            Keychain.set(slug, c.encoded)
            account = nil
            NotificationCenter.default.post(name: changed, object: nil)
        }
        signingIn = t
        defer { signingIn = nil }
        try await t.value
    }

    /// Forgets the sign-in on this Mac. (Suno keeps the songs; the access granted can also be ended at suno.com.)
    static func signOut() {
        signingIn?.cancel()
        Keychain.set(slug, nil)
        account = nil
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// What a Suno failure says in the window.
    static func problem(_ e: Error) -> String {
        if let s = e as? SunoError {
            switch s {
            case .notSignedIn: return L10n.text("suno.notSignedIn")
            case .signedOut: return L10n.text("suno.signedOut")
            case .tool(let m, let reason):
                if reason == "plan_required" { return L10n.text("suno.planRequired") }
                if reason == "quota_exhausted" { return L10n.text("suno.noCredits") }
                return L10n.text("suno.said", m)
            default: break
            }
        }
        return L10n.error(e)
    }

    /// The reason an agent is given for a Suno failure.
    static func reason(_ e: Error) -> String {
        guard let s = e as? SunoError else { return "provider_failed" }
        switch s {
        case .notSignedIn: return "not_signed_in"
        case .signedOut: return "signed_out"
        case .tool(_, let reason): return reason ?? "provider_failed"
        default: return "provider_failed"
        }
    }
}

// MARK: The window: Track › Make a Song with Suno…, Make a Sound with Suno…, Import from Suno…

extension EditorWindowController {
    private func sunoLabel(_ text: String, width: CGFloat = 380) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        l.preferredMaxLayoutWidth = width
        l.frame.size = l.sizeThatFits(NSSize(width: width, height: 600))
        return l
    }

    /// The account's balance as a line, read before the sheet is shown: information beside the unknown price, never a
    /// price. nil when it couldn't be read (the sheet still asks; the making says what is wrong).
    private func sunoBalance() async -> (line: String, usage: SunoUsage)? {
        guard let u = try? await SunoConnection.service().usage() else { return nil }
        let n: (Int?) -> String = { $0.map { L10n.number(Double($0), 0) } ?? "?" }
        return (L10n.text("suno.ask.balance", u.plan ?? "Suno", n(u.credits), n(u.downloads)), u)
    }

    private func sunoSignedInOrSay() -> Bool {
        guard SunoConnection.isSignedIn else { session.say(L10n.text("suno.notSignedIn"), .error); return false }
        return true
    }

    /// What a sheet asks Suno for.
    private enum SunoAsk {
        case song, sound
        /// A song Suno made, in the document: continued from the clip's end, or covered in a new style.
        case extend(SunoSourceClip, title: String), cover(SunoSourceClip, title: String)
    }

    @objc func makeSunoSong(_ sender: Any?) { Task { await askSuno(.song) } }
    @objc func makeSunoSound(_ sender: Any?) { Task { await askSuno(.sound) } }
    @objc func extendWithSuno(_ sender: Any?) { remakeWithSuno(cover: false) }
    @objc func coverWithSuno(_ sender: Any?) { remakeWithSuno(cover: true) }

    /// Track › Extend with Suno… and Cover with Suno…: on the clip from Suno under the playhead (SunoSourceClip.pick).
    private func remakeWithSuno(cover: Bool) {
        guard let c = SunoSourceClip.pick(in: session.project, playhead: session.playhead, currentTrack: session.currentTrack) else {
            session.say(L10n.text("suno.ask.noClip"), .error); return
        }
        let title = session.project.tracks.lazy.flatMap(\.clips).first { $0.id == c.clip }
            .flatMap { session.project.source($0.sourceID)?.madeMusic?.title }.flatMap { $0.isEmpty ? nil : $0 } ?? c.song
        Task { await askSuno(cover ? .cover(c, title: title) : .extend(c, title: title)) }
    }

    /// Track › Separate Stems with Suno…: Suno's own stems of the song a clip from Suno came from, two or twelve parts.
    @objc func stemsWithSuno(_ sender: Any?) {
        guard sunoSignedInOrSay() else { return }
        guard let c = SunoSourceClip.pick(in: session.project, playhead: session.playhead, currentTrack: session.currentTrack) else {
            session.say(L10n.text("suno.ask.noClip"), .error); return
        }
        let title = session.project.tracks.lazy.flatMap(\.clips).first { $0.id == c.clip }
            .flatMap { session.project.source($0.sourceID)?.madeMusic?.title }.flatMap { $0.isEmpty ? nil : $0 } ?? c.song
        let track = session.project.tracks.first { $0.clips.contains { $0.id == c.clip } }?.id
        Task {
            let balance = await sunoBalance()
            let pick = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 380, height: 26), pullsDown: false)
            pick.addItems(withTitles: [L10n.text("suno.ask.stems.two"), L10n.text("suno.ask.stems.twelve")])
            pick.setAccessibilityLabel(L10n.text("suno.ask.stems.ax"))
            pick.setAccessibilityIdentifier("suno.stems.mode")
            var views: [NSView] = [pick]
            if let balance { views.append(sunoLabel(balance.line)) }
            views.append(sunoLabel(L10n.text("suno.ask.cost.stems")))
            views.append(sunoLabel(L10n.text("suno.ask.terms")))
            let unknown = UnknownPriceBox(service: "suno", name: "Suno")
            views.append(unknown.view)
            let alert = JammerAlert()
            alert.messageText = L10n.text("suno.ask.stems.title", title)
            alert.informativeText = L10n.text("suno.ask.stems.text")
            alert.addButton(withTitle: L10n.text("button.send"))
            alert.addButton(withTitle: L10n.text("button.cancel"))
            alert.returnNeverPays()
            UnknownPriceBox.place(views, in: alert)
            unknown.gate(alert.buttons[0])
            let answer: NSApplication.ModalResponse
            if let w = window { answer = await alert.beginSheetModal(for: w) } else { answer = alert.runModal() }
            guard answer == .alertFirstButtonReturn else { return }
            unknown.sent()
            do {
                _ = try JobRegistry.shared.startSuno(session, what: .stems(song: c.song, mode: pick.indexOfSelectedItem == 1 ? .twelve : .two),
                                                     keep: nil, at: c.start, spendDownloads: true, mute: track)
                session.say(L10n.text("suno.working"), .progress)
            } catch {
                session.say(SunoConnection.problem(error), .error)
            }
        }
    }

    /// Track › Read Tempo and Sections from Suno: free, so no sheet; the clip from Suno under the playhead.
    @objc func analyzeWithSuno(_ sender: Any?) {
        guard sunoSignedInOrSay() else { return }
        guard let c = SunoSourceClip.pick(in: session.project, playhead: session.playhead, currentTrack: session.currentTrack) else {
            session.say(L10n.text("suno.ask.noClip"), .error); return
        }
        do {
            _ = try JobRegistry.shared.startSunoAnalysis(session, clip: c.clip, tempo: true, sections: true)
            session.say(L10n.text("suno.analysis.working"), .progress)
        } catch {
            session.say(SunoConnection.problem(error), .error)
        }
    }

    /// Track › Transcribe to MIDI with Suno…: the song a clip from Suno came from, written out as MIDI at Suno; nothing
    /// changes in the document, and the file is saved where the user chooses.
    @objc func midiWithSuno(_ sender: Any?) {
        guard sunoSignedInOrSay() else { return }
        guard let c = SunoSourceClip.pick(in: session.project, playhead: session.playhead, currentTrack: session.currentTrack) else {
            session.say(L10n.text("suno.ask.noClip"), .error); return
        }
        let title = session.project.tracks.lazy.flatMap(\.clips).first { $0.id == c.clip }
            .flatMap { session.project.source($0.sourceID)?.madeMusic?.title }.flatMap { $0.isEmpty ? nil : $0 } ?? c.song
        Task {
            let balance = await sunoBalance()
            var views: [NSView] = []
            if let balance { views.append(sunoLabel(balance.line)) }
            views.append(sunoLabel(L10n.text("suno.ask.cost.midi")))
            let unknown = UnknownPriceBox(service: "suno", name: "Suno")
            views.append(unknown.view)
            let alert = JammerAlert()
            alert.messageText = L10n.text("suno.ask.midi.title", title)
            alert.informativeText = L10n.text("suno.ask.midi.text")
            alert.addButton(withTitle: L10n.text("button.send"))
            alert.addButton(withTitle: L10n.text("button.cancel"))
            alert.returnNeverPays()
            UnknownPriceBox.place(views, in: alert)
            unknown.gate(alert.buttons[0])
            let answer: NSApplication.ModalResponse
            if let w = window { answer = await alert.beginSheetModal(for: w) } else { answer = alert.runModal() }
            guard answer == .alertFirstButtonReturn else { return }
            unknown.sent()
            do {
                _ = try JobRegistry.shared.startSunoMIDI(session, song: c.song) { [weak self] file, midi in self?.offerMIDI(file, midi, title: title) }
                session.say(L10n.text("suno.working"), .progress)
            } catch {
                session.say(SunoConnection.problem(error), .error)
            }
        }
    }

    /// The MIDI file is here: said with its instruments, and saved where the user chooses (a copy; Jämmer keeps its own).
    private func offerMIDI(_ file: URL, _ midi: SunoMIDI, title: String) {
        let list = midi.instruments.map { L10n.text("suno.midi.track", $0.name, L10n.number(Double($0.notes), 0)) }.joined(separator: ", ")
        session.say(L10n.text("suno.midi.done", list.isEmpty ? title : list), .success)
        let panel = NSSavePanel()
        panel.title = L10n.text("suno.midi.save")
        panel.nameFieldStringValue = (title.isEmpty ? "Suno" : title) + ".mid"
        panel.allowedContentTypes = [.midi]
        let save: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            guard r == .OK, let url = panel.url else { return }
            do {
                // The save panel asked before replacing a file of that name.
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                try FileManager.default.copyItem(at: file, to: url)
                self?.session.say(L10n.text("suno.midi.saved", url.lastPathComponent), .success)
            } catch { self?.session.say(L10n.error(error), .error) }
        }
        if let w = window { panel.beginSheetModal(for: w, completionHandler: save) } else { save(panel.runModal()) }
    }

    /// The sheet before a making: what to make, the balance, the unknown price every time (SIBLINGS, "Okänt pris"),
    /// and Send, which Return never presses.
    private func askSuno(_ ask: SunoAsk) async {
        guard sunoSignedInOrSay() else { return }
        var sound = false
        if case .sound = ask { sound = true }
        let balance = await sunoBalance()
        let box = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 72))
        box.hasVerticalScroller = true
        box.borderType = .bezelBorder
        // As tall as the box even when empty: an empty text view shrinks to no height, and a click in the box then
        // falls beside it and nothing can be typed (Anders, 2026-11-30, in the Suno sheet).
        let text = NSTextView(frame: NSRect(origin: .zero, size: box.contentSize))
        text.minSize = NSSize(width: 0, height: box.contentSize.height)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.isRichText = false
        text.font = .systemFont(ofSize: NSFont.systemFontSize)
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        text.allowsUndo = true
        box.documentView = text
        let draftKey: String
        switch ask { case .song: draftKey = "suno.song"; case .sound: draftKey = "suno.sound"; case .extend: draftKey = "suno.extend"; case .cover: draftKey = "suno.cover" }
        text.string = session.drafts[draftKey] ?? ""
        text.setAccessibilityLabel(L10n.text("suno.ask.description.ax"))
        text.setAccessibilityIdentifier("suno.description")
        let option = NSButton(checkboxWithTitle: sound ? L10n.text("suno.ask.loop") : L10n.text("suno.ask.instrumental"), target: nil, action: nil)
        option.setAccessibilityIdentifier(sound ? "suno.loop" : "suno.instrumental")
        option.sizeToFit()
        var views: [NSView] = [box]
        // A cover has no option here: its words are not carried over, so it is instrumental (an agent can give lyrics).
        if case .cover = ask {} else { views.append(option) }
        if let balance { views.append(sunoLabel(balance.line)) }
        views.append(sunoLabel(sound ? L10n.text("suno.ask.cost.sound") : L10n.text("suno.ask.cost.song")))
        views.append(sunoLabel(L10n.text("suno.ask.terms")))
        let unknown = UnknownPriceBox(service: "suno", name: "Suno")
        views.append(unknown.view)
        let alert = JammerAlert()
        switch ask {
        case .song: alert.messageText = L10n.text("suno.ask.song.title"); alert.informativeText = L10n.text("suno.ask.song.text")
        case .sound: alert.messageText = L10n.text("suno.ask.sound.title"); alert.informativeText = L10n.text("suno.ask.sound.text")
        case .extend(let c, let title):
            alert.messageText = L10n.text("suno.ask.extend.title", title)
            alert.informativeText = L10n.text("suno.ask.extend.text", formatTime(c.inSong.upperBound, millis: false))
        case .cover(_, let title):
            alert.messageText = L10n.text("suno.ask.cover.title", title)
            alert.informativeText = L10n.text("suno.ask.cover.text")
        }
        alert.addButton(withTitle: L10n.text("button.send"))
        alert.addButton(withTitle: L10n.text("button.cancel"))
        alert.returnNeverPays()
        // Sending takes ⌘Return, never Return alone, which is a new line in the text (COMFORT 60, 63).
        alert.buttons[0].keyEquivalent = "\r"
        alert.buttons[0].keyEquivalentModifierMask = [.command]
        UnknownPriceBox.place(views, in: alert)
        unknown.gate(alert.buttons[0])
        // Typing goes into the field from the start.
        DispatchQueue.main.async { alert.window.makeFirstResponder(text) }
        let answer: NSApplication.ModalResponse
        if let w = window { answer = await alert.beginSheetModal(for: w) } else { answer = alert.runModal() }
        guard answer == .alertFirstButtonReturn else { session.drafts[draftKey] = text.string; return }
        let words = text.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let on = option.state == .on
        let what: SunoMaking.What
        var at = session.playhead
        switch ask {
        case .sound:
            guard !words.isEmpty else { session.say(L10n.text("suno.ask.empty"), .error); session.drafts[draftKey] = text.string; return }
            what = .sounds(SunoSoundRequest(description: String(words.prefix(500)), loop: on))
        case .song:
            guard !words.isEmpty || on else { session.say(L10n.text("suno.ask.empty"), .error); session.drafts[draftKey] = text.string; return }
            // Simple mode: Suno writes the lyrics and the style from the description.
            what = .song(SunoSongRequest(description: words.isEmpty ? nil : String(words.prefix(3000)), instrumental: on))
        case .extend(let c, _):
            // Words for the continuation, or none: Suno goes on with the song's own. The continuation follows the clip.
            what = .extend(SunoExtendRequest(source: c.song, continueAt: max(0.4, c.inSong.upperBound), lyrics: words.isEmpty ? nil : String(words.prefix(5000)),
                                             instrumental: on ? true : nil))
            at = c.end
        case .cover(let c, _):
            guard !words.isEmpty else { session.say(L10n.text("suno.ask.empty"), .error); session.drafts[draftKey] = text.string; return }
            what = .cover(SunoCoverRequest(source: c.song, style: String(words.prefix(1000))))
            at = c.start
        }
        session.drafts[draftKey] = nil
        unknown.sent()
        start(what, at: at)
    }

    @objc func importFromSuno(_ sender: Any?) {
        Task {
            guard sunoSignedInOrSay() else { return }
            let songs: [SunoClip]
            do { songs = try await SunoConnection.service().library(limit: 50).clips } catch { session.say(SunoConnection.problem(error), .error); return }
            guard !songs.isEmpty else { session.say(L10n.text("suno.libraryEmpty"), .info); return }
            let balance = await sunoBalance()
            let pick = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 380, height: 26))
            pick.addItems(withTitles: songs.map { c in
                let d = c.duration.map { " (\(L10n.number($0, 0)) s)" } ?? ""
                return (c.title.isEmpty ? String(c.id.prefix(8)) : c.title) + d
            })
            pick.setAccessibilityLabel(L10n.text("suno.ask.song.pick.ax"))
            pick.setAccessibilityIdentifier("suno.song")
            var views: [NSView] = [pick]
            if let balance { views.append(sunoLabel(balance.line)) }
            views.append(sunoLabel(L10n.text("suno.ask.cost.import")))
            views.append(sunoLabel(L10n.text("suno.ask.terms")))
            let unknown = UnknownPriceBox(service: "suno", name: "Suno")
            views.append(unknown.view)
            let alert = JammerAlert()
            alert.messageText = L10n.text("suno.ask.import.title")
            alert.informativeText = L10n.text("suno.ask.import.text")
            alert.addButton(withTitle: L10n.text("button.send"))
            alert.addButton(withTitle: L10n.text("button.cancel"))
            alert.returnNeverPays()
            UnknownPriceBox.place(views, in: alert)
            unknown.gate(alert.buttons[0])
            let answer: NSApplication.ModalResponse
            if let w = window { answer = await alert.beginSheetModal(for: w) } else { answer = alert.runModal() }
            guard answer == .alertFirstButtonReturn, songs.indices.contains(pick.indexOfSelectedItem) else { return }
            unknown.sent()
            start(.library([songs[pick.indexOfSelectedItem].id]), at: session.playhead)
        }
    }

    /// The making as a job of the document's (the status bar shows it and ⌘. stops it), its tracks from `at`.
    private func start(_ what: SunoMaking.What, at: Frame) {
        do {
            _ = try JobRegistry.shared.startSuno(session, what: what, keep: nil, at: at, spendDownloads: true)
            session.say(L10n.text("suno.working"), .progress)
        } catch {
            session.say(SunoConnection.problem(error), .error)
        }
    }
}
