#!/bin/sh
# turns on the automatic updates (reelhouse-update.timer); harmless where systemd is not running (containers)
if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl enable --now reelhouse-update.timer >/dev/null 2>&1 || systemctl enable reelhouse-update.timer >/dev/null 2>&1 || true
fi
exit 0
