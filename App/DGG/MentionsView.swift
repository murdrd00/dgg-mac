import SwiftUI
import DGGKit

/// Everything that's named you in chat, newest first, from polecat.me's
/// logger (as Glorp's mentions screen): not just this session, back to
/// December 2025. A name opens their profile, the end loads more.
struct MentionsView: View {
    var vm: BigscreenViewModel
    var emotes: EmoteImageStore
    @Environment(\.openWindow) private var openWindow

    @State private var lines: [Mentions.Line] = []
    @State private var loading = false
    @State private var failed = false
    @State private var ended = false
    @State private var cache = LineCache()
    @State private var loadedFor: String?

    private var me: String? { vm.accountName }

    var body: some View {
        GeometryReader { box in
            let width = max(80, box.size.width - 32)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if me == nil {
                        note("Sign in on destiny.gg in Settings to see who's mentioned you.")
                    }
                    ForEach(lines) { line in
                        row(line, width: width)
                            .onAppear { if line.id == lines.last?.id { Task { await more() } } }
                    }
                    if loading {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                    } else if failed {
                        HStack {
                            note("polecat.me didn't answer.")
                            Button("Try Again") { Task { await more() } }
                        }
                    } else if me != nil, lines.isEmpty, ended {
                        note("No mentions yet.")
                    }
                }
                .padding(16)
            }
        }
        .background(Color.page)
        .task(id: me) {
            guard let me, loadedFor != me else { return }
            loadedFor = me
            lines = []
            ended = false
            await more()
        }
        .toolbar {
            Button {
                lines = []
                ended = false
                Task { await more() }
            } label: { Image(systemName: "arrow.clockwise") }
                .help("Refresh")
                .disabled(loading || me == nil)
        }
    }

    private func row(_ m: Mentions.Line, width: CGFloat) -> some View {
        let text = cache.string(id: uuid(m.id), generation: emotes.generation, size: vm.chatFontSize) {
            let line = ChatLine(nick: m.nick, features: m.flairs, text: m.text, at: m.at, watching: nil)
            return ChatFormat.attributed(.message(DisplayLine(line: line, style: vm.style(features: m.flairs))),
                                         emotes: emotes)
        }
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Button(m.nick) { openWindow(id: "user", value: m.nick) }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.semibold))
                    .help("Show \(m.nick)")
                Text(m.at, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
            }
            ChatLineLabel(attributed: text, width: width)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
    }

    /// The line cache is keyed by UUID; polecat's ids are numbers.
    private func uuid(_ id: Int) -> UUID {
        let hex = String(format: "%032llx", UInt64(bitPattern: Int64(id)))
        let s = "\(hex.prefix(8))-\(hex.dropFirst(8).prefix(4))-\(hex.dropFirst(12).prefix(4))-\(hex.dropFirst(16).prefix(4))-\(hex.dropFirst(20))"
        return UUID(uuidString: s) ?? UUID()
    }

    private func more() async {
        guard let me, !loading, !ended else { return }
        loading = true
        failed = false
        let page = await Mentions.page(me, offset: lines.count)
        loading = false
        guard let page else { failed = true; return }
        let seen = Set(lines.map(\.id))
        lines += page.filter { !seen.contains($0.id) }
        if page.count < Mentions.pageSize { ended = true }
    }
}
