#!/bin/sh
# $1 = 0: the package is being removed (not upgraded): stop the automatic updates
if [ "$1" = "0" ] && command -v systemctl >/dev/null 2>&1; then
    systemctl disable --now reelhouse-update.timer >/dev/null 2>&1 || true
fi
exit 0
