import AppKit
import SwiftUI

/// State of one "ask about this selection" bar.
final class AskSession: ObservableObject {
    enum Phase: Equatable {
        case needsPermission
        case nothingSelected
        case ready
        case working(String)          // status line, e.g. "Searching the web…"
        case answered
        case failed(ClaudeRunner.Failure)
    }

    @Published var selection: String
    @Published var question = ""
    @Published var phase: Phase
    @Published var answer = ""
    @Published var sources: [AnswerParser.Source] = []
    /// How many web searches Claude ran, and how many cited links weren't in their results.
    @Published var searchCount = 0
    @Published var droppedSources = 0
    /// Which Claude model to ask; the last choice is remembered.
    @Published var model = AskModel.saved {
        didSet { UserDefaults.standard.set(model.rawValue, forKey: Pref.askModel) }
    }
    /// The model Claude Code reports it actually used, for the "Answered by" line.
    @Published var answeredBy: String?

    private let runner = ClaudeRunner()

    init(selection: String, phase: Phase) {
        self.selection = selection
        self.phase = phase
    }

    var truncated: Bool { selection.count > ClaudeRunner.maxSelection }

    func ask(_ preset: String? = nil) {
        // One run at a time: Enter in the question box isn't disabled while working.
        if case .working = phase { return }
        if let preset { question = preset }
        guard !selection.isEmpty else { return }
        answer = ""
        sources = []
        searchCount = 0
        droppedSources = 0
        answeredBy = nil
        phase = .working("Asking \(model.title)…")
        runner.run(selection: selection, question: question, model: model) { [weak self] event in
            guard let self else { return }
            switch event {
            case .started(let modelID):
                self.answeredBy = AskModel.displayName(for: modelID)
            case .searching(let q):
                self.phase = .working(q.map { "Searching the web for “\($0)”…" } ?? "Searching the web…")
            case .reading(let url):
                let host = url.flatMap { URL(string: $0)?.host } ?? "a page"
                self.phase = .working("Reading \(host)…")
            case .text(let partial):
                self.answer = AnswerParser.split(partial).body
                if case .working = self.phase {} else { self.phase = .working("Writing…") }
            case .finished(let full, let found, let searches):
                let parts = AnswerParser.split(full)
                self.answer = parts.body
                // Only show links the web search really returned, never ones written from memory.
                self.sources = parts.sources.filter { found.contains(AnswerParser.normalize($0.url.absoluteString)) }
                self.searchCount = searches
                self.droppedSources = parts.sources.count - self.sources.count
                self.phase = .answered
            case .failed(let failure):
                self.phase = .failed(failure)
            }
        }
    }

    func stop() { runner.cancel() }

    #if DEBUG
    /// Sample content for checking the layout (CURSORFORGE_PREVIEW=ask).
    static var preview: AskSession {
        let s = AskSession(selection: "Rubber duck debugging is a method of debugging code by articulating a problem in spoken or written natural language.", phase: .answered)
        s.question = "Is this a real technique?"
        let sample = """
        Yes. It's a well-known technique: explaining your code line by line to an object (classically a rubber duck) \
        often reveals the bug, because putting the problem into words forces you to check assumptions. \
        The name comes from *[The Pragmatic Programmer](https://pragprog.com/titles/tpp20/)*.

        Sources:
        - [Rubber duck debugging - Wikipedia](https://en.wikipedia.org/wiki/Rubber_duck_debugging)
        - [The Pragmatic Programmer, 20th Anniversary Edition](https://pragprog.com/titles/tpp20/)
        """
        let parts = AnswerParser.split(sample)
        s.answer = parts.body
        s.sources = parts.sources
        s.answeredBy = "Sonnet 5.5"
        s.searchCount = 1
        return s
    }
    #endif
}

/// A floating panel that can take keyboard input without pulling the user's
/// current app to the background.
final class AskPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 480, height: 200),
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        // Stays on the desktop it was opened on (it doesn't follow you to other
        // desktops), and stays open when you switch away: it only closes with its
        // close button, Esc, or the shortcut again.
        collectionBehavior = [.managed, .fullScreenAuxiliary]
    }
}

/// Shows the bar under the selection when the shortcut is pressed.
final class AskController: NSObject, NSWindowDelegate {
    static let shared = AskController()

    private var hotKey: HotKey?
    private var panel: AskPanel?
    private var session: AskSession?
    private var anchor: NSPoint = .zero

    /// (Re)registers the shortcut from Settings. Returns an error message if macOS refused it.
    @discardableResult
    func configure() -> String? {
        hotKey = nil
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: Pref.askEnabled) as? Bool ?? true else { return nil }
        let shortcut = AskShortcut(rawValue: defaults.string(forKey: Pref.askShortcut) ?? "") ?? .optionSpace
        do {
            hotKey = try HotKey(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers) { [weak self] in
                self?.trigger()
            }
            return nil
        } catch HotKey.Failure.alreadyTaken {
            return "\(shortcut.title) is already used by another app. Pick a different shortcut."
        } catch {
            return "macOS didn't accept \(shortcut.title) as a shortcut."
        }
    }

    func trigger() {
        if let panel, panel.isVisible {
            // Pressing it again in the bar closes it; from another app on the same
            // desktop it brings the open bar back.
            if panel.isKeyWindow { close(); return }
            if panel.isOnActiveSpace { panel.orderFrontRegardless(); panel.makeKey(); return }
            // The open bar is on another desktop: start a new one here instead.
            close()
        }

        let selection: SelectionReader.Selection?
        let phase: AskSession.Phase
        if !SelectionReader.isTrusted {
            selection = nil
            phase = .needsPermission
        } else {
            selection = SelectionReader.read()
            phase = selection == nil ? .nothingSelected : .ready
        }

        let session = AskSession(selection: selection?.text ?? "", phase: phase)
        self.session = session
        show(session: session, near: selection?.bounds)
    }

    private func show(session: AskSession, near bounds: CGRect?) {
        let panel = self.panel ?? AskPanel()
        panel.delegate = self
        self.panel = panel

        let view = PaletteScope {
            AskView(session: session,
                    onClose: { [weak self] in self?.close() },
                    onResize: { [weak self] size in self?.resize(to: size) })
        }
        panel.contentView = NSHostingView(rootView: view)

        // Just below the selection, or below the pointer when the app doesn't say where it is.
        let mouse = NSEvent.mouseLocation
        anchor = bounds.map { NSPoint(x: $0.minX, y: $0.minY - 8) } ?? NSPoint(x: mouse.x - 24, y: mouse.y - 16)
        resize(to: CGSize(width: 480, height: 160))
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    /// Keeps the bar's top-left corner at the anchor and on screen.
    private func resize(to size: CGSize) {
        guard let panel else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        var origin = NSPoint(x: anchor.x, y: anchor.y - size.height)
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        if origin.y < visible.minY + 8 { origin.y = visible.minY + 8 }
        if origin.y + size.height > visible.maxY - 8 { origin.y = visible.maxY - size.height - 8 }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    func close() {
        session?.stop()
        session = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
    }

}

// MARK: - View

struct AskView: View {
    @ObservedObject var session: AskSession
    var onClose: () -> Void
    var onResize: (CGSize) -> Void
    @FocusState private var focused: Bool

    private let presets = ["Explain", "Fact-check", "Summarize", "Define"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            switch session.phase {
            case .needsPermission: permissionNotice
            case .nothingSelected: notice("Select some text first, then press the shortcut again.", icon: "text.cursor")
            default: content
            }
        }
        .padding(16)
        .frame(width: 480, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(GlassBackdrop(tint: 0.5).clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(LinearGradient(colors: [.white.opacity(0.4), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom)))
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { onResize(geo.size) }
                .onChange(of: geo.size) { onResize($0) }
        })
        .preferredColorScheme(.dark)
        .onExitCommand(perform: onClose)
        .onAppear { focused = true }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkle.magnifyingglass").foregroundStyle(Saku.teal)
            Text("Ask Claude").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            Spacer()
            Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)) }
                .buttonStyle(AppButtonStyle(color: .grey, size: 10))
                .help("Close (Esc)")
        }
    }

    @ViewBuilder private var content: some View {
        // The selection, quoted.
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(Saku.teal).frame(width: 3)
            Text(session.selection.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(.system(size: 12))
                .foregroundStyle(Saku.muted)
                .lineLimit(3)
                .textSelection(.enabled)
        }
        .fixedSize(horizontal: false, vertical: true)
        if session.truncated {
            Text("Long selection: only the first \(ClaudeRunner.maxSelection.formatted()) characters will be sent.")
                .font(.system(size: 11)).foregroundStyle(Saku.muted)
        }

        // Question box.
        HStack(spacing: 8) {
            TextField("Ask about this…  (Enter for a quick explanation)", text: $session.question)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .focused($focused)
                .onSubmit { session.ask() }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .glass(cornerRadius: 8, shadow: false)
            modelMenu
            Button { session.ask() } label: { Image(systemName: "arrow.up") }
                .buttonStyle(AppButtonStyle(color: .teal, size: 12))
                .disabled(isWorking)
        }
        if case .ready = session.phase {
            HStack(spacing: 6) {
                ForEach(presets, id: \.self) { p in
                    Button(p) { session.ask(p == "Explain" ? "Explain this and give useful context." : p) }
                        .buttonStyle(AppButtonStyle(color: .grey, size: 11))
                }
            }
        }

        // Progress, answer, sources.
        if case .working(let status) = session.phase {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(status).font(.system(size: 12)).foregroundStyle(Saku.muted).lineLimit(1)
                Spacer()
                Button("Stop") { session.stop(); session.phase = .ready }
                    .buttonStyle(AppButtonStyle(color: .grey, size: 11))
            }
        }
        if !session.answer.isEmpty {
            ScrollView {
                Text(markdown(session.answer))
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .tint(Saku.teal)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: 300)
            .fixedSize(horizontal: false, vertical: true)
        }
        if !session.sources.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("SOURCES").font(.system(size: 10, weight: .heavy)).foregroundStyle(Saku.muted)
                ForEach(Array(session.sources.enumerated()), id: \.element.id) { i, source in
                    Link(destination: source.url) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(i + 1)")
                                .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Saku.teal))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(source.title).font(.system(size: 12, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                                Text(source.host).font(.system(size: 11)).foregroundStyle(Saku.muted).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.up.right.square").foregroundStyle(Saku.muted)
                        }
                    }
                    .buttonStyle(.plain)
                    .help(source.url.absoluteString)
                }
            }
            .padding(10)
            .glass(cornerRadius: 10, shadow: false)
        }
        if case .answered = session.phase {
            if let by = session.answeredBy {
                Label("Answered by \(by)" + (session.searchCount > 0 ? " · \(session.searchCount) web search\(session.searchCount == 1 ? "" : "es")" : ""),
                      systemImage: "checkmark.seal")
                    .font(.system(size: 11)).foregroundStyle(Saku.muted)
            }
            if session.searchCount == 0 {
                Label("No web search was run, so this answer is from Claude's own knowledge and has no sources.",
                      systemImage: "exclamationmark.circle")
                    .font(.system(size: 11)).foregroundStyle(Saku.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else if session.droppedSources > 0 {
                Text("\(session.droppedSources) cited link(s) weren't in the search results, so they're not listed.")
                    .font(.system(size: 11)).foregroundStyle(Saku.muted)
            }
        }
        if case .failed(let failure) = session.phase { failureNotice(failure) }
    }

    private var isWorking: Bool { if case .working = session.phase { true } else { false } }

    /// Compact model chooser next to the question box.
    private var modelMenu: some View {
        Picker("Model", selection: $session.model) {
            ForEach(AskModel.allCases) { option in
                Text(option.title).tag(option)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .disabled(isWorking)
        .help("Which Claude model answers: \(session.model.detail)")
    }

    private func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    private var permissionNotice: some View {
        VStack(alignment: .leading, spacing: 10) {
            notice("Duckey needs Accessibility permission to read the text you select.", icon: "hand.raised.fill")
            Text("Turn on Duckey in System Settings → Privacy & Security → Accessibility, then press the shortcut again.")
                .font(.system(size: 12)).foregroundStyle(Saku.muted)
            Button("Open Accessibility Settings") { SelectionReader.requestPermission() }
                .buttonStyle(AppButtonStyle(color: .teal, size: 12))
        }
    }

    @ViewBuilder private func failureNotice(_ failure: ClaudeRunner.Failure) -> some View {
        switch failure {
        case .notSignedIn:
            VStack(alignment: .leading, spacing: 8) {
                notice("Claude isn't signed in on this Mac.", icon: "person.crop.circle.badge.exclamationmark")
                Text("Open Terminal, run the command below, and sign in in your browser. Then try again.")
                    .font(.system(size: 12)).foregroundStyle(Saku.muted)
                HStack {
                    Text("claude auth login").font(.system(size: 12, design: .monospaced)).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.08)))
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("claude auth login", forType: .string)
                    }
                    .buttonStyle(AppButtonStyle(color: .grey, size: 11))
                }
            }
        case .notInstalled:
            notice("Claude Code isn't installed, so Duckey can't reach Claude.", icon: "exclamationmark.triangle.fill")
        case .timedOut:
            notice("Claude took too long to answer. Try again.", icon: "clock.badge.exclamationmark")
        case .needsNewerClaudeCode:
            VStack(alignment: .leading, spacing: 8) {
                notice("\(session.model.title) needs a newer version of Claude Code.", icon: "arrow.up.circle")
                Text("Update it by running this in Terminal, or pick another model above.")
                    .font(.system(size: 12)).foregroundStyle(Saku.muted)
                HStack {
                    Text("claude update").font(.system(size: 12, design: .monospaced)).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.08)))
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("claude update", forType: .string)
                    }
                    .buttonStyle(AppButtonStyle(color: .grey, size: 11))
                    Button("Use Opus 5") { session.model = .opusPrevious; session.ask() }
                        .buttonStyle(AppButtonStyle(color: .teal, size: 11))
                }
            }
        case .modelUnavailable(let text):
            VStack(alignment: .leading, spacing: 8) {
                notice("\(session.model.title) isn't available on your Claude account right now.", icon: "lock.circle")
                Text(text).font(.system(size: 11)).foregroundStyle(Saku.muted).fixedSize(horizontal: false, vertical: true)
                Button("Use Sonnet 5.5 instead") { session.model = .sonnet; session.ask() }
                    .buttonStyle(AppButtonStyle(color: .teal, size: 11))
            }
        case .message(let text):
            notice(text, icon: "exclamationmark.triangle.fill")
        }
    }

    private func notice(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
    }
}
