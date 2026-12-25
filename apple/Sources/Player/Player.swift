import OpenGLES
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

/// The video: mpv inside the core draws into an OpenGL ES layer (the same render path the Qt app uses on iOS:
/// rh_video_init once with the context current, then rh_video_render into the layer's framebuffer each frame).
///
/// All of it runs on a thread of its own (HP 2026-12-24: "as listas do player travam ainda"). Before, every frame was
/// drawn on the main thread by a GLKView, so each frame of a full-screen video (2556×1179 px on an iPhone 14 Pro)
/// took the main thread away from the lists scrolling over it. Now the main thread only lays the view out.
@MainActor
final class Player {
    static let shared = Player()

    func prepare() {
        guard let b = Core.shared.bridge else { return }
        VideoRenderer.shared.start(bridge: b)
    }
}

/// The render thread: one GL context, the mpv render context made with it, and the framebuffer of the visible layer.
/// mpv asks for a frame from its own thread (`requestFrame`); several asks before a draw make one draw.
final class VideoRenderer: @unchecked Sendable {
    static let shared = VideoRenderer()

    private let cond = NSCondition()
    // guarded by cond
    private var jobs: [() -> Void] = []
    private var frameWanted = false
    private var thread: Thread?

    // only touched on the render thread
    private var context: EAGLContext?
    private var bridge: OpaquePointer?
    private(set) var ready = false
    private var layer: CAEAGLLayer?
    private var fbo: GLuint = 0
    private var rbo: GLuint = 0
    private var width: GLint = 0
    private var height: GLint = 0
    private var storedSize = CGSize.zero
    /// the app is in the background: iOS ends an app that draws with OpenGL there (the sound keeps playing, so mpv
    /// keeps asking for frames)
    private var hidden = false

    func start(bridge b: OpaquePointer) {
        cond.lock()
        let first = thread == nil
        if first {
            let t = Thread { [unowned self] in self.loop() }
            t.name = "reelhouse.video"
            t.qualityOfService = .userInteractive
            thread = t
            t.start()
        }
        cond.unlock()
        guard first else { return }
        run { [self] in
            guard let ctx = EAGLContext(api: .openGLES3) ?? EAGLContext(api: .openGLES2) else { return }
            context = ctx
            bridge = b
            EAGLContext.setCurrent(ctx)
            rh_set_gl_loader { name in
                guard let name else { return nil }
                // RTLD_DEFAULT: OpenGL ES is linked into the app
                return dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)
            }
            ready = rh_video_init(b) == 0
            if !ready, let e = rh_video_error(b) { NSLog("video: %@", String(cString: e)); rh_free_str(e) }
        }
        let nc = NotificationCenter.default
        // synchronously before the app goes: the last draw has finished when the system takes the GPU away
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [self] _ in setHidden(true) }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [self] _ in setHidden(true) }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [self] _ in setHidden(false) }
    }

    /// from the main thread; when hiding, waits until the render thread has stopped drawing
    func setHidden(_ h: Bool) {
        let done = DispatchSemaphore(value: 0)
        run { [self] in
            hidden = h
            if h, let ctx = context { EAGLContext.setCurrent(ctx); glFinish() }
            done.signal()
        }
        if h { _ = done.wait(timeout: .now() + 1) }
        if !h { requestFrame() }
    }

    /// from mpv's thread: a new frame is ready
    func requestFrame() {
        cond.lock()
        frameWanted = true
        cond.signal()
        cond.unlock()
    }

    /// the layer to draw into (nil when the player goes away) and its size in pixels, from the main thread
    func attach(_ l: CAEAGLLayer?, size: CGSize) {
        run { [self] in
            if l !== layer || size != storedSize {
                layer = l
                storedSize = size
                makeStorage()
            }
        }
        requestFrame()
    }

    private func run(_ job: @escaping () -> Void) {
        cond.lock()
        jobs.append(job)
        cond.signal()
        cond.unlock()
    }

    private func loop() {
        while true {
            cond.lock()
            while jobs.isEmpty && !frameWanted { cond.wait() }
            let todo = jobs
            jobs.removeAll()
            let draw = frameWanted
            frameWanted = false
            cond.unlock()
            autoreleasepool {
                for j in todo { j() }
                if draw { self.draw() }
            }
        }
    }

    private func makeStorage() {
        guard let ctx = context else { return }
        EAGLContext.setCurrent(ctx)
        if fbo == 0 { glGenFramebuffers(1, &fbo) }
        if rbo == 0 { glGenRenderbuffers(1, &rbo) }
        glBindRenderbuffer(GLenum(GL_RENDERBUFFER), rbo)
        guard let layer, storedSize.width >= 1, storedSize.height >= 1 else {
            // no layer: let the old picture's memory go
            _ = ctx.renderbufferStorage(Int(GL_RENDERBUFFER), from: nil)
            width = 0; height = 0
            return
        }
        _ = ctx.renderbufferStorage(Int(GL_RENDERBUFFER), from: layer)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
        glFramebufferRenderbuffer(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_RENDERBUFFER), rbo)
        glGetRenderbufferParameteriv(GLenum(GL_RENDERBUFFER), GLenum(GL_RENDERBUFFER_WIDTH), &width)
        glGetRenderbufferParameteriv(GLenum(GL_RENDERBUFFER), GLenum(GL_RENDERBUFFER_HEIGHT), &height)
    }

    private func draw() {
        guard ready, !hidden, let ctx = context, let b = bridge, layer != nil, width > 0, height > 0 else { return }
        EAGLContext.setCurrent(ctx)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
        glViewport(0, 0, width, height)
        rh_video_render(b, GLint(fbo), width, height)
        glBindRenderbuffer(GLenum(GL_RENDERBUFFER), rbo)
        _ = ctx.presentRenderbuffer(Int(GL_RENDERBUFFER))
    }
}

/// The layer mpv draws into, from the render thread.
final class GLVideoView: UIView {
    override class var layerClass: AnyClass { CAEAGLLayer.self }
    private var gl: CAEAGLLayer { layer as! CAEAGLLayer }
    private var sent = CGSize.zero
    private var attached = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        backgroundColor = .black
        contentScaleFactor = UIScreen.main.nativeScale
        gl.isOpaque = true
        gl.drawableProperties = [kEAGLDrawablePropertyRetainedBacking: false,
                                 kEAGLDrawablePropertyColorFormat: kEAGLColorFormatRGBA8]
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        send()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            attached = false
            sent = .zero
            VideoRenderer.shared.attach(nil, size: .zero)
        } else {
            send()
        }
    }

    private func send() {
        guard window != nil else { return }
        let s = CGSize(width: (bounds.width * contentScaleFactor).rounded(), height: (bounds.height * contentScaleFactor).rounded())
        guard !attached || s != sent else { return }
        attached = true
        sent = s
        VideoRenderer.shared.attach(gl, size: s)
    }
}

/// The view mpv draws into. The GL view sits inside a plain holder: the holder follows SwiftUI's frame (also when the
/// phone turns) and lays the flipped GL view out by bounds and centre, so its drawable always has the real size and
/// the picture keeps its proportions instead of being stretched.
final class VideoHolder: UIView {
    let gl: GLVideoView
    init(gl: GLVideoView) {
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
    }
}

struct VideoView: UIViewRepresentable {
    func makeUIView(context: Context) -> VideoHolder {
        let v = GLVideoView(frame: .zero)
        // mpv draws an OpenGL framebuffer bottom-up (rh_video_render does not flip): turned upright here
        if ProcessInfo.processInfo.environment["REELHOUSE_VIDEO_NOFLIP"] != "1" {
            v.transform = CGAffineTransform(scaleX: 1, y: -1)
        }
        return VideoHolder(gl: v)
    }

    // nothing to do on SwiftUI's updates: the holder follows its frame by itself (asking for a layout here ran with
    // every tick of the player's clock)
    func updateUIView(_ v: VideoHolder, context: Context) {}
}

/// Turning the screen for the video: landscape while the player is open (as the Qt app does on phones), back to
/// portrait when it closes. The phone can still be turned by hand.
@MainActor
enum Orientation {
    /// Holds the screen in `mask` (the app allows only these turns until `release`) and turns it there now.
    static func lock(_ mask: UIInterfaceOrientationMask) {
        AppDelegate.lock = mask
        set(mask)
        // once more when the full-screen cover has finished coming up (asked during its animation, iOS can drop it)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if AppDelegate.lock == mask { set(mask) } }
    }

    /// Every turn allowed again; the screen goes back to `to`.
    static func release(to mask: UIInterfaceOrientationMask = .portrait) {
        AppDelegate.lock = nil
        set(mask)
    }

    static func set(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        // every controller on screen re-reads the allowed turns (the player is a full-screen cover over the root)
        var vc = scene.keyWindow?.rootViewController
        while let c = vc {
            c.setNeedsUpdateOfSupportedInterfaceOrientations()
            vc = c.presentedViewController
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
}

/// The player page: the video, and over it the controls in Liquid Glass. A tap shows or hides them; they hide by
/// themselves after 3 s of playing. Frequent controls (play, seek, ±10 s) sit at the bottom.
struct PlayerScreen: View {
    @State private var shown = true
    @State private var scrub: Double?
    @State private var hideTask: Task<Void, Never>?
    @State private var swaps = false
    /// the side drawers of the Qt player: episodes on the right edge, X-Ray on the left edge
    @State private var episodes = false
    @State private var xray = false
    /// the X-Ray opened by itself on a pause (closes again when the video plays), as in Qt
    @State private var xrayAuto = false
    @State private var stats = false
    /// the clock on the right of the seek bar: time left (default) or the whole length (a tap switches, as in Qt)
    @State private var showTotal = false
    @State private var pinch: CGFloat = 1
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
            if shown && !xray && !episodes && p["stage"].str == "playing" && p["studyQuiz"].isNull { controls.transition(.opacity) }
            // Qt's edge tabs and drawers: X-Ray on the left edge, the episodes on the right edge, both in the middle
            // of the height (HP 2026-12-18)
            if p["stage"].str == "playing" && p["studyQuiz"].isNull { drawers }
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
        .onAppear {
            armHide(); Orientation.lock(.landscape)
            // the X-Ray's state follows the player the whole time (not only while its drawer is open): the drawer
            // opens by itself on a pause when it is ready, and its tab knows whether to fetch
            Core.watchXray = true
            core.refresh(["xray"])
        }
        .onDisappear { Orientation.release(); Core.watchXray = false }
        .sheet(isPresented: $swaps) { StudySwapsSheet().glassSheet([.medium, .large]) }
        .sheet(isPresented: $stats) { PlayerStatsSheet().glassSheet([.medium, .large]) }
        // the X-Ray opens by itself on a pause when it has something for this moment, and closes when it plays again
        .onChange(of: p["paused"].bool) { _, paused in
            if paused, !xray, !episodes, core.xray["status"].str == "ready" {
                withAnimation(.easeOut(duration: 0.25)) { xray = true; xrayAuto = true; shown = false }
            } else if !paused, xray, xrayAuto {
                withAnimation(.easeOut(duration: 0.25)) { xray = false; xrayAuto = false }
            }
        }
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
                }.exclusively(before: TapGesture().onEnded {
                    // with a drawer open, a tap on the picture closes it (the controls stay away while a drawer is
                    // open: its edge tab sat on the pause button, HP 2026-12-25)
                    if xray || episodes {
                        withAnimation(.easeOut(duration: 0.25)) { xray = false; xrayAuto = false; episodes = false }
                    } else {
                        withAnimation(.easeOut(duration: 0.2)) { shown.toggle() }; armHide()
                    }
                }))
                // a pinch out fills the screen (cropping), a pinch in fits the whole picture again
                .simultaneousGesture(MagnifyGesture().onEnded { v in
                    let mode = v.magnification > 1.08 ? "crop" : v.magnification < 0.92 ? "fit" : ""
                    if !mode.isEmpty { core.cmd(["cmd": "video_scale", "mode": mode]) { _ in Core.shared.refresh(["player"]) } }
                })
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
            // top: back and the title in one glass capsule (Qt's title pill)
            HStack(spacing: Grid.gutter) {
                Button { core.cmd(["cmd": "close_player"]) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                            .frame(width: 32, height: Grid.touch)
                        Text(p["title"].str).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .padding(.leading, 6).padding(.trailing, 16)
                    .frame(minHeight: Grid.touch)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .glassCapsule()
                .accessibilityLabel(T("Close"))
                .accessibilityIdentifier("player-close")
                Spacer(minLength: 0)
            }
            .pageMargins()
            .padding(.top, compact ? 4 : 8)
            Spacer()
            // centre: back 10 s, play / pause, ahead 10 s (a double tap on a side does the same)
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
            // bottom: Qt's control bar in glass: the seek bar with both clocks, then the buttons
            VStack(spacing: compact ? 0 : 6) {
                HStack(spacing: 10) {
                    Text(clock(pos)).font(.caption.monospacedDigit().weight(.semibold)).frame(minWidth: 44, alignment: .trailing)
                        .accessibilityIdentifier("player-pos")
                    seekBar(pos: pos, dur: dur)
                    Button { showTotal.toggle() } label: {
                        Text(showTotal ? clock(dur) : "-" + clock(max(0, dur - pos))).font(.caption.monospacedDigit().weight(.semibold))
                            .frame(minWidth: 52, minHeight: 32, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(T("Switch between total and remaining time"))
                }
                HStack(spacing: 4) {
                    if p["isSeries"].bool {
                        barButton("backward.end.fill", T("Previous episode"), id: "player-prev") { core.cmd(["cmd": "prev_episode"]) }
                    }
                    if p["hasNext"].bool {
                        barButton("forward.end.fill", T("Next episode"), id: "player-next") { core.cmd(["cmd": "next_episode"]) }
                    }
                    skipGroup
                    araraButton
                    Spacer(minLength: 8)
                    QualityMenu(sources: $sources)
                    AudioMenu(addingAudio: $addingAudio)
                    SubtitlesMenu()
                    SpeedMenu()
                    barButton(scaleIcon, T("Video scale") + ": " + T(scaleName), id: "player-scale") {
                        let next = ["fit": "crop", "crop": "stretch", "stretch": "fit"][p["videoScale"].text ?? "fit"] ?? "fit"
                        core.cmd(["cmd": "video_scale", "mode": next]) { _ in Core.shared.refresh(["player"]) }
                    }
                    MoreMenu(clip: $clip, stats: $stats)
                }
                .foregroundStyle(.white)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, compact ? 4 : 10)
            .glassRect(compact ? 20 : 24)
            .pageMargins()
            .padding(.bottom, compact ? 0 : 8)
        }
    }

    private var scaleName: String {
        switch p["videoScale"].text ?? "fit" { case "crop": return "Fill the screen (crop)"; case "stretch": return "Stretch"; default: return "Fit" }
    }
    private var scaleIcon: String {
        switch p["videoScale"].text ?? "fit" { case "crop": return "rectangle.arrowtriangle.2.outward"; case "stretch": return "arrow.left.and.right.square"; default: return "aspectratio" }
    }

    /// A plain icon button of the bar (Qt's OsdButton "osd"): 44 pt, white, no glass of its own on the glass bar.
    private func barButton(_ icon: String, _ label: String, id: String, action: @escaping () -> Void) -> some View {
        Button { action(); armHide() } label: {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold)).frame(width: Grid.touch, height: Grid.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    /// Qt's skip group: one pill with [» 90s] (jump ahead) and the round [A] switch (openings and endings skipped
    /// by themselves; grey off, the accent on).
    private var skipGroup: some View {
        let auto = p["autoSkip"].bool
        return HStack(spacing: 2) {
            Button { core.cmd(["cmd": "skip_forward"]); armHide() } label: {
                HStack(spacing: 3) {
                    Image(systemName: "forward.fill").font(.caption.weight(.bold))
                    Text("\(p["skipSeconds"].int == 0 ? 90 : p["skipSeconds"].int)s").font(.subheadline.weight(.semibold).monospacedDigit())
                }
                .padding(.leading, 10).padding(.trailing, 4)
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(T("Skip ahead"))
            .accessibilityIdentifier("player-skip")
            Button {
                core.cmd(["cmd": "set_setting", "path": "anime_skip.auto_skip", "value": !auto]) { _ in Core.shared.refresh(["player", "prefs", "settings"]) }
                core.toast = !auto ? T("Openings and endings are skipped by themselves") : T("Openings and endings are no longer skipped by themselves")
            } label: {
                Text("A").font(.system(size: 13, weight: .heavy))
                    .foregroundStyle(auto ? Color.white : Color.white.opacity(0.85))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(auto ? Color.accentColor : Color.white.opacity(0.18)))
                    .frame(width: 36, height: Grid.touch)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(T("Skip openings and endings by themselves"))
            .accessibilityValue(auto ? T("on") : T("off"))
            .accessibilityIdentifier("player-autoskip")
        }
        .padding(.trailing, 4)
        .background(Capsule().fill(Color.white.opacity(0.12)))
    }

    /// Arara is always in the bar (HP 2026-12-18: it went away once study mode was on): the words it swapped into the
    /// subtitle when there are any (with their count), else study while watching (turn it on, the language).
    private var araraButton: some View {
        let n = p["studySwaps"].arr.count
        return Button { if n > 0 { swaps = true } else { studyQuick = true } } label: {
            Arara(mood: n > 0 ? "peek" : "wave", size: 28).frame(width: Grid.touch, height: Grid.touch)
                .overlay(alignment: .topTrailing) {
                    if n > 0 {
                        Text("\(n)").font(.caption2.weight(.bold)).foregroundStyle(.white)
                            .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                            .background(Capsule().fill(Color.accentColor))
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(n > 0 ? T("Words Arara swapped") : T("Study while watching"))
        .accessibilityIdentifier("player-arara")
    }

    /// The seek bar: the slider, the opening / ending and chapter marks of the core and the study marks under it,
    /// and the preview picture over the thumb while it is dragged.
    private func seekBar(pos: Double, dur: Double) -> some View {
        Slider(value: Binding(get: { pos }, set: { scrub = $0 }), in: 0...dur, onEditingChanged: { editing in
            if !editing, let s = scrub { core.cmd(["cmd": "seek", "pos": s]); scrub = nil; armHide() }
        })
        .tint(.white)
        .overlay(alignment: .bottomLeading) {
            if let s = scrub, p["thumbnails"].bool {
                GeometryReader { g in
                    let w: CGFloat = 160, h: CGFloat = 90
                    let x = min(max(0, g.size.width * s / max(1, dur) - w / 2), max(0, g.size.width - w))
                    VStack(spacing: 4) {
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
        .background {
            ZStack {
                // where openings, endings and recaps start and end (or the chapters): small ticks, as in Qt
                GeometryReader { g in
                    ForEach(Array(p["marks"].arr.enumerated()), id: \.offset) { _, m in
                        Capsule().fill(Color.white.opacity(0.75)).frame(width: 2, height: 10)
                            .position(x: CGFloat(m.num / dur) * g.size.width, y: g.size.height / 2)
                    }
                }
                StudyMarks(marks: p["studyMarks"].arr, dur: dur)
            }
            .padding(.horizontal, 14)
            .allowsHitTesting(false)
        }
    }

    /// Qt's edge tabs: a glass tab in the middle of each side edge; a tap opens its drawer over that side.
    private static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    }
    private static var windowInsets: UIEdgeInsets { window?.safeAreaInsets ?? .zero }
    private static var windowWidth: CGFloat { window?.bounds.width ?? UIScreen.main.bounds.width }

    @ViewBuilder private var drawers: some View {
        let hasEpisodes = p["isSeries"].bool && !p["episodes"].arr.isEmpty
        GeometryReader { geo in
            // inside the screen's safe area with a margin, whatever the views around let through: the drawers sat
            // glued to the edge, under the Dynamic Island and the round corners (HP 2026-12-24: "fora do eixo")
            let g = geo.frame(in: .global)
            let win = Self.windowInsets
            let screenW = Self.windowWidth
            let lead = max(8, win.left + 8 - g.minX)
            let trail = max(8, win.right + 8 - (screenW - g.maxX))
            let w = min(400, (geo.size.width - lead - trail) * 0.46)
            ZStack {
                if xray {
                    XRaySheet(close: { withAnimation(.easeOut(duration: 0.25)) { xray = false; xrayAuto = false } })
                        .equatable()
                        .frame(width: w)
                        .frame(maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .glassRect(22)
                        .padding(.vertical, 8)
                        .padding(.leading, lead)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                if episodes && hasEpisodes {
                    EpisodesSheet(close: { withAnimation(.easeOut(duration: 0.25)) { episodes = false } })
                        .equatable()
                        .frame(width: w)
                        .frame(maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .glassRect(22)
                        .padding(.vertical, 8)
                        .padding(.trailing, trail)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                if shown || xray || episodes {
                    HStack(spacing: 0) {
                        edgeTab(icon: "person.crop.rectangle.stack", label: "X-Ray", open: xray, left: true, id: "player-xray") {
                            withAnimation(.easeOut(duration: 0.25)) { xray.toggle(); xrayAuto = false; if xray { episodes = false; shown = false } }
                            if xray, core.xray["status"].str == "waiting" { core.cmd(["cmd": "xray_fetch", "source": core.xray["source"].text ?? "auto"]) }
                        }
                        .padding(.leading, xray ? lead + w + 6 : lead)
                        Spacer(minLength: 0)
                        if hasEpisodes {
                            edgeTab(icon: "list.bullet.rectangle", label: T("Episodes"), open: episodes, left: false, id: "player-episodes") {
                                withAnimation(.easeOut(duration: 0.25)) { episodes.toggle(); if episodes { xray = false; xrayAuto = false; shown = false } }
                            }
                            .padding(.trailing, episodes ? trail + w + 6 : trail)
                        }
                    }
                    .frame(maxHeight: .infinity)
                    .transition(.opacity)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func edgeTab(icon: String, label: String, open: Bool, left: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button { action(); armHide() } label: {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 16, weight: .semibold))
                Image(systemName: (open == left) ? "chevron.left" : "chevron.right").font(.system(size: 12, weight: .bold)).opacity(0.7)
            }
            .foregroundStyle(.white)
            .frame(width: 34, height: 96)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassCapsule()
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

}

/// The look of a menu button on the control bar: a 44 pt white icon (Qt's OsdButton "osd").
private struct BarMenuLabel: View {
    let icon: String
    var text: String? = nil
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold))
            if let text { Text(text).font(.caption.weight(.semibold).monospacedDigit()) }
        }
        .frame(minWidth: Grid.touch, minHeight: Grid.touch)
        .contentShape(Rectangle())
        .foregroundStyle(.white)
    }
}

/// Qt's quality menu: the qualities of this release, then the other torrents.
struct QualityMenu: View {
    @Binding var sources: Bool
    private var core: Core { Core.shared }
    var body: some View {
        let p = core.playerSlow
        Menu {
            Section(T("Quality")) {
                ForEach(Array(p["qualities"].arr.enumerated()), id: \.offset) { _, q in
                    Button { core.cmd(["cmd": "switch_stream", "index": q["index"].int]) } label: {
                        if q["current"].bool { Label(q["label"].str, systemImage: "checkmark") } else { Text(q["label"].str) }
                    }
                }
            }
            if p["streams"].arr.count > 1 {
                Button { sources = true } label: { Label(T("Choose another torrent…"), systemImage: "square.stack.3d.up") }
            }
        } label: { BarMenuLabel(icon: "dial.medium") }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(T("Video quality and torrent"))
        .accessibilityIdentifier("player-quality")
    }
}

/// Qt's audio menu: the tracks, the delay and the sync, an audio file of your own, dubbing from other torrents.
struct AudioMenu: View {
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
            Menu {
                Section(T("Audio delay") + String(format: ": %+.1f s", p["audioDelay"].num)) {
                    Button(T("Earlier") + " (−0.1 s)") { core.cmd(["cmd": "audio_delay", "value": p["audioDelay"].num - 0.1]) }
                    Button(T("Later") + " (+0.1 s)") { core.cmd(["cmd": "audio_delay", "value": p["audioDelay"].num + 0.1]) }
                    Button(T("Reset")) { core.cmd(["cmd": "audio_delay", "value": 0]) }
                }
                if let note = p["audioSyncNote"].text { Text(T(note)) }
            } label: { Label(T("Audio delay"), systemImage: "timer") }
            Menu {
                Button { addingAudio = true } label: { Label(T("Add an audio track from a file…"), systemImage: "plus") }
                Button { core.cmd(["cmd": "audio_sync"]) } label: { Label(T("Line the added audio up with the speech"), systemImage: "waveform.path") }
                Button(role: .destructive) { core.cmd(["cmd": "audio_remove"]) { _ in Core.shared.refresh(["player"]) } } label: {
                    Label(T("Remove the added audio"), systemImage: "trash")
                }
            } label: { Label(T("Audio from a file"), systemImage: "waveform.badge.plus") }
            if !p["audioSources"].arr.isEmpty {
                Menu {
                    ForEach(p["audioSources"].arr, id: \.self) { a in
                        Button(flagEmoji(a["flag"].str) + " " + a["label"].str) { core.cmd(["cmd": "dub_try", "index": a["index"].int, "lang": a["lang"].str]) }
                    }
                } label: { Label(T("Dubbing from other torrents"), systemImage: "waveform") }
            }
            Button { core.cmd(["cmd": "auto_dub", "on": !p["autoDub"].bool]) { _ in Core.shared.refresh(["player"]) } } label: {
                if p["autoDub"].bool { Label(T("Look for a dub in other torrents"), systemImage: "checkmark") } else { Text(T("Look for a dub in other torrents")) }
            }
            Button { core.cmd(["cmd": "toggle_mute"]) } label: {
                Label(p["muted"].bool ? T("Unmute") : T("Mute"), systemImage: p["muted"].bool ? "speaker.wave.2" : "speaker.slash")
            }
        } label: { BarMenuLabel(icon: p["muted"].bool ? "speaker.slash.fill" : "speaker.wave.2.fill") }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(T("Audio track"))
        .accessibilityIdentifier("player-audio")
    }
}

/// Qt's subtitles menu: the tracks, subtitles from other sources, the delay and the sync, translation and where the
/// lines sit, karaoke.
struct SubtitlesMenu: View {
    private var core: Core { Core.shared }
    var body: some View {
        let p = core.playerSlow
        Menu {
            Section(T("Subtitles")) {
                Button { core.cmd(["cmd": "set_sub", "id": 0]) } label: { Text(T("Off")) }
                ForEach(p["subs"].arr, id: \.self) { s in
                    Button { core.cmd(["cmd": "set_sub", "id": s["id"].int]) } label: {
                        let name = [s["langName"].str, s["title"].str].filter { !$0.isEmpty }.joined(separator: " · ")
                        if s["selected"].bool { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
            }
            if !p["subSources"].arr.isEmpty {
                Menu {
                    ForEach(p["subSources"].arr, id: \.self) { c in
                        Button(c["label"].str) { core.cmd(["cmd": "load_sub_cand", "index": c["index"].int]) }
                    }
                } label: { Label(T("Subtitles from other sources"), systemImage: "captions.bubble.fill") }
            }
            Menu {
                Section(T("Subtitle delay") + String(format: ": %+.1f s", p["subDelay"].num)) {
                    Button(T("Earlier") + " (−0.1 s)") { core.cmd(["cmd": "sub_delay", "value": p["subDelay"].num - 0.1]) }
                    Button(T("Later") + " (+0.1 s)") { core.cmd(["cmd": "sub_delay", "value": p["subDelay"].num + 0.1]) }
                    Button(T("Sync with the speech")) { core.cmd(["cmd": "sub_sync"]) }
                    Button(T("Reset")) { core.cmd(["cmd": "sub_delay", "value": 0]) }
                }
                if let note = p["subSyncNote"].text { Text(T(note)) }
            } label: { Label(T("Sync"), systemImage: "timer") }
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
            KaraokeMenu()
        } label: { BarMenuLabel(icon: "captions.bubble.fill") }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(T("Subtitles"))
        .accessibilityIdentifier("player-subs")
    }
}

/// Qt's speed popover: presets from 0.25× to 4×, the speed shown on the button.
struct SpeedMenu: View {
    private var core: Core { Core.shared }
    var body: some View {
        let sp = core.playerSlow["speed"].num == 0 ? 1 : core.playerSlow["speed"].num
        Menu {
            Section(T("Playback speed")) {
                ForEach([0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 3.0, 4.0], id: \.self) { v in
                    Button { core.cmd(["cmd": "speed", "value": v]) { _ in Core.shared.refresh(["player"]) } } label: {
                        let t = String(format: "%g×", v)
                        if abs(sp - v) < 0.01 { Label(t, systemImage: "checkmark") } else { Text(t) }
                    }
                }
            }
        } label: { BarMenuLabel(icon: "gauge.with.dots.needle.67percent", text: abs(sp - 1) < 0.01 ? nil : String(format: "%g×", sp)) }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(T("Playback speed"))
        .accessibilityValue(String(format: "%g×", sp))
        .accessibilityIdentifier("player-speed")
    }
}

/// What the bar has no room for (Qt's "More" of a phone): Anime4K, the Editor (a clip to Study), the line to Anki,
/// the statistics.
struct MoreMenu: View {
    @Binding var clip: Bool
    @Binding var stats: Bool
    private var core: Core { Core.shared }
    var body: some View {
        let p = core.playerSlow
        Menu {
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
            } label: { Label("Anime4K", systemImage: "sparkles.tv") }
            Menu {
                ForEach([("fit", "Fit"), ("crop", "Fill the screen (crop)"), ("stretch", "Stretch")], id: \.0) { k, n in
                    Button { core.cmd(["cmd": "video_scale", "mode": k]) { _ in Core.shared.refresh(["player"]) } } label: {
                        if (p["videoScale"].text ?? "fit") == k { Label(T(n), systemImage: "checkmark") } else { Text(T(n)) }
                    }
                }
            } label: { Label(T("Video scale"), systemImage: "aspectratio") }
            Button { clip = true } label: { Label(T("Editor") + " · " + T("Save a clip as a study card"), systemImage: "scissors") }
            // the line on screen, with its sound and picture, sent to Anki (AnkiConnect; Preferences > Study)
            Button { core.cmd(["cmd": "autocard"]) } label: { Label(T("Send this line to Anki"), systemImage: "paperplane") }
            Button { core.cmd(["cmd": "refresh_stats"]); stats = true } label: { Label(T("Statistics"), systemImage: "chart.bar") }
        } label: { BarMenuLabel(icon: "ellipsis.circle") }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(T("More"))
        .accessibilityIdentifier("player-more")
    }
}

/// Qt's statistics popover: the numbers of the player and the torrent, read again every second while open.
struct PlayerStatsSheet: View {
    @Environment(\.dismiss) private var dismiss
    private var core: Core { Core.shared }
    var body: some View {
        NavigationStack {
            List(Array(core.player["stats"].arr.enumerated()), id: \.offset) { _, row in
                HStack {
                    Text(T(row.arr.first?.str ?? "")).foregroundStyle(.secondary)
                    Spacer()
                    Text(row.arr.dropFirst().first?.text ?? "").monospacedDigit().multilineTextAlignment(.trailing)
                }
            }
            .navigationTitle(T("Statistics"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(T("Close"))
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            while !Task.isCancelled {
                core.cmd(["cmd": "refresh_stats"])
                try? await Task.sleep(for: .seconds(1))
            }
        }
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
