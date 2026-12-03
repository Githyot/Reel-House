import GLKit
import OpenGLES
import SwiftUI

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

/// The view mpv draws into.
struct VideoView: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> GLKView {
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
        return v
    }

    func updateUIView(_ v: GLKView, context: Context) {}

    final class Coordinator: NSObject, GLKViewDelegate {
        func glkView(_ view: GLKView, drawIn rect: CGRect) {
            guard let b = MainActor.assumeIsolated({ Core.shared.bridge }) else { return }
            var fbo: GLint = 0
            glGetIntegerv(GLenum(GL_FRAMEBUFFER_BINDING), &fbo)
            rh_video_render(b, fbo, Int32(view.drawableWidth), Int32(view.drawableHeight))
        }
    }
}

/// The player page: the video, and over it the controls in Liquid Glass. A tap shows or hides them; they hide by
/// themselves after 3 s of playing. Frequent controls (play, seek, ±10 s) sit at the bottom.
struct PlayerScreen: View {
    @State private var shown = true
    @State private var scrub: Double?
    @State private var hideTask: Task<Void, Never>?
    private var core: Core { Core.shared }
    private var p: JSON { core.player }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoView().ignoresSafeArea()
            if p["stage"].str != "playing" { loading }
            if shown { controls.transition(.opacity) }
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { shown.toggle() }; armHide() }
        .statusBarHidden(!shown)
        .persistentSystemOverlays(shown ? .automatic : .hidden)
        .onAppear { armHide() }
        .preferredColorScheme(.dark)
    }

    private func armHide() {
        hideTask?.cancel()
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
                if p["stage"].str == "failed" {
                    Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.yellow)
                    Text(p["error"].str).font(.subheadline).multilineTextAlignment(.center).foregroundStyle(.white)
                    Button(T("Try another source")) { core.cmd(["cmd": "retry_stream"]) }.modifier(PlainGlass())
                } else {
                    ProgressView().tint(.white).controlSize(.large)
                    Text(p["message"].text ?? T("Loading…")).font(.subheadline).foregroundStyle(.white.opacity(0.9)).multilineTextAlignment(.center)
                    if let sub = p["subMessage"].text { Text(sub).font(.caption).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center) }
                }
            }
            .pageMargins()
        }
        .allowsHitTesting(p["stage"].str == "failed")
    }

    private var controls: some View {
        let dur = max(p["dur"].num, 0.001)
        let pos = scrub ?? p["pos"].num
        return VStack(spacing: 0) {
            // top: close and the title
            HStack(spacing: Grid.gutter) {
                RoundButton(systemImage: "xmark", label: T("Close")) { core.cmd(["cmd": "close_player"]) }
                Text(p["title"].str).font(.headline).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                TrackMenu()
            }
            .pageMargins()
            .padding(.top, 8)
            Spacer()
            // centre: back 10 s, play / pause, ahead 10 s
            HStack(spacing: 40) {
                Button { core.cmd(["cmd": "seek_relative", "secs": -10]); armHide() } label: {
                    Image(systemName: "gobackward.10").font(.system(size: 26, weight: .semibold)).frame(width: 56, height: 56)
                }.glassCircle()
                Button { core.cmd(["cmd": "pause"]); armHide() } label: {
                    Image(systemName: p["paused"].bool ? "play.fill" : "pause.fill").font(.system(size: 34, weight: .bold)).frame(width: 80, height: 80)
                }.glassCircle()
                Button { core.cmd(["cmd": "seek_relative", "secs": 10]); armHide() } label: {
                    Image(systemName: "goforward.10").font(.system(size: 26, weight: .semibold)).frame(width: 56, height: 56)
                }.glassCircle()
            }
            .foregroundStyle(.white)
            Spacer()
            // bottom: the seek bar with the times, next episode
            VStack(spacing: 8) {
                Slider(value: Binding(get: { pos }, set: { scrub = $0 }), in: 0...dur, onEditingChanged: { editing in
                    if !editing, let s = scrub { core.cmd(["cmd": "seek", "pos": s]); scrub = nil; armHide() }
                })
                .tint(.white)
                HStack {
                    Text(clock(pos)).font(.caption.monospacedDigit())
                    Spacer()
                    if !p["next"].isNull {
                        Button { core.cmd(["cmd": "next_episode"]) } label: {
                            Label(T("Next episode"), systemImage: "forward.end.fill").font(.caption.weight(.semibold))
                        }
                        .modifier(PlainGlass())
                    }
                    Spacer()
                    Text("-" + clock(max(0, dur - pos))).font(.caption.monospacedDigit())
                }
                .foregroundStyle(.white)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .glassRect(24)
            .pageMargins()
            .padding(.bottom, 8)
        }
    }
}

/// Audio, subtitles and speed in one menu at the top right.
struct TrackMenu: View {
    private var core: Core { Core.shared }
    var body: some View {
        let p = core.player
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
            Section(T("Speed")) {
                ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { v in
                    Button(String(format: "%.2g×", v)) { core.cmd(["cmd": "speed", "value": v]) }
                }
            }
        } label: {
            Image(systemName: "captions.bubble").font(.system(size: 17, weight: .semibold)).frame(width: Grid.touch, height: Grid.touch)
        }
        .glassCircle()
        .foregroundStyle(.white)
        .accessibilityLabel(T("Audio and subtitles"))
    }
}
