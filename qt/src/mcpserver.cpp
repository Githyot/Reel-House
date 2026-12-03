#include "mcpserver.h"

#include <QBuffer>
#include <QClipboard>
#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QFileInfo>
#include <QFont>
#include <QFontMetricsF>
#include <QGuiApplication>
#include <QHostAddress>
#include <QImage>
#include <QJSValue>
#include <QJsonDocument>
#include <QKeySequence>
#include <QMetaMethod>
#include <QMouseEvent>
#include <QPointingDevice>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQmlExpression>
#include <QQuickItem>
#include <QQuickWindow>
#include <QRandomGenerator>
#include <QRegularExpression>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTimer>
#include <QUrl>
#include <QUuid>
#include <QSysInfo>
#include <algorithm>
#include <QWheelEvent>
#include <QWindow>
#ifdef REELHOUSE_QPA
// The same path real input takes (what Qt's own QTest uses): QML Shortcuts, double clicks and hover all work.
#include <qpa/qwindowsysteminterface.h>
#endif

static const char *kProtocol = "2025-06-18";
static const int kMaxBody = 8 * 1024 * 1024;

static QJsonObject textContent(const QString &t) { return {{"type", "text"}, {"text", t}}; }
static QJsonObject toolResult(const QString &t, bool error = false) {
    return {{"content", QJsonArray{textContent(t)}}, {"isError", error}};
}
static QString compact(const QJsonValue &v) {
    if (v.isObject()) return QString::fromUtf8(QJsonDocument(v.toObject()).toJson(QJsonDocument::Indented));
    if (v.isArray()) return QString::fromUtf8(QJsonDocument(v.toArray()).toJson(QJsonDocument::Indented));
    return QJsonDocument(QJsonArray{v}).toJson(QJsonDocument::Compact).mid(1).chopped(1);
}
static QString cut(QString s, int max) {
    if (max > 0 && s.size() > max) s = s.left(max) + QStringLiteral("\n… (cut at %1 of %2 characters; ask with a larger max_chars or a path)").arg(max).arg(s.size());
    return s;
}

// A QVariant from QML as JSON (QObjects named by their type, nested lists and maps followed a few levels).
static QJsonValue toJson(const QVariant &v0, int depth = 0) {
    QVariant v = v0;
    if (v.metaType() == QMetaType::fromType<QJSValue>()) v = v.value<QJSValue>().toVariant();
    if (!v.isValid() || v.isNull()) return QJsonValue::Null;
    if (depth > 6) return QStringLiteral("…");
    if (QObject *o = v.value<QObject *>()) {
        QJsonObject r{{"object", QString::fromLatin1(o->metaObject()->className())}};
        if (!o->objectName().isEmpty()) r["objectName"] = o->objectName();
        return r;
    }
    switch (v.metaType().id()) {
    case QMetaType::QVariantMap: {
        QJsonObject r;
        const QVariantMap m = v.toMap();
        for (auto it = m.begin(); it != m.end(); ++it) r[it.key()] = toJson(it.value(), depth + 1);
        return r;
    }
    case QMetaType::QVariantList:
    case QMetaType::QStringList: {
        QJsonArray r;
        for (const QVariant &x : v.toList()) r.append(toJson(x, depth + 1));
        return r;
    }
    case QMetaType::QUrl: return v.toUrl().toString();
    case QMetaType::QPointF: case QMetaType::QPoint: { const QPointF p = v.toPointF(); return QJsonObject{{"x", p.x()}, {"y", p.y()}}; }
    case QMetaType::QSizeF: case QMetaType::QSize: { const QSizeF s = v.toSizeF(); return QJsonObject{{"width", s.width()}, {"height", s.height()}}; }
    case QMetaType::QRectF: case QMetaType::QRect: { const QRectF r = v.toRectF(); return QJsonObject{{"x", r.x()}, {"y", r.y()}, {"width", r.width()}, {"height", r.height()}}; }
    case QMetaType::QColor: return v.toString();
    default: break;
    }
    const QJsonValue j = QJsonValue::fromVariant(v);
    if (j.isNull() && v.canConvert<QString>()) return v.toString();
    return j;
}

McpServer::McpServer(const QString &dataDir, const QString &logDir, QObject *parent)
    : QObject(parent), m_dataDir(dataDir), m_logDir(logDir) {
    m_forced = qEnvironmentVariable("REELHOUSE_MCP") == QLatin1String("1");
    if (const int p = qEnvironmentVariableIntValue("REELHOUSE_MCP_PORT"); p >= 1024 && p <= 65535) m_port = p;
    loadToken();
}

McpServer::~McpServer() { stop(); }

void McpServer::setEngine(QQmlEngine *engine) { m_engine = engine; }

bool McpServer::available() const {
#if defined(Q_OS_ANDROID) || defined(Q_OS_IOS)
    // phones: only for automated tests (the iOS simulator in CI starts the app with REELHOUSE_MCP=1)
    return m_forced;
#else
    return true;
#endif
}

bool McpServer::running() const { return m_server && m_server->isListening(); }
QString McpServer::url() const { return QStringLiteral("http://127.0.0.1:%1/mcp").arg(m_port); }

QString McpServer::claudeCommand() const {
    return QStringLiteral("claude mcp add --scope user --transport http reelhouse %1 --header \"Authorization: Bearer %2\"").arg(url(), m_token);
}

QString McpServer::clientJson() const {
    const QJsonObject server{{"type", "http"}, {"url", url()}, {"headers", QJsonObject{{"Authorization", "Bearer " + m_token}}}};
    return QString::fromUtf8(QJsonDocument(QJsonObject{{"mcpServers", QJsonObject{{"reelhouse", server}}}}).toJson(QJsonDocument::Indented));
}

void McpServer::loadToken() {
    QFile f(m_dataDir + "/mcp-token.txt");
    if (f.open(QIODevice::ReadOnly)) m_token = QString::fromUtf8(f.readAll()).trimmed();
    if (m_token.size() < 24) newToken();
}

void McpServer::newToken() {
    QByteArray raw(24, Qt::Uninitialized);
    QRandomGenerator::system()->fillRange(reinterpret_cast<quint32 *>(raw.data()), raw.size() / 4);
    m_token = QString::fromLatin1(raw.toBase64(QByteArray::Base64UrlEncoding | QByteArray::OmitTrailingEquals));
    QDir().mkpath(m_dataDir);
    QFile f(m_dataDir + "/mcp-token.txt");
    if (f.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        f.write(m_token.toUtf8());
        f.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
    }
    emit changed();
}

void McpServer::copy(const QString &text) {
    if (auto *c = QGuiApplication::clipboard()) c->setText(text);
}

void McpServer::configure(bool on, int port) {
    if (!available()) return;
    if (port < 1024 || port > 65535) port = 47615;
    if (const int p = qEnvironmentVariableIntValue("REELHOUSE_MCP_PORT"); m_forced && p >= 1024 && p <= 65535) port = p;
    const bool want = on || m_forced;
    if (want == m_want && port == m_port && (!want || running())) return;
    const bool restart = running() && port != m_port;
    m_want = want;
    m_port = port;
    if (!want || restart) stop();
    if (want && !running()) start();
    emit changed();
}

void McpServer::start() {
    m_error.clear();
    m_server = new QTcpServer(this);
    connect(m_server, &QTcpServer::newConnection, this, &McpServer::onConnection);
    // 127.0.0.1 only: other machines on the network never reach it
    if (!m_server->listen(QHostAddress::LocalHost, quint16(m_port))) {
        m_error = m_server->errorString();
        qWarning().noquote() << "[mcp] could not listen on 127.0.0.1:" + QString::number(m_port) + ":" << m_error;
        m_server->deleteLater();
        m_server = nullptr;
        return;
    }
    qInfo().noquote() << "[mcp] listening on" << url();
}

void McpServer::stop() {
    if (!m_server) return;
    for (QTcpSocket *s : m_buf.keys()) s->abort();
    m_buf.clear();
    m_server->close();
    m_server->deleteLater();
    m_server = nullptr;
    qInfo() << "[mcp] stopped";
}

void McpServer::onConnection() {
    while (QTcpSocket *s = m_server->nextPendingConnection()) {
        m_buf.insert(s, QByteArray());
        connect(s, &QTcpSocket::readyRead, this, [this, s] { onReadable(s); });
        connect(s, &QTcpSocket::disconnected, this, [this, s] { m_buf.remove(s); s->deleteLater(); });
    }
}

void McpServer::reply(QTcpSocket *s, int status, const QByteArray &body, const QByteArray &type, const QList<QPair<QByteArray, QByteArray>> &extra) {
    static const QHash<int, QByteArray> reasons{{200, "OK"}, {202, "Accepted"}, {400, "Bad Request"}, {401, "Unauthorized"}, {403, "Forbidden"},
                                                {404, "Not Found"}, {405, "Method Not Allowed"}, {413, "Payload Too Large"}};
    QByteArray h = "HTTP/1.1 " + QByteArray::number(status) + " " + reasons.value(status, "Error") + "\r\n";
    if (!body.isEmpty()) h += "Content-Type: " + type + "\r\n";
    h += "Content-Length: " + QByteArray::number(body.size()) + "\r\nCache-Control: no-store\r\nConnection: keep-alive\r\n";
    for (const auto &e : extra) h += e.first + ": " + e.second + "\r\n";
    s->write(h + "\r\n" + body);
}

void McpServer::onReadable(QTcpSocket *s) {
    QByteArray &buf = m_buf[s];
    buf += s->readAll();
    for (;;) {
        const int end = buf.indexOf("\r\n\r\n");
        if (end < 0) {
            if (buf.size() > 64 * 1024) { reply(s, 413, "{}"); s->disconnectFromHost(); }
            return;
        }
        const QList<QByteArray> lines = buf.left(end).split('\n');
        const QList<QByteArray> first = lines.value(0).trimmed().split(' ');
        const QByteArray method = first.value(0), target = first.value(1);
        QHash<QByteArray, QByteArray> hd;
        for (int i = 1; i < lines.size(); ++i) {
            const int c = lines[i].indexOf(':');
            if (c > 0) hd.insert(lines[i].left(c).trimmed().toLower(), lines[i].mid(c + 1).trimmed());
        }
        const int len = hd.value("content-length", "0").toInt();
        if (len < 0 || len > kMaxBody) { reply(s, 413, "{}"); s->disconnectFromHost(); return; }
        if (buf.size() < end + 4 + len) return;  // the body is still coming
        const QByteArray body = buf.mid(end + 4, len);
        buf.remove(0, end + 4 + len);

        const QUrl u(QString::fromLatin1("http://x") + QString::fromLatin1(target));
        // DNS rebinding: a web page could point some name at 127.0.0.1; only local names are accepted.
        static const QRegularExpression local(QStringLiteral("^(localhost|127\\.0\\.0\\.1|\\[::1\\])(:\\d+)?$"), QRegularExpression::CaseInsensitiveOption);
        const QString host = QString::fromLatin1(hd.value("host"));
        if (!host.isEmpty() && !local.match(host).hasMatch()) { reply(s, 403, R"({"error":"host not allowed"})"); continue; }
        if (hd.contains("origin")) {
            const QUrl o(QString::fromLatin1(hd.value("origin")));
            if (!local.match(o.host() == QLatin1String("::1") ? QStringLiteral("[::1]") : o.host()).hasMatch()) {
                reply(s, 403, R"({"error":"origin not allowed"})");
                continue;
            }
        }
        if (u.path() != QLatin1String("/mcp") && u.path() != QLatin1String("/")) { reply(s, 404, R"({"error":"use /mcp"})"); continue; }
        // the token: "Authorization: Bearer <token>" (or X-Reelhouse-Token)
        QByteArray given = hd.value("x-reelhouse-token");
        const QByteArray auth = hd.value("authorization");
        if (auth.toLower().startsWith("bearer ")) given = auth.mid(7).trimmed();
        const QByteArray want = m_token.toUtf8();
        unsigned diff = given.size() == want.size() ? 0u : 1u;
        for (int i = 0; i < want.size() && i < given.size(); ++i) diff |= unsigned(uchar(given[i]) ^ uchar(want[i]));
        if (diff != 0 || want.isEmpty()) {
            qWarning() << "[mcp] refused a request without the right token";
            reply(s, 401, R"J({"error":"missing or wrong token: see Preferences > General > Advanced > Testing by Claude (MCP)"})J", "application/json",
                  {{"WWW-Authenticate", "Bearer"}});
            continue;
        }
        if (method == "GET") { reply(s, 405, {}, {}, {{"Allow", "POST, DELETE"}}); continue; }  // no server-sent stream
        if (method == "DELETE") { reply(s, 200, {}); continue; }                                    // end of a session: nothing kept
        if (method != "POST") { reply(s, 405, {}, {}, {{"Allow", "POST, DELETE"}}); continue; }

        QJsonParseError pe{};
        const QJsonDocument doc = QJsonDocument::fromJson(body, &pe);
        if (pe.error != QJsonParseError::NoError) {
            const QJsonObject e{{"jsonrpc", "2.0"}, {"id", QJsonValue::Null}, {"error", QJsonObject{{"code", -32700}, {"message", "parse error: " + pe.errorString()}}}};
            reply(s, 400, QJsonDocument(e).toJson(QJsonDocument::Compact));
            continue;
        }
        const bool batch = doc.isArray();
        const QJsonArray msgs = batch ? doc.array() : QJsonArray{doc.object()};
        // the answers come back as each finishes (wait and screenshots may take a moment); the reply goes once all did
        struct Pending { int left; QJsonArray out; bool isInit = false; };
        auto *p = new Pending{int(msgs.size()), {}};
        QPointer<QTcpSocket> sp(s);
        auto finish = [this, p, sp, batch] {
            if (sp) {
                if (p->out.isEmpty()) reply(sp, 202, {});
                else {
                    QList<QPair<QByteArray, QByteArray>> extra;
                    if (p->isInit) extra.append({"Mcp-Session-Id", QUuid::createUuid().toString(QUuid::WithoutBraces).toLatin1()});
                    reply(sp, 200, batch ? QJsonDocument(p->out).toJson(QJsonDocument::Compact) : QJsonDocument(p->out.first().toObject()).toJson(QJsonDocument::Compact),
                          "application/json", extra);
                }
            }
            delete p;
        };
        if (msgs.isEmpty()) { finish(); continue; }
        for (const QJsonValue &m : msgs) {
            if (m.toObject().value("method").toString() == QLatin1String("initialize")) p->isInit = true;
            handleMessage(m.toObject(), [p, finish](QJsonObject r) {
                if (!r.isEmpty()) p->out.append(r);
                if (--p->left == 0) finish();
            });
        }
    }
}

void McpServer::handleMessage(const QJsonObject &msg, std::function<void(QJsonObject)> done) {
    const QString method = msg.value("method").toString();
    const bool isRequest = msg.contains("id");
    const QJsonValue id = msg.value("id");
    auto ok = [id](const QJsonObject &result) { return QJsonObject{{"jsonrpc", "2.0"}, {"id", id}, {"result", result}}; };
    auto fail = [id](int code, const QString &text) { return QJsonObject{{"jsonrpc", "2.0"}, {"id", id}, {"error", QJsonObject{{"code", code}, {"message", text}}}}; };
    if (!isRequest) { done({}); return; }  // notifications (initialized, cancelled) and answers need nothing back
    if (method == QLatin1String("initialize")) {
        const QString asked = msg.value("params").toObject().value("protocolVersion").toString();
        static const QStringList known{"2025-06-18", "2025-03-26", "2024-11-05"};
        qInfo().noquote() << "[mcp] client connected:" << msg.value("params").toObject().value("clientInfo").toObject().value("name").toString();
        done(ok({{"protocolVersion", known.contains(asked) ? asked : QString::fromLatin1(kProtocol)},
                 {"capabilities", QJsonObject{{"tools", QJsonObject{{"listChanged", false}}}}},
                 {"serverInfo", QJsonObject{{"name", "reelhouse"}, {"title", "Reelhouse"}, {"version", m_version}}},
                 {"instructions", "Reelhouse is a Qt 6/QML app with a Rust core, running on the owner's computer. Start with app_info, then ui_tree "
                                  "or screenshot to see the window. Pages talk to the core with Core.cmd({cmd: ...}); run_command sends the same. "
                                  "get_state reads the core's state (library, torrents, player, study...). read_log tails reelhouse-qt.log. "
                                  "Coordinates are window coordinates (those of ui_tree). Act as the owner's tester: do not delete their data."}}));
        return;
    }
    if (method == QLatin1String("ping")) { done(ok({})); return; }
    if (method == QLatin1String("tools/list")) { done(ok({{"tools", toolList()}})); return; }
    if (method == QLatin1String("resources/list")) { done(ok({{"resources", QJsonArray{}}})); return; }
    if (method == QLatin1String("prompts/list")) { done(ok({{"prompts", QJsonArray{}}})); return; }
    if (method == QLatin1String("tools/call")) {
        const QJsonObject params = msg.value("params").toObject();
        const QString name = params.value("name").toString();
        QElapsedTimer t;
        t.start();
        ++m_calls;
        m_lastCall = QDateTime::currentDateTime().toString(QStringLiteral("HH:mm:ss")) + " " + name;
        emit activity();
        callTool(name, params.value("arguments").toObject(), [done, ok, name, t](QJsonObject r) {
            qInfo().noquote() << "[mcp]" << name << (r.value("isError").toBool() ? "failed" : "ok") << "in" << t.elapsed() << "ms";
            done(ok(r));
        });
        return;
    }
    done(fail(-32601, "method not found: " + method));
}

// ---- tools ----

static QJsonObject prop(const char *type, const char *desc) { return {{"type", type}, {"description", desc}}; }
static QJsonObject tool(const char *name, const char *desc, const QJsonObject &props = {}, const QStringList &req = {}, bool readOnly = false) {
    QJsonObject schema{{"type", "object"}, {"properties", props}};
    if (!req.isEmpty()) schema["required"] = QJsonArray::fromStringList(req);
    return {{"name", name}, {"description", desc}, {"inputSchema", schema}, {"annotations", QJsonObject{{"readOnlyHint", readOnly}}}};
}

QJsonArray McpServer::toolList() const {
    const QJsonObject target{{"x", prop("number", "Window x (as in ui_tree)")}, {"y", prop("number", "Window y")},
                             {"index", prop("integer", "Number of an item in the last ui_tree")},
                             {"text", prop("string", "Visible text of the item (exact first, then contains; case-insensitive)")},
                             {"nth", prop("integer", "With text: which match, from 0 (default 0)")}};
    QJsonObject click = target;
    click["button"] = prop("string", "left (default), right or middle");
    click["double"] = prop("boolean", "Double click");
    QJsonObject scroll = target;
    scroll["dy"] = prop("number", "Wheel notches down (positive) or up (negative); default 3");
    scroll["dx"] = prop("number", "Wheel notches right/left");
    return {
        tool("app_info", "Version, platform, data and log folders, window size and what is on screen now (mode, tab, page stack, player, open dialogs).", {}, {}, true),
        tool("get_state", "Reads a state of the Rust core as JSON, as the pages see it. Names: home, search, library, detail, player, settings, prefs, "
                          "notices, genre, calendar, manga (also holds the mode and Text novels), study, learn, shared, studytime, pomodoro, xray, "
                          "tasks, dlpick, torrents, profiles, net, privacy, categories, kaiwa, kaiwa_live, kaiwa_status, ollama, voice, theme_video, "
                          "study_clip, browser.",
             {{"name", prop("string", "State name")}, {"path", prop("string", "Optional dot path inside it, e.g. general.ui_scale or list.0")},
              {"max_chars", prop("integer", "Cut the answer at this many characters (default 60000)")}}, {"name"}, true),
        tool("run_command", "Sends one command to the core, exactly like a page's Core.cmd({...}). Examples: {cmd:'set_mode', mode:'video'|'images'|'text'|'study'|'research'}, "
                            "{cmd:'set_setting', path:'general.ui_scale', value:120}, {cmd:'close_detail'}, {cmd:'close_player'}. Find others with grep 'Core.cmd' in qt/qml. "
                            "Returns {ok, error, ...}.",
             {{"command", QJsonObject{{"type", "object"}, {"description", "The command object, with its 'cmd' field"}}}}, {"command"}),
        tool("read_log", "The end of the app's log (debug/reelhouse-qt.log beside the program), optionally only lines containing a text. "
                         "Other files of that debug folder can be named (reelhouse-qt.old.log = the previous run, crash.txt...).",
             {{"lines", prop("integer", "How many lines from the end (default 150, max 3000)")}, {"contains", prop("string", "Only lines containing this (case-insensitive)")},
              {"file", prop("string", "A file of the debug folder (default reelhouse-qt.log); 'list' lists them")}}, {}, true),
        tool("screenshot", "A picture of the app window (PNG or JPEG). Only when the owner allows pictures.",
             {{"max_width", prop("integer", "Scale down to this width (default 1280)")}, {"format", prop("string", "jpeg (default, smaller) or png")}}, {}, true),
        tool("ui_tree", "The visible items of the window as an indented list: [index] Type \"text\" @x,y wxh and flags (click = can be clicked, input = text field, focus). "
                        "Items without text, name or action are skipped (their children stay). Use index or coordinates with ui_click.",
             {{"contains", prop("string", "Only items whose text or type contains this")}, {"max_items", prop("integer", "Default 400")},
              {"all", prop("boolean", "Also list plain items without text or action")}}, {}, true),
        tool("layout_check", "Looks for layout faults in what is on screen (no picture needed): texts drawn over each other, texts with no "
                             "room (zero size), texts running out of their box or off the window edge, cut names (elided), and texts under "
                             "the phone's safe area (notch / Dynamic Island, home indicator), short labels cut, words split over two lines, and "
                             "buttons on top of each other.",
             {{"safe_top", prop("number", "Height of the top unsafe band (default 0)")}, {"safe_bottom", prop("number", "Height of the bottom band (default 0)")},
              {"max", prop("integer", "Most faults listed per kind (default 40)")},
              {"extra", prop("array", "Native (UIKit) buttons drawn over the QML: [{name, x, y, w, h}] in window points")}}, {}, true),
        tool("ui_click", "Clicks in the window like the mouse (moves there first, so hover works). Target by index (last ui_tree), text, or x/y.", click),
        tool("ui_scroll", "Turns the mouse wheel over a point or item.", scroll),
        tool("ui_key", "Presses a key or shortcut in the window: Escape, Return, Tab, Backspace, Left, F11, Space, Ctrl+F, Alt+Left...",
             {{"key", prop("string", "Key name as Qt's QKeySequence writes it")}, {"repeat", prop("integer", "Times (default 1)")}}, {"key"}),
        tool("ui_type", "Types text into the focused field (click it first). Add enter:true to press Return after.",
             {{"text", prop("string", "Text to type")}, {"enter", prop("boolean", "Press Return at the end")}}, {"text"}),
        tool("qml_eval", "Runs a JavaScript expression in Main.qml's scope (ids such as win, prefs, playerItem; Core, Theme and Platform singletons) and "
                         "returns the value as JSON. E.g. win.tab, win.top, win.openPrefs('system'), Core.cmd({cmd:'set_mode', mode:'study'}).",
             {{"expression", prop("string", "The expression")}}, {"expression"}),
        tool("wait", "Waits a while (for a page, a download or an animation) and then answers.", {{"ms", prop("integer", "Milliseconds, 50 to 30000 (default 1000)")}}, {}, true),
    };
}

void McpServer::callTool(const QString &name, const QJsonObject &a, std::function<void(QJsonObject)> done) {
    if (name == QLatin1String("wait")) {
        const int ms = qBound(50, a.value("ms").toInt(1000), 30000);
        QTimer::singleShot(ms, this, [done, ms] { done(toolResult(QStringLiteral("waited %1 ms").arg(ms))); });
        return;
    }
    QJsonObject r;
    if (name == QLatin1String("app_info")) r = toolAppInfo();
    else if (name == QLatin1String("get_state")) r = toolState(a);
    else if (name == QLatin1String("run_command")) r = toolCommand(a);
    else if (name == QLatin1String("read_log")) r = toolLog(a);
    else if (name == QLatin1String("screenshot")) r = toolScreenshot(a);
    else if (name == QLatin1String("ui_tree")) r = toolTree(a);
    else if (name == QLatin1String("layout_check")) r = toolLayout(a);
    else if (name == QLatin1String("ui_click")) r = toolClick(a);
    else if (name == QLatin1String("ui_scroll")) r = toolScroll(a);
    else if (name == QLatin1String("ui_key")) r = toolKey(a);
    else if (name == QLatin1String("ui_type")) r = toolType(a);
    else if (name == QLatin1String("qml_eval")) r = toolEval(a);
    else r = toolResult("unknown tool: " + name, true);
    done(r);
}

QQuickWindow *McpServer::window() const {
    for (QWindow *w : QGuiApplication::topLevelWindows())
        if (auto *q = qobject_cast<QQuickWindow *>(w); q && q->isVisible() && q->objectName() != QLatin1String("rh-offscreen")) return q;
    for (QWindow *w : QGuiApplication::topLevelWindows())
        if (auto *q = qobject_cast<QQuickWindow *>(w)) return q;
    return nullptr;
}

QJsonObject McpServer::toolAppInfo() {
    QJsonObject r{{"app", "Reelhouse"}, {"version", m_version}, {"os", QSysInfo::prettyProductName()}, {"qt", QString::fromLatin1(qVersion())},
                  {"dataDir", m_dataDir}, {"logFile", m_logDir + "/reelhouse-qt.log"}, {"mcp", url()}};
    if (QQuickWindow *w = window()) {
        r["window"] = QJsonObject{{"width", w->width()}, {"height", w->height()}, {"visibility", int(w->visibility())},
                                  {"active", w->isActive()}, {"devicePixelRatio", w->devicePixelRatio()}, {"title", w->title()}};
        QJsonObject ui;
        for (const char *p : {"tab", "mtab", "top", "stack", "inPlayer", "inDetail", "images", "texts", "study", "research", "modeDepth", "searchOpen", "padMode", "uiScaleF"}) {
            const QVariant v = w->property(p);
            if (v.isValid()) ui[QString::fromLatin1(p)] = toJson(v);
        }
        if (m_state) ui["mode"] = m_state(QStringLiteral("manga")).value("mode").toString();
        r["ui"] = ui;
        QJsonArray popups;
        if (QQuickItem *root = w->contentItem()) {
            const QList<QQuickItem *> kids = root->childItems();
            for (QQuickItem *k : kids)
                if (QString::fromLatin1(k->metaObject()->className()).contains("Overlay"))
                    for (QQuickItem *p : k->childItems())
                        if (p->isVisible()) popups.append(QString::fromLatin1(p->metaObject()->className()).section("_QML", 0, 0));
        }
        r["openPopups"] = popups;
        if (QQuickItem *f = w->activeFocusItem()) r["focus"] = QString::fromLatin1(f->metaObject()->className()).section("_QML", 0, 0);
    } else {
        r["window"] = "no window";
    }
    return toolResult(compact(r));
}

QJsonObject McpServer::toolState(const QJsonObject &a) {
    if (!m_state) return toolResult("the core is not connected", true);
    const QString name = a.value("name").toString();
    QJsonValue v = QJsonObject::fromVariantMap(m_state(name));
    if (v.toObject().isEmpty()) return toolResult("empty or unknown state: " + name + " (see the tool description for the names)", true);
    const QString path = a.value("path").toString();
    if (!path.isEmpty())
        for (const QString &k : path.split('.', Qt::SkipEmptyParts)) {
            bool num = false;
            const int i = k.toInt(&num);
            if (num && v.isArray()) v = v.toArray().at(i);
            else if (v.isObject()) v = v.toObject().value(k);
            else { v = QJsonValue::Undefined; break; }
        }
    if (v.isUndefined()) return toolResult("nothing at " + path, true);
    return toolResult(cut(compact(v), a.value("max_chars").toInt(60000)));
}

QJsonObject McpServer::toolCommand(const QJsonObject &a) {
    if (!m_cmd) return toolResult("the core is not connected", true);
    const QJsonObject c = a.value("command").toObject();
    if (c.value("cmd").toString().isEmpty()) return toolResult("command needs a 'cmd' field", true);
    qInfo().noquote() << "[mcp] command" << QJsonDocument(c).toJson(QJsonDocument::Compact).left(300);
    const QVariantMap r = m_cmd(c.toVariantMap());
    return toolResult(cut(compact(QJsonObject::fromVariantMap(r)), 60000), r.value("ok", true).toBool() == false);
}

QJsonObject McpServer::toolLog(const QJsonObject &a) {
    QDir dir(m_logDir);
    QString file = a.value("file").toString("reelhouse-qt.log");
    if (file == QLatin1String("list")) {
        QStringList out;
        for (const QFileInfo &fi : dir.entryInfoList(QDir::Files, QDir::Time))
            out << QStringLiteral("%1  %2 KB  %3").arg(fi.fileName()).arg(fi.size() / 1024).arg(fi.lastModified().toString(Qt::ISODate));
        return toolResult(m_logDir + ":\n" + out.join('\n'));
    }
    file = QFileInfo(file).fileName();  // only files of the debug folder
    QFile f(dir.filePath(file));
    if (!f.open(QIODevice::ReadOnly)) return toolResult("cannot read " + f.fileName(), true);
    const qint64 size = f.size();
    const qint64 from = qMax<qint64>(0, size - 16 * 1024 * 1024);  // the last 16 MB at most
    f.seek(from);
    QStringList lines = QString::fromUtf8(f.readAll()).split('\n');
    if (from > 0 && !lines.isEmpty()) lines.removeFirst();
    const QString want = a.value("contains").toString();
    if (!want.isEmpty()) {
        QStringList keep;
        for (const QString &l : lines)
            if (l.contains(want, Qt::CaseInsensitive)) keep << l;
        lines = keep;
    }
    while (!lines.isEmpty() && lines.last().isEmpty()) lines.removeLast();
    const int n = qBound(1, a.value("lines").toInt(150), 3000);
    const int total = lines.size();
    if (lines.size() > n) lines = lines.mid(lines.size() - n);
    for (QString &l : lines)
        if (l.size() > 600) l = l.left(600) + "…";
    return toolResult(QStringLiteral("%1 (%2 of %3 lines)\n").arg(file).arg(lines.size()).arg(total) + lines.join('\n'));
}

QJsonObject McpServer::toolScreenshot(const QJsonObject &a) {
    QQuickWindow *w = window();
    if (!w) return toolResult("no window", true);
    QImage img = w->grabWindow();
    if (img.isNull()) return toolResult("the window could not be grabbed (minimized?)", true);
    const qreal dpr = img.devicePixelRatio();
    const int maxW = qBound(160, a.value("max_width").toInt(1280), 3840);
    if (img.width() > maxW) img = img.scaledToWidth(maxW, Qt::SmoothTransformation);
    const bool png = a.value("format").toString() == QLatin1String("png");
    QByteArray bytes;
    QBuffer buf(&bytes);
    buf.open(QIODevice::WriteOnly);
    img.save(&buf, png ? "PNG" : "JPEG", png ? -1 : 82);
    const double factor = double(w->width()) / img.width();
    const QString note = QStringLiteral("window %1x%2 (device pixel ratio %3); picture %4x%5: window x = picture x * %6")
                             .arg(w->width()).arg(w->height()).arg(dpr).arg(img.width()).arg(img.height()).arg(factor, 0, 'f', 3);
    return {{"content", QJsonArray{QJsonObject{{"type", "image"}, {"data", QString::fromLatin1(bytes.toBase64())}, {"mimeType", png ? "image/png" : "image/jpeg"}},
                                   textContent(note)}},
            {"isError", false}};
}

// What an item says: its text, title, label... (the first non-empty one)
static QString itemText(const QObject *o) {
    for (const char *p : {"text", "title", "label", "placeholderText", "tip", "toolTip", "tooltip", "iconName", "subtitle"}) {
        const QVariant v = o->property(p);
        if (v.metaType().id() == QMetaType::QString) {
            QString s = v.toString().simplified();
            if (!s.isEmpty()) return s.size() > 120 ? s.left(120) + "…" : s;
        }
    }
    return {};
}
static QString typeName(const QObject *o) {
    QString t = QString::fromLatin1(o->metaObject()->className()).section("_QML", 0, 0);
    if (t.startsWith(QLatin1String("QQuick"))) t = t.mid(6);
    return t;
}
static bool clickable(const QQuickItem *it) {
    const QMetaObject *m = it->metaObject();
    if (m->indexOfSignal("clicked()") >= 0 || m->indexOfSignal("activated()") >= 0 || m->indexOfSignal("toggled()") >= 0) return true;
    for (int i = m->methodOffset(); i < m->methodCount(); ++i) {
        const QMetaMethod mm = m->method(i);
        if (mm.methodType() == QMetaMethod::Signal && (mm.name() == "clicked" || mm.name() == "activated")) return true;
    }
    if (typeName(it) == QLatin1String("MouseArea")) return it->isEnabled();
    for (QObject *c : it->children())
        if (QString::fromLatin1(c->metaObject()->className()).contains(QLatin1String("TapHandler"))) return true;
    return false;
}
static bool editable(const QQuickItem *it) {
    const QString t = QString::fromLatin1(it->metaObject()->className());
    return t.contains(QLatin1String("TextInput")) || t.contains(QLatin1String("TextField")) || t.contains(QLatin1String("TextEdit")) || t.contains(QLatin1String("TextArea"));
}
static bool shown(const QQuickItem *it, const QRectF &win) {
    if (!it->isVisible() || it->opacity() <= 0.01) return false;
    const QRectF r = it->mapRectToScene(QRectF(0, 0, it->width(), it->height()));
    // zero-size items may still hold children (Columns without size): only skip when far outside
    return r.width() <= 0 || r.height() <= 0 || r.intersects(win);
}
// The first text found inside an item (for buttons that are only a MouseArea over a label).
static QString innerText(const QQuickItem *it, int depth = 0) {
    if (depth > 3) return {};
    for (QQuickItem *c : it->childItems()) {
        if (!c->isVisible()) continue;
        if (const QString t = itemText(c); !t.isEmpty()) return t;
        if (const QString t = innerText(c, depth + 1); !t.isEmpty()) return t;
    }
    return {};
}

QJsonObject McpServer::toolTree(const QJsonObject &a) {
    QQuickWindow *w = window();
    if (!w || !w->contentItem()) return toolResult("no window", true);
    const QString want = a.value("contains").toString();
    const int maxItems = qBound(20, a.value("max_items").toInt(400), 3000);
    const bool all = a.value("all").toBool();
    const QRectF winRect(0, 0, w->width(), w->height());
    m_lastTree.clear();
    QStringList out;
    int skipped = 0;
    std::function<void(QQuickItem *, int, const QString &)> walk = [&](QQuickItem *it, int depth, const QString &above) {
        if (!shown(it, winRect)) return;
        QString text = itemText(it);
        const bool click = clickable(it) && it->isEnabled();
        const bool input = editable(it);
        if (text.isEmpty() && click) {
            const QString in = innerText(it);
            if (!in.isEmpty()) text = "≈" + in;
            else if (it->parentItem() && typeName(it) == QLatin1String("MouseArea")) {
                // a MouseArea over a label: the parent's text, or a sibling's
                QString t = itemText(it->parentItem());
                if (t.isEmpty()) t = innerText(it->parentItem());
                if (!t.isEmpty()) text = "≈" + t;
            }
        }
        // the label inside a button repeats the button's text: listed once
        const bool repeat = !all && !click && !input && !text.isEmpty() && text == above;
        const bool interesting = !repeat && (all || !text.isEmpty() || click || input || !it->objectName().isEmpty());
        int next = depth;
        const QString passDown = text.isEmpty() ? above : text.startsWith(QStringLiteral("≈")) ? text.mid(1) : text;
        if (interesting) {
            const QString type = typeName(it);
            const bool match = want.isEmpty() || text.contains(want, Qt::CaseInsensitive) || type.contains(want, Qt::CaseInsensitive)
                               || it->objectName().contains(want, Qt::CaseInsensitive);
            if (match) {
                if (out.size() >= maxItems) { ++skipped; }
                else {
                    const QRectF r = it->mapRectToScene(QRectF(0, 0, it->width(), it->height()));
                    QString line = QString(want.isEmpty() ? depth * 2 : 0, ' ') + QStringLiteral("[%1] %2").arg(m_lastTree.size()).arg(type);
                    if (!it->objectName().isEmpty()) line += " #" + it->objectName();
                    if (!text.isEmpty()) line += " \"" + text + "\"";
                    line += QStringLiteral(" @%1,%2 %3x%4").arg(qRound(r.x())).arg(qRound(r.y())).arg(qRound(r.width())).arg(qRound(r.height()));
                    QStringList flags;
                    if (click) flags << "click";
                    if (input) flags << "input";
                    if (it->hasActiveFocus()) flags << "focus";
                    if (!it->isEnabled()) flags << "disabled";
                    const QVariant checked = it->property("checked");
                    if (checked.metaType().id() == QMetaType::Bool && it->property("checkable").toBool()) flags << (checked.toBool() ? "on" : "off");
                    if (!flags.isEmpty()) line += " (" + flags.join(',') + ")";
                    out << line;
                    m_lastTree.append(it);
                }
            }
            next = depth + 1;
        }
        // children drawn on top come last in the list, as the eye sees them
        QList<QQuickItem *> kids = it->childItems();
        std::stable_sort(kids.begin(), kids.end(), [](QQuickItem *x, QQuickItem *y) { return x->z() < y->z(); });
        for (QQuickItem *c : kids) walk(c, next, passDown);
    };
    walk(w->contentItem(), 0, QString());
    QString head = QStringLiteral("window %1x%2, %3 items").arg(w->width()).arg(w->height()).arg(out.size());
    if (skipped) head += QStringLiteral(" (%1 more not listed: narrow with contains or raise max_items)").arg(skipped);
    return toolResult(head + "\n" + out.join('\n'));
}

// layout_check: every visible text, where it is really painted (its glyphs, not its box), cut by the window and by
// the clipping items above it; then the pairs drawn over each other and the texts with no room.
QJsonObject McpServer::toolLayout(const QJsonObject &a) {
    QQuickWindow *w = window();
    if (!w || !w->contentItem()) return toolResult("no window", true);
    const QRectF winRect(0, 0, w->width(), w->height());
    const double safeTop = a.value("safe_top").toDouble(0), safeBottom = a.value("safe_bottom").toDouble(0);
    const int maxN = qBound(5, a.value("max").toInt(40), 500);
    struct T { QQuickItem *it; QString text; QRectF r; QRectF raw; int order; };
    QList<T> texts;
    struct C { QQuickItem *it; QRectF r; QString name; int order; };
    // what paints a solid surface (a panel, a bar, a picture, the glass): something drawn later over a text or a button
    // hides it (HP 2026-12-03: the reader's Translation sheet opened under the header, its title covered)
    struct S { QQuickItem *it; QRectF r; int order; };
    QList<S> surfaces;
    int order = 0;
    QList<C> controls;   // small things to tap (buttons, tap areas): two of them on top of each other is a fault
    QStringList zero, overflow, edge, elided, unsafeBand, broken, cutShort;
    int inScroll = 0;   // inside a Flickable: a text scrolled to the edge or under the home indicator is normal there
    std::function<void(QQuickItem *, QRectF, double)> walk = [&](QQuickItem *it, QRectF clipR, double op) {
        if (!it->isVisible()) return;
        op *= it->opacity();
        if (op <= 0.05) return;
        const QRectF box = it->mapRectToScene(QRectF(0, 0, it->width(), it->height()));
        if (it->clip()) clipR = clipR.intersected(box);
        if (clipR.isEmpty()) return;
        const int myOrder = ++order;
        if (it->width() >= 24 && it->height() >= 24) {
            bool solid = false;
            if (it->inherits("QQuickRectangle")) solid = it->property("color").value<QColor>().alphaF() * op >= 0.6;
            else if (it->inherits("QQuickImage") || it->inherits("QQuickShaderEffect")) solid = op >= 0.6;
            if (solid) {
                const QRectF r = box.intersected(clipR);
                if (r.width() >= 16 && r.height() >= 16) surfaces.append({it, r, myOrder});
            }
        }
        if (it->inherits("QQuickText") || it->inherits("QQuickTextInput") || it->inherits("QQuickTextEdit")) {
            const QString text = it->property("text").toString().simplified();
            if (!text.isEmpty()) {
                const double cw = it->property("contentWidth").toDouble(), ch = it->property("contentHeight").toDouble();
                const double bw = it->width(), bh = it->height();
                const int ha = it->property("horizontalAlignment").toInt(), va = it->property("verticalAlignment").toInt();
                const double pw = it->property("elide").toInt() != 0 || it->property("wrapMode").toInt() != 0 ? qMin(cw, bw) : cw;
                const double ph = qMin(ch, qMax(bh, ch));
                double x = 0, y = 0;
                if (ha & Qt::AlignRight) x = bw - pw; else if (ha & Qt::AlignHCenter) x = (bw - pw) / 2;
                if (va & Qt::AlignBottom) y = bh - ph; else if (va & Qt::AlignVCenter) y = (bh - ph) / 2;
                const QRectF raw = it->mapRectToScene(QRectF(x, y, pw, ph));
                const QRectF vis = raw.intersected(clipR);
                const QString name = "\"" + (text.size() > 50 ? text.left(50) + "…" : text) + "\" (" + typeName(it) + ")";
                auto at = [](const QRectF &r) { return QStringLiteral(" @%1,%2 %3x%4").arg(qRound(r.x())).arg(qRound(r.y())).arg(qRound(r.width())).arg(qRound(r.height())); };
                if (bw < 2 || bh < 2 || vis.width() < 3 || vis.height() < 3) {
                    // only when its box is wholly on screen: a text scrolled out of a list, or half under the edge of
                    // its scrolling area, is not a fault
                    if (clipR.contains(box) || bw < 2 || bh < 2) zero << name + at(box) + QStringLiteral(" box %1x%2").arg(bw, 0, 'f', 0).arg(bh, 0, 'f', 0);
                } else {
                    texts.append({it, text, vis, raw, myOrder});
                    if (it->property("truncated").toBool()) {
                        // a short label (a button, a tab, a heading) cut with … is a fault; a long title in a card may be cut
                        if (text.size() <= 24) cutShort << name + at(vis); else elided << name + at(vis);
                    }
                    // a word split over two lines ("Catalo / g"): the box is narrower than one of its words
                    if (it->inherits("QQuickText") && it->property("wrapMode").toInt() != 0 && it->property("lineCount").toInt() > 1) {
                        const QFontMetricsF fm(it->property("font").value<QFont>());
                        for (const QString &word : text.split(' ', Qt::SkipEmptyParts))
                            // a path or an address has no place to break: it may wrap anywhere
                            if (!word.contains('/') && !word.contains('\\') && word.size() <= 30 && fm.horizontalAdvance(word) > bw + 1) {
                                broken << name + at(vis) + QStringLiteral(" \"%1\" needs %2, has %3").arg(word).arg(qRound(fm.horizontalAdvance(word))).arg(qRound(bw));
                                break;
                            }
                    }
                    else if (cw > bw + 2 && it->property("elide").toInt() == 0 && it->property("wrapMode").toInt() == 0 && !it->clip())
                        overflow << name + at(raw) + QStringLiteral(" needs %1, has %2").arg(qRound(cw)).arg(qRound(bw));
                    if (!inScroll && (raw.left() < -1 || raw.right() > winRect.right() + 1)) {
                        if (raw.intersected(clipR).width() + 2 < raw.width()) edge << name + at(raw);
                    }
                    if (!inScroll && ((safeTop > 0 && vis.top() < safeTop - 1) || (safeBottom > 0 && vis.bottom() > winRect.bottom() - safeBottom + 1)))
                        unsafeBand << name + at(vis);
                }
            }
        }
        if ((it->inherits("QQuickAbstractButton") || it->inherits("QQuickMouseArea")) && it->isEnabled()
            && it->width() >= 8 && it->height() >= 8 && it->width() <= 220 && it->height() <= 120) {
            const QRectF r = box.intersected(clipR);
            if (r.width() >= 6 && r.height() >= 6) {
                // a name for the report: its text, or the first text inside it, or its type
                QString nm = it->property("text").toString().simplified();
                if (nm.isEmpty() && it->parentItem()) nm = it->parentItem()->property("text").toString().simplified();
                if (nm.isEmpty()) {
                    std::function<QString(QQuickItem *)> firstText = [&](QQuickItem *k) -> QString {
                        for (QQuickItem *c : k->childItems()) {
                            const QString t = c->property("text").toString().simplified();
                            if (!t.isEmpty()) return t;
                            const QString d = firstText(c);
                            if (!d.isEmpty()) return d;
                        }
                        return QString();
                    };
                    nm = firstText(it->parentItem() && it->inherits("QQuickMouseArea") ? it->parentItem() : it);
                }
                controls.append({it, r, (nm.isEmpty() ? typeName(it) : "\"" + nm.left(30) + "\""), myOrder});
            }
        }
        const bool scroller = it->inherits("QQuickFlickable");
        if (scroller) ++inScroll;
        QList<QQuickItem *> kids = it->childItems();
        // in the order they are painted: by z, then as declared
        std::stable_sort(kids.begin(), kids.end(), [](QQuickItem *x, QQuickItem *y) { return x->z() < y->z(); });
        for (QQuickItem *c : kids) walk(c, clipR, op);
        if (scroller) --inScroll;
    };
    // a dialog that fills the window (Preferences on a phone) hides the pages under it: only it is checked then
    // a dialog that fills the window (Preferences on a phone) hides the pages under it: only the Overlay is checked then.
    // The Overlay (dialogs, menus) is a child of contentItem (Qt 6) or a sibling of it.
    bool covered = false;
    QStringList coverNote;
    QQuickItem *overlay = nullptr;
    QList<QQuickItem *> places = w->contentItem()->childItems();
    if (QQuickItem *root = w->contentItem()->parentItem()) places += root->childItems();
    for (QQuickItem *k : places)
        if (QString::fromLatin1(k->metaObject()->className()).contains("Overlay")) { overlay = k; break; }
    if (overlay) {
        for (QQuickItem *p : overlay->childItems()) {
            if (!p->isVisible() || p->opacity() < 0.95) continue;
            if (!QString::fromLatin1(p->metaObject()->className()).contains("Popup")) continue;   // not the dimmed scrim
            const QRectF r = p->mapRectToScene(QRectF(0, 0, p->width(), p->height())).intersected(winRect);
            if (r.width() * r.height() >= winRect.width() * winRect.height() * 0.75) covered = true;
            coverNote << QStringLiteral("%1 %2x%3").arg(QString::fromLatin1(p->metaObject()->className())).arg(qRound(r.width())).arg(qRound(r.height()));
        }
    }
    if (covered) walk(overlay, winRect, 1.0);
    else {
        walk(w->contentItem(), winRect, 1.0);
        if (QQuickItem *root = w->contentItem()->parentItem())
            for (QQuickItem *k : root->childItems())
                if (k != w->contentItem()) walk(k, winRect, 1.0);
    }
    QStringList over;
    for (int i = 0; i < texts.size(); ++i)
        for (int j = i + 1; j < texts.size(); ++j) {
            const T &p = texts[i], &q = texts[j];
            if (p.it->isAncestorOf(q.it) || q.it->isAncestorOf(p.it)) continue;
            const QRectF x = p.r.intersected(q.r);
            if (x.isEmpty()) continue;
            const double small = qMin(p.r.width() * p.r.height(), q.r.width() * q.r.height());
            if (x.width() * x.height() < qMax(30.0, small * 0.2)) continue;
            if (p.text == q.text && qAbs(p.r.x() - q.r.x()) < 2 && qAbs(p.r.y() - q.r.y()) < 2) continue;  // a shadow / outline copy
            over << QStringLiteral("\"%1\" over \"%2\" at %3,%4 (%5x%6)").arg(p.text.left(40), q.text.left(40)).arg(qRound(x.x())).arg(qRound(x.y()))
                        .arg(qRound(x.width())).arg(qRound(x.height()));
        }
    // tap targets on top of each other (one hides the other, or a tap lands on the wrong one); also the native buttons
    // the caller passes (`extra`: [{name, x, y, w, h}], UIKit draws them over every QML item)
    QStringList tapOver;
    auto area = [](const QRectF &r) { return r.width() * r.height(); };
    auto related = [](QQuickItem *a, QQuickItem *b) {
        if (a->isAncestorOf(b) || b->isAncestorOf(a)) return true;
        // a tap area filling its own button, or two areas of one control
        QQuickItem *pa = a->parentItem(), *pb = b->parentItem();
        return pa && (pa == pb || pa == b || pb == a);
    };
    for (int i = 0; i < controls.size(); ++i)
        for (int j = i + 1; j < controls.size(); ++j) {
            const C &p = controls[i], &q = controls[j];
            if (related(p.it, q.it)) continue;
            const QRectF x = p.r.intersected(q.r);
            if (x.isEmpty()) continue;
            const double small = qMin(area(p.r), area(q.r));
            const bool twin = area(x) >= small * 0.97 && qAbs(area(p.r) - area(q.r)) < small * 0.05;   // the same target twice
            if (area(x) < small * 0.25 || twin) continue;
            tapOver << QStringLiteral("%1 over %2 at %3,%4 (%5x%6)").arg(p.name, q.name).arg(qRound(x.x())).arg(qRound(x.y()))
                           .arg(qRound(x.width())).arg(qRound(x.height()));
        }
    for (const QJsonValue &v : a.value("extra").toArray()) {
        const QVariantMap m = v.toObject().toVariantMap();
        const QRectF r(m.value("x").toDouble(), m.value("y").toDouble(), m.value("w").toDouble(), m.value("h").toDouble());
        if (r.width() < 2 || r.height() < 2) continue;
        for (const C &q : controls) {
            const QRectF x = r.intersected(q.r);
            if (x.isEmpty() || area(x) < qMin(area(r), area(q.r)) * 0.25) continue;
            tapOver << QStringLiteral("native %1 over %2 at %3,%4 (%5x%6)").arg(m.value("name").toString(), q.name).arg(qRound(x.x())).arg(qRound(x.y()))
                           .arg(qRound(x.width())).arg(qRound(x.height()));
        }
    }
    // COVERED: a text or a button with a solid surface painted after it on top (a bar over a sheet, a panel under the
    // header). Pieces of the same control (its background, its highlight) do not count: the two must meet only further
    // up than two levels over the text.
    QStringList coveredBy;
    auto near = [](QQuickItem *t, QQuickItem *s) {
        QQuickItem *p = t->parentItem();
        for (int i = 0; i < 2 && p; ++i, p = p->parentItem())
            if (p == s || p->isAncestorOf(s)) return true;
        return false;
    };
    auto label = [](QQuickItem *s) {
        QString n = s->objectName();
        QQuickItem *p = s;
        for (int i = 0; i < 4 && n.isEmpty() && p; ++i, p = p->parentItem()) {
            n = p->objectName();
            if (n.isEmpty()) { const QString t = typeName(p); if (!t.startsWith("Q")) n = t; }
        }
        return (n.isEmpty() ? typeName(s) : n) + "/" + typeName(s);
    };
    auto checkCover = [&](QQuickItem *it, const QRectF &r, int ord, const QString &name) {
        const double a = r.width() * r.height();
        if (a < 20) return;
        for (const S &s : surfaces) {
            if (s.order <= ord || s.it->isAncestorOf(it) || it->isAncestorOf(s.it) || near(it, s.it)) continue;
            const QRectF x = r.intersected(s.r);
            if (x.width() * x.height() < a * 0.4) continue;
            coveredBy << QStringLiteral("%1 under %2 at %3,%4 (%5x%6)").arg(name, label(s.it)).arg(qRound(x.x())).arg(qRound(x.y()))
                             .arg(qRound(x.width())).arg(qRound(x.height()));
            return;
        }
    };
    for (const T &t : texts) checkCover(t.it, t.r, t.order, "\"" + t.text.left(40) + "\"");
    for (const C &c : controls) checkCover(c.it, c.r, c.order, c.name);
    // the native (UIKit) pieces are over every QML item: a text under one is hidden too
    for (const QJsonValue &v : a.value("extra").toArray()) {
        const QVariantMap m = v.toObject().toVariantMap();
        const QRectF r(m.value("x").toDouble(), m.value("y").toDouble(), m.value("w").toDouble(), m.value("h").toDouble());
        if (r.width() < 2 || r.height() < 2) continue;
        for (const T &t : texts) {
            const QRectF x = r.intersected(t.r);
            if (x.isEmpty() || x.width() * x.height() < t.r.width() * t.r.height() * 0.4) continue;
            // the QML twin of a native button lies under it on purpose (NativeBars), drawn unseen
            coveredBy << QStringLiteral("\"%1\" under native %2 at %3,%4 (%5x%6)").arg(t.text.left(40), m.value("name").toString()).arg(qRound(x.x())).arg(qRound(x.y()))
                             .arg(qRound(x.width())).arg(qRound(x.height()));
        }
    }
    QStringList out;
    auto section = [&](const QString &title, const QStringList &l) {
        if (l.isEmpty()) return;
        out << QStringLiteral("%1: %2").arg(title).arg(l.size());
        for (int i = 0; i < l.size() && i < maxN; ++i) out << "  " + l[i];
    };
    section("OVERLAP (texts drawn over each other)", over);
    section("TAP OVERLAP (buttons on top of each other)", tapOver);
    section("COVERED (text or button under a panel, bar or native piece)", coveredBy);
    section("NO ROOM (text with zero or tiny size)", zero);
    section("OVERFLOW (text wider than its box)", overflow);
    section("OFF EDGE (text cut by the window edge)", edge);
    section("UNSAFE (text under the notch / home indicator band)", unsafeBand);
    section("WORD BROKEN (a word split over two lines)", broken);
    section("CUT SHORT (a short label cut with …)", cutShort);
    section("ELIDED (name cut with …)", elided);
    const QString head = QStringLiteral("window %1x%2, %3 texts checked, safe area top %4 bottom %5").arg(w->width()).arg(w->height()).arg(texts.size()).arg(safeTop).arg(safeBottom);
    const QString headFull = head + (coverNote.isEmpty() ? QString() : QStringLiteral("; dialogs: %1%2").arg(coverNote.join(", "), covered ? " (pages under it skipped)" : ""));
    return toolResult(headFull + "\n" + (out.isEmpty() ? QStringLiteral("no layout faults") : out.join('\n')));
}

QQuickItem *McpServer::findByText(const QString &text, int nth, QString *why) const {
    QQuickWindow *w = window();
    if (!w) { *why = "no window"; return nullptr; }
    const QRectF winRect(0, 0, w->width(), w->height());
    QList<QQuickItem *> exact, partial;
    std::function<void(QQuickItem *)> walk = [&](QQuickItem *it) {
        if (!shown(it, winRect)) return;
        const QString t = itemText(it);
        if (!t.isEmpty()) {
            if (t.compare(text, Qt::CaseInsensitive) == 0) exact << it;
            else if (t.contains(text, Qt::CaseInsensitive)) partial << it;
        }
        QList<QQuickItem *> kids = it->childItems();
        std::stable_sort(kids.begin(), kids.end(), [](QQuickItem *x, QQuickItem *y) { return x->z() > y->z(); });  // top first
        for (QQuickItem *c : kids) walk(c);
    };
    walk(w->contentItem());
    const QList<QQuickItem *> &pick = exact.isEmpty() ? partial : exact;
    if (nth < 0 || nth >= pick.size()) { *why = QStringLiteral("no visible item with the text \"%1\" (%2 found)").arg(text).arg(pick.size()); return nullptr; }
    return pick.at(nth);
}

bool McpServer::targetPoint(const QJsonObject &a, QPointF *p, QString *why) {
    QQuickItem *it = nullptr;
    if (a.contains("index")) {
        const int i = a.value("index").toInt(-1);
        if (i < 0 || i >= m_lastTree.size() || !m_lastTree.at(i)) { *why = "no item with that index (run ui_tree again)"; return false; }
        it = m_lastTree.at(i);
    } else if (a.contains("text")) {
        it = findByText(a.value("text").toString(), a.value("nth").toInt(0), why);
        if (!it) return false;
    } else if (a.contains("x") && a.contains("y")) {
        *p = QPointF(a.value("x").toDouble(), a.value("y").toDouble());
        return true;
    } else {
        *why = "give index, text or x and y";
        return false;
    }
    *p = it->mapToScene(QPointF(it->width() / 2, it->height() / 2));
    return true;
}

static void sendMouse(QQuickWindow *w, QEvent::Type type, QPointF pos, Qt::MouseButton button, Qt::MouseButtons buttons) {
#ifdef REELHOUSE_QPA
    QWindowSystemInterface::handleMouseEvent(w, pos, w->mapToGlobal(pos), buttons, button, type);
    QWindowSystemInterface::flushWindowSystemEvents();
#else
    QMouseEvent ev(type, pos, pos, w->mapToGlobal(pos), button, buttons, Qt::NoModifier);
    QCoreApplication::sendEvent(w, &ev);
#endif
}

QJsonObject McpServer::toolClick(const QJsonObject &a) {
    QQuickWindow *w = window();
    if (!w) return toolResult("no window", true);
    QPointF p;
    QString why;
    if (!targetPoint(a, &p, &why)) return toolResult(why, true);
    if (p.x() < 0 || p.y() < 0 || p.x() >= w->width() || p.y() >= w->height())
        return toolResult(QStringLiteral("the point %1,%2 is outside the window (%3x%4); scroll first").arg(p.x()).arg(p.y()).arg(w->width()).arg(w->height()), true);
    const QString b = a.value("button").toString("left");
    const Qt::MouseButton btn = b == QLatin1String("right") ? Qt::RightButton : b == QLatin1String("middle") ? Qt::MiddleButton : Qt::LeftButton;
    sendMouse(w, QEvent::MouseMove, p, Qt::NoButton, Qt::NoButton);
    const int times = a.value("double").toBool() ? 2 : 1;
    for (int i = 0; i < times; ++i) {
        sendMouse(w, QEvent::MouseButtonPress, p, btn, btn);
        sendMouse(w, QEvent::MouseButtonRelease, p, btn, Qt::NoButton);
    }
    QString under;
    if (QQuickItem *f = w->activeFocusItem()) under = " focus now on " + typeName(f);
    return toolResult(QStringLiteral("clicked at %1,%2.%3").arg(qRound(p.x())).arg(qRound(p.y())).arg(under));
}

QJsonObject McpServer::toolScroll(const QJsonObject &a) {
    QQuickWindow *w = window();
    if (!w) return toolResult("no window", true);
    QPointF p(w->width() / 2.0, w->height() / 2.0);
    QString why;
    if ((a.contains("index") || a.contains("text") || a.contains("x")) && !targetPoint(a, &p, &why)) return toolResult(why, true);
    const QPoint angle(-qRound(a.value("dx").toDouble(0) * 120), -qRound(a.value("dy").toDouble(a.contains("dx") ? 0 : 3) * 120));
    sendMouse(w, QEvent::MouseMove, p, Qt::NoButton, Qt::NoButton);
#ifdef REELHOUSE_QPA
    QWindowSystemInterface::handleWheelEvent(w, p, w->mapToGlobal(p), QPoint(), angle);
    QWindowSystemInterface::flushWindowSystemEvents();
#else
    QWheelEvent ev(p, w->mapToGlobal(p), QPoint(), angle, Qt::NoButton, Qt::NoModifier, Qt::NoScrollPhase, false);
    QCoreApplication::sendEvent(w, &ev);
#endif
    return toolResult(QStringLiteral("scrolled %1,%2 notches at %3,%4").arg(-angle.x() / 120).arg(-angle.y() / 120).arg(qRound(p.x())).arg(qRound(p.y())));
}

static void sendKey(QQuickWindow *w, QEvent::Type type, int key, Qt::KeyboardModifiers mods, const QString &text) {
#ifdef REELHOUSE_QPA
    QWindowSystemInterface::handleKeyEvent(w, type, key, mods, text);
    QWindowSystemInterface::flushWindowSystemEvents();
#else
    QKeyEvent ev(type, key, mods, text);
    QCoreApplication::sendEvent(w, &ev);
#endif
}

QJsonObject McpServer::toolKey(const QJsonObject &a) {
    QQuickWindow *w = window();
    if (!w) return toolResult("no window", true);
    const QKeySequence seq = QKeySequence::fromString(a.value("key").toString(), QKeySequence::PortableText);
    if (seq.isEmpty() || seq[0].key() == Qt::Key_unknown) return toolResult("unknown key: " + a.value("key").toString(), true);
    const QKeyCombination kc = seq[0];
    const int key = kc.key();
    const Qt::KeyboardModifiers mods = kc.keyboardModifiers();
    QString text;
    if (key == Qt::Key_Return || key == Qt::Key_Enter) text = "\r";
    else if (key == Qt::Key_Tab) text = "\t";
    else if (key == Qt::Key_Space) text = " ";
    else if (key == Qt::Key_Backspace) text = "\b";
    else if (key == Qt::Key_Escape) text = QString(QChar(27));
    else if (key >= 0x20 && key < 0x7f && !(mods & (Qt::ControlModifier | Qt::AltModifier | Qt::MetaModifier)))
        text = (mods & Qt::ShiftModifier) ? QString(QChar(key)) : QString(QChar(key)).toLower();
    const int times = qBound(1, a.value("repeat").toInt(1), 50);
    for (int i = 0; i < times; ++i) {
        sendKey(w, QEvent::KeyPress, key, mods, text);
        sendKey(w, QEvent::KeyRelease, key, mods, text);
    }
    QString focus = w->activeFocusItem() ? typeName(w->activeFocusItem()) : QStringLiteral("nothing");
    return toolResult(QStringLiteral("pressed %1%2; focus on %3").arg(seq.toString(QKeySequence::PortableText)).arg(times > 1 ? QStringLiteral(" x%1").arg(times) : QString()).arg(focus));
}

QJsonObject McpServer::toolType(const QJsonObject &a) {
    QQuickWindow *w = window();
    if (!w) return toolResult("no window", true);
    const QString text = a.value("text").toString();
    for (const QChar ch : text) {
        const int key = ch.isLetterOrNumber() && ch.unicode() < 0x80 ? ch.toUpper().unicode() : 0;
        sendKey(w, QEvent::KeyPress, key, Qt::NoModifier, QString(ch));
        sendKey(w, QEvent::KeyRelease, key, Qt::NoModifier, QString(ch));
    }
    if (a.value("enter").toBool()) {
        sendKey(w, QEvent::KeyPress, Qt::Key_Return, Qt::NoModifier, "\r");
        sendKey(w, QEvent::KeyRelease, Qt::Key_Return, Qt::NoModifier, "\r");
    }
    QString now;
    if (QQuickItem *f = w->activeFocusItem()) now = QStringLiteral(" %1 now holds: \"%2\"").arg(typeName(f), f->property("text").toString().left(200));
    else now = " (nothing has the focus: click a field first)";
    return toolResult(QStringLiteral("typed %1 characters.").arg(text.size()) + now);
}

QJsonObject McpServer::toolEval(const QJsonObject &a) {
    QQuickWindow *w = window();
    QQmlContext *ctx = w ? QQmlEngine::contextForObject(w) : nullptr;
    if (!ctx && m_engine) ctx = m_engine->rootContext();
    if (!ctx) return toolResult("no QML context", true);
    const QString src = a.value("expression").toString();
    qInfo().noquote() << "[mcp] eval" << src.left(300);
    QQmlExpression expr(ctx, w, src);
    bool undef = false;
    const QVariant v = expr.evaluate(&undef);
    if (expr.hasError()) return toolResult("error: " + expr.error().toString(), true);
    if (undef) return toolResult("undefined");
    return toolResult(cut(compact(toJson(v)), 60000));
}
