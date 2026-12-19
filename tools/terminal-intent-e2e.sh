#!/bin/bash
# End-to-end check of Terminal Intent and D-Bus activation on a private D-Bus session and a headless mutter, so nothing
# touches the live desktop. Needs a built Terminal (BUILD, default /tmp/tbuild), mutter, dbus-run-session and PyGObject.
# GLIB_LIB may name a directory holding GLib 2.91+ libraries, for the checks that launch through GLib.
# Prints PASS/FAIL per check.
set -u
BUILD=$(realpath "${BUILD:-/tmp/tbuild}")
export T=$(mktemp -d)
export BUILD GLIB_LIB=${GLIB_LIB:-}
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/runtime" "$T/home/work dir" "$T/bin" "$T/schemas" "$T/data/dbus-1/services" "$T/data/applications"
chmod 700 "$T/runtime"
cp "$BUILD"/../../oculus-terminal/data/*.gschema.xml "$T/schemas/" 2>/dev/null ||
    cp "$(dirname "$0")"/../data/*.gschema.xml "$T/schemas/"
glib-compile-schemas "$T/schemas" 2>/dev/null || cp "$BUILD/data/gschemas.compiled" "$T/schemas/"
# The wrapper records the Wayland requests, which is how the checks count windows
printf '#!/bin/sh\nWAYLAND_DEBUG=client exec "%s" --gapplication-service 2>"%s/wayland.log"\n' \
    "$BUILD/src/com.oculusdesktop.terminal" "$T" >"$T/bin/terminal-service"
chmod +x "$T/bin/terminal-service"
sed "s|^Exec=.*|Exec=$T/bin/terminal-service|" \
    "$BUILD/data/com.oculusdesktop.terminal.service" >"$T/data/dbus-1/services/com.oculusdesktop.terminal.service"
sed -e "s|^Exec=com.oculusdesktop.terminal|Exec=$BUILD/src/com.oculusdesktop.terminal|" -e '/^TryExec/d' \
    "$BUILD/data/com.oculusdesktop.terminal.desktop" >"$T/data/applications/com.oculusdesktop.terminal.desktop"
for stub in sudo oculus-toolbox-enter; do
    printf '#!/bin/sh\necho "$*" >"%s/%s.ran"\nexec sleep 60\n' "$T" "$stub" >"$T/bin/$stub"
    chmod +x "$T/bin/$stub"
done

export HOME=$T/home XDG_RUNTIME_DIR=$T/runtime XDG_DATA_HOME=$T/data XDG_CONFIG_HOME=$T/config
export GSETTINGS_SCHEMA_DIR=$T/schemas GSETTINGS_BACKEND=memory GDK_BACKEND=wayland GTK_A11Y=none NO_AT_BRIDGE=1
export WAYLAND_DISPLAY=intent-e2e SHELL=/bin/bash PATH=$T/bin:$PATH XDG_CURRENT_DESKTOP=Pantheon
[ -z "$GLIB_LIB" ] || export LD_LIBRARY_PATH=$GLIB_LIB
unset DISPLAY

mutter --headless --wayland --no-x11 --virtual-monitor 1280x800 --wayland-display=$WAYLAND_DISPLAY >"$T/mutter.log" 2>&1 &
mutter_pid=$!
for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ] && break; sleep 0.2; done
dbus-run-session -- python3 "$(dirname "$(realpath "$0")")/terminal-intent-e2e.py"
rc=$?
kill $mutter_pid 2>/dev/null
exit $rc
