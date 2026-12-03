#include "platform.h"
#include <QGuiApplication>
#include <QInputDevice>
#include <QJsonDocument>
#include <QJsonObject>
#include <QScreen>
#include <QStandardPaths>
#include <QDebug>
#include <functional>

extern "C" {
#include "bridge.h"
}

#ifdef Q_OS_ANDROID
#include <QJniObject>
#include <QJniEnvironment>
#include <QtCore/qnativeinterface.h>
#endif

#ifdef Q_OS_IOS
// platform_ios.mm (Objective-C++): the safe area of the UIWindow and the idle timer.
QMarginsF reelhouseIosSafeArea();
void reelhouseIosKeepScreenOn(bool on);
void reelhouseIosLandscape(bool on);
// nativebars_ios.mm: the tab bar and the top buttons in UIKit's Liquid Glass
void reelhouseIosTabBar(const QVariantMap &spec, std::function<void(const QString &)> onTap);
void reelhouseIosButtons(const QVariantList &spec, std::function<void(const QString &)> onTap);
void reelhouseIosActionSheet(const QString &title, const QVariantList &items, std::function<void(int)> onPick);
#endif

Platform::Platform(QObject *parent) : QObject(parent) {
    // What the core can do here (helper programs, Chromium...), from qtbridge: platform::caps().
    if (char *j = rh_platform_caps()) {
        const QJsonDocument d = QJsonDocument::fromJson(QByteArray(j));
        rh_free_str(j);
        if (d.isObject()) m_caps = d.object().toVariantMap();
    }
    m_safeArea = {{"top", 0.0}, {"left", 0.0}, {"right", 0.0}, {"bottom", 0.0}};
#ifdef Q_OS_ANDROID
    // Android TV: the system says "leanback" and usually has no touch screen.
    {
        QJniObject activity = QNativeInterface::QAndroidApplication::context();
        if (activity.isValid()) {
            QJniObject pm = activity.callObjectMethod("getPackageManager", "()Landroid/content/pm/PackageManager;");
            QJniObject feature = QJniObject::fromString("android.software.leanback");
            if (pm.isValid()) m_tv = pm.callMethod<jboolean>("hasSystemFeature", "(Ljava/lang/String;)Z", feature.object<jstring>());
        }
    }
#endif
    detectTouch();
    m_safeTimer.setSingleShot(true);
    m_safeTimer.setInterval(50);
    connect(&m_safeTimer, &QTimer::timeout, this, &Platform::refreshSafeArea);
    qInfo() << "platform:" << os() << (isMobile() ? "mobile" : "desktop") << "touch" << m_touch << "tv" << m_tv << "caps" << m_caps;
}

QString Platform::os() const {
    if (isAndroid()) return QStringLiteral("android");
    if (isIOS()) return QStringLiteral("ios");
    if (isWindows()) return QStringLiteral("windows");
    if (isMac()) return QStringLiteral("macos");
    if (isLinux()) return QStringLiteral("linux");
    return QSysInfo::productType();
}

void Platform::detectTouch() {
    bool t = isMobile() && !m_tv;
    if (!t) {
        for (const QInputDevice *d : QInputDevice::devices())
            if (d->type() == QInputDevice::DeviceType::TouchScreen) { t = true; break; }
    }
    if (t != m_touch) { m_touch = t; emit touchChanged(); }
}

void Platform::attach(QWindow *w) {
    if (m_window == w) return;
    if (m_window) m_window->disconnect(this);
    m_window = w;
    if (!w) return;
    connect(w, &QWindow::widthChanged, &m_safeTimer, qOverload<>(&QTimer::start));
    connect(w, &QWindow::heightChanged, &m_safeTimer, qOverload<>(&QTimer::start));
    connect(w, &QWindow::screenChanged, &m_safeTimer, qOverload<>(&QTimer::start));
    connect(w, &QWindow::visibilityChanged, &m_safeTimer, qOverload<>(&QTimer::start));
    if (QScreen *s = w->screen()) connect(s, &QScreen::orientationChanged, &m_safeTimer, qOverload<>(&QTimer::start));
    refreshSafeArea();
}

void Platform::refreshSafeArea() {
    QVariantMap m = {{"top", 0.0}, {"left", 0.0}, {"right", 0.0}, {"bottom", 0.0}};
#if defined(Q_OS_IOS)
    const QMarginsF i = reelhouseIosSafeArea();
    m = {{"top", i.top()}, {"left", i.left()}, {"right", i.right()}, {"bottom", i.bottom()}};
#elif defined(Q_OS_ANDROID)
    // The insets of the decor view (status bar, navigation bar, cutout), in device pixels: API 28 names.
    QJniObject activity = QNativeInterface::QAndroidApplication::context();
    if (activity.isValid()) {
        QJniObject window = activity.callObjectMethod("getWindow", "()Landroid/view/Window;");
        QJniObject decor = window.isValid() ? window.callObjectMethod("getDecorView", "()Landroid/view/View;") : QJniObject();
        QJniObject insets = decor.isValid() ? decor.callObjectMethod("getRootWindowInsets", "()Landroid/view/WindowInsets;") : QJniObject();
        if (insets.isValid()) {
            const qreal dpr = m_window ? m_window->devicePixelRatio() : (QGuiApplication::primaryScreen() ? QGuiApplication::primaryScreen()->devicePixelRatio() : 1.0);
            auto get = [&](const char *name) { return insets.callMethod<jint>(name) / dpr; };
            m = {{"top", get("getSystemWindowInsetTop")}, {"left", get("getSystemWindowInsetLeft")}, {"right", get("getSystemWindowInsetRight")},
                 {"bottom", get("getSystemWindowInsetBottom")}};
        }
    }
#endif
    if (m != m_safeArea) { m_safeArea = m; emit safeAreaChanged(); }
}

void Platform::keepScreenOn(bool on) {
#if defined(Q_OS_ANDROID)
    // FLAG_KEEP_SCREEN_ON on the activity's window; must run on the Android UI thread.
    QNativeInterface::QAndroidApplication::runOnAndroidMainThread([on] {
        QJniObject activity = QNativeInterface::QAndroidApplication::context();
        if (!activity.isValid()) return;
        QJniObject window = activity.callObjectMethod("getWindow", "()Landroid/view/Window;");
        if (!window.isValid()) return;
        const jint FLAG_KEEP_SCREEN_ON = 128;
        if (on) window.callMethod<void>("addFlags", "(I)V", FLAG_KEEP_SCREEN_ON);
        else window.callMethod<void>("clearFlags", "(I)V", FLAG_KEEP_SCREEN_ON);
    });
#elif defined(Q_OS_IOS)
    reelhouseIosKeepScreenOn(on);
#else
    Q_UNUSED(on);
#endif
}

void Platform::videoLandscape(bool on) {
#if defined(Q_OS_ANDROID)
    // SCREEN_ORIENTATION_SENSOR_LANDSCAPE (6) while a video plays, back to the user's choice (UNSPECIFIED, -1) after
    QNativeInterface::QAndroidApplication::runOnAndroidMainThread([on] {
        QJniObject activity = QNativeInterface::QAndroidApplication::context();
        if (activity.isValid()) activity.callMethod<void>("setRequestedOrientation", "(I)V", jint(on ? 6 : -1));
    });
#elif defined(Q_OS_IOS)
    reelhouseIosLandscape(on);
#else
    Q_UNUSED(on);
#endif
}

bool Platform::installApk(const QString &path) {
#if defined(Q_OS_ANDROID)
    QJniObject ctx = QNativeInterface::QAndroidApplication::context();
    if (!ctx.isValid()) return false;
    QJniEnvironment env;
    QJniObject file("java/io/File", "(Ljava/lang/String;)V", QJniObject::fromString(path).object<jstring>());
    QJniObject pkg = ctx.callObjectMethod("getPackageName", "()Ljava/lang/String;");
    QJniObject authority = QJniObject::fromString(pkg.toString() + QStringLiteral(".qtprovider"));
    // content:// address of the file (a file:// one is refused from Android 7 on)
    QJniObject uri = QJniObject::callStaticObjectMethod("androidx/core/content/FileProvider", "getUriForFile",
        "(Landroid/content/Context;Ljava/lang/String;Ljava/io/File;)Landroid/net/Uri;", ctx.object(), authority.object<jstring>(), file.object());
    if (env.checkAndClearExceptions() || !uri.isValid()) {
        qWarning() << "update: no FileProvider address for" << path;
        return false;
    }
    QJniObject action = QJniObject::fromString(QStringLiteral("android.intent.action.VIEW"));
    QJniObject intent("android/content/Intent", "(Ljava/lang/String;)V", action.object<jstring>());
    QJniObject mime = QJniObject::fromString(QStringLiteral("application/vnd.android.package-archive"));
    intent.callObjectMethod("setDataAndType", "(Landroid/net/Uri;Ljava/lang/String;)Landroid/content/Intent;", uri.object(), mime.object<jstring>());
    const jint FLAG_GRANT_READ_URI_PERMISSION = 1, FLAG_ACTIVITY_NEW_TASK = 0x10000000;
    intent.callObjectMethod("addFlags", "(I)Landroid/content/Intent;", FLAG_GRANT_READ_URI_PERMISSION | FLAG_ACTIVITY_NEW_TASK);
    ctx.callMethod<void>("startActivity", "(Landroid/content/Intent;)V", intent.object());
    if (env.checkAndClearExceptions()) {
        qWarning() << "update: the system installer did not open for" << path;
        return false;
    }
    return true;
#else
    Q_UNUSED(path);
    return false;
#endif
}

QVariantMap Platform::folders() const {
    auto loc = [](QStandardPaths::StandardLocation l) { return QStandardPaths::writableLocation(l); };
    return {{"data", loc(QStandardPaths::AppDataLocation)},     {"cache", loc(QStandardPaths::CacheLocation)},
            {"temp", loc(QStandardPaths::TempLocation)},        {"downloads", loc(QStandardPaths::DownloadLocation)},
            {"movies", loc(QStandardPaths::MoviesLocation)},    {"pictures", loc(QStandardPaths::PicturesLocation)},
            {"documents", loc(QStandardPaths::DocumentsLocation)}};
}

bool Platform::nativeBars() const {
#ifdef Q_OS_IOS
    return qEnvironmentVariable("REELHOUSE_NATIVE_BARS") != QLatin1String("0");
#else
    return false;
#endif
}

void Platform::setNativeTabBar(const QVariantMap &spec) {
#ifdef Q_OS_IOS
    QPointer<Platform> self(this);
    reelhouseIosTabBar(spec, [self](const QString &id) { if (self) emit self->nativeTab(id); });
#else
    Q_UNUSED(spec);
#endif
}

void Platform::setNativeButtons(const QVariantList &spec) {
#ifdef Q_OS_IOS
    QPointer<Platform> self(this);
    reelhouseIosButtons(spec, [self](const QString &id) { if (self) emit self->nativeButton(id); });
#else
    Q_UNUSED(spec);
#endif
}

void Platform::nativeMenu(int token, const QString &title, const QVariantList &items) {
#ifdef Q_OS_IOS
    QPointer<Platform> self(this);
    reelhouseIosActionSheet(title, items, [self, token](int i) { if (self) emit self->nativeMenuPicked(token, i); });
#else
    Q_UNUSED(title); Q_UNUSED(items);
    QMetaObject::invokeMethod(this, [this, token]() { emit nativeMenuPicked(token, -1); }, Qt::QueuedConnection);
#endif
}
