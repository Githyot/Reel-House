#!/usr/bin/env python3
"""Smoke test of the iOS app in the simulator (CI): installs the .app, starts it with the test server on
(REELHOUSE_MCP=1, qt/src/mcpserver.cpp; the simulator shares the Mac's 127.0.0.1), walks the main pages, plays a short
video and writes a report. Exit code 1 when the app crashed, never answered, or the video did not play.
Usage: ios-sim-test.py <path to .app> <bundle id> <report dir>"""
import json, os, subprocess, sys, time, urllib.request, glob

APP, BUNDLE, OUT = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(OUT, exist_ok=True)
PORT = 47615
report, problems = [], []
START = time.time()


def log(*a):
    line = " ".join(str(x) for x in a)
    print(line, flush=True)
    report.append(line)


def sh(*cmd, check=True, env=None):
    r = subprocess.run(cmd, capture_output=True, text=True, env=env)
    if check and r.returncode != 0:
        raise RuntimeError(f"{' '.join(cmd)} -> {r.returncode}: {r.stderr.strip()[:400]}")
    return r.stdout


def pick_device():
    """The owner's phone: an iPhone 14 Pro (393x852 pt, Dynamic Island) on the newest iOS runtime, made if missing."""
    data = json.loads(sh("xcrun", "simctl", "list", "-j"))
    runtimes = [r for r in data["runtimes"] if r.get("isAvailable") and r.get("platform", "iOS") == "iOS" and "iOS" in r.get("name", "")]
    runtimes.sort(key=lambda r: [int(x) for x in r["version"].split(".")])
    want = "com.apple.CoreSimulator.SimDeviceType.iPhone-14-Pro"
    for rt in reversed(runtimes):
        for d in data["devices"].get(rt["identifier"], []):
            if d.get("deviceTypeIdentifier") == want and d.get("isAvailable", True):
                log("simulator:", d["name"], rt["name"])
                return d["udid"]
    for rt in reversed(runtimes):
        if any(t.get("identifier") == want for t in rt.get("supportedDeviceTypes", [])) or not rt.get("supportedDeviceTypes"):
            r = subprocess.run(["xcrun", "simctl", "create", "RH iPhone 14 Pro", want, rt["identifier"]], capture_output=True, text=True)
            if r.returncode == 0:
                log("simulator: iPhone 14 Pro (made)", rt["name"])
                return r.stdout.strip()
    # any iPhone
    for runtime, devs in data["devices"].items():
        if "iOS" in runtime:
            for d in devs:
                if d["name"].startswith("iPhone") and d.get("isAvailable", True):
                    log("simulator (no 14 Pro):", d["name"], runtime.split(".")[-1])
                    return d["udid"]
    raise SystemExit("no iPhone simulator available")


UDID = pick_device()
sh("xcrun", "simctl", "boot", UDID, check=False)
sh("xcrun", "simctl", "bootstatus", UDID, "-b")
sh("xcrun", "simctl", "install", UDID, APP)
env = dict(os.environ, SIMCTL_CHILD_REELHOUSE_MCP="1", SIMCTL_CHILD_REELHOUSE_MCP_PORT=str(PORT))
console = open(os.path.join(OUT, "console.txt"), "w")
proc = subprocess.Popen(["xcrun", "simctl", "launch", "--console-pty", "--terminate-running-process", UDID, BUNDLE],
                        stdout=console, stderr=subprocess.STDOUT, env=env)
data_dir = sh("xcrun", "simctl", "get_app_container", UDID, BUNDLE, "data").strip()
log("data container:", data_dir)


def alive():
    return proc.poll() is None


TOKEN = None

_id = 0


def rpc(method, params=None, timeout=60):
    global _id
    _id += 1
    body = json.dumps({"jsonrpc": "2.0", "id": _id, "method": method, "params": params or {}}).encode()
    req = urllib.request.Request(f"http://127.0.0.1:{PORT}/mcp", data=body, method="POST",
                                 headers={"Content-Type": "application/json", "Accept": "application/json",
                                          "Authorization": f"Bearer {TOKEN}"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read())


HUNG = []


def stack_dump(why):
    """The app froze: print where its main thread is stuck (simulator apps are plain Mac processes, so `sample` works)."""
    pid = sh("pgrep", "-f", "reelhouse-qt.app/reelhouse-qt", check=False).split()
    if not pid:
        log("stack dump: no pid")
        return
    out = sh("sample", pid[0], "3", check=False)
    save(f"hang-{len(HUNG)}.txt", out)
    log(f"=== main thread while frozen ({why}) ===")
    lines = out.splitlines()
    try:
        a = next(i for i, l in enumerate(lines) if "Thread_" in l and ("main-thread" in l or "DispatchQueue_1" in l))
    except StopIteration:
        a = 0
    for l in lines[a:a + 90]:
        log("  STACK", l[:220])



def _watchdog():
    """The whole test stalled (it once hung for an hour after the HTTP stream): say where the app was, then stop."""
    log("=== TEST TIMED OUT after 65 min ===")
    try:
        stack_dump("test timed out")
    except Exception as e:
        log("stack dump failed:", e)
    os._exit(3)


import threading as _threading
_wd = _threading.Timer(65 * 60, _watchdog)
_wd.daemon = True
_wd.start()


def tool(_tool, **args):
    t0 = time.time()
    try:
        r = rpc("tools/call", {"name": _tool, "arguments": args}, timeout=40)
    except Exception as e:
        what = f"{_tool} {json.dumps(args)[:120]}"
        log(f"TIMEOUT/ERROR after {time.time() - t0:.0f}s: {what}: {e}")
        if not HUNG:
            stack_dump(what)
        HUNG.append(what)
        # The simulator's software GPU compiles new shaders (first video frame, first lens) on the render thread and
        # can hold a frame for tens of seconds on a slow runner. If the app answers again within 90 s it was such a
        # stall: report it, but only a real freeze (no answer at all) fails the test.
        t1 = time.time()
        back = False
        while time.time() - t1 < 90 and alive():
            try:
                rpc("tools/call", {"name": "app_info", "arguments": {}}, timeout=15)
                back = True
                break
            except Exception:
                pass
        if back:
            log(f"STALL (recovered after {time.time() - t0:.0f}s): {what}")
        else:
            problems.append(f"app froze or dropped the call: {what}")
        return "ERROR " + str(e)
    dt = time.time() - t0
    if dt > 5:
        log(f"slow call ({dt:.1f}s): {_tool} {json.dumps(args)[:120]}")
    if "error" in r:
        return "ERROR " + json.dumps(r["error"])
    res = r.get("result", {})
    text = "\n".join(c.get("text", "") for c in res.get("content", []) if c.get("type") == "text")
    return ("ERROR " if res.get("isError") else "") + text


def save(name, text):
    with open(os.path.join(OUT, name), "w") as f:
        f.write(text)


def connect():
    global TOKEN
    t0 = time.time()
    while time.time() - t0 < 150 and alive():
        hits = glob.glob(os.path.join(data_dir, "**", "mcp-token.txt"), recursive=True)
        if hits:
            TOKEN = open(hits[0]).read().strip() or TOKEN
        if TOKEN:
            try:
                rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "ci", "version": "1"}}, 5)
                return True
            except Exception:
                pass
        time.sleep(1)
    return False


ok_server = connect()
if not ok_server and alive():
    log(f"no answer at start (token found: {bool(TOKEN)}); where the app is stuck:")
    stack_dump("startup")
    problems.append("the app did not answer within 2.5 min of the first launch (stack above)")
    # launch once more: was it a one-off on a cold simulator?
    proc.kill()
    sh("xcrun", "simctl", "terminate", UDID, BUNDLE, check=False)
    TOKEN = None
    for f in glob.glob(os.path.join(data_dir, "**", "mcp-token.txt"), recursive=True):
        os.remove(f)
    proc = subprocess.Popen(["xcrun", "simctl", "launch", "--console-pty", "--terminate-running-process", UDID, BUNDLE],
                            stdout=console, stderr=subprocess.STDOUT, env=env)
    ok_server = connect()
    log("second launch answered:", ok_server)

if not ok_server:
    problems.append("the app never answered on the test server (crash at start?)")
    log("app alive:", alive())
else:
    log("test server answered")
    # First frame: the simulator draws with a software GPU that JIT-compiles every shader on the main thread
    # (libGLVMPlugin/LLVM in the stack), which can hold it 40+ s once on a cold simulator. A real iPhone uses
    # Metal and does not do this. Give that one warm-up up to 2 min; a freeze after it still counts.
    t0 = time.time()
    first = None
    while time.time() - t0 < 120 and alive():
        try:
            r = rpc("tools/call", {"name": "app_info", "arguments": {}}, timeout=40)
            first = "\n".join(c.get("text", "") for c in r.get("result", {}).get("content", []) if c.get("type") == "text")
            break
        except Exception as e:
            log(f"warm-up: first frame not drawn yet after {time.time() - t0:.0f}s ({e})")
    log(f"warm-up done after {time.time() - t0:.0f}s")
    save("01-app_info.txt", first if first is not None else tool("app_info"))
    tool("wait", ms=4000)
    save("02-ui_tree-home.txt", tool("ui_tree"))
    for mode in ["video", "images", "text", "study"]:   # no Research (browser) mode on the iPhone (HP 2026-12-03)
        r = tool("run_command", command={"cmd": "set_mode", "mode": mode})
        tool("wait", ms=2500)
        save(f"03-mode-{mode}.txt", r + "\n\n" + tool("app_info") + "\n\n" + tool("ui_tree", max_items=150))
        log(f"mode {mode}:", r[:160].replace("\n", " "), "| alive:", alive())
        if not alive():
            problems.append(f"crashed opening mode {mode}")
            break
    for st in ["home", "library", "manga", "study", "learn", "prefs", "net", "torrents"]:
        if not alive():
            break
        r = tool("get_state", name=st, max_chars=4000)
        save(f"04-state-{st}.txt", r)
        log(f"state {st}: {len(r)} chars", "ERROR " + r[:200] if r.startswith("ERROR") else "")
        if r.startswith("ERROR"):
            problems.append(f"state {st}: {r[:200]}")
        if len(HUNG) > 2:
            break
    # the layout on the owner's phone size: every main screen, checked for texts over each other, without room, cut
    # by the edge or under the Dynamic Island / home indicator (layout_check in qt/src/mcpserver.cpp)
    if alive() and len(HUNG) <= 2:
        def ev(expr):
            return tool("qml_eval", expression=expr)
        def ev_json(expr):
            # qml_eval hands back a JSON string; a JSON.stringify result comes back quoted once more
            v = json.loads(ev(expr))
            return json.loads(v) if isinstance(v, str) else v
        try:
            geo = ev_json("JSON.stringify({w: win.width, h: win.height, sw: win.screen.width, sh: win.screen.height, safe: Platform.safeAreaInsets, themeSafe: Theme.safe})")
        except Exception as e:
            geo = {}
            log("geometry read failed:", e)
        if not isinstance(geo, dict):
            geo = {}
        log("window vs screen:", json.dumps(geo))
        if geo and (abs(geo.get("w", 0) - geo.get("sw", 0)) > 1 or abs(geo.get("h", 0) - geo.get("sh", 0)) > 1):
            problems.append(f"the app does not fill the screen: window {geo.get('w')}x{geo.get('h')}, screen {geo.get('sw')}x{geo.get('sh')}")
        # Liquid Glass: Apple's own tab bar and top buttons (NativeBars.qml) and the refraction shader (Glass.qml)
        try:
            ev("Core.cmd({cmd:'set_mode', mode:'video'}); win.tab = 'discover'")
            time.sleep(3)
            nb = ev_json("JSON.stringify({native: Platform.nativeBars, shader: Platform.liquidShader, on: nativeBars.on, "
                         "navVisible: bottomNav.visible, navOpacity: bottomNav.opacity, cap: bottomNav.capsuleRect(), "
                         "covers: nativeBars.covers(), overlay: (nativeBars.Overlay.overlay ? Array.prototype.map.call(nativeBars.Overlay.overlay.children, function(c) { return String(c) + ' ' + c.visible + ' ' + c.width + 'x' + c.height }) : []), "
                         "tab: nativeBars.lastTab.length > 5 ? JSON.parse(nativeBars.lastTab).visible : null, "
                         "buttons: nativeBars.lastButtons.length > 5 ? JSON.parse(nativeBars.lastButtons).map(function(b) { return b.id + ':' + b.visible }) : []})")
            log("liquid glass:", json.dumps(nb))
            if isinstance(nb, dict) and nb.get("on"):
                if nb.get("tab") is not True:
                    problems.append("the native tab bar is not shown on the start page")
                # Apple's own bar on this phone (measured with the Swift app's XCUITest): a 62 pt capsule 21 pt from the
                # left and 21 pt over the bottom, Search as a 62 pt circle 21 pt from the right
                try:
                    tb = ev_json("JSON.stringify(JSON.parse(nativeBars.lastTab))")
                    H = float((geo or {}).get("h") or 852)
                    log("tab bar frame:", {k: tb.get(k) for k in ("x", "y", "w", "h")}, "search:", tb.get("search"))
                    if abs(tb["x"] - 21) > 1 or abs(tb["h"] - 62) > 1 or abs(tb["y"] + tb["h"] - (H - 21)) > 1:
                        problems.append(f"tab bar not where Apple's is: x {tb['x']} y {tb['y']} h {tb['h']} (want x 21, h 62, bottom {H - 21})")
                    s2 = tb.get("search") or {}
                    if not s2 or abs(s2.get("x", 0) + s2.get("w", 0) - (float((geo or {}).get("w") or 393) - 21)) > 1:
                        problems.append(f"search circle not where Apple's is: {s2}")
                except Exception as e:
                    log("tab bar frame read failed:", e)
                ev("win.tab = 'discover'; Platform.nativeTab('library')")
                time.sleep(1)
                landed = ev_json("JSON.stringify(win.tab)")
                log("native tab bar tap -> library:", landed)
                if landed != "library":
                    problems.append(f"a tap on the native tab bar did not switch the page (tab is {landed})")
                ev("win.tab = 'discover'")
        except Exception as e:
            log("liquid glass read failed:", e)
        # HP (2026-12-03): no Research mode on the iPhone: asking for it lands back on Video
        try:
            ev("Core.cmd({cmd:'set_mode', mode:'research'})")
            time.sleep(2)
            m = ev_json("JSON.stringify(Core.manga.mode || 'video')")
            log("research mode asked -> mode:", m)
            if m != "video":
                problems.append(f"the Research mode still opens on the iPhone (mode {m})")
        except Exception as e:
            log("research check failed:", e)
        safe = (geo or {}).get("safe") or {}
        st, sb = float(safe.get("top") or 0), float(safe.get("bottom") or 0)
        screens = [("video", "Core.cmd({cmd:'set_mode', mode:'video'}); win.tab = 'discover'"),
                   ("video library", "win.tab = 'library'"), ("video calendar", "win.tab = 'calendar'"),
                   ("video search", "win.tab = 'search'"), ("video discover", "win.tab = 'discover'"),
                   ("images", "Core.cmd({cmd:'set_mode', mode:'images'})"), ("images explore", "win.modeTab('explore')"),
                   ("images history", "win.modeTab('history')"), ("images library", "win.modeTab('library')"),
                   ("text", "Core.cmd({cmd:'set_mode', mode:'text'})"), ("text explore", "win.modeTab('explore')"),
                   ("text history", "win.modeTab('history')"), ("text library", "win.modeTab('library')"),
                   ("study", "Core.cmd({cmd:'set_mode', mode:'study'})"),
                   ("back to video", "Core.cmd({cmd:'set_mode', mode:'video'}); win.tab = 'discover'"),
                   # a detail page (HP 2026-12-03: buttons over each other there): the first title of Discover
                   ("detail", "var h = (Core.home.hero || []); var r = (Core.home.rows || []); for (var i = 0; i < r.length && h.length === 0; ++i) h = r[i].items || []; if (h.length) Core.cmd({cmd:'open_detail', item: h[0]})"),
                   ("detail back", "win.back()")]
        # every page of Preferences, as its own list names them
        screens.append(("prefs", "win.openPrefs('general')"))
        try:
            modes = ev_json("JSON.stringify(prefs.modes.map(function(m) { return {id: m.id, pages: prefs.pagesOf(m.id).map(function(p) { return p.id }) } }))")
        except Exception as e:
            modes = []
            log("prefs pages unknown:", e)
        for m in modes:
            for pg in m.get("pages", []):
                screens.append((f"prefs {m['id']}/{pg}", f"prefs.go('{m['id']}', '{pg}')"))
        screens.append(("prefs closed", "prefs.close()"))
        # pictures of the main screens for the owner to look at (HP asked for them; they go in their own artifact)
        shots = os.path.join(OUT, "screens")
        os.makedirs(shots, exist_ok=True)
        sh("xcrun", "simctl", "status_bar", UDID, "override", "--time", "9:41", "--batteryLevel", "100", "--cellularBars", "4", check=False)
        shot_n = [0]
        def shot(label):
            shot_n[0] += 1
            sh("xcrun", "simctl", "io", UDID, "screenshot", "--type=png",
               os.path.join(shots, f"{shot_n[0]:02d}-{label.replace(' ', '-').replace('/', '-')}.png"), check=False)
        want_shot = {"detail", "video discover", "video library", "video calendar", "video search", "images", "images explore",
                     "text", "text explore", "study", "prefs"}
        faults = 0
        for label, expr in screens:
            r = ev(expr)
            tool("wait", ms=1800)
            if r.startswith("ERROR"):
                log(f"layout {label}: could not open ({r[:160]})")
                continue
            try:
                extra = ev_json("JSON.stringify((nativeBars.lastButtons.length > 5 ? JSON.parse(nativeBars.lastButtons).filter(function(b) { return b.visible }).map(function(b) { return {name: b.id, x: b.x, y: b.y, w: b.w, h: b.h} }) : [])"
                                ".concat(nativeBars.lastTab.length > 5 && JSON.parse(nativeBars.lastTab).visible ? [(function(t) { return {name: 'tab bar', x: t.x, y: t.y, w: t.w, h: t.h} })(JSON.parse(nativeBars.lastTab))] : []))")
                if not isinstance(extra, list):
                    extra = []
            except Exception:
                extra = []
            chk = tool("layout_check", safe_top=st, safe_bottom=sb, max=25, extra=extra)
            if label in want_shot or label.startswith("prefs app/"):
                shot(label)
            save(f"07-layout-{label.replace(' ', '-').replace('/', '-')}.txt", chk + "\n\n" + tool("ui_tree", max_items=300))
            lines = chk.splitlines()
            bad = [l for l in lines if l.split(":")[0] in ("OVERLAP (texts drawn over each other)", "NO ROOM (text with zero or tiny size)",
                                                       "OFF EDGE (text cut by the window edge)", "UNSAFE (text under the notch / home indicator band)",
                                                       "OVERFLOW (text wider than its box)", "WORD BROKEN (a word split over two lines)",
                                                       "CUT SHORT (a short label cut with …)", "TAP OVERLAP (buttons on top of each other)",
                                                       "COVERED (text or button under a panel, bar or native piece)")]
            log(f"layout {label}: {lines[0] if lines else chk[:100]}")
            for l in lines[1:]:
                log("   ", l[:230])
            if bad:
                faults += 1
                problems.append(f"layout faults on {label}: " + "; ".join(b for b in bad))
            if not alive():
                problems.append(f"crashed on layout screen {label}")
                break
        log(f"layout: {faults} screens with faults")

        def native_extra():
            try:
                x = ev_json("JSON.stringify((nativeBars.lastButtons.length > 5 ? JSON.parse(nativeBars.lastButtons).filter(function(b) { return b.visible }).map(function(b) { return {name: b.id, x: b.x, y: b.y, w: b.w, h: b.h} }) : [])"
                            ".concat(nativeBars.lastTab.length > 5 && JSON.parse(nativeBars.lastTab).visible ? [(function(t) { return {name: 'tab bar', x: t.x, y: t.y, w: t.w, h: t.h} })(JSON.parse(nativeBars.lastTab))] : []))")
                return x if isinstance(x, list) else []
            except Exception:
                return []

        def check_here(label, want_picture=False):
            # HP (2026-12-03): after turning, the window kept the other orientation's size ("o app está enorme")
            try:
                wg = ev_json("JSON.stringify({w: win.width, h: win.height, sw: win.screen.width, sh: win.screen.height})") or {}
                log(f"window {label}: {wg}")
                if wg and (abs(wg.get("w", 0) - wg.get("sw", 0)) > 1 or abs(wg.get("h", 0) - wg.get("sh", 0)) > 1):
                    problems.append(f"window not the screen's size on {label}: {wg}")
            except Exception as e:
                log("window size read failed:", e)
            try:
                log(f"sizes {label}:", ev("JSON.stringify({body: [body.width, body.height], host: [host.width, host.height], depth: win.modeDepth, top: win.top})"))
            except Exception:
                pass
            g = ev_json("JSON.stringify(Theme.safe)") or {}
            chk = tool("layout_check", safe_top=float((g or {}).get("top") or 0), safe_bottom=float((g or {}).get("bottom") or 0), max=25, extra=native_extra())
            save(f"08-{label.replace(' ', '-').replace('/', '-')}.txt", chk + "\n\n" + tool("ui_tree", max_items=300))
            if want_picture:
                shot(label)
            lines = chk.splitlines()
            log(f"check {label}: {lines[0] if lines else chk[:100]}")
            for l in lines[1:]:
                log("   ", l[:230])
            bad = [l for l in lines if l.startswith(("OVERLAP", "TAP OVERLAP", "COVERED", "UNSAFE", "OFF EDGE", "CUT SHORT", "WORD BROKEN"))]
            if bad:
                # the items of the screen, to see where the faulty ones sit (the artifact cannot always be read)
                for l in tool("ui_tree", max_items=90).splitlines()[:90]:
                    log("    tree:", l[:200])
                problems.append(f"layout faults on {label}: " + "; ".join(bad))

        # HP (2026-12-03): the reader's sheets (Translation...) opened under the header. A chapter from the built-in
        # source, then every tool of the round button at the bottom right, each sheet checked for anything over it.
        try:
            ev("Core.cmd({cmd:'set_mode', mode:'images'})"); tool("wait", ms=1500)
            ev("Core.cmd({cmd:'manga_browse', what:'popular'})")
            first = None
            for _ in range(20):
                time.sleep(1)
                first = ev_json("JSON.stringify(((Core.manga.list || {}).items || [])[0] || null)")
                if first:
                    break
            if first:
                ev("Core.cmd({cmd:'manga_open', series: Core.manga.list.items[0]})")
                ch = None
                for _ in range(20):
                    time.sleep(1)
                    ch = ev_json("JSON.stringify(((Core.manga.view || {}).chapters || []).length ? Core.manga.view.chapters[Core.manga.view.chapters.length - 1].id : null)")
                    if ch:
                        break
                if ch:
                    ev(f"Core.cmd({{cmd:'manga_read', id: {json.dumps(ch)}}})")
                    for _ in range(25):
                        time.sleep(1)
                        if ev_json("JSON.stringify(!!win.readerItem && (Core.manga.reader || {}).pages && Core.manga.reader.pages.length > 0)") is True:
                            break
                    time.sleep(2)
                    check_here("reader", True)
                    tools = ev_json("JSON.stringify(win.readerItem ? win.readerItem.toolItems().map(function(t) { return t.id }) : [])") or []
                    log("reader tools:", tools)
                    for t in tools:
                        if t in ("lock", "card"):
                            continue
                        ev(f"win.readerItem.runTool('{t}'); 'ok'"); tool("wait", ms=1200)
                        check_here(f"reader sheet {t}", True)
                        ev("win.readerItem.closeSheets(); 'ok'"); tool("wait", ms=800)
                    ev("win.readerItem.barsOn = true; 'ok'"); tool("wait", ms=800)
                    check_here("reader controls", True)
                    # turning the phone in the reader (HP: the app closed when turned)
                    ev("Platform.videoLandscape(true); 'ok'"); tool("wait", ms=3000)
                    if not alive():
                        problems.append("crashed turning the phone in the reader")
                    else:
                        check_here("reader landscape", True)
                        ev("Platform.videoLandscape(false); 'ok'"); tool("wait", ms=3000)
                        if not alive():
                            problems.append("crashed turning the phone back in the reader")
                    if alive():
                        ev("Core.cmd({cmd:'manga_close_reader'})"); tool("wait", ms=1200)
                        ev("Core.cmd({cmd:'manga_close'})"); tool("wait", ms=800)
                else:
                    log("reader test skipped: no chapters came")
                    ev("Core.cmd({cmd:'manga_close'})"); tool("wait", ms=800)
            else:
                log("reader test skipped: the built-in source gave nothing (network?)")
        except Exception as e:
            log("reader test failed:", e)

        # HP (2026-12-03): turning the phone closed the app. Each main screen in landscape and back, checked.
        if alive():
            for label, expr in [("video discover", "Core.cmd({cmd:'set_mode', mode:'video'}); win.tab = 'discover'"),
                                ("video library", "win.tab = 'library'"),
                                ("detail", "var h = (Core.home.hero || []); var r = (Core.home.rows || []); for (var i = 0; i < r.length && h.length === 0; ++i) h = r[i].items || []; if (h.length) Core.cmd({cmd:'open_detail', item: h[0]})"),
                                ("images", "win.back(); Core.cmd({cmd:'set_mode', mode:'images'})"),
                                ("text", "Core.cmd({cmd:'set_mode', mode:'text'})"),
                                ("prefs", "Core.cmd({cmd:'set_mode', mode:'video'}); win.openPrefs('general')")]:
                ev(expr); tool("wait", ms=1500)
                ev("Platform.videoLandscape(true); 'ok'"); tool("wait", ms=3000)
                if not alive():
                    problems.append(f"crashed turning the phone on {label}")
                    log(f"rotate {label}: app DIED")
                    break
                check_here(f"landscape {label}", label in ("video discover", "detail"))
                ev("Platform.videoLandscape(false); 'ok'"); tool("wait", ms=3000)
                if not alive():
                    problems.append(f"crashed turning the phone back on {label}")
                    log(f"rotate back {label}: app DIED")
                    break
                log(f"rotate {label}: ok")
            if alive():
                ev("prefs.close(); 'ok'")
        # the menus: More over the tab bar, the Catalog in the header
        for what in ("more", "catalog"):
            ev("Core.cmd({cmd:'set_mode', mode:'video'}); win.tab = 'discover'"); tool("wait", ms=1200)
            r = ev(f"win.testOpen('{what}'); 'ok'"); tool("wait", ms=1200)
            log(f"menu {what}:", r[:120])
            shot(f"menu {what}")
            ev("for (var i = 0; i < Overlay.overlay.children.length; ++i) { var c = Overlay.overlay.children[i]; if (c.close) c.close() } 'ok'")
            tool("wait", ms=600)
        # the back button at the top left goes to the screen seen before, like a browser
        ev("win.tab = 'discover'"); tool("wait", ms=500)
        ev("win.tab = 'calendar'"); tool("wait", ms=500)
        ev("win.tab = 'library'"); tool("wait", ms=500)
        b1 = ev("win.navBack(); win.tab"); tool("wait", ms=900)
        b2 = ev("win.navBack(); win.tab"); tool("wait", ms=900)
        log("back like a browser: library ->", b1, "->", b2)
        if "calendar" not in b1 or "discover" not in b2:
            problems.append(f"back did not return to the screens seen before (got {b1}, {b2})")

    # the video: an mpv test pattern made inside the app (no file needed), then a public sample over HTTP
    if alive() and len(HUNG) <= 2:
        tool("run_command", command={"cmd": "set_mode", "mode": "video"})
        played = False
        sources = []
        # a local H.264 file made on the runner (MPVKit's FFmpeg has no lavfi test sources)
        local = os.path.join(data_dir, "Documents", "ci-sample.mp4")
        os.makedirs(os.path.dirname(local), exist_ok=True)
        if subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=25:duration=40",
                           "-f", "lavfi", "-i", "sine=frequency=440:duration=40", "-c:v", "libx264", "-pix_fmt", "yuv420p",
                           "-c:a", "aac", "-shortest", local], capture_output=True).returncode == 0:
            sources.append(("local mp4", local))
        else:
            log("ffmpeg not on the runner, skipping the local file")
        # a public sample over HTTPS: the first that answers from the runner (sample hosts move files and block bots)
        import urllib.request
        for cand in ["https://www.w3schools.com/html/mov_bbb.mp4",
                     "https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/360/Big_Buck_Bunny_360_10s_1MB.mp4",
                     "https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/BigBuckBunny.mp4"]:
            try:
                with urllib.request.urlopen(urllib.request.Request(cand, headers={"Range": "bytes=0-1023", "User-Agent": "Mozilla/5.0"}), timeout=15) as resp:
                    if resp.status in (200, 206):
                        sources.append(("HTTP sample", cand))
                        break
            except Exception as e:
                log("sample not reachable:", cand, e)
        else:
            log("no public sample answered; the HTTP stream is not tested")
        for title, url in sources:
            r = tool("run_command", command={"cmd": "play_url", "url": url, "title": title})
            log(f"play {title}:", r[:200].replace("\n", " "))
            best = 0.0
            first_at = None
            t_play = time.time()
            for i in range(45):
                time.sleep(1)
                if not alive():
                    problems.append(f"crashed playing {title}")
                    break
                st = tool("get_state", name="player", max_chars=60000)
                try:
                    js = json.loads(st)
                    pos = float(js.get("pos") or 0)
                    best = max(best, pos)
                    if pos > 0 and first_at is None:
                        first_at = round(time.time() - t_play)
                    if i % 5 == 0:
                        log(f"  t={i}s stage={js.get('stage')} pos={pos:.1f} error={js.get('error') or js.get('message') or ''}"[:220])
                except Exception:
                    if i % 5 == 0:
                        log("  player state:", st[:200].replace("\n", " "))
                if best >= 5:
                    break
            save(f"05-player-{'local' if url == local else 'http'}.txt", st + "\n\n" + tool("app_info") + "\n\n" + tool("read_log", lines=200, contains="player"))
            if best >= 5:
                log(f"video plays ({title}): position {best:.1f} s, first frame after {first_at if first_at is not None else '?'} s")
                played = True
                # the player's controls inside the safe area (HP 2026-12-03: the Dynamic Island hid the side buttons)
                if url == local and "check_here" in globals():
                    try:
                        tool("qml_eval", expression="playerItem.poke ? playerItem.poke() : 0; 'ok'")
                        time.sleep(1)
                        check_here("player", True)
                    except Exception as e:
                        log("player layout check failed:", e)
            else:
                log(f"video did NOT advance ({title}), best position {best:.1f} s")
                if url != local:
                    problems.append(f"the stream over HTTP did not play ({title})")
            # both: the file and the stream (a stream must start before it is all downloaded)
            tool("run_command", command={"cmd": "close_player"})
            tool("wait", ms=1500)
        if not played and alive():
            problems.append("no video advanced past 5 s")
        tool("run_command", command={"cmd": "close_player"})
        for _ in range(8):
            time.sleep(1)
            if not alive():
                problems.append("crashed when closing the player")
                log("app DIED after close_player")
                break
        log("after close_player, alive:", alive())
    if alive() and len(HUNG) <= 2:
        full = tool("read_log", lines=3000)
        save("06-log-tail.txt", full)
        # print the suspicious lines here too (the artifact is not always at hand)
        seen, bad = set(), []
        for line in full.splitlines():
            low = line.lower()
            if any(k in low for k in ("error", "warning", "typeerror", "referenceerror", "failed", "cannot", "could not", "panic")):
                key = line[line.find("]") + 1:][:160] if "]" in line else line[:160]
                if key not in seen:
                    seen.add(key)
                    bad.append(line[:300])
        log(f"log: {len(full.splitlines())} lines, {len(bad)} distinct error/warning lines")
        for line in bad[:120]:
            log("  LOG", line)

# the app's own log files and any crash report
for f in glob.glob(os.path.join(data_dir, "**", "*.log"), recursive=True) + glob.glob(os.path.join(data_dir, "**", "crash.txt"), recursive=True):
    try:
        save("file-" + os.path.basename(f), open(f, errors="replace").read()[-400000:])
    except Exception:
        pass
if not alive():
    time.sleep(20)  # the crash reporter takes a moment
    for f in glob.glob(os.path.join(data_dir, "**", "*.log"), recursive=True):
        tail = open(f, errors="replace").read().splitlines()[-40:]
        log(f"app log {os.path.basename(f)}, last {len(tail)} lines:")
        for l in tail:
            log("  APPLOG", l[:240])
if not alive():
    recent = [os.path.basename(f) for f in glob.glob(os.path.expanduser("~/Library/Logs/DiagnosticReports/*")) if os.path.getmtime(f) >= START]
    log("crash reports written during the test:", recent or "none")
    r = subprocess.run(["xcrun", "simctl", "spawn", UDID, "log", "show", "--last", "4m", "--style", "compact",
                        "--predicate", 'process == "reelhouse-qt" AND (messageType == error OR messageType == fault)'],
                       capture_output=True, text=True)
    for l in (r.stdout or "").splitlines()[-40:]:
        log("  SYSLOG", l[:240])
for f in glob.glob(os.path.expanduser("~/Library/Logs/DiagnosticReports/*.ips")):
    if os.path.getmtime(f) < START or "reelhouse" not in os.path.basename(f).lower():
        continue
    problems.append("crash report: " + os.path.basename(f))
    raw = open(f, errors="replace").read()
    save("crash-" + os.path.basename(f), raw)
    try:
        body = json.loads(raw[raw.index("\n") + 1:])
        imgs = body.get("usedImages", [])
        log("CRASH", json.dumps(body.get("exception", {}))[:300], json.dumps(body.get("termination", {}))[:300])
        for th in body.get("threads", []):
            if th.get("triggered"):
                for fr in th.get("frames", [])[:45]:
                    im = imgs[fr["imageIndex"]].get("name", "?") if fr.get("imageIndex", -1) < len(imgs) else "?"
                    log("  FRAME", im, fr.get("symbol", hex(fr.get("imageOffset", 0))), fr.get("sourceFile", ""), fr.get("sourceLine", ""))
    except Exception as e:
        log("crash report parse failed:", e, raw[:1500])

# what the app printed (Qt/QML warnings land here too)
try:
    console.flush()
    con = open(os.path.join(OUT, "console.txt"), errors="replace").read().splitlines()
    for l in con:
        if "tab bar glass corners" in l:
            log("native glass:", l.strip()[:200])
    log(f"console: {len(con)} lines; last 60:")
    for l in con[-60:]:
        log("  CON", l[:240])
except Exception as e:
    log("console read failed:", e)
log("app alive at the end:", alive())
if alive():
    sh("xcrun", "simctl", "terminate", UDID, BUNDLE, check=False)
log("PROBLEMS:" if problems else "no problems found", *(["\n - " + p for p in problems]))
save("00-report.txt", "\n".join(report))
sys.exit(1 if problems else 0)
