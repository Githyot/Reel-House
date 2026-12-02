#pragma once
#include <QObject>
#include <QHash>
#include <QJsonArray>
#include <QJsonObject>
#include <QPointer>
#include <QVariantMap>
#include <functional>

class QTcpServer;
class QTcpSocket;
class QQmlEngine;
class QQuickItem;
class QQuickWindow;

// A Model Context Protocol server inside the app, so Claude (Claude Code on the owner's PC, or any MCP client) can test
// Reelhouse directly: read the core's state and the log, send the same commands the pages send, look at the window,
// read the item tree, click, scroll, type and run a line of QML.
//
// Transport: MCP "Streamable HTTP" without streams (each POST /mcp answers with one JSON body), on 127.0.0.1 only.
// Every request needs the token (header "Authorization: Bearer <token>"), kept in <data>/mcp-token.txt; a browser page
// cannot reach it (Origin and Host are checked against DNS rebinding). Off by default: Preferences > General >
// Advanced > "Testing by Claude (MCP)" (general.mcp_server / general.mcp_port), or REELHOUSE_MCP=1 (REELHOUSE_MCP_PORT)
// for one run. Desktop only. Every call goes to the log as "[mcp] ...".
class McpServer : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool available READ available CONSTANT)
    Q_PROPERTY(bool running READ running NOTIFY changed)
    Q_PROPERTY(int port READ port NOTIFY changed)
    Q_PROPERTY(QString url READ url NOTIFY changed)
    Q_PROPERTY(QString token READ token NOTIFY changed)
    Q_PROPERTY(QString error READ error NOTIFY changed)
    // The line that adds this server to Claude Code on this computer.
    Q_PROPERTY(QString claudeCommand READ claudeCommand NOTIFY changed)
    // The JSON for clients configured by file (.mcp.json, Claude Desktop with mcp-remote...).
    Q_PROPERTY(QString clientJson READ clientJson NOTIFY changed)
    Q_PROPERTY(int calls READ calls NOTIFY activity)
    Q_PROPERTY(QString lastCall READ lastCall NOTIFY activity)
public:
    using CmdFn = std::function<QVariantMap(const QVariantMap &)>;
    using StateFn = std::function<QVariantMap(const QString &)>;
    McpServer(const QString &dataDir, const QString &logDir, QObject *parent = nullptr);
    ~McpServer() override;
    // The core (CoreBridge::cmd / CoreBridge::state) and the QML engine whose first window is tested.
    void setCore(CmdFn cmd, StateFn state) { m_cmd = std::move(cmd); m_state = std::move(state); }
    void setEngine(QQmlEngine *engine);
    void setVersion(const QString &v) { m_version = v; }
    // Turns the server on or off (the preference; REELHOUSE_MCP=1 keeps it on).
    void configure(bool on, int port);

    bool available() const;
    bool running() const;
    int port() const { return m_port; }
    QString url() const;
    QString token() const { return m_token; }
    QString error() const { return m_error; }
    QString claudeCommand() const;
    QString clientJson() const;
    int calls() const { return m_calls; }
    QString lastCall() const { return m_lastCall; }
    Q_INVOKABLE void newToken();
    Q_INVOKABLE void copy(const QString &text);

    // One JSON-RPC message (public for the self-test): `done` gets the answer, or an empty object for a notification.
    void handleMessage(const QJsonObject &msg, std::function<void(QJsonObject)> done);
signals:
    void changed();
    void activity();
private:
    void start();
    void stop();
    void onConnection();
    void onReadable(QTcpSocket *s);
    void reply(QTcpSocket *s, int status, const QByteArray &body, const QByteArray &type = "application/json", const QList<QPair<QByteArray, QByteArray>> &extra = {});
    void loadToken();
    QJsonArray toolList() const;
    void callTool(const QString &name, const QJsonObject &args, std::function<void(QJsonObject)> done);

    // tools
    QJsonObject toolAppInfo();
    QJsonObject toolState(const QJsonObject &a);
    QJsonObject toolCommand(const QJsonObject &a);
    QJsonObject toolLog(const QJsonObject &a);
    QJsonObject toolScreenshot(const QJsonObject &a);
    QJsonObject toolTree(const QJsonObject &a);
    QJsonObject toolLayout(const QJsonObject &a);
    QJsonObject toolClick(const QJsonObject &a);
    QJsonObject toolScroll(const QJsonObject &a);
    QJsonObject toolKey(const QJsonObject &a);
    QJsonObject toolType(const QJsonObject &a);
    QJsonObject toolEval(const QJsonObject &a);

    QQuickWindow *window() const;
    QQuickItem *findByText(const QString &text, int nth, QString *why) const;
    bool targetPoint(const QJsonObject &a, QPointF *p, QString *why);

    QTcpServer *m_server = nullptr;
    QHash<QTcpSocket *, QByteArray> m_buf;
    QString m_dataDir, m_logDir, m_token, m_error, m_lastCall, m_version;
    int m_port = 47615;
    bool m_want = false, m_forced = false;
    int m_calls = 0;
    CmdFn m_cmd;
    StateFn m_state;
    QPointer<QQmlEngine> m_engine;
    // the items numbered by the last ui_tree, for ui_click {index}
    QList<QPointer<QQuickItem>> m_lastTree;
};
