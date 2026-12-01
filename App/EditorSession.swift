import AppKit
import JammerAgent
import JammerAudio
import JammerCore
import JammerEngine
import Observation

/// Copy and cut go here, shared by every window.
@MainActor
enum AppClipboard {
    static var content: ClipboardContent?
}

/// One open document: the project, the selection and playhead around it, undo,
/// playback and the caches the timeline draws from.
@MainActor
@Observable
final class EditorSession {
    /// The strips' peak meters (StripMeters), read while the sound plays.
    let meters = StripMeters()
    /// A wait in this window that isn't a job (an export, a preview, an area edit): the status bar shows it with
    /// a Stop beside the jobs (COMFORT 7).
    struct Wait: Identifiable {
        let id = UUID()
        let started = Date()
        var label: String
        let stop: @MainActor () -> Void
    }
    var waits: [Wait] = []
    func beginWait(_ label: String, stop: @escaping @MainActor () -> Void) -> UUID {
        let w = Wait(label: label, stop: stop)
        waits.append(w)
        return w.id
    }
    func updateWait(_ id: UUID, _ label: String) {
        if let i = waits.firstIndex(where: { $0.id == id }) { waits[i].label = label }
    }
    func endWait(_ id: UUID) { waits.removeAll { $0.id == id } }

    /// A late result that met an edit made meanwhile: kept in History as a branch from where the work began, and said
    /// so (COMFORT 59, 77). Returns its node.
    func keepLate(_ result: Project, action: String, under node: UUID?) -> UUID? {
        guard let id = try? history?.keep(result, action: L10n.text("history.lateResult", action), under: node) else { return nil }
        historyVersion += 1
        document?.updateChangeCount(.changeDone)
        return id
    }

    /// Unfreezing a strip, the one way for the mixer, the assistant and the agent: one undo step.
    func unfreeze(_ id: UUID) throws {
        let name = project.strip(id)?.name ?? ""
        commit(try project.unfreezing(id), action: L10n.text("freeze.undo.action", name))
    }
    /// The waits the status bar shows: this document's, and what Jämmer is doing for another app.
    var shownWaits: [Wait] { waits + AgentServer.shared.siblingWaits }

    /// Stable while the window is open; the agent API addresses documents by it.
    let agentID = UUID().uuidString
    private(set) var project: Project
    var selection: Range<Frame>? { didSet { if selection?.isEmpty == true { selection = nil } } }
    var playhead: Frame = 0
    private(set) var isPlaying = false
    /// Bumped on every document change (the timeline's cache key).
    private(set) var version = 0
    private(set) var peaks: [UUID: PeakIndex] = [:]
    private(set) var peakProgress: [UUID: Double] = [:]
    /// What the status line says. Set as a text, it is information; `say` sets what kind of line it is
    /// (an error, a warning, something done), which gives it its symbol and what VoiceOver says first.
    var status: String? { didSet { retry = nil; if !sayingKind { statusKind = .info; fadeStatus() } } }
    /// What Try Again beside a failure in the status bar does: the same step again (COMFORT 50). Gone with the line.
    private(set) var retry: (@MainActor () -> Void)?
    /// Each speaker's voiceprint from the last diarisation, by speaker number: in memory only, for voice profiles
    /// (never saved in the document, never in an API answer).
    var speakerPrints: [Int: [Float]] = [:]
    private(set) var statusKind: StateKind = .info
    @ObservationIgnored private var sayingKind = false
    func say(_ text: String?, _ kind: StateKind, retry: (@MainActor () -> Void)? = nil) {
        sayingKind = true
        status = text
        statusKind = kind
        sayingKind = false
        self.retry = retry
        fadeStatus()
    }

    /// Receipts go by themselves (COMFORT 55): what was done, after 8 s; a warning after 30 s. An error stays until
    /// something else is said, and so does what is still going on (progress).
    @ObservationIgnored private var statusGeneration = 0
    private func fadeStatus() {
        statusGeneration += 1
        let generation = statusGeneration, text = status
        let seconds: Double? = switch statusKind {
        case .info, .success: 8
        case .warning: 30
        case .error, .progress: nil
        }
        guard text != nil, let seconds else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, self.statusGeneration == generation, self.status == text else { return }
            self.status = nil
        }
    }
    var lastAnalysis: LoudnessResult?
    var volume: Float = (UserDefaults.standard.object(forKey: "playback.volume") as? Float) ?? 1 {
        didSet {
            output.setGain(volume)
            UserDefaults.standard.set(volume, forKey: "playback.volume")
        }
    }

    @ObservationIgnored weak var document: JammerDocument?
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored let pool = SourcePool()
    /// Set for a document read from a project file (see ProjectAccess): where it may read audio.
    @ObservationIgnored var readsFromPackage: URL?
    @ObservationIgnored var isRestricted = false
    @ObservationIgnored var askedAboutOutside = false
    /// A new plan (an edit, solo, plugins) ends a Play Around Selection: what it previewed is no longer the document.
    @ObservationIgnored private(set) var plan: RenderPlan { didSet { if around != nil { stop() } } }
    /// While Transport › Play Around Selection plays: the preview, and where its frames are on the timeline.
    @ObservationIgnored private(set) var around: PlayAround?
    var isPlayingAround: Bool { isPlaying && around != nil }
    /// Transport › Loop Selection: the range playing over and over.
    private(set) var looping: Range<Frame>?
    var isLooping: Bool { isPlaying && looping != nil }
    /// The units playing the tracks' inserts. Exports and measurements make their own.
    @ObservationIgnored private(set) var inserts: InsertHost
    /// Safe mode: every plugin loads in Apple's host process instead of Jämmer's (tried 2026-11-15:
    /// AUHostingServiceXPC appears and the unit processes). That a crash there leaves Jämmer standing isn't tested.
    static var pluginSafeMode: Bool {
        get { UserDefaults.standard.bool(forKey: "plugins.safeMode") }
        set { UserDefaults.standard.set(newValue, forKey: "plugins.safeMode") }
    }
    @ObservationIgnored private(set) var output: AudioOutput
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var peakTasks: [UUID: Task<Void, Never>] = [:]

    /// `fromPackage`: the project was read from a project file, so its audio is read only where
    /// that is allowed (ProjectAccess). The rule is in place before the first file is opened:
    /// compiling the plan and drawing the waveforms already read the audio.
    init(project: Project, fromPackage: Bool = false, package: URL? = nil) {
        self.project = project
        if fromPackage {
            readsFromPackage = package
            isRestricted = true
            pool.restrict(ProjectAccess.rule(package: package))
        }
        output = Self.makeOutput(project, volume: 1)
        inserts = InsertHost(channels: project.channels, sampleRate: project.sampleRate, outOfProcess: Self.pluginSafeMode)
        plan = PlanCompiler.compile(project, pool: pool)
        output.setPlan(plan)
        output.setGain(volume)
        history = try? History(root: project)
        loadPeaks()
        syncInserts()
    }

    /// The way to the device for a document: its channels and rate, listening binaurally when chosen and
    /// the document is wider than stereo.
    static func makeOutput(_ project: Project, volume: Float) -> AudioOutput {
        let output = AudioOutput(channels: project.channels, sampleRate: project.sampleRate)
        output.setGain(volume)
        output.binaural = UserDefaults.standard.bool(forKey: "listen.binaural")
        #if DEBUG
        // A test copy is started with `-silentOutput YES` (scripts/with-app.sh always passes it): the
        // engine plays, meters and counts as usual and hands the device silence. What it would have
        // handed over is counted instead, so "what was heard" can be measured without a sound.
        if Self.silentOutput { output.setSilent(true) }
        #endif
        return output
    }

    /// Listening on headphones through Apple's spatial mixer (documents wider than stereo). A setting of the
    /// app, not of the document; every open document follows it.
    static var binaural: Bool {
        get { UserDefaults.standard.bool(forKey: "listen.binaural") }
        set {
            UserDefaults.standard.set(newValue, forKey: "listen.binaural")
            for s in AgentRegistry.shared.sessions { s.output.binaural = newValue }
            // The head is followed only while listening binaurally.
            if !newValue, followHead { followHead = false }
        }
    }

    /// Following the listener's head with headphones that have motion sensors (HeadTracker): binaural listening
    /// turns with it. Off until switched on, and not remembered past the app's run, so macOS's question about the
    /// headphones' motion only comes when it is asked for.
    static var followHead = false {
        didSet {
            guard followHead != oldValue else { return }
            let tracker = HeadTracker.shared
            if followHead {
                tracker.onPose = { pose in for s in AgentRegistry.shared.sessions { s.output.head = pose } }
                tracker.onProblem = { why in
                    followHead = false
                    for s in AgentRegistry.shared.sessions { s.say(why, .error) }
                }
                tracker.start()
            } else {
                tracker.stop()
                for s in AgentRegistry.shared.sessions { s.output.head = nil }
            }
        }
    }

    /// Brings the playing units in line with the document's inserts (new, removed,
    /// changed settings), then plays through them.
    func syncInserts() {
        let p = project
        guard !p.allInserts.isEmpty || !inserts.isEmpty else { return }
        let host = inserts
        Task { @MainActor in
            guard await host.sync(p), host === self.inserts else { return }
            self.plan = PlanCompiler.compile(self.project.listening(solo: self.solo), pool: self.pool, inserts: host)
            self.output.setPlan(self.plan)
            self.pluginsVersion += 1
        }
    }

    /// Bumped when the running plugins change (windows and lists refresh).
    var pluginsVersion = 0

    /// Spectrogram drawing: the tool and the area drawn (on one track).
    enum SpectralTool: String { case box, lasso, brush }
    struct SpectralArea { var shape: SpectralShape; var track: Int }
    var spectralTool: SpectralTool = .box
    /// The palette's tool (Commands.tools: select, split, trim, fade, gain, box, lasso, brush, zoom, hand): how the
    /// timeline answers the mouse. View state, never part of the document. A spectral tool is also `spectralTool`.
    var tool = "select" { didSet { if let s = SpectralTool(rawValue: tool) { spectralTool = s } } }
    /// The track last clicked in: what the Track menu acts on (view state, not part of the document).
    var currentTrack: UUID?
    /// The track height zoom (View › Taller Tracks, Shorter Tracks, Fit Tracks) and how far the tracks are scrolled, in
    /// points (LaneLayout): view state, never an undo step, kept per document with the panels.
    var trackZoom: Double = 1
    var trackScroll: Double = 0
    /// Recording (App/Recording.swift): the armed tracks and their inputs, never saved; the recording going on now.
    var armed: [UUID: Recorder.Arm] = [:]
    var recording: RecordingNow?
    @ObservationIgnored var recorder: Recorder?
    @ObservationIgnored var recordTimer: Timer?
    @ObservationIgnored var inputLatency: Frame = 0
    /// Text typed in a dialog that was cancelled, offered again when it opens next (COMFORT 8): per document, while open.
    @ObservationIgnored var drafts: [String: String] = [:]
    /// The marker whose flag was clicked last: Transport › Rename Marker… and Delete Marker act on it.
    var currentMarker: UUID?
    /// The marker those commands act on: the clicked one while it still exists, else the one at the playhead.
    var markerInFocus: Marker? {
        project.markers.first { $0.id == currentMarker } ?? project.markers.first { $0.position == playhead }
    }
    var spectralArea: SpectralArea? {
        didSet { if let a = spectralArea { status = L10n.text("spectral.area.status", L10n.message(a.shape.summarySaid.keyed), project.tracks[safe: a.track]?.name ?? L10n.text("spectral.area.aTrack")) } }
    }

    /// Runs spectral_edit on the drawn area.
    func editArea(_ action: SpectralAction, db: Double = -20) {
        guard let area = spectralArea, let track = project.tracks[safe: area.track] else { NSSound.beep(); return }
        var params: [String: JSONValue] = ["action": .string(action.rawValue), "tracks": .array([.string(track.id.uuidString)]), "db": .number(db)]
        switch area.shape {
        case .box(let a, let b, let lo, let hi):
            params["shape"] = .string("box"); params["start"] = .number(a); params["end"] = .number(b); params["low"] = .number(lo); params["high"] = .number(hi)
        case .polygon(let pts):
            params["shape"] = .string("polygon"); params["points"] = .array(pts.flatMap { [.number($0.t), .number($0.f)] })
        case .brush(let pts, let r, let rt):
            params["shape"] = .string("brush"); params["points"] = .array(pts.flatMap { [.number($0.t), .number($0.f)] })
            params["radius"] = .number(r); params["radiusTime"] = .number(rt)
        }
        let title = action == .heal ? L10n.text("audio.healArea") : L10n.text("spectral.attenuate.action")
        Task {
            let r = await run([Step(op: "spectral_edit", params: params)], action: title)
            if let f = r.first(where: { $0.status == .failed }) {
                // In the window's language, as perform says a failure (the comfort sweep: heal's error was English).
                if f.reason == "stopped" { say(L10n.text("job.stopped"), .info) } else { status = f.keyed.map(L10n.message) ?? f.error; NSSound.beep() }
            } else { spectralArea = nil; status = L10n.text("status.done", title) }
        }
    }

    /// Set when a sibling app handed Jämmer a file to edit; ⌘S then saves back into it.
    var linkedFile: LinkedFile? {
        didSet {
            if let l = linkedFile {
                linkRecord = l.record
                lostLink = nil
            }
            watchLink()
            // The link is in Jämmer's own journal from now on, and the window is not among the system's
            // saved windows: one way back after a restart or a crash, not two.
            window?.isRestorable = false
            noteInLinkJournal()
            (window?.windowController as? EditorWindowController)?.showLink()
        }
    }
    /// What is kept of the link across a restart.
    private(set) var linkRecord: LinkedFile.Record?
    /// The document's entry in Jämmer's own journal of linked documents (LinkJournalStore).
    var linkEntryID: UUID?
    /// Brought back from the journal when Jämmer started, with changes that were never saved back. True
    /// until they are saved back or given up; the window and `linkedFile.recovered` say so.
    var recovered = false
    /// …and it had been kept for later on purpose (a window closed, or Jämmer quit), not left by a stop.
    var keptFromBefore = false
    /// Steps made since the file was handed over or last saved back: what closing without saving would lose.
    var stepsNotSavedBack = 0
    /// The window is closing with its changes kept for later: the journal's entry stays when the document goes.
    var keepsLinkEntry = false
    /// An ordinary document is autosaved a second after each step, not when macOS's clock next comes
    /// round: by the clock, a hard stop 6 s after a change lost a document that had never been saved
    /// (measured 2026-11-17). Steps that follow each other within the second make one write. A linked
    /// document isn't autosaved at all: Jämmer's journal has it after every step.
    private var autosaveWaiting: DispatchWorkItem?
    func autosaveSoon() {
        guard linkRecord == nil, document != nil else { return }
        autosaveWaiting?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let document = self?.document, document.hasUnautosavedChanges else { return }
            document.autosave(withImplicitCancellability: true) { _ in }
        }
        autosaveWaiting = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// The document as it now stands into the journal, once the step that is being made is done with
    /// (so that "has changes" is what it is after the step).
    func noteInLinkJournal() {
        guard linkRecord != nil else { return }
        DispatchQueue.main.async { [weak self] in if let self { LinkJournalStore.note(self) } }
    }
    /// Set for a document that was linked and whose file can't be used any more (gone, read-only,
    /// another kind of file). It is still not an ordinary document: ⌘S says what is wrong instead of
    /// offering Save As.
    private(set) var lostLink: (name: String, requester: String, why: String)?
    var wasLinked: Bool { linkedFile != nil || lostLink != nil }

    /// The sibling's file can go away, come back or be replaced while the document is open (the sibling
    /// deletes its clip, a disk is unplugged). The title, the menu, ⌘S and `linkedFile.available` in the
    /// agent API have to say what is true now, not what was true when the document opened, so the file is
    /// looked at once a second while there is a link, and again right before every save and listing.
    @ObservationIgnored private var linkWatch: Timer?
    private func watchLink() {
        guard linkRecord != nil, linkWatch == nil else { return }
        linkWatch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                // A document that has been closed is not watched any more.
                guard let self else { return }
                if self.document == nil { self.stopWatchingLink() } else { self.checkLink() }
            }
        }
    }
    func stopWatchingLink() { linkWatch?.invalidate(); linkWatch = nil }

    /// Looks at the linked file now and takes the consequences if its state changed.
    func checkLink() {
        guard let record = linkRecord else { return }
        switch LinkedFile.restore(record) {
        case .linked(let link):
            guard linkedFile == nil else { return }
            linkedFile = link
            status = L10n.text("link.back", link.fileName, link.requester)
        case .lost(let name, let requester, let why):
            guard lostLink?.why != why || linkedFile != nil else { return }
            linkedFile = nil
            lostLink = (name, requester, why)
            status = L10n.text("link.cantSaveBack", name, requester, why)
            (window?.windowController as? EditorWindowController)?.showLink()
            document?.invalidateRestorableState()
        }
    }

    /// After a restart: the link again, or the fact that it is lost.
    func restoreLink(_ record: LinkedFile.Record) {
        linkRecord = record
        window?.isRestorable = false
        watchLink()
        switch LinkedFile.restore(record) {
        case .linked(let link):
            linkedFile = link
        case .lost(let name, let requester, let why):
            linkedFile = nil
            lostLink = (name, requester, why)
            status = L10n.text("link.cantSaveBack", name, requester, why)
            (window?.windowController as? EditorWindowController)?.showLink()
        }
    }

    /// Turns safe mode on or off and starts every plugin again.
    func restartPlugins() {
        inserts = InsertHost(channels: project.channels, sampleRate: project.sampleRate, outOfProcess: Self.pluginSafeMode)
        plan = PlanCompiler.compile(project.listening(solo: solo), pool: pool, inserts: inserts, ridable: mixerAhead != nil, limiters: limiters)
        output.setPlan(plan)
        pluginsVersion += 1
        syncInserts()
    }

    /// Settings compared as property lists (serialising the same state twice needn't give
    /// the same bytes), so an undo that re-applies a state doesn't come back as an edit.
    static func sameState(_ a: Data?, _ b: Data?) -> Bool {
        if a == b { return true }
        guard let a, let b,
              let x = try? PropertyListSerialization.propertyList(from: a, format: nil) as? NSDictionary,
              let y = try? PropertyListSerialization.propertyList(from: b, format: nil) as? NSDictionary else { return false }
        return x.isEqual(y)
    }

    /// A plugin's own window changed its settings: store them as one undo step.
    func commitPluginState(track: UUID, insert: UUID, state: Data?) {
        // `track` is the id of the strip the plugin is on: a track or a bus.
        guard var list = project.strip(track)?.inserts, let i = list.firstIndex(where: { $0.id == insert }),
              !Self.sameState(list[i].state, state) else { return }
        var p = project
        list[i].state = state
        p.setInserts(list, on: track)
        inserts.markApplied(insert, state: state)
        commit(p, action: L10n.text("action.change", list[i].name))
    }

    var undoManager: UndoManager? { document?.undoManager }
    var name: String { document?.displayName ?? project.tracks.first?.name ?? L10n.text("document.untitled") }
    var duration: Double { project.duration }
    var missingSources: [SourceRef] { project.sources.filter { pool.missing.contains($0.id) } }

    // MARK: Changing the document

    /// Replaces the project as one undo step named `action`.
    func commit(_ newProject: Project, action: String) {
        let old = project
        // Every change passes here: a file it rendered (a repair, stems, a freeze, a step) keeps the mark of speech
        // made with a cloned voice that its track played there before.
        var newProject = newProject
        newProject.inheritSyntheticMarks(from: old)
        newProject.inheritOrigins(from: old)
        guard newProject != old else { return }
        // A frozen strip is a file of what it was: a change to what it was made from is not taken.
        if let name = old.frozenViolation(in: newProject) {
            status = L10n.text("freeze.refused", name)
            NSSound.beep()
            return
        }
        PluginStateTrust.noteMade(from: old, to: newProject)
        replace(with: newProject)
        // A step that made a new file: this document is now known to use it (File › Storage…).
        if newProject.sources.map(\.id) != old.sources.map(\.id) { StorageScanner.note(self) }
        // The history tree records the change; undo and redo move along it (a change after
        // an undo starts a branch rather than discarding the old future).
        let from = history?.current
        try? history?.record(project, action: action)
        undoGroup {
            if let from, let to = history?.current {
                registerMove(back: from, forward: to, action: action)
            } else {
                undoManager?.registerUndo(withTarget: self) { target in
                    MainActor.assumeIsolated { target.commit(old, action: action) }
                }
            }
            undoManager?.setActionName(action)
        }
        historyVersion += 1
    }

    /// One change, one undo step, also for agent requests and finished jobs (no user
    /// events between them): see UndoManager.separateStep.
    private func undoGroup(_ body: () -> Void) {
        guard let um = undoManager else { body(); return }
        um.separateStep(body)
    }

    /// The document's history (View › History, `GET …/history`).
    @ObservationIgnored var history: History?
    var historyVersion = 0

    /// Undo (and then redo) as moves between two history nodes.
    private func registerMove(back: UUID, forward: UUID, action: String) {
        undoManager?.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.moveHistory(to: back)
                target.registerMove(back: forward, forward: back, action: action)
                target.undoManager?.setActionName(action)
            }
        }
    }

    private func moveHistory(to id: UUID) {
        guard let p = try? history?.move(to: id) else { return }
        replace(with: p)
        historyVersion += 1
    }

    /// Goes to any step in the history; itself one undo step back to where you were.
    func jump(to id: UUID) throws {
        guard let h = history, let node = h.node(id) else { throw HistoryError.unknownNode }
        let from = h.current
        guard from != id else { return }
        moveHistory(to: id)
        let action = L10n.text("history.goTo", node.action)
        undoGroup {
            registerMove(back: from, forward: id, action: action)
            undoManager?.setActionName(action)
        }
    }

    /// A finished transcription: one undo step. Sources the project no longer uses are skipped.
    /// A finished diarisation, worked out on an earlier copy of the document. Turns are
    /// anchored in the sources, so they carry over onto edits made meanwhile.
    func applySpeakers(from diarized: Project) {
        var p = project
        p.speakers = diarized.speakers
        p.speakerTurns = diarized.speakerTurns.filter { p.source($0.sourceID) != nil }
        p.compactSpeakers()
        p.labelWords()
        commit(p, action: L10n.text("audio.findSpeakers"))
    }

    /// A finished transcription (paid or long), on the document as it is now: a transcript corrected meanwhile isn't
    /// written over; the new one is kept in History as a branch instead (COMFORT 59, 77).
    func applyTranscripts(_ ts: [SourceTranscript], basedOn base: Project, under node: UUID?) {
        var p = project
        let held = p.setTranscripts(ts, basedOn: base)
        commit(p, action: L10n.text("transcript.transcribe"))
        guard !held.isEmpty else { return }
        var all = base
        for t in ts where all.source(t.sourceID) != nil { all.setTranscript(t) }
        _ = keepLate(all, action: L10n.text("transcript.transcribe"), under: node)
        say(L10n.text("error.step.changedMeanwhile.kept"), .warning)
    }

    /// A paid transcription stopped after some answers came: what they said is paid for and kept, not applied (the
    /// person stopped it), as a branch in History from where the work began, the document as it was plus them.
    func keepStoppedTranscripts(_ ts: [SourceTranscript], basedOn base: Project, under node: UUID?) {
        guard !ts.isEmpty else { return }
        var all = base
        for t in ts where all.source(t.sourceID) != nil { all.setTranscript(t) }
        guard keepLate(all, action: L10n.text("transcript.transcribe.stopped"), under: node) != nil else { return }
        say(L10n.count("transcript.stopped.kept", ts.reduce(0) { $0 + $1.words.count }), .warning)
    }

    /// A finished repair. If the user edited meanwhile, the repaired clips are carried
    /// over by id onto the current project, so neither the edit nor the repair is lost.
    func commitRestoration(_ repaired: Project, basedOn base: Project, action: String, under node: UUID? = nil) {
        guard project != base else { commit(repaired, action: action); return }
        var p = project
        let byID = Dictionary(repaired.tracks.flatMap(\.clips).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let changed = Set(byID.keys.filter { id in base.tracks.flatMap(\.clips).first { $0.id == id }.map { $0.sourceID != byID[id]!.sourceID } ?? false })
        var touched = false
        for t in p.tracks.indices {
            for c in p.tracks[t].clips.indices where changed.contains(p.tracks[t].clips[c].id) {
                let old = p.tracks[t].clips[c], new = byID[old.id]!
                // Only if the clip still covers the same stretch of audio.
                guard old.sourceID == base.tracks.flatMap(\.clips).first(where: { $0.id == old.id })?.sourceID,
                      old.sourceStart == base.tracks.flatMap(\.clips).first(where: { $0.id == old.id })?.sourceStart,
                      old.length == new.length else { continue }
                p.tracks[t].clips[c].sourceID = new.sourceID
                p.tracks[t].clips[c].sourceStart = new.sourceStart
                touched = true
            }
        }
        // Nothing of it fits the document as it is now: the repair took long, so it is kept in History, not dropped.
        guard touched else {
            _ = keepLate(repaired, action: action, under: node)
            say(L10n.text("error.step.changedMeanwhile.kept"), .warning)
            return
        }
        for s in repaired.sources where p.source(s.id) == nil { p.sources.append(s) }
        for t in repaired.transcripts where !p.transcripts.contains(where: { $0.sourceID == t.sourceID }) { p.transcripts.append(t) }
        p.pruneSources()
        commit(p, action: action)
    }

    /// While previewing a repair: play `plan` instead of the document (nil goes back).
    func setPreviewPlan(_ preview: RenderPlan?) {
        output.setPlan(preview ?? plan)
    }

    /// Used when a document is read, without undo. A saved history whose current step is
    /// this project continues; otherwise the history starts here.
    func load(_ newProject: Project, history saved: History? = nil) {
        replace(with: newProject)
        if let saved, let p = try? saved.project(of: saved.current), p.tracks == project.tracks, p.markers == project.markers {
            history = saved
        } else {
            history = try? History(root: project)
        }
        historyVersion += 1
    }

    /// Sources that now live inside the package. Applied to every project this
    /// session installs, undo steps included, so undo never points back outside.
    private var collected: [UUID: SourceRef] = [:]

    /// After "collect and save": these sources are the package's copies from now on.
    func adoptCollected(_ refs: [SourceRef]) {
        for r in refs { collected[r.id] = r }
        replace(with: project)
    }

    /// Opens the sources again under the pool's current rule and rebuilds what plays.
    func reloadAudio() { replace(with: project) }

    /// The document's own id, given the first time it records (the recording's journal is kept under it): not an
    /// undo step, and never taken away by one. The document counts as changed, so the autosave a second later
    /// writes it, an untitled document's too, and a crash while recording finds the journal again.
    func documentIdentity() -> UUID {
        if let id = project.documentID { return id }
        var p = project
        let id = UUID()
        p.documentID = id
        replace(with: p)
        document?.updateChangeCount(.changeDone)
        autosaveSoon()
        return id
    }

    private func replace(with newProject: Project) {
        let before = project
        var newProject = newProject
        // The document's id is who it is, not what it holds: an undo to a moment before it was given keeps it.
        if newProject.documentID == nil { newProject.documentID = before.documentID }
        if !collected.isEmpty {
            for i in newProject.sources.indices {
                if let r = collected[newProject.sources[i].id] { newProject.sources[i] = r }
            }
        }
        project = newProject
        if let s = selection { selection = s.clamped(to: 0..<max(1, project.length)) }
        playhead = min(playhead, project.length)
        if project.channels != before.channels {
            // Another layout: the engine and the plugins are made for a channel count, so both are made again
            // (playback stops; the plugins start again with the new count).
            if isPlaying { stop() }
            output = Self.makeOutput(project, volume: volume)
            inserts = InsertHost(channels: project.channels, sampleRate: project.sampleRate, outOfProcess: Self.pluginSafeMode)
            pluginsVersion += 1
        }
        plan = PlanCompiler.compile(project.listening(solo: solo), pool: pool, inserts: inserts, ridable: mixerAhead != nil, limiters: limiters)
        output.setPlan(plan)
        version += 1
        syncInserts()
        loadPeaks()
        document?.invalidateRestorableState()
        if linkRecord != nil { stepsNotSavedBack += 1 }
        noteInLinkJournal()
        autosaveSoon()
        if isPlaying {
            // A change to the mix alone (a mute, a level, a pan, a send, a lane) goes on in the engine
            // from where the sound is: nothing is restarted, so no plugin's tail is cut, and it is heard
            // when the ring has played up to it (a few blocks while the mixer window is in use, up to a
            // third of a second otherwise). A change to what is on the timeline is heard at once, by
            // starting again from the playhead, as before.
            if before.tracks.map(\.clips) == project.tracks.map(\.clips), before.sources == project.sources {
                #if DEBUG
                if UserDefaults.standard.bool(forKey: "stepProbe") {
                    NSLog("Jammer: a mix change while playing: heard in %.0f ms (the ring is %@), %lld plans gone on so far", output.buffered * 1_000, mixerAhead == nil ? "long" : "short", output.continued)
                }
                #endif
            } else {
                try? output.play(from: output.playhead)
            }
        }
    }

    /// Runs steps from the menu, the palette or an agent. All or nothing: a
    /// failure leaves the document as it was. One undo step.
    func run(_ steps: [Step], action: String) async -> [StepResult] {
        let probe0 = Date()
        var initial = EditState(project: project, selection: selection, playhead: playhead, clipboard: AppClipboard.content,
                                pool: pool, media: MediaStore.folder)
        initial.currentTrack = currentTrack
        let start = initial
        let pool = self.pool
        let safe = Self.pluginSafeMode
        // A step still running after half a second shows in the status bar with a Stop (COMFORT 7). A stopped run
        // applies nothing: the steps left are skipped, and what the running one made is not taken in.
        let stop = JobRegistry.StopFlag()
        let startNode = history?.current
        var wait: UUID?
        let shower = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            wait = self.beginWait(L10n.text("status.working", action)) { stop.set() }
        }
        let work = Task.detached(priority: .userInitiated) { () -> ([StepResult], EditState) in
            var s = start
            // Loudness is measured on the mix as heard, plugins included.
            let r = StepRunner.run(steps, on: &s, measure: { p, range in
                LoudnessMeter.measure(PlanCompiler.mixBlocking(p, pool: pool, outOfProcess: safe), range)
            }, stopped: { stop.isSet })
            return (r, s)
        }
        // The caller's task cancelled (the assistant's Stop) stops it too.
        var (results, end) = await withTaskCancellationHandler { await work.value } onCancel: { stop.set() }
        shower.cancel()
        if let wait { endWait(wait) }
        if stop.isSet, results.allSatisfy({ $0.status == .done }), let last = steps.last {
            // Stopped during the last step: it finished, but nothing of it is taken in.
            results[results.count - 1] = .stopped(last.op)
            end = start
        }
        guard results.allSatisfy({ $0.status == .done }) else { return results }
        // Someone edited the document while this ran (a hand, another run, an agent): the result was worked out from
        // the document as it was. It goes on top as its own step when they changed different things; when they met,
        // it is kept as a branch in History instead, and nothing made meanwhile is undone (COMFORT 77, Glimmer's form).
        var final = end.project
        if project != start.project, let last = steps.last {
            switch ProjectMerge.merge(base: start.project, ours: end.project, theirs: project) {
            case .merged(let m):
                final = m
            case .conflict:
                let kept = keepLate(end.project, action: action, under: startNode)
                results[results.count - 1] = .changedMeanwhile(last.op, kept: kept)
                return results
            }
        }
        let probe1 = Date()
        if final != project { commit(final, action: action) }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "stepProbe") {
            let probe2 = Date()
            DispatchQueue.main.async {
                NSLog("Jammer: step probe: the step itself %.1f ms, taking it into the document %.1f ms, the window after it %.1f ms",
                      probe1.timeIntervalSince(probe0) * 1_000, probe2.timeIntervalSince(probe1) * 1_000, Date().timeIntervalSince(probe2) * 1_000)
            }
        }
        #endif
        if let last = steps.last, last.op == "loudness_preset", let preset = LoudnessPreset(rawValue: last.params["preset"]?.string ?? "") {
            presetTarget = (.init(integrated: preset.integrated, ceiling: preset.truePeakCeiling), end.project)
        }
        // The selection and the playhead are the run's only if nobody moved them meanwhile.
        if selection == start.selection { selection = end.selection }
        if playhead == start.playhead { playhead = end.playhead }
        if currentTrack == start.currentTrack, end.currentTrack != start.currentTrack, let t = end.currentTrack,
           project.tracks.contains(where: { $0.id == t }) { currentTrack = t }
        AppClipboard.content = end.clipboard
        if isPlaying, end.playhead != start.playhead { try? output.play(from: playhead) }
        // What a step wants said with its result (automation that stayed where it was under a moved track):
        // in the status line, where it happens.
        if let warning = results.flatMap(\.warnings).first { say(warning, .warning) }
        return results
    }

    /// One operation from the menu or the palette; shows failures in the status line.
    /// `saying`: what the status line says when the step went through and has nothing of its own to say.
    func perform(_ op: String, _ params: [String: JSONValue] = [:], saying: String? = nil) {
        let title = L10n.operation(op)
        Task {
            let r = await run([Step(op: op, params: params)], action: title)
            if let failed = r.first(where: { $0.status == .failed }), failed.reason == "stopped" {
                say(L10n.text("job.stopped"), .info)
            } else if let failed = r.first(where: { $0.status == .failed }) {
                // The step's name means nothing in the status bar, and the reason has to fit there.
                // (A line that says what didn't go: an error, by its symbol and to VoiceOver.)
                say(op == "detect_tempo" && failed.reason == "no_steady_tempo" ? L10n.text("tempo.none")
                    : op == "duck" && failed.reason == "no_speech" ? L10n.text("duck.noSpeech")
                    : failed.keyed.map(L10n.message) ?? failed.error, .error, retry: { [weak self] in self?.perform(op, params, saying: saying) })
                NSSound.beep()
            } else if op == "acx_match", let info = r.first?.info {
                // What was done, and the noise floor, which isn't touched: over −60 dB, Reduce Noise is a choice of its own.
                let done = info["unchanged"] == 1 ? L10n.text("acx.match.unchanged")
                    : info["limited"] == 1 ? L10n.text("acx.match.limited", L10n.number(info["rmsAfter"] ?? 0, 1), L10n.number(info["truePeakAfter"] ?? 0, 1), L10n.number(info["reductionMaxDB"] ?? 0, 1))
                    : L10n.text("acx.match.done", L10n.number(info["rmsAfter"] ?? 0, 1), L10n.number(info["truePeakAfter"] ?? 0, 1))
                let floor = info["noiseFloorTooHigh"] == 1 ? " " + L10n.text("acx.match.noise", L10n.number(info["noiseFloorAfter"] ?? 0, 1)) : ""
                say(done + floor, info["noiseFloorTooHigh"] == 1 ? .warning : .success)
            } else if op == "level_speakers", let info = r.first?.info, let n = info["speakers"], let heldSecs = info["heldSeconds"] {
                // The ride, and whether it was held under what it wanted to keep the peaks under −1 dBTP.
                say(heldSecs > 0 ? L10n.text("level.ride.held", String(Int(n)), L10n.number(heldSecs, 1), L10n.number(info["heldMaxDB"] ?? 0, 1))
                                 : L10n.text("level.ride.done", String(Int(n)), L10n.number(info["spreadBeforeLU"] ?? 0, 1), L10n.number(info["spreadAfterLU"] ?? 0, 1)),
                    heldSecs > 0 ? .warning : .success)
            } else if op == "level_speakers", let info = r.first?.info, let n = info["speakers"], info["shortMaxDB"] != nil {
                // What the levelling did, and whether a speaker was held back to keep the peaks under −1 dBTP (clip JA-2).
                let held = Int(info["heldByPeak"] ?? 0)
                say(held > 0 ? L10n.text("level.done.held", String(Int(n)), String(held), L10n.number(info["shortMaxDB"] ?? 0, 1))
                             : L10n.text("level.done", String(Int(n)), L10n.number(info["maxChangeDB"] ?? 0, 1), L10n.number(info["truePeakAfter"] ?? 0, 1)),
                    held > 0 ? .warning : .success)
            } else if op == "limit", let info = r.first?.info, let after = info["truePeakAfter"], let cut = info["reductionMaxDB"], let secs = info["limitedSeconds"] {
                status = L10n.text("limit.done", L10n.number(after, 2), L10n.number(cut, 1), L10n.number(secs, 1))
                    + (info["beforePlugins"] == 1 ? " " + L10n.text("limit.done.beforePlugins") : "")
            } else if let info = r.first?.info, let after = info["integratedAfter"], let target = info["target"] {
                status = info["limited"] == 1
                    ? L10n.text("loudness.done.limited", title, L10n.number(after, 1), L10n.number(info["reductionMaxDB"] ?? 0, 1), L10n.number(info["limitedSeconds"] ?? 0, 1))
                        + (info["limitedByPeak"] == 1 ? " " + L10n.text("loudness.done.target", L10n.number(target, 0)) : "")
                    : info["limitedByPeak"] == 1
                    ? L10n.text("loudness.done.short", L10n.number(after, 1), L10n.number(target, 0))
                    : L10n.text("loudness.done", title, L10n.number(after, 1), L10n.number(info["gainDB"] ?? 0, 2, sign: true))
            } else if op == "detect_tempo", let info = r.first?.info, let bpm = info["bpm"] {
                func shown(_ v: Double) -> String { v == v.rounded() ? L10n.number(v, 0) : L10n.number(v, 2) }
                let tempi = Int(info["tempi"] ?? 1)
                if tempi > 1 {
                    // Each tempo and where it begins: the map's last changes (the first is the beat before them), less the
                    // bridges, the one-beat changes between two stretches (a stretch has at least 8 beats).
                    let changes = Array(project.tempo.changes.suffix(tempi + Int(info["bridges"] ?? 0)))
                    let stretches = changes.indices.filter { k in
                        k + 1 == changes.count || project.seconds(changes[k + 1].position - changes[k].position) >= 2 * 60 / changes[k].bpm
                    }
                    let steps = stretches.map { changes[$0] }.map { "\(shown($0.bpm)) (\(formatTime(project.seconds($0.position), millis: false)))" }
                    status = L10n.text("tempo.done.map", String(tempi), steps.joined(separator: ", "))
                } else {
                    status = L10n.text("tempo.done", shown(bpm), L10n.number(info["firstBeat"] ?? 0, 3))
                }
                if let replaced = info["replaced"], let said = status { status = said + " " + L10n.text("tempo.replaced", String(Int(replaced))) }
            } else if op == "echo", let info = r.first?.info {
                let tail = info["tailSeconds"] ?? 0
                let done = tail > 0 ? L10n.text("echo.done.tail", L10n.number(params["delay"]?.double ?? 0.3, 2), L10n.number(tail, 1))
                                    : L10n.text("echo.done", L10n.number(params["delay"]?.double ?? 0.3, 2))
                // Echoes add up: over full scale it is said, with the way on (the coordinator, 2026-11-30).
                if info["wouldClip"] == 1 { say(done + " " + L10n.text("peaks.over", L10n.number(info["truePeakAfter"] ?? 0, 1, sign: true)), .warning) }
                else { say(done, .success) }
            } else if op == "duck", let info = r.first?.info, let regions = info["regions"] {
                let n = Int(regions), by = params["amount"]?.double ?? -12
                let amount = "\(by < 0 ? "−" : "")\(abs(by).formatted(.number.precision(.fractionLength(0...1))))"
                status = info["replaced"] ?? 0 > 0 ? L10n.text("duck.done.replaced", L10n.count("duck.passages", n), amount) : L10n.text("duck.done", L10n.count("duck.passages", n), amount)
            } else if let info = r.first?.info, let gain = info["gainDB"] {
                // A raise that takes the peaks over full scale (Normalize, Gain): said, with the way on; the sound is as asked.
                if info["wouldClip"] == 1 {
                    say(L10n.text("gain.done", title, L10n.number(gain, 2, sign: true)) + ". " + L10n.text("peaks.over", L10n.number(info["truePeakAfter"] ?? 0, 1, sign: true)), .warning)
                } else {
                    status = L10n.text("gain.done", title, L10n.number(gain, 2, sign: true))
                }
            } else {
                status = saying
            }
        }
    }

    // MARK: Playback

    /// Space: while recording it ends the recording (the takes kept), as ⌘R does.
    func togglePlay() {
        if recording != nil { stopRecording(); return }
        isPlaying ? stop() : play()
    }

    #if DEBUG
    static let silentOutput = UserDefaults.standard.bool(forKey: "silentOutput")
    /// Where playback last started (project frames), for comparing what went out with a render.
    private(set) var lastPlayStart: Frame = 0
    /// What the engine handed to the device since playback last started.
    var tapped: (frames: Int64, rmsDB: Double?) { output.tapped }
    #endif

    /// The strips that are soloed: a way of listening, not part of the document. Not saved, not undone,
    /// and nothing that is exported, measured or bounced is changed by it. Ids of strips that are gone
    /// are dropped when it is read.
    private(set) var solo: Set<UUID> = []
    var soloNames: [String] {
        project.tracks.filter { solo.contains($0.id) }.map(\.name) + project.buses.filter { solo.contains($0.id) }.map(\.name)
    }
    func setSolo(_ strips: Set<UUID>) {
        solo = strips.filter { id in project.tracks.contains { $0.id == id } || project.bus(id) != nil }
        plan = PlanCompiler.compile(project.listening(solo: solo), pool: pool, inserts: inserts, ridable: mixerAhead != nil, limiters: limiters)
        output.setPlan(plan)
        // Said in the window for as long as it is on, so that a quiet mix is never a puzzle.
        (window?.windowController as? EditorWindowController)?.showLink()
        version += 1
    }

    /// Times, since playback last started, that the sound card asked for audio and there wasn't enough
    /// rendered: each is a gap that was heard. (The engine counts nothing finer: a block that was late
    /// but in time for the card isn't heard and isn't counted.)
    var underruns: Int64 { max(0, output.underruns - underrunsAtStart) }

    /// The master's limiter, kept from one playing plan to the next, so that a mix change goes on without starting it afresh.
    @ObservationIgnored private let limiters = LimiterKeeper()

    // MARK: A hand on the mixer

    /// How far ahead the engine renders while the mixer window is in use, in seconds; nil: the whole ring.
    /// 20 ms to begin with. If the render thread can't keep that without dropouts it is stepped up, to 40
    /// and then 80 ms, and the mixer window says which holds, rather than let the sound stutter.
    private(set) var mixerAhead: Double?
    /// Dropouts since the ring was made short this time.
    private(set) var mixerDropouts: Int64 = 0
    static let mixerAheadSteps = [0.02, 0.04, 0.08]
    @ObservationIgnored private var aheadStep = 0
    @ObservationIgnored private var dropoutsSeen: Int64 = 0
    @ObservationIgnored private var aheadWatch: Timer?
    @ObservationIgnored private var aheadRelease: DispatchWorkItem?

    /// The mixer window came to the front (true) or left it (false; the ring is long again half a second later).
    func mixerInUse(_ on: Bool) {
        aheadRelease?.cancel()
        aheadRelease = nil
        if on {
            guard mixerAhead == nil else { return }
            aheadStep = 0
            mixerDropouts = 0
            dropoutsSeen = output.underruns
            mixerAhead = Self.mixerAheadSteps[0]
            output.setAhead(seconds: Self.mixerAheadSteps[0])
            // Every track a strip of its own from now, so that a fader has something to be ridden on.
            plan = PlanCompiler.compile(project.listening(solo: solo), pool: pool, inserts: inserts, ridable: true, limiters: limiters)
            output.setPlan(plan)
            aheadWatch = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.watchDropouts() }
            }
        } else {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                aheadWatch?.invalidate()
                aheadWatch = nil
                endAllPasses()
                writeModes = [:]
                mixerAhead = nil
                output.setAhead(seconds: 0)
            }
            aheadRelease = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
        }
    }
    // MARK: A level ridden while the sound plays

    /// How a strip's fader is taken while the sound plays: only heard (and sent when it is let go, as
    /// always), or written as the strip's level lane while it is held (Touch), or from when it is taken
    /// until playback stops (Latch). Not saved: every strip is in Read when a document opens, when the
    /// mixer window leaves the front, and, for Latch, when playback stops.
    enum WriteMode: String, CaseIterable { case read, touch, latch }
    var writeModes: [UUID: WriteMode] = [:]
    func writeMode(_ strip: UUID) -> WriteMode { writeModes[strip] ?? Self.startingWriteMode }
    /// Read, always, outside a check: `-mixerWriteMode touch` (or latch) starts a test copy's strips in that mode (debug builds).
    static let startingWriteMode: WriteMode = {
        #if DEBUG
        if let given = UserDefaults.standard.string(forKey: "mixerWriteMode"), let mode = WriteMode(rawValue: given) { return mode }
        #endif
        return .read
    }()

    private struct Ride {
        var kind: Int32, index: Int32
        var serial: UInt64
        /// The strip's fader (with its group's) when it was taken: the lane is what is added to this.
        var base: Double
        var writes: Bool
        var last: Double        // the level last put on, in the lane's place (or on top, in Read)
        var heard: [AutomationPoint] = []
        var gliding = false
    }
    @ObservationIgnored private var rides: [UUID: Ride] = [:]
    @ObservationIgnored private var rideTimer: Timer?
    /// Strips being written right now (the mixer window shows it).
    private(set) var writing: Set<UUID> = []

    /// The level a strip's control should stand at when it is taken in Touch or Latch: the fader plus the lane where the sound is.
    func rideStart(_ strip: UUID) -> Double? {
        guard isPlaying, writeMode(strip) != .read, let level = project.level(of: strip, at: output.playhead) else { return nil }
        return level.totalDB
    }

    /// A strip's level control was taken (true) or let go (false) at `level` dB. Returns whether the
    /// control should send its value as the fader, as it always has: yes unless it was a ride that is written.
    @discardableResult
    func faderHeld(_ strip: UUID, _ held: Bool, level: Double) -> Bool {
        guard isPlaying, mixerAhead != nil, let at = plan.strips[strip], let now = project.level(of: strip, at: output.playhead) else { return true }
        let mode = writeMode(strip)
        if held {
            if var ride = rides[strip] {          // taken again while it glides back, or in Latch
                ride.gliding = false
                rides[strip] = ride
                faderMoved(strip, level: level)
                return false
            }
            let writes = mode != .read
            // In the lane's place when written; on top of the lane when only heard.
            let value = writes ? level - now.faderDB : level - now.faderDB
            rides[strip] = Ride(kind: at.kind, index: at.index, serial: plan.serial, base: now.faderDB, writes: writes, last: value)
            output.setLiveGain(kind: at.kind, index: at.index, db: value, replaces: writes, serial: plan.serial)
            if writes { writing.insert(strip) }
            startRideTimer()
            return false
        }
        guard var ride = rides[strip] else { return true }
        if !ride.writes {
            // Only heard: the control sends its value as the fader now; the plan that comes of it takes over from the trim.
            rides[strip] = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.output.setLiveGain(kind: ride.kind, index: ride.index, db: 0, replaces: false, serial: 0) }
            return true
        }
        if mode == .touch { ride.gliding = true; rides[strip] = ride }   // back to the lane over a quarter of a second, then written
        return false                                                      // Latch: goes on at this level until playback stops
    }
    /// The control moved while it is held.
    func faderMoved(_ strip: UUID, level: Double) {
        guard var ride = rides[strip], !ride.gliding else { return }
        ride.last = level - ride.base
        rides[strip] = ride
        output.setLiveGain(kind: ride.kind, index: ride.index, db: ride.last, replaces: ride.writes, serial: ride.serial)
    }

    private func startRideTimer() {
        guard rideTimer == nil else { return }
        rideTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.rideTick() } }
    }
    /// Sixty times a second: what the engine has put on is taken into the passes, and a strip that glides back is moved on.
    private func rideTick() {
        takeApplied()
        let step = 1.0 / 60 / Automation.writeGlide
        for (strip, var ride) in rides where ride.gliding {
            let target = project.lane(strip: strip, param: .gain).flatMap { $0.enabled ? $0.value(at: output.playhead) : nil } ?? 0
            // A straight way back in the time that is left: all of it when the level is there.
            let left = target - ride.last
            if abs(left) < 0.02 { endPass(strip); continue }
            ride.last += left * min(1, step * 4)
            rides[strip] = ride
            output.setLiveGain(kind: ride.kind, index: ride.index, db: ride.last, replaces: true, serial: ride.serial)
        }
        if rides.isEmpty { rideTimer?.invalidate(); rideTimer = nil }
    }
    private func takeApplied() {
        for a in output.takeApplied() {
            guard let strip = rides.first(where: { $0.value.kind == a.kind && $0.value.index == a.index && $0.value.writes })?.key else { continue }
            if let last = rides[strip]!.heard.last, a.frame <= last.frame { continue }
            rides[strip]!.heard.append(AutomationPoint(frame: a.frame, value: a.db))
        }
    }
    /// A pass is over: what was heard becomes the strip's lane between its first and last frame, as one step.
    private func endPass(_ strip: UUID) {
        takeApplied()
        guard let ride = rides.removeValue(forKey: strip) else { return }
        writing.remove(strip)
        let name = project.tracks.first { $0.id == strip }?.name ?? project.bus(strip)?.name ?? ""
        if ride.writes, ride.heard.count > 1 {
            let old = project.lane(strip: strip, param: .gain) ?? AutomationLane(strip: strip, points: [])
            let (lane, _) = old.written(ride.heard)
            let rate = project.sampleRate
            let said = L10n.text("mixer.write.done", L10n.count("automation.ax.points", Automation.thinned(ride.heard, tolerance: Automation.writeTolerance).count), name,
                                 formatTime(Double(ride.heard.first!.frame) / rate), formatTime(Double(ride.heard.last!.frame) / rate))
            perform("set_automation", ["strip": .string(strip.uuidString), "param": .string("gain"),
                                       "points": .array(lane.points.map { JSONValue.array([.number(Double($0.frame) / rate), .number($0.value)]) })], saying: said)
        }
        // The plan with the lane takes over from the trim between two blocks; the trim is taken off once it has.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, rides[strip] == nil else { return }
            output.setLiveGain(kind: ride.kind, index: ride.index, db: 0, replaces: false, serial: 0)
        }
    }
    /// Playback stopped, or the mixer left the front: every pass is written, and Latch is Read again.
    func endAllPasses() {
        for strip in Array(rides.keys) { endPass(strip) }
        for (strip, mode) in writeModes where mode == .latch { writeModes[strip] = .read }
    }

    private func watchDropouts() {
        let now = output.underruns
        guard isPlaying, now > dropoutsSeen else { dropoutsSeen = now; return }
        mixerDropouts += now - dropoutsSeen
        dropoutsSeen = now
        if aheadStep < Self.mixerAheadSteps.count - 1 {
            aheadStep += 1
            mixerAhead = Self.mixerAheadSteps[aheadStep]
            output.setAhead(seconds: Self.mixerAheadSteps[aheadStep])
        }
    }
    @ObservationIgnored private var underrunsAtStart: Int64 = 0

    func play(from frame: Frame? = nil) {
        let span = Perf.Span("play.start")
        defer { span.end() }
        var start = frame ?? (selection?.lowerBound ?? playhead)
        // From the end, playing starts again from the start; recording there goes on from where it is.
        if start >= project.length, recording == nil { start = 0 }
        looping = nil
        do {
            underrunsAtStart = output.underruns
            #if DEBUG
            lastPlayStart = start
            output.startTap()
            #endif
            try output.play(from: start)
            isPlaying = true
            NotificationCenter.default.post(name: PulsingGlow.transportChanged, object: nil)
            playhead = start
            startTimer()
        } catch {
            status = L10n.error(error)
        }
    }

    /// Transport › Play Around Selection: two seconds before the selection, the join Delete would make, two seconds
    /// after, on every track, without changing the document. Pressed again while it plays, it stops.
    func playAround() {
        if isPlayingAround { stop(); return }
        guard recording == nil, let sel = selection, let a = PlayAround(project.listening(solo: solo), selection: sel) else { return }
        if isPlaying { stop() }
        do {
            underrunsAtStart = output.underruns
            output.setPlan(PlanCompiler.compile(a.preview, pool: pool, inserts: inserts, limiters: limiters))
            around = a
            try output.play(from: 0)
            isPlaying = true
            NotificationCenter.default.post(name: PulsingGlow.transportChanged, object: nil)
            playhead = a.start
            startTimer()
        } catch {
            around = nil
            output.setPlan(plan)
            status = L10n.error(error)
        }
    }

    /// Transport › Loop Selection: the selection over and over, with no gap where it goes round, each time as it sounds
    /// played from its start; edits and levels are heard as it goes. Pressed again (or Space), it stops where it is.
    func loopSelection() {
        if isLooping { stop(); return }
        guard recording == nil, let sel = selection?.clamped(to: 0..<project.length), !sel.isEmpty else { return }
        if isPlaying { stop() }
        do {
            underrunsAtStart = output.underruns
            try output.play(from: sel.lowerBound, loop: sel)
            looping = sel
            isPlaying = true
            NotificationCenter.default.post(name: PulsingGlow.transportChanged, object: nil)
            playhead = sel.lowerBound
            startTimer()
        } catch {
            status = L10n.error(error)
        }
    }

    func stop() {
        endAllPasses()
        looping = nil
        output.stop()
        isPlaying = false
        NotificationCenter.default.post(name: PulsingGlow.transportChanged, object: nil)
        if around != nil {
            // Back to the document, the playhead where the selection starts (the selection is still there).
            around = nil
            output.setPlan(plan)
            playhead = selection?.lowerBound ?? playhead
        } else {
            playhead = output.playhead
        }
        timer?.invalidate()
        timer = nil
        // Let the device sleep a moment later (restarting it costs a little latency).
        Task {
            try? await Task.sleep(for: .seconds(5))
            if !isPlaying { output.stopDevice() }
        }
    }

    func seek(_ frame: Frame) {
        // A seek during Play Around Selection leaves the preview: the document plays on from where it was clicked.
        if around != nil { around = nil; output.setPlan(plan) }
        playhead = max(0, min(frame, project.length))
        // While looping: a click inside the loop goes on looping from there; outside it, the document plays on from it.
        if let l = looping {
            if l.contains(playhead), isPlaying { try? output.play(from: playhead, loop: l); return }
            looping = nil
        }
        if isPlaying { try? output.play(from: playhead) }
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.playhead = self.around.map { $0.documentFrame(self.output.playhead) } ?? self.output.playhead
                if !self.output.isPlaying { self.stop() }
            }
        }
    }

    // MARK: Peaks

    static var peakCache: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "\(Bundle.main.bundleIdentifier ?? "com.brattoo.jammer")/Peaks")
    }

    /// The window is closing: its peaks that are still being built are stopped (each at its next chunk; nothing half
    /// built is cached).
    func stopPeaks() {
        for task in peakTasks.values { task.cancel() }
        peakTasks = [:]
        peakProgress = [:]
    }

    /// The waveforms' peaks are built two sources at a time, whatever documents ask for them.
    static let peakLimit = TaskLimit(2)

    private func loadPeaks() {
        for ref in project.sources where peaks[ref.id] == nil && peakTasks[ref.id] == nil {
            let url = SourcePool.resolve(ref)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let cacheURL = Self.peakCache.appending(path: PeakIndex.cacheKey(for: url, info: ref.info) + ".peaks")
            let info = ref.info
            let id = ref.id
            peakProgress[id] = PeakReading.waiting
            let span = Perf.Span("peaks")
            let name = ref.name
            let report: @Sendable (Double) -> Void = { [weak self] p in Task { @MainActor in self?.peakProgress[id] = p } }
            peakTasks[id] = Task { [weak self] in
                // Two sources at a time, stoppable (a window that closes stops its builds: Stoppable reaches the
                // detached work, where Task.isCancelled is always false), progress at most four times a second.
                let throttle = Throttle(perSecond: 4)
                let index = await Self.peakLimit.run { await Stoppable.run(priority: .utility) { stopped -> PeakIndex? in
                    report(0)   // its turn: from waiting to reading
                    if let cached = PeakIndex.read(from: cacheURL), cached.frames == info.frames { return cached }
                    guard let src = AudioFileReader.openSource(info, at: url) else { return nil }
                    defer { jm_source_release(src) }
                    let built = PeakIndex.build(reading: { at, n in
                        var out = [Float](repeating: 0, count: n * info.channels)
                        let got = Int(jm_source_read(src, at, Int64(n), &out))
                        if got < n { out.removeLast((n - got) * info.channels) }
                        return out
                    }, channels: info.channels, frames: info.frames, progress: { p in
                        if throttle.ready() { report(p) }
                        return !stopped()
                    })
                    // A build that was stopped half way is no index, and nothing is cached for it.
                    if !stopped() { try? built?.write(to: cacheURL) }
                    return stopped() ? nil : built
                }.value }
                span.end(name)
                guard let self else { return }
                self.peakTasks[id] = nil
                self.peakProgress[id] = nil
                if let index {
                    self.peaks[id] = index
                    self.version += 1
                }
            }
        }
    }

    // MARK: Analysis and export

    /// The project with only `tracks` in it, as they sound (gain, fades, effects), over the same
    /// timeline. A track that is named plays even if it is muted: it was asked for.
    func alone(_ tracks: Set<UUID>?) -> Project {
        // (A track that a plugin on one of these listens to stays as its key, heard nowhere.)
        project.only(tracks: tracks)
    }

    func analyze(_ range: Range<Frame>? = nil, tracks: Set<UUID>? = nil) async -> LoudnessResult {
        let plan = await PlanCompiler.mix(alone(tracks), pool: pool, outOfProcess: Self.pluginSafeMode)
        let r = range ?? 0..<project.length
        let result = await Task.detached(priority: .userInitiated) { LoudnessMeter.measure(plan, r) }.value
        if range == nil, tracks == nil { lastAnalysis = result }
        return result
    }

    /// Dialogue-gated loudness of the mix: the loudness over the parts the document knows to be speech.
    func analyzeDialogue(_ range: Range<Frame>? = nil) async -> DialogueLoudness {
        let plan = await PlanCompiler.mix(project, pool: pool, outOfProcess: Self.pluginSafeMode)
        let r = range ?? 0..<project.length
        let speech = project.speechRanges(in: r)
        return await Task.detached(priority: .userInitiated) { DialogueLoudness.measure(plan, r, speech: speech.ranges, source: speech.source) }.value
    }

    /// The document measured for ACX's requirements: the mix, its pauses, its ends, and, when the document
    /// is at 44.1 kHz, the MP3 it would be handed in as (192 kbps, constant bit rate), decoded again.
    func acxMeasured() async -> ACX.Measured {
        let mix = await analyze()
        let p = project, pool = pool
        let (floor, head, tail) = await Task.detached(priority: .userInitiated) { () -> (Restoration.NoiseFloor?, Double, Double) in
            let a = Restoration.analyze(p, range: 0..<p.length, pool: pool)
            let quiet = p.silences(minLength: p.frames(0.05), threshold: -45, pool: pool)
            let head = quiet.first.map { $0.lowerBound == 0 ? p.seconds(Frame($0.count)) : 0 } ?? 0
            let tail = quiet.last.map { $0.upperBound >= p.length ? p.seconds(Frame($0.count)) : 0 } ?? 0
            return (a.noiseFloor, head, tail)
        }.value
        var m = ACX.Measured(mix: mix, noiseFloor: floor?.level, noiseSeconds: floor?.seconds ?? 0, channels: p.channels, sampleRate: p.sampleRate,
                             seconds: p.seconds(p.length), head: head, tail: tail)
        let dir = FileManager.default.temporaryDirectory.appending(path: "jammer-acx-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "check.mp3")
        do {
            // At ACX's rate, converted when the document is at another.
            _ = try await export(to: file, options: .init(encoded: EncodedExportOptions(format: .mp3, bitRate: ACX.minBitRate), chapters: false, sampleRate: ACX.sampleRate))
            if let measured = await Task.detached(priority: .userInitiated, operation: { EncodedWriter.measureWritten(file, scratch: dir) }).value {
                m.encoded = measured
                m.encodedBitRate = ACX.minBitRate
                m.encodedSampleRate = ACX.sampleRate
            } else {
                m.encodedReason = Said("acx.on.unread", "the MP3 couldn't be read back on this Mac")
            }
        } catch {
            m.encodedReason = Said("acx.on.notMade", "the MP3 couldn't be made (%@)", inner: Said.of(error))
        }
        return m
    }

    struct ExportOptions: Sendable {
        var encoding: WAVWriter.Encoding = .int24
        var range: Range<Frame>?
        var dither = false
        /// AIFF, FLAC, ALAC or AAC; nil writes WAV.
        var encoded: EncodedExportOptions?
        /// Chapters from the markers: ID3 CHAP in MP3, a chapter track in AAC/ALAC, CHAPTERxxx in Opus.
        var chapters = true
        /// Also write Podcasting 2.0 JSON chapters next to the file.
        var chaptersJSON = false
        /// Lossy formats: measure the file as written and correct the gain before the encoder
        /// until it meets this (at most two corrections, never past the ceiling).
        var loudness: LoudnessDelivery.Target?
        /// Only these tracks (see `alone`); the file still covers the whole timeline, so stems line up.
        var tracks: Set<UUID>?
        /// The file's sample rate when it is to differ from the document's (one of `Resampler.rates`).
        var sampleRate: Double?
        /// WAV in a 5.1, 7.1 or 7.1.4 document: each placed track as an ADM object with its place over time, after
        /// the bed of everything else (ADMObjects). The document's rate, the whole mix.
        var admObjects = false
    }

    /// The target of a loudness preset, while the document is still as that preset left it:
    /// a lossy export is then delivered at it without being asked.
    private var presetTarget: (target: LoudnessDelivery.Target, project: Project)?
    var deliveryTarget: LoudnessDelivery.Target? {
        guard let p = presetTarget, p.project == project else { return nil }
        return p.target
    }

    /// Renders to a WAV file off the main thread. Keeps the first source's
    /// Broadcast Wave and iXML data when exporting from the start.
    @discardableResult
    /// Writes the file. With a limiter on the master the file is then measured as written, and written
    /// again with the limiter aiming further under its ceiling until the file holds it: the promise is
    /// about the file, whatever the conversion, the dither or the encoder did after the limiter.
    ///
    /// The file is written beside its place under a hidden name and moved there only when whole: a stopped (`stop`)
    /// or failed export leaves the folder as it was, an earlier file of that name included (COMFORT 7).
    func export(to url: URL, options: ExportOptions, stop: JobRegistry.StopFlag = .init(),
                progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> LoudnessDelivery? {
        let fm = FileManager.default
        let temp = url.deletingLastPathComponent()
            .appending(path: ".\(url.deletingPathExtension().lastPathComponent).jammer-\(UUID().uuidString.prefix(8)).\(url.pathExtension)")
        let chapters = { (u: URL) in u.deletingPathExtension().appendingPathExtension("chapters.json") }
        do {
            let delivery = try await exportWhole(to: temp, options: options, stop: stop, progress: progress)
            if stop.isSet { throw CancellationError() }
            for (from, to) in [(temp, url), (chapters(temp), chapters(url))] where fm.fileExists(atPath: from.path) {
                if fm.fileExists(atPath: to.path) { _ = try fm.replaceItemAt(to, withItemAt: from) } else { try fm.moveItem(at: from, to: to) }
            }
            return delivery
        } catch {
            try? fm.removeItem(at: temp)
            try? fm.removeItem(at: chapters(temp))
            throw error
        }
    }

    private func exportWhole(to url: URL, options: ExportOptions, stop: JobRegistry.StopFlag, progress: @escaping @Sendable (Double) -> Void) async throws -> LoudnessDelivery? {
        lastExportLimiter = nil
        if options.admObjects { try await exportADMObjects(to: url, options: options, stop: stop, progress: progress); return nil }
        guard let ceiling = project.master.limiter?.ceilingDB else {
            return try await exportOnce(to: url, options: options, masterMargin: Mixer.masterMargins[0], stop: stop, progress: progress)
        }
        var peak = Double.infinity
        for margin in Mixer.exportMargins {
            if stop.isSet { throw CancellationError() }
            let delivery = try await exportOnce(to: url, options: options, masterMargin: margin, stop: stop, progress: progress)
            let measured = await Task.detached(priority: .userInitiated) {
                EncodedWriter.measureWritten(url, scratch: FileManager.default.temporaryDirectory)
            }.value
            guard let measured else {
                try? FileManager.default.removeItem(at: url)
                throw MasterCeilingError(ceilingDB: ceiling, truePeakDB: nil)
            }
            peak = measured.truePeak
            #if DEBUG
            // A debug build started with `-masterMeasureOffsetDB` reads every file that much hotter than it
            // is, so that the export that can't be held, which a working limiter never gives, can be seen.
            peak += UserDefaults.standard.double(forKey: "masterMeasureOffsetDB")
            #endif
            if peak <= ceiling {
                lastExportLimiter = (ceiling, peak, margin)
                return delivery
            }
        }
        try? FileManager.default.removeItem(at: url)
        throw MasterCeilingError(ceilingDB: ceiling, truePeakDB: peak)
    }

    /// The ceiling, the true peak the file measured, and how far under the ceiling the limiter had to aim,
    /// for the last export through a master limiter; nil when there was none.
    var lastExportLimiter: (ceilingDB: Double, truePeakDB: Double, marginDB: Double)?

    /// A WAV of the bed followed by an ADM object for each placed track (ITU-R BS.2076-3; ADMObjects): the bed
    /// rendered from the document with those tracks' own sound kept out (their sends stay in), each object its
    /// track alone before the panner, all rendered side by side, block by block, into one file.
    private func exportADMObjects(to url: URL, options: ExportOptions, stop: JobRegistry.StopFlag, progress: @escaping @Sendable (Double) -> Void) async throws {
        let range = options.range ?? 0..<project.length
        guard !range.isEmpty else { throw EditError.emptyRange }
        guard options.encoded == nil, options.sampleRate == nil, options.tracks == nil else {
            throw ExportError.unsupported(Said("error.export.objects_wav", "ADM objects are written in WAV, at the document's rate, from the whole mix."))
        }
        let objects = ADMObjects.objects(project, range: range)
        guard let chunks = ADMObjects.chunks(bed: project.layout, objects: objects, title: name, rate: project.sampleRate) else {
            throw ExportError.unsupported(Said("error.export.no_objects", "There are no ADM objects to write: they are the tracks the surround panner places, in a 5.1, 7.1 or 7.1.4 document."))
        }
        let safe = Self.pluginSafeMode, pool = self.pool, project = self.project
        let bed = await PlanCompiler.mix(ADMObjects.bedProject(project), pool: pool, outOfProcess: safe)
        var plans: [(plan: RenderPlan, channels: Int)] = []
        var done = Set<UUID>()
        for o in objects where done.insert(o.track).inserted {
            guard let alone = ADMObjects.objectProject(project, track: o.track) else { continue }
            plans.append((await PlanCompiler.mix(alone, pool: pool, outOfProcess: safe), alone.channels))
        }
        var wav = WAVWriter.Options(encoding: options.encoding, channels: project.channels + objects.count, sampleRate: project.sampleRate,
                                    channelMask: project.layout.mask, dither: options.dither)
        wav.foreignChunks = chunks
        let finalOptions = wav, bedChannels = project.channels, objectPlans = plans
        try await Task.detached(priority: .userInitiated) {
            let writer = try WAVWriter(url: url, options: finalOptions)
            var at = range.lowerBound
            while at < range.upperBound {
                if stop.isSet { throw CancellationError() }
                let n = Int(min(Frame(65_536), range.upperBound - at))
                let block = ADMObjects.interleave(bed: bed.render(from: at, frames: n), bedChannels: bedChannels,
                                                  objects: objectPlans.map { $0.plan.render(from: at, frames: n) }, objectChannels: objectPlans.map(\.channels))
                try writer.write(block)
                at += Frame(n)
                progress(Double(at - range.lowerBound) / Double(range.count))
            }
            try writer.finish()
        }.value
    }

    private func exportOnce(to url: URL, options: ExportOptions, masterMargin: Double, stop: JobRegistry.StopFlag,
                            progress: @escaping @Sendable (Double) -> Void) async throws -> LoudnessDelivery? {
        // Units of its own: playback keeps going untouched while this renders.
        let mixed = await PlanCompiler.mix(alone(options.tracks), pool: pool, outOfProcess: Self.pluginSafeMode, masterMargin: masterMargin)
        let asked = options.range ?? 0..<project.length
        guard !asked.isEmpty else { throw EditError.emptyRange }
        let chapters = project.chapters(in: asked)
        // Another sample rate than the document's: the mix is rendered once and converted (r8brain, see
        // docs/MASTERING.md), and everything below, the loudness correction included, then works on the
        // converted audio as if it were the document. Times in seconds (chapters) stay as they are.
        var plan = mixed, range = asked, project = self.project, pool = self.pool
        var scratch: URL?
        defer { if let scratch { try? FileManager.default.removeItem(at: scratch) } }
        lastExportSampleRate = project.sampleRate
        if let to = options.sampleRate, to != project.sampleRate {
            let dir = FileManager.default.temporaryDirectory.appending(path: "jammer-convert-\(UUID().uuidString.prefix(8))")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            scratch = dir
            let file = dir.appending(path: "converted.wav")
            let from = project.sampleRate, channels = project.channels
            try UploadStore.checkSpace(for: Int64(Double(asked.count) * to / from) * Int64(channels) * 4, at: dir)
            let converted = try await Task.detached(priority: .userInitiated) {
                // The stop reaches the conversion at its next block (before, it ran to its end first).
                try SampleRateConversion.render(mixed, range: asked, to: to, into: file, progress: { progress($0 * 0.5) }, cancelled: { stop.isSet })
            }.value
            project = Project(source: converted)
            pool = SourcePool()
            plan = PlanCompiler.compile(project, pool: pool)
            range = 0..<project.length
            lastExportSampleRate = to
        }
        let scale = project.sampleRate / self.project.sampleRate
        if options.chaptersJSON, !chapters.isEmpty {
            try ChapterFormats.podcastingJSON(chapters).write(to: url.deletingPathExtension().appendingPathExtension("chapters.json"))
        }
        if var encoded = options.encoded {
            if encoded.format == .mp3, options.chapters {
                encoded.id3 = ChapterFormats.id3Tag(chapters, title: name)
            }
            if [.opus, .aac, .alac].contains(encoded.format), options.chapters {
                encoded.chapters = chapters
                encoded.language = project.transcripts.first?.language
            }
            if let target = options.loudness, encoded.format.loudnessIsCompensated {
                let project = project, pool = pool, range = range, plan = plan, safe = Self.pluginSafeMode, final = encoded
                return try await Task.detached(priority: .userInitiated) {
                    try LoudnessDelivery.deliver(target, encode: { gain in
                        var p = project
                        if gain != 0 { try p.changeGain(range, by: gain) }
                        // The first encode uses the plan already made; a corrected one needs its own.
                        let use = gain == 0 ? plan : PlanCompiler.mixBlocking(p, pool: pool, outOfProcess: safe, masterMargin: masterMargin)
                        try EncodedWriter.export(use, range: range, to: url, options: final) { p in progress(p); return !stop.isSet }
                    }, measure: { EncodedWriter.measureWritten(url, scratch: FileManager.default.temporaryDirectory) })
                }.value
            }
            let (thePlan, theRange, final) = (plan, range, encoded)
            try await Task.detached(priority: .userInitiated) {
                try EncodedWriter.export(thePlan, range: theRange, to: url, options: final) { p in progress(p); return !stop.isSet }
            }.value
            return nil
        }
        // A document wider than stereo is written with its layout's channel mask (5.1 as the side pair), and as
        // ADM BWF: each track named by its loudspeaker in `chna` and `axml` (ITU-R BS.2088, the common definitions).
        var wav = WAVWriter.Options(encoding: options.encoding, channels: project.channels, sampleRate: project.sampleRate,
                                    channelMask: project.layout.isAmbisonic ? 0 : project.layout.mask, dither: options.dither)
        if let adm = ADM.chunks(for: project.layout, title: name) { wav.foreignChunks = adm }
        // Speech made with a cloned voice says so in the file (LIST/INFO ICMT), as the series' rule 9 asks.
        if let note = project.syntheticNote(in: range) { wav.foreignChunks.append(("LIST", WAVWriter.infoList(comment: note))) }
        let first = self.project.sources.first?.info
        if asked.lowerBound == 0 {
            if var bext = first?.bext {
                bext.codingHistory += "A=PCM,F=\(Int(project.sampleRate)),W=\(options.encoding == .int16 ? 16 : (options.encoding == .int24 ? 24 : 32)),T=Jammer\r\n"
                bext.loudnessValue = nil
                bext.loudnessRange = nil
                bext.maxTruePeakLevel = nil
                wav.bext = bext
            }
            wav.ixml = first?.ixml
        }
        // Markers follow the audio to the new rate.
        wav.markers = self.project.markers.filter { asked.contains($0.position) }
            .map { FileMarker(position: Frame((Double($0.position - asked.lowerBound) * scale).rounded()), length: Frame((Double($0.length) * scale).rounded()), name: $0.cueLabel) }
        let finalOptions = wav
        let (thePlan, theRange) = (plan, range)
        let dithered = try await Task.detached(priority: .userInitiated) { () -> Int64 in
            let writer = try WAVWriter(url: url, options: finalOptions)
            let total = Double(theRange.count)
            var done = 0.0
            try thePlan.render(theRange) { block in
                if stop.isSet { throw CancellationError() }
                try writer.write(block)
                done += Double(block.count / thePlan.channels)
                progress(done / total)
            }
            try writer.finish()
            return writer.ditheredSamples
        }.value
        // What was done about dither, said afterwards: "tpdf", or "not_needed" when it was asked for and
        // every sample already sat on a step of the target depth (audio that was 16 bits to begin with).
        lastExportDither = !options.dither || options.encoding == .float32 ? "none" : dithered > 0 ? "tpdf" : "not_needed"
        return nil
    }

    /// See `export`: "none", "tpdf" or "not_needed" for the last WAV written.
    var lastExportDither = "none"
    /// The sample rate of the last file written.
    var lastExportSampleRate = 0.0
}
