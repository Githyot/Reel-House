import GLKit
import OpenGLES
import SwiftUI
import UniformTypeIdentifiers

/// The video: mpv inside the core draws into an OpenGL ES view (the same render path the Qt app uses on iOS:
/// rh_video_init once with the context current, then rh_video_render into the view's framebuffer each frame).
@MainActor
final class Player {
    static let shared = Player()
    let context: EAGLContext? = EAGLContext(api: .openGLES3) ?? EAGLContext(api: .openGLES2)
    private(set) var ready = false
    private(set) var error = ""
    weak var view: GLKView?

    func prepare() {
        guard !ready, let ctx = context, let b = Core.shared.bridge else { return }
        EAGLContext.setCurrent(ctx)
        rh_set_gl_loader { name in
            guard let name else { return nil }
            // RTLD_DEFAULT: OpenGL ES is linked into the app
            return dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)
        }
        ready = rh_video_init(b) == 0
        if !ready, let e = rh_video_error(b) { error = String(cString: e); rh_free_str(e) }
        Core.shared.frameHandler = { [weak self] in self?.view?.setNeedsDisplay() }
    }
}

/// The view mpv draws into. The GL view sits inside a plain holder: the holder follows SwiftUI's frame (also when the
/// phone turns) and lays the flipped GL view out by bounds and centre, so its drawable always has the real size and
/// the picture keeps its proportions instead of being stretched.
final class VideoHolder: UIView {
    let gl: GLKView
    init(gl: GLKView) {
        self.gl = gl
        super.init(frame: .zero)
        backgroundColor = .black
        addSubview(gl)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        gl.bounds = CGRect(origin: .zero, size: bounds.size)
        gl.center = CGPoint(x: bounds.midX, y: bounds.midY)
        gl.setNeedsDisplay()
    }
}

struct VideoView: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> VideoHolder {
        let v = GLKView(frame: .zero, context: Player.shared.context ?? EAGLContext(api: .openGLES2)!)
        v.drawableColorFormat = .RGBA8888
        v.drawableDepthFormat = .formatNone
        v.enableSetNeedsDisplay = true
        v.contentScaleFactor = UIScreen.main.nativeScale
        v.isOpaque = true
        v.backgroundColor = .black
        v.delegate = context.coordinator
        // mpv draws an OpenGL framebuffer bottom-up (rh_video_render does not flip): turned upright here
        if ProcessInfo.processInfo.environment["REELHOUSE_VIDEO_NOFLIP"] != "1" {
            v.transform = CGAffineTransform(scaleX: 1, y: -1)
        }
        Player.shared.view = v
        return VideoHolder(gl: v)
    }

    func updateUIView(_ v: VideoHolder, context: Context) { v.setNeedsLayout() }

    final class Coordinator: NSObject, GLKViewDelegate {
        func glkView(_ view: GLKView, drawIn rect: CGRect) {
            guard let b = MainActor.assumeIsolated({ Core.shared.bridge }) else { return }
            var fbo: GLint = 0
            glGetIntegerv(GLenum(GL_FRAMEBUFFER_BINDING), &fbo)
            rh_video_render(b, fbo, Int32(view.drawableWidth), Int32(view.drawableHeight))
        }
    }
}

/// Turning the screen for the video: landscape while the player is open (as the Qt app does on phones), back to
/// portrait when it closes. The phone can still be turned by hand.
@MainActor
enum Orientation {
    static func set(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }
}

/// The player page: the video, and over it the controls in Liquid Glass. A tap shows or hides them; they hide by
/// themselves after 3 s of playing. Frequent controls (play, seek, ±10 s) sit at the bottom.
struct PlayerScreen: View {
    @State private var shown = true
    @State private var scrub: Double?
    @State private var hideTask: Task<Void, Never>?
    @State private var swaps = false
    @State private var episodes = false
    @State private var xray = false
    @State private var sources = false
    @State private var studyQuick = false
    @State private var clip = false
    @State private var addingAudio = false
    /// swipe up / down: brightness on the left half, volume on the right (Android Qt player); the level being changed
    @State private var swipe: (kind: String, start: Double, level: Double)?
    @Environment(\.verticalSizeClass) private var vClass
    private var compact: Bool { vClass == .compact }
    private var core: Core { Core.shared }
    private var p: JSON { core.player }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoView().ignoresSafeArea()
            // the taps and swipes on the picture live on their own layer under the controls: on the whole screen they
            // fought the buttons for every touch (HP 2026-12-18: "botões do player ainda não fazem nada")
            touchSurface
            if p["stage"].str != "playing" { loading }
            if p["stage"].str == "playing" { study }
            if p["stage"].str == "playing" && p["studyQuiz"].isNull { PlayerExtras(raised: shown) }
            // the controls only over a playing video: while it loads, asks for the P2P consent or failed, the
            // panel in the middle owns the screen (HP, 2026-12-06: the controls stole its taps)
            if shown && p["stage"].str == "playing" && p["studyQuiz"].isNull { controls.transition(.opacity) }
            if let sw = swipe {
                Label("\(Int(sw.level * 100)) %", systemImage: sw.kind == "light" ? "sun.max.fill" : "speaker.wave.2.fill")
                    .font(.headline.monospacedDigit()).foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassCapsule()
                    .allowsHitTesting(false)
            }
        }
        .statusBarHidden(!shown)
        .persistentSystemOverlays(shown ? .automatic : .hidden)
        .onAppear { armHide(); Orientation.set(.landscape) }
        .onDisappear { Orientation.set(.portrait) }
        .sheet(isPresented: $swaps) { StudySwapsSheet().glassSheet([.medium, .large]) }
        .sheet(isPresented: $episodes) { EpisodesSheet().glassSheet([.medium, .large]) }
        .sheet(isPresented: $xray) { XRaySheet().glassSheet([.medium, .large]) }
        .sheet(isPresented: $sources) { PlayerSourcesSheet().glassSheet([.medium, .large]) }
        .sheet(isPresented: $studyQuick) { StudyQuickSheet().glassSheet([.medium, .large]) }
        .sheet(isPresented: $clip) { ClipSheet().glassSheet([.medium]) }
        // an audio track from a file (Qt: audio_add): copied next to the app's data first, the picked file is only lent
        .fileImporter(isPresented: $addingAudio, allowedContentTypes: [.audio, .mpeg4Audio, .mp3, .data]) { r in
            guard case .success(let url) = r else { return }
            let ok = url.startAccessingSecurityScopedResource()
            defer { if ok { url.stopAccessingSecurityScopedResource() } }
            let dir = Core.dataDir.appendingPathComponent("imports", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dst = dir.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: dst)
            do {
                try FileManager.default.copyItem(at: url, to: dst)
                core.cmd(["cmd": "audio_add", "path": dst.path]) { _ in Core.shared.refresh(["player"]) }
            } catch { core.toast = error.localizedDescription }
        }
        .preferredColorScheme(.dark)
    }

    /// The picture's own touches, under the controls: a tap shows or hides the controls, a double tap on the left or
    /// right half goes back or ahead 10 s (like the Qt player on phones), a swipe up / down on the left half sets the
    /// brightness and on the right half the volume. Only while the video plays: the loading, consent and failed panels
    /// own the screen then.
    @ViewBuilder private var touchSurface: some View {
        if p["stage"].str == "playing" && p["studyQuiz"].isNull {
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .gesture(DragGesture(minimumDistance: 24).onChanged { v in
                    guard abs(v.translation.height) > abs(v.translation.width) else { return }
                    let screen = UIScreen.main.bounds
                    if swipe == nil {
                        let left = v.startLocation.x < screen.width / 2
                        swipe = left ? ("light", Double(UIScreen.main.brightness), Double(UIScreen.main.brightness))
                                     : ("volume", min(1, p["volume"].num / 100), min(1, p["volume"].num / 100))
                    }
                    guard var sw = swipe else { return }
                    sw.level = min(1, max(0, sw.start - Double(v.translation.height / (screen.height * 0.6))))
                    swipe = sw
                    if sw.kind == "light" { UIScreen.main.brightness = CGFloat(sw.level) }
                    else { core.cmd(["cmd": "volume", "value": Int(sw.level * 100)]) }
                }.onEnded { _ in withAnimation(.easeOut(duration: 0.3)) { swipe = nil } })
                .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { v in
                    let w = UIScreen.main.bounds.width
                    core.cmd(["cmd": "seek_relative", "secs": v.location.x < w / 2 ? -10 : 10])
                }.exclusively(before: TapGesture().onEnded { withAnimation(.easeOut(duration: 0.2)) { shown.toggle() }; armHide() }))
                .accessibilityIdentifier("player-surface")
        }
    }

    /// Study while watching over the video (StudyOverlay.swift): the notice and Arara at the top, the word card, and
    /// the question on the paused video, which takes the taps while it shows.
    @ViewBuilder private var study: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: Grid.gutter) {
                if !p["flash"].isNull && p["studyQuiz"].isNull { FlashWord(f: p["flash"]).transition(.opacity) }
                Spacer(minLength: 0)
                AraraCue(cue: p["studyCue"])
            }
            if let n = p["studyNotice"].text, p["studyQuiz"].isNull {
                StudyNotice(text: n).frame(maxWidth: .infinity)
            }
            Spacer(minLength: 0)
        }
        .pageMargins()
        .padding(.top, shown ? 64 : 8)
        .allowsHitTesting(false)
        if !p["studyQuiz"].isNull {
            ZStack {
                LinearGradient(colors: [.clear, .black.opacity(0.45), .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {}
                GeometryReader { geo in
                    ScrollView {
                        VStack(spacing: 0) {
                            Spacer(minLength: 56)
                            StudyQuizCard(quiz: p["studyQuiz"])
                        }
                        .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .bottom)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .defaultScrollAnchor(.bottom)
                }
                .pageMargins()
                .padding(.bottom, 8)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func armHide() {
        hideTask?.cancel()
        if TestEnv.keepControls { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled, !p["paused"].bool, scrub == nil { withAnimation(.easeOut(duration: 0.3)) { shown = false } }
        }
    }

    private var loading: some View {
        ZStack {
            RemoteImage(url: p["loadingBg"].url, placeholder: .black).ignoresSafeArea().opacity(0.35)
            VStack(spacing: 16) {
                if let logo = p["loadingLogo"].url {
                    RemoteImage(url: logo, contentMode: .fit, placeholder: .clear).frame(width: 220, height: 80)
                }
                if p["stage"].str == "consent" {
                    ScrollView {
                        VStack(spacing: 16) {
                            Image(systemName: "person.3.sequence.fill").font(.largeTitle).foregroundStyle(.white)
                            Text(T("This video comes from a torrent (P2P). While it plays, the app downloads pieces from other people and also sends pieces to them, and your IP address is visible to them. Only play what you have the right to watch. With a debrid account in Preferences nothing is shared."))
                                .font(.subheadline).multilineTextAlignment(.center).foregroundStyle(.white)
                                .fixedSize(horizontal: false, vertical: true)
                            PrimaryButton(title: T("I understand, play"), systemImage: "play.fill") { core.cmd(["cmd": "p2p_accept"]) }
                                .accessibilityIdentifier("p2p-accept")
                            Button { core.cmd(["cmd": "close_player"]) } label: {
                                Text(T("Close")).font(.subheadline.weight(.semibold)).padding(.horizontal, 24).frame(minHeight: Grid.touch)
                            }
                            .modifier(PlainGlass())
                        }
                        .padding(20)
                        .frame(maxWidth: 480)
                        .glassRect(28)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                } else if p["stage"].str == "failed" {
                    Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.yellow)
                    Text(p["error"].str).font(.subheadline).multilineTextAlignment(.center).foregroundStyle(.white)
                    Button(T("Try another source")) { core.cmd(["cmd": "retry_stream"]) }.modifier(PlainGlass())
                } else {
                    ProgressView().tint(.white).controlSize(.large)
                    if let t = p["title"].text { Text(t).font(.headline).foregroundStyle(.white).multilineTextAlignment(.center).lineLimit(2) }
                    Text(T(p["statusLine"].text ?? p["message"].text ?? "Loading…")).font(.subheadline).foregroundStyle(.white.opacity(0.9))
                        .multilineTextAlignment(.center)
                    LoadingNumbers(stats: p["stats"].arr)
                    if let sub = p["statusSub"].text ?? p["subMessage"].text {
                        Text(sub).font(.caption).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
                    }
                }
            }
            .pageMargins()
        }
        // a way out while it loads (the controls are hidden until the video plays)
        .overlay(alignment: .topLeading) {
            if p["stage"].str != "consent" {
                Button { core.cmd(["cmd": "close_player"]) } label: {
                    Image(systemName: "xmark").font(.headline).frame(width: Grid.touch, height: Grid.touch)
                }
                .modifier(GlassRound())
                .foregroundStyle(.white)
                .accessibilityLabel(T("Close"))
                .padding(.leading, Grid.margin)
                .padding(.top, 8)
            }
        }
    }

    private var controls: some View {
        let dur = max(p["dur"].num, 0.001)
        let pos = scrub ?? p["pos"].num
        return VStack(spacing: 0) {
            // top: close and the title
            HStack(spacing: Grid.gutter) {
                RoundButton(systemImage: "xmark", label: T("Close")) { core.cmd(["cmd": "close_player"]) }
                    .accessibilityIdentifier("player-close")
                Text(p["title"].str).font(.headline).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !p["studySwaps"].arr.isEmpty {
                    Button { swaps = true } label: {
                        Arara(mood: "peek", size: 30).frame(width: Grid.touch, height: Grid.touch)
                            .overlay(alignment: .topTrailing) {
                                Text("\(p["studySwaps"].arr.count)").font(.caption2.weight(.bold)).foregroundStyle(.white)
                                    .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                                    .background(Capsule().fill(Color.accentColor))
                            }
                    }
                    .modifier(GlassRound())
                    .accessibilityLabel(T("Words Arara swapped"))
                }
                if !core.prefs["general"]["study_in_player"].bool || core.prefs["general"]["study_lang"].str.isEmpty {
                    Button { studyQuick = true } label: {
                        Arara(mood: "wave", size: 30).frame(width: Grid.touch, height: Grid.touch)
                    }
                    .modifier(GlassRound())
                    .accessibilityLabel(T("Study while watching"))
                }
                if p["streams"].arr.count > 1 {
                    RoundButton(systemImage: "square.stack.3d.up", label: T("Sources")) { sources = true }
                }
                if p["isSeries"].bool && !p["episodes"].arr.isEmpty {
                    RoundButton(systemImage: "list.bullet.rectangle", label: T("Episodes")) { episodes = true }
                }
                RoundButton(systemImage: "person.crop.rectangle.stack", label: "X-Ray") {
                    xray = true
                    if core.xray["status"].str == "waiting" { core.cmd(["cmd": "xray_fetch", "source": core.xray["source"].text ?? "auto"]) }
                }
                .accessibilityIdentifier("player-xray")
                TrackMenu(clip: $clip, addingAudio: $addingAudio)
            }
            .pageMargins()
            .padding(.top, compact ? 4 : 8)
            Spacer()
            // centre: back 10 s, play / pause, ahead 10 s
            HStack(spacing: compact ? 56 : 40) {
                Button { core.cmd(["cmd": "seek_relative", "secs": -10]); armHide() } label: {
                    Image(systemName: "gobackward.10").font(.system(size: 26, weight: .semibold)).frame(width: 56, height: 56)
                }.modifier(GlassRound())
                .accessibilityIdentifier("player-back10")
                Button { core.cmd(["cmd": "pause"]); armHide() } label: {
                    Image(systemName: p["paused"].bool ? "play.fill" : "pause.fill").font(.system(size: 34, weight: .bold)).frame(width: 80, height: 80)
                }.modifier(GlassRound())
                .accessibilityLabel(p["paused"].bool ? T("Play") : T("Pause"))
                .accessibilityIdentifier("player-playpause")
                Button { core.cmd(["cmd": "seek_relative", "secs": 10]); armHide() } label: {
                    Image(systemName: "goforward.10").font(.system(size: 26, weight: .semibold)).frame(width: 56, height: 56)
                }.modifier(GlassRound())
                .accessibilityIdentifier("player-fwd10")
            }
            .foregroundStyle(.white)
            Spacer()
            // bottom: the seek bar with the times, next episode
            VStack(spacing: compact ? 2 : 8) {
                Slider(value: Binding(get: { pos }, set: { scrub = $0 }), in: 0...dur, onEditingChanged: { editing in
                    if !editing, let s = scrub { core.cmd(["cmd": "seek", "pos": s]); scrub = nil; armHide() }
                })
                .tint(.white)
                // the preview picture over the thumb while dragging (Preferences > Playback > seek-bar previews)
                .overlay(alignment: .bottomLeading) {
                    if let s = scrub, p["thumbnails"].bool {
                        GeometryReader { g in
                            let w: CGFloat = 160, h: CGFloat = 90
                            let x = min(max(0, g.size.width * s / max(1, dur) - w / 2), max(0, g.size.width - w))
                            VStack(spacing: 4) {
                                // until the first picture comes (or if this device makes none), only the time
                                if !core.thumb.isNull {
                                    Group {
                                        if let u = core.thumb["path"].url, abs(core.thumb["t"].num - s) < 30 {
                                            RemoteImage(url: u, contentMode: .fit, placeholder: .black)
                                        } else {
                                            Color.black.overlay { ProgressView().tint(.white) }
                                        }
                                    }
                                    .frame(width: w, height: h)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.6), lineWidth: 1))
                                }
                                Text(clock(s)).font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(.white)
                            }
                            .offset(x: x, y: core.thumb.isNull ? -28 : -h - 28)
                        }
                        .allowsHitTesting(false)
                    }
                }
                .onChange(of: scrub.map { Int($0 / 5) }) { _, b in
                    if let b, p["thumbnails"].bool { core.cmd(["cmd": "request_thumb", "t": Double(b * 5)]) }
                }
                // the study questions and the parts without subtitles, on the track (the thumb's radius in from each end)
                .background { StudyMarks(marks: p["studyMarks"].arr, dur: dur).padding(.horizontal, 14) }
                HStack {
                    Text(clock(pos)).font(.caption.monospacedDigit()).accessibilityIdentifier("player-pos")
                    Spacer()
                    HStack(spacing: 8) {
                        if p["isSeries"].bool {
                            Button { core.cmd(["cmd": "prev_episode"]) } label: {
                                Image(systemName: "backward.end.fill").font(.caption.weight(.semibold)).frame(minWidth: 32, minHeight: 32)
                            }
                            .modifier(PlainGlass())
                            .accessibilityLabel(T("Previous episode"))
                        }
                        Button { core.cmd(["cmd": "skip_forward"]) } label: {
                            Label("+\(p["skipSeconds"].int) s", systemImage: "forward.fill").font(.caption.weight(.semibold))
                        }
                        .modifier(PlainGlass())
                        .accessibilityLabel(T("Skip ahead"))
                        if p["hasNext"].bool {
                            Button { core.cmd(["cmd": "next_episode"]) } label: {
                                Image(systemName: "forward.end.fill").font(.caption.weight(.semibold)).frame(minWidth: 32, minHeight: 32)
                            }
                            .modifier(PlainGlass())
                            .accessibilityLabel(T("Next episode"))
                        }
                    }
                    Spacer()
                    Text("-" + clock(max(0, dur - pos))).font(.caption.monospacedDigit())
                }
                .foregroundStyle(.white)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, compact ? 6 : 12)
            .glassRect(compact ? 18 : 24)
            .pageMargins()
            .padding(.bottom, compact ? 0 : 8)
        }
    }
}

/// Audio, subtitles and speed in one menu at the top right.
struct TrackMenu: View {
    @Binding var clip: Bool
    @Binding var addingAudio: Bool
    private var core: Core { Core.shared }
    var body: some View {
        let p = core.playerSlow
        Menu {
            Section(T("Audio")) {
                ForEach(p["audio"].arr, id: \.self) { a in
                    Button { core.cmd(["cmd": "set_audio", "id": a["id"].int]) } label: {
                        if a["selected"].bool { Label(a["label"].text ?? a["langName"].str, systemImage: "checkmark") } else { Text(a["label"].text ?? a["langName"].str) }
                    }
                }
            }
            Section(T("Subtitles")) {
                Button { core.cmd(["cmd": "set_sub", "id": 0]) } label: { Text(T("Off")) }
                ForEach(p["subs"].arr, id: \.self) { s in
                    Button { core.cmd(["cmd": "set_sub", "id": s["id"].int]) } label: {
                        let name = [s["langName"].str, s["title"].str].filter { !$0.isEmpty }.joined(separator: " · ")
                        if s["selected"].bool { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
            }
            KaraokeMenu()
            // Anime4K: sharper anime with mpv's shaders (the core downloads them the first time)
            Menu {
                Button { core.cmd(["cmd": "upscale_mode", "n": 0]) { _ in Core.shared.refresh(["player"]) } } label: {
                    if !p["upscaling"].bool { Label(T("Off"), systemImage: "checkmark") } else { Text(T("Off")) }
                }
                ForEach(Array(p["upscaleModes"].arr.enumerated()), id: \.offset) { i, m in
                    Button { core.cmd(["cmd": "upscale_mode", "n": i + 1]) { _ in Core.shared.refresh(["player"]) } } label: {
                        let on = p["upscaling"].bool && p["upscaleMode"].str == m.str
                        if on { Label(T("Mode") + " " + m.str, systemImage: "checkmark") } else { Text(T("Mode") + " " + m.str) }
                    }
                }
            } label: {
                Label("Anime4K", systemImage: "sparkles.tv")
            }
            Menu {
                ForEach([("fit", "Fit"), ("crop", "Fill the screen (crop)"), ("stretch", "Stretch")], id: \.0) { k, n in
                    Button { core.cmd(["cmd": "video_scale", "mode": k]) { _ in Core.shared.refresh(["player"]) } } label: {
                        if (p["videoScale"].text ?? "fit") == k { Label(T(n), systemImage: "checkmark") } else { Text(T(n)) }
                    }
                }
            } label: { Label(T("Video scale"), systemImage: "aspectratio") }
            Menu {
                Section(T("Subtitle delay") + String(format: ": %+.1f s", p["subDelay"].num)) {
                    Button(T("Earlier") + " (−0.1 s)") { core.cmd(["cmd": "sub_delay", "value": p["subDelay"].num - 0.1]) }
                    Button(T("Later") + " (+0.1 s)") { core.cmd(["cmd": "sub_delay", "value": p["subDelay"].num + 0.1]) }
                    Button(T("Sync with the speech")) { core.cmd(["cmd": "sub_sync"]) }
                    Button(T("Reset")) { core.cmd(["cmd": "sub_delay", "value": 0]) }
                }
                Section(T("Audio delay") + String(format: ": %+.1f s", p["audioDelay"].num)) {
                    Button(T("Earlier") + " (−0.1 s)") { core.cmd(["cmd": "audio_delay", "value": p["audioDelay"].num - 0.1]) }
                    Button(T("Later") + " (+0.1 s)") { core.cmd(["cmd": "audio_delay", "value": p["audioDelay"].num + 0.1]) }
                    Button(T("Reset")) { core.cmd(["cmd": "audio_delay", "value": 0]) }
                }
                if let note = p["subSyncNote"].text { Text(T(note)) }
            } label: { Label(T("Sync"), systemImage: "timer") }
            // an audio track of your own (a dub from a file): add it, line it up with the speech, take it away
            Menu {
                Button { addingAudio = true } label: { Label(T("Add an audio track from a file…"), systemImage: "plus") }
                Button { core.cmd(["cmd": "audio_sync"]) } label: { Label(T("Line the added audio up with the speech"), systemImage: "waveform.path") }
                Button(role: .destructive) { core.cmd(["cmd": "audio_remove"]) { _ in Core.shared.refresh(["player"]) } } label: {
                    Label(T("Remove the added audio"), systemImage: "trash")
                }
            } label: { Label(T("Audio from a file"), systemImage: "waveform.badge.plus") }
            Button { clip = true } label: { Label(T("Save a clip as a study card"), systemImage: "scissors") }
            // the line on screen, with its sound and picture, sent to Anki (AnkiConnect; Preferences > Study)
            Button { core.cmd(["cmd": "autocard"]) } label: { Label(T("Send this line to Anki"), systemImage: "paperplane") }
            // translate the subtitle being shown into your language, and where the lines sit (Qt's SubsMenu)
            Menu {
                let cur = p["subs"].arr.first { $0["selected"].bool }
                if let pct = p["translating"].isNull ? nil : p["translating"].int {
                    Section(T("Translating…") + " \(pct)%") {
                        Button(T("Cancel the translation"), role: .destructive) { core.cmd(["cmd": "cancel_translation"]) }
                    }
                } else if let cur {
                    let target = core.prefs["subtitles"]["target_lang"].text ?? Core.shared.uiLang
                    Button { core.cmd(["cmd": "translate_subtitle", "track": cur["id"].int, "target": target]) } label: {
                        Label(T("Translate this subtitle") + " → " + target, systemImage: "character.bubble")
                    }
                } else {
                    Text(T("Turn a subtitle on to translate it"))
                }
                Section(T("Position")) {
                    ForEach([(100, "Bottom"), (90, "A little higher"), (75, "Higher"), (50, "Middle"), (8, "Top")], id: \.0) { v, n in
                        Button { core.cmd(["cmd": "set_sub_layout", "pos": v, "align": p["subAlign"].text ?? "center", "margin": 0]) { _ in Core.shared.refresh(["player"]) } } label: {
                            if p["subPos"].int == v { Label(T(n), systemImage: "checkmark") } else { Text(T(n)) }
                        }
                    }
                }
            } label: { Label(T("Translate and position"), systemImage: "textformat.size") }
            if !p["subSources"].arr.isEmpty {
                Menu {
                    ForEach(p["subSources"].arr, id: \.self) { c in
                        Button(c["label"].str) { core.cmd(["cmd": "load_sub_cand", "index": c["index"].int]) }
                    }
                } label: { Label(T("Subtitles from other sources"), systemImage: "captions.bubble.fill") }
            }
            if !p["audioSources"].arr.isEmpty {
                Menu {
                    ForEach(p["audioSources"].arr, id: \.self) { a in
                        Button(flagEmoji(a["flag"].str) + " " + a["label"].str) { core.cmd(["cmd": "dub_try", "index": a["index"].int, "lang": a["lang"].str]) }
                    }
                } label: { Label(T("Dubbing from other torrents"), systemImage: "waveform") }
            }
            Button { core.cmd(["cmd": "toggle_mute"]) } label: {
                Label(p["muted"].bool ? T("Unmute") : T("Mute"), systemImage: p["muted"].bool ? "speaker.wave.2" : "speaker.slash")
            }
            Section(T("Speed")) {
                ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { v in
                    Button(String(format: "%.2g×", v)) { core.cmd(["cmd": "speed", "value": v]) }
                }
            }
        } label: {
            Image(systemName: "captions.bubble").font(.system(size: 17, weight: .semibold)).frame(width: Grid.touch, height: Grid.touch)
        }
        .menuStyle(.button)
        .modifier(GlassRound())
        .foregroundStyle(.white)
        .accessibilityLabel(T("Audio and subtitles"))
        .accessibilityIdentifier("player-tracks")
    }
}

/// A round glass button: the system's glass button style (not a glass effect laid over the button, whose touch
/// handling took the taps on iOS 26) in a circle; the thin material before iOS 26.
struct GlassRound: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glass).buttonBorderShape(.circle)
        } else {
            content.buttonStyle(.bordered).buttonBorderShape(.circle)
        }
    }
}
