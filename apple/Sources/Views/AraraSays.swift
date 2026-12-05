import SwiftUI

/// Arara with a speech bubble: one of its funny lines for a moment of the app (src/mascot_lines.rs, asked as the
/// state "mascot:<lang>:<moment>", a new random line each time), or a fixed text. A tap makes it hop and answer with
/// one of its "tap" lines. The mascot's name is Arara everywhere (HP, 2026-11-03).
struct AraraSays: View {
    var mood: String = "idle"
    var moment: String = ""
    var text: String = ""
    var size: CGFloat = 72
    @State private var line = ""
    @State private var poked = ""
    @State private var hop = false
    private var core: Core { Core.shared }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Button(action: poke) {
                Arara(mood: poked.isEmpty ? mood : "surprised", size: size)
                    .offset(y: hop ? -10 : 0)
            }
            .buttonStyle(.plain)
            .frame(minWidth: Grid.touch, minHeight: Grid.touch)
            let say = poked.isEmpty ? (text.isEmpty ? line : text) : poked
            if !say.isEmpty {
                Text(say)
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(BubbleShape().fill(Color(.secondarySystemBackground)))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
            }
        }
        .task(id: moment) {
            guard !moment.isEmpty else { return }
            line = await core.state("mascot:\(core.uiLang):\(moment)")["text"].str
        }
        .accessibilityElement(children: .combine)
    }

    private func poke() {
        Task {
            let t = await core.state("mascot:\(core.uiLang):tap")["text"].str
            withAnimation(.spring(duration: 0.25)) { poked = t.isEmpty ? "!" : t; hop = true }
            try? await Task.sleep(for: .milliseconds(250))
            withAnimation(.spring(duration: 0.3)) { hop = false }
            try? await Task.sleep(for: .seconds(3))
            withAnimation { poked = "" }
        }
    }
}

/// A speech bubble with a small tail on its left, toward Arara.
private struct BubbleShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path(roundedRect: r, cornerRadius: 14, style: .continuous)
        let y = r.midY
        p.move(to: CGPoint(x: r.minX + 1, y: y - 7))
        p.addLine(to: CGPoint(x: r.minX - 7, y: y))
        p.addLine(to: CGPoint(x: r.minX + 1, y: y + 7))
        p.closeSubpath()
        return p
    }
}

/// An empty or waiting page (the computer app's StatusPage): Arara in a mood, a title and a line under it, centred,
/// then optional actions.
struct AraraEmpty<Actions: View>: View {
    var mood: String
    var title: String
    var message: String = ""
    var moment: String = ""
    @ViewBuilder var actions: () -> Actions
    @State private var line = ""
    private var core: Core { Core.shared }

    var body: some View {
        VStack(spacing: 12) {
            Arara(mood: mood, size: 104)
            if !title.isEmpty {
                Text(title).font(.title3.weight(.semibold)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            let m = message.isEmpty ? line : message
            if !m.isEmpty {
                Text(m).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            actions()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .pageMargins()
        .task(id: moment) {
            guard !moment.isEmpty else { return }
            line = await core.state("mascot:\(core.uiLang):\(moment)")["text"].str
        }
    }
}

extension AraraEmpty where Actions == EmptyView {
    init(mood: String, title: String, message: String = "", moment: String = "") {
        self.init(mood: mood, title: title, message: message, moment: moment) { EmptyView() }
    }
}

/// The Study banners the core sends (streak in danger, goal reached, reviews waiting…), brought by Arara at the top
/// of the screen for a few seconds, as the computer app's BannerHost. A tap does what the banner offers.
struct AraraBanner: View {
    @State private var current: JSON = .null
    @State private var hideTask: Task<Void, Never>?
    private var core: Core { Core.shared }

    var body: some View {
        Group {
            if !current.isNull {
                Button(action: tap) {
                    HStack(spacing: 10) {
                        Arara(mood: current["mood"].text ?? "idle", size: 48)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("ReelHouse").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            if let t = current["title"].text { Text(T(t)).font(.subheadline.weight(.semibold)).lineLimit(2) }
                            if let b = current["body"].text { Text(T(b)).font(.footnote).foregroundStyle(.secondary).lineLimit(3) }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassRect(24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pageMargins()
                .padding(.top, 4)
                .gesture(DragGesture(minimumDistance: 10).onEnded { v in if v.translation.height < 0 { hide() } })
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityIdentifier("arara-banner")
            }
        }
        .animation(.spring(duration: 0.4), value: current)
        .onChange(of: core.banner) { _, b in
            guard !b.isNull else { return }
            current = b
            hideTask?.cancel()
            hideTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled { current = .null }
            }
        }
    }

    private func tap() {
        let a = current["action"]
        if !a.isNull, !a["cmd"].str.isEmpty { core.cmd(a.obj.mapValues { $0.any }) }
        hide()
    }
    private func hide() { hideTask?.cancel(); current = .null }
}

/// A message for people instead of the technical one the core gives (an address, a socket error): "could not reach
/// 127.0.0.1:49978 (… Connection refused (os error 61))" becomes a plain sentence in the app's language.
@MainActor func friendly(_ e: String) -> String {
    let l = e.lowercased()
    if l.contains("127.0.0.1") || l.contains("localhost") {
        return T("The extensions are getting ready. Try again in a moment.")
    }
    let net = ["could not reach", "connection refused", "connection failed", "network error", "os error", "timed out",
               "not connected", "dns", "connect error", "unreachable"]
    if net.contains(where: l.contains) {
        return T("Could not connect. Check the internet and try again.")
    }
    return T(e)
}
