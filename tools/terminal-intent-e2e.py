#!/usr/bin/python3
# The checks of terminal-intent-e2e.sh, which sets up the private bus and compositor this needs.
import os
import re
import shlex
import subprocess
import sys
import time

from gi.repository import Gio, GLib

NAME = "com.oculusdesktop.terminal"
PATH = "/com/oculusdesktop/terminal"
T = os.environ["T"]
HOME = os.environ["HOME"]
bus = Gio.bus_get_sync(Gio.BusType.SESSION)
failed = False


def check(name, ok, detail=""):
    global failed
    failed = failed or not ok
    print(("PASS " if ok else "FAIL ") + name + ("" if ok or not detail else f"  [{detail}]"), flush=True)


def call(interface, method, args, signature=None, dest=NAME, path=PATH):
    return bus.call_sync(dest, path, interface, method, GLib.Variant(signature, args) if signature else None,
                         None, Gio.DBusCallFlags.NONE, 20000, None)


def raw(value):
    return os.fsencode(value) + b"\0"


def command(argv=None, env=None, directory=None):
    result = {}
    if argv is not None:
        result["exec"] = GLib.Variant("aay", [raw(a) for a in argv])
    if env is not None:
        result["env"] = GLib.Variant("aay", [raw(e) for e in env])
    if directory is not None:
        result["working_directory"] = GLib.Variant("ay", raw(directory))
    return result


def launch(commands, keep=False, entry=""):
    options = {"keep-terminal-open": GLib.Variant("b", keep)}
    call("org.freedesktop.Terminal1", "LaunchCommand", (commands, raw(entry), options, {}), "(aa{sv}aya{sv}a{sv})")


def wait(test, seconds=10):
    end = time.time() + seconds
    while time.time() < end:
        value = test()
        if value:
            return value
        time.sleep(0.1)
    return test()


def running():
    return call("org.freedesktop.DBus", "NameHasOwner", (NAME,), "(s)", "org.freedesktop.DBus",
                "/org/freedesktop/DBus").unpack()[0]


def windows():
    """Open toplevel windows of the running Terminal, from its Wayland requests."""
    log = read("wayland.log")
    return len(re.findall(r"xdg_surface[#@]\d+\.get_toplevel\(", log)) - len(re.findall(r"xdg_toplevel[#@]\d+\.destroy\(", log))


def terminals():
    """(pid, argv, cwd) of every direct child of the Terminal."""
    pid = call("org.freedesktop.DBus", "GetConnectionUnixProcessID", (NAME,), "(s)", "org.freedesktop.DBus",
               "/org/freedesktop/DBus").unpack()[0]
    found = []
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        try:
            with open(f"/proc/{entry}/stat") as stat:
                if int(stat.read().rsplit(")", 1)[1].split()[1]) != pid:
                    continue
            with open(f"/proc/{entry}/cmdline", "rb") as cmdline:
                argv = [a.decode(errors="replace") for a in cmdline.read().split(b"\0") if a]
            found.append((int(entry), argv, os.readlink(f"/proc/{entry}/cwd")))
        except OSError:
            pass
    return found


def read(name):
    try:
        with open(os.path.join(T, name), errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def quit_terminal():
    if not running():
        return
    pid = call("org.freedesktop.DBus", "GetConnectionUnixProcessID", (NAME,), "(s)", "org.freedesktop.DBus",
               "/org/freedesktop/DBus").unpack()[0]
    os.kill(pid, 15)
    wait(lambda: not running())
    if os.path.exists(f"{T}/wayland.log"):
        os.remove(f"{T}/wayland.log")


# 1. Cold start by D-Bus activation: argv without a shell in between, environment and a relative folder
script = 'printf "%s|" "$@" "$INTENT" "$PWD" >"$0"; sleep 2'
launch([command(["/bin/sh", "-c", script, f"{T}/one", "two words", "$(false)", "'q'"], ["INTENT=a=b"], "work dir")])
got = wait(lambda: read("one"))
check("command gets its arguments, environment and folder", got == f"two words|$(false)|'q'|a=b|{HOME}/work dir|", got)
check("one window for the call", wait(lambda: windows() == 1), windows())
check("the window closes when the command ends", wait(lambda: not running() or windows() == 0), windows())

# 2. Several commands, kept open
quit_terminal()
launch([command(["/bin/sh", "-c", f"echo a >{T}/a"], directory="work dir"),
        command(["/bin/sh", "-c", f"echo b >{T}/b"])], keep=True)
check("both commands run", wait(lambda: read("a") and read("b")))
check("kept open: a shell replaces each command, in its folder",
      wait(lambda: sorted(c for _, _, c in terminals()) == sorted([HOME, f"{HOME}/work dir"])), terminals())
check("two commands, one window", windows() == 1, windows())

# 3. No command: a shell at home
quit_terminal()
launch([])
check("an empty request opens a shell at home",
      wait(lambda: [c for _, _, c in terminals()] == [HOME]), terminals())

# 4. Failures
quit_terminal()
launch([command(["/bin/sh", "-c", f"echo ran >{T}/nowhere"], directory="/does/not/exist")])
check("a missing folder keeps a shell open and does not run the command",
      wait(lambda: len(terminals()) == 1) and not read("nowhere"), terminals())
quit_terminal()
launch([command(["/does/not/exist"]), command(["/bin/sh", "-c", f"echo ok >{T}/after; sleep 30"])])
check("a command that cannot start does not stop the next one", wait(lambda: read("after")))
check("its tab stays open with a shell", wait(lambda: len(terminals()) == 2), terminals())
try:
    launch([command(env=["NOVALUE"])])
    check("bad env is InvalidArgs", False)
except GLib.Error as e:
    check("bad env is InvalidArgs", "InvalidArgs" in e.message, e.message)

# 5. Activation and desktop actions, each from a cold start
quit_terminal()
call("org.freedesktop.Application", "Activate", ({},), "(a{sv})")
check("Activate opens a window with a shell", wait(lambda: windows() == 1 and len(terminals()) == 1), terminals())
call("org.freedesktop.Application", "Activate", ({},), "(a{sv})")
time.sleep(0.5)
check("Activate again only presents it", windows() == 1 and len(terminals()) == 1, terminals())
for action, marker in (("NewWindow", None), ("NewRootWindow", "sudo.ran"), ("NewToolboxWindow", "oculus-toolbox-enter.ran")):
    quit_terminal()
    call("org.freedesktop.Application", "ActivateAction", (action, [], {}), "(sava{sv})")
    ok = wait(lambda: windows() == 1 and (marker is None or os.path.exists(f"{T}/{marker}")))
    check(f"desktop action {action}", ok, terminals() if running() else "not running")

# 6. Through GLib (needs 2.91): a Terminal=true entry reaches LaunchCommand, and the default can be set and read
if os.environ.get("GLIB_LIB"):
    quit_terminal()
    entry = f"{T}/data/applications/org.example.InTerminal.desktop"
    with open(entry, "w") as f:
        f.write("[Desktop Entry]\nType=Application\nName=In Terminal\nTerminal=true\n"
                f"Exec=/bin/sh -c \"echo via-glib >{T}/glib; sleep 30\"\n")
    probe = f"""
import ctypes, sys
from gi.repository import Gio, GioUnix, GLib
lib = ctypes.CDLL("libgio-2.0.so.0")
lib.g_desktop_app_info_new.restype = ctypes.c_void_p
lib.g_desktop_app_info_set_as_default_for_intent.argtypes = [ctypes.c_void_p] + [ctypes.c_char_p] * 2 + [ctypes.c_void_p]
lib.g_desktop_app_info_get_default_for_intent.restype = ctypes.c_void_p
lib.g_app_info_get_id.restype = ctypes.c_char_p
lib.g_app_info_get_id.argtypes = [ctypes.c_void_p]
info = lib.g_desktop_app_info_new(b"com.oculusdesktop.terminal.desktop")
print(lib.g_desktop_app_info_set_as_default_for_intent(info, b"org.freedesktop.Terminal1", None, None))
default = lib.g_desktop_app_info_get_default_for_intent(b"org.freedesktop.Terminal1", None)
print(lib.g_app_info_get_id(default).decode() if default else None)
"""
    out = os.popen(f"{sys.executable} -c {shlex.quote(probe)} 2>&1").read().split()
    check("set and read the default terminal", out[-2:] == ["1", "com.oculusdesktop.terminal.desktop"], out)
    # From a cold start, launched by a process that stays around as launchers in the desktop do
    stay = f"""
from gi.repository import Gio, GLib
Gio.DesktopAppInfo.new_from_filename({entry!r}).launch([], None)
loop = GLib.MainLoop()
GLib.timeout_add_seconds(8, loop.quit)
loop.run()
"""
    launcher = subprocess.Popen([sys.executable, "-c", stay])
    check("a Terminal=true app starts the default terminal", wait(lambda: read("glib")) == "via-glib\n" and running())
    launcher.wait()

    # `gio launch` exits at once, and GLib 2.91 can exit before the request is delivered: always with no terminal
    # running yet, sometimes even with one. That is GLib's to fix, so these are reported rather than checked.
    for state in ("running", "not running"):
        if state == "not running":
            quit_terminal()
        if os.path.exists(f"{T}/glib"):
            os.remove(f"{T}/glib")
        subprocess.run(["gio", "launch", entry], timeout=30)
        print(f"NOTE gio launch, terminal {state}:", "delivered" if wait(lambda: read("glib"), 5) else "lost")
else:
    print("SKIP GLib launch checks (set GLIB_LIB to GLib 2.91+ libraries)")

quit_terminal()
sys.exit(1 if failed else 0)
