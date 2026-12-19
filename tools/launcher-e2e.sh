#!/bin/bash
# End-to-end check of the Launcher bridge on a private D-Bus session and a headless mutter, so nothing touches the
# live desktop. Needs a built Terminal (BUILD, default /tmp/tbuild), mutter, and an installed Flatpak app to act as
# the sandboxed caller (APP, default com.oculusdesktop.calculator; any app with python3 and PyGObject works).
# Run it where flatpak, meson and mutter are installed (the toolbox). Prints PASS/FAIL per check.
set -u
BUILD=${BUILD:-/tmp/tbuild}
APP=${APP:-com.oculusdesktop.calculator}
SOCKET=terminal-e2e-$$
export BUILD APP SOCKET
exec dbus-run-session -- bash -c '
    unset DISPLAY WAYLAND_DISPLAY
    mutter --headless --wayland --no-x11 --virtual-monitor 1280x800 --wayland-display=$SOCKET >/dev/null 2>&1 &
    mutter_pid=$!
    for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/$SOCKET" ] && break; sleep 0.2; done
    export WAYLAND_DISPLAY=$SOCKET GDK_BACKEND=wayland GTK_A11Y=none NO_AT_BRIDGE=1
    GSETTINGS_SCHEMA_DIR=$BUILD/data GSETTINGS_BACKEND=memory $BUILD/src/com.oculusdesktop.terminal --gapplication-service \
        >$XDG_RUNTIME_DIR/$SOCKET.term.log 2>&1 &
    term_pid=$!
    for _ in $(seq 50); do
        gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
            --method org.freedesktop.DBus.NameHasOwner com.oculusdesktop.terminal.Launcher 2>/dev/null | grep -q true && break
        sleep 0.2
    done

    # Keep the private bus from starting a second document portal, which would fight the live one over /run/user/UID/doc
    python3 -c "
import sys
from gi.repository import Gio, GLib
Gio.bus_own_name(Gio.BusType.SESSION, \"org.freedesktop.portal.Documents\", Gio.BusNameOwnerFlags.NONE, None, None, None)
GLib.timeout_add_seconds(120, sys.exit)
GLib.MainLoop().run()" &
    stub_pid=$!
    sleep 1

    shared=$XDG_RUNTIME_DIR/app/$APP
    mkdir -p "$shared"; rm -f "$shared/proof"
    cat >"$shared/client.py" <<PY
import sys
from gi.repository import Gio, GLib
bus = Gio.bus_get_sync(Gio.BusType.SESSION)
loop = GLib.MainLoop(); got = {}
def on_exited(conn, sender, path, iface, name, params):
    got["sig"] = params.unpack(); loop.quit()
bus.signal_subscribe(None, "com.oculusdesktop.terminal.Launcher", "Exited", None, None, 0, on_exited)
try:
    reply = bus.call_sync("com.oculusdesktop.terminal.Launcher", "/com/oculusdesktop/terminal/Launcher",
                          "com.oculusdesktop.terminal.Launcher", "RunInApp", GLib.Variant("(as)", (sys.argv[1:],)),
                          GLib.VariantType("(u)"), 0, 5000, None)
except GLib.Error as e:
    print("ERROR", e.message); sys.exit(3)
GLib.timeout_add_seconds(20, loop.quit); loop.run()
print("EXITED", got.get("sig"))
PY
    fail=0
    check() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fail=1; fi; }

    # 1. A host process (not a Flatpak) is refused
    out=$(gdbus call --session --dest com.oculusdesktop.terminal.Launcher --object-path /com/oculusdesktop/terminal/Launcher \
        --method com.oculusdesktop.terminal.Launcher.RunInApp "[\"true\"]" 2>&1)
    check "host caller refused" "echo \"\$out\" | grep -qi \"Only Flatpak apps\""

    # 2. An app without the name cannot see the service at all
    out=$(flatpak run --command=python3 $APP "$shared/client.py" true 2>&1)
    check "app without the grant cannot reach it" "echo \"\$out\" | grep -q \"ERROR\""

    # 3. An app with the grant runs a program in its own sandbox; the exit status comes back
    out=$(flatpak run --talk-name=com.oculusdesktop.terminal.Launcher --command=python3 $APP "$shared/client.py" \
        sh -c "echo \$FLATPAK_ID > \$XDG_RUNTIME_DIR/app/\$FLATPAK_ID/proof; exit 7" 2>&1)
    check "program runs and exit status 7 is reported" "echo \"\$out\" | grep -q \"EXITED (.*, 7)\""
    check "program ran inside the caller sandbox" "[ \"\$(cat \$shared/proof 2>/dev/null)\" = \"\$APP\" ]"

    # 4. Flatpak options in the caller words stay the program arguments
    out=$(flatpak run --talk-name=com.oculusdesktop.terminal.Launcher --command=python3 $APP "$shared/client.py" \
        sh -c "test \"\$1\" = --filesystem=host" sh --filesystem=host 2>&1)
    check "flatpak options are arguments, not options" "echo \"\$out\" | grep -q \"EXITED (.*, 0)\""

    # 5. The grant reaches the launcher only: not the Terminal interfaces that run commands on the host, neither
    #    through the launcher name nor through the unique name of whoever owns it
    cat >"$shared/escape.py" <<PY
import os
from gi.repository import Gio, GLib
bus = Gio.bus_get_sync(Gio.BusType.SESSION)
name = "com.oculusdesktop.terminal.Launcher"
owner = bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetNameOwner",
                      GLib.Variant("(s)", (name,)), None, 0, 5000, None).unpack()[0]
marker = os.environ["MARKER"]
command = {"exec": GLib.Variant("aay", [b"/bin/sh\\0", b"-c\\0", ("echo x >" + marker).encode() + b"\\0"])}
attempts = {
    "Terminal1": ("org.freedesktop.Terminal1", "LaunchCommand",
                  GLib.Variant("(aa{sv}aya{sv}a{sv})", ([command], b"\\0", {}, {}))),
    "CommandLine": ("org.gtk.Application", "CommandLine",
                    GLib.Variant("(oaaya{sv})", ("/x", [b"terminal\\0", b"-x\\0", b"touch\\0", marker.encode() + b"\\0"], {}))),
}
for dest in (name, owner):
    for label, (interface, method, args) in attempts.items():
        try:
            bus.call_sync(dest, "/com/oculusdesktop/terminal", interface, method, args, None, 0, 5000, None)
            print("REACHED", label, dest)
        except GLib.Error as e:
            print("REFUSED", label, dest, e.message)
PY
    rm -f "$XDG_RUNTIME_DIR/$SOCKET.escaped"
    out=$(flatpak run --talk-name=com.oculusdesktop.terminal.Launcher --env=MARKER=$XDG_RUNTIME_DIR/$SOCKET.escaped \
        --command=python3 $APP "$shared/escape.py" 2>&1)
    sleep 2
    check "granted app cannot reach the main interfaces" \
        "[ \$(echo \"\$out\" | grep -c ^REFUSED) = 4 ] && [ ! -e \$XDG_RUNTIME_DIR/$SOCKET.escaped ]"
    echo "$out" | cut -c1-160
    rm -f "$XDG_RUNTIME_DIR/$SOCKET.escaped" "$shared/escape.py"

    kill $term_pid $mutter_pid $stub_pid 2>/dev/null
    rm -f "$shared/client.py" "$shared/proof"
    exit $fail
'
