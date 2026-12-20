"""Compiles every QML file of the app with Qt's own QML compiler (PySide6, no window) and fails on the errors that
stop the window from loading at all: a property or handler set twice, a syntax error. Types that only the app
registers (Core, Theme, Platform...) are unknown here, so "is not a type" / "unavailable" errors are left out.

    python3 -I tools/qml_compile_check.py qt/qml/*.qml

Why: 0.9.0-38 shipped with two onVisibleChanged in ModeBrowser.qml ("Property value set multiple times") and the
app closed before showing a window, which qmllint does not report.
"""
import os
import sys

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
from PySide6.QtCore import QUrl  # noqa: E402
from PySide6.QtGui import QGuiApplication  # noqa: E402
from PySide6.QtQml import QQmlComponent, QQmlEngine  # noqa: E402

FATAL = ("set multiple times", "Duplicate", "Expected token", "Syntax error", "Unexpected token", "Invalid property assignment")

app = QGuiApplication([])
engine = QQmlEngine()
bad = []
for f in sys.argv[1:]:
    c = QQmlComponent(engine, QUrl.fromLocalFile(os.path.abspath(f)))
    for e in c.errors():
        m = e.toString()
        if any(k in m for k in FATAL):
            bad.append(m)
for m in bad:
    print("::error::" + m)
print(f"{len(sys.argv) - 1} QML files compiled, {len(bad)} errors that stop the window")
sys.exit(1 if bad else 0)
