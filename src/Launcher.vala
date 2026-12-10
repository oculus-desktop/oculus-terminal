/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Lets a sandboxed Flatpak app show a program in a Terminal tab without being able to run anything on the host.
 *
 * Granting an app the Terminal's own bus name would let it run any command (`--execute`), so this is a separate name,
 * `com.oculusdesktop.terminal.Launcher`, with one method. The service works out the caller's app ID itself
 * (CallerInfo) and always runs `flatpak run --command=<argv[0]> <caller app ID> <argv[1:]>`, so the program runs inside
 * the caller's own sandbox, with the caller's own permissions. The caller cannot name another app, pass a Flatpak
 * option, or pass an environment or working directory. See docs/adr/0016-sandbox-bridges.md.
 */
[DBus (name = "com.oculusdesktop.terminal.Launcher")]
public class Terminal.Launcher : Object {
    public const string BUS_NAME = "com.oculusdesktop.terminal.Launcher";
    public const string OBJECT_PATH = "/com/oculusdesktop/terminal/Launcher";

    public const int MAX_ARGS = 256;
    public const int MAX_ARG_BYTES = 64 * 1024;
    public const int MAX_OPEN_PER_APP = 8;

    /** The program in handle `handle` ended with `status` (128 + signal if it was killed, 143 if the tab was closed). */
    public signal void exited (uint handle, int status);

    [DBus (visible = false)]
    public DBusConnection connection { get; construct; }

    /** Runs `argv` (the full command line of the host-side process) in a new tab; returns false if it cannot. */
    [DBus (visible = false)]
    public delegate bool OpenTab (string app_id, string[] argv, uint handle);

    [DBus (visible = false)]
    public delegate void Finished (int status);

    [DBus (visible = false)]
    public OpenTab open_tab;

    private uint next_handle = 1;
    private HashTable<uint, string> open_handles = new HashTable<uint, string> (direct_hash, direct_equal);

    public Launcher (DBusConnection connection) {
        Object (connection: connection);
    }

    /**
     * Opens a Terminal tab that runs `argv` inside the calling app's sandbox. Returns a handle; `exited` is emitted
     * with it when the program ends.
     */
    public async uint run_in_app (string[] argv, BusName sender) throws Error {
        var app_id = yield CallerInfo.app_id (connection, sender);
        if (app_id == null) {
            throw new DBusError.ACCESS_DENIED ("Only Flatpak apps can use the terminal launcher");
        }

        validate (argv);

        if (count_open (app_id) >= MAX_OPEN_PER_APP) {
            throw new DBusError.LIMITS_EXCEEDED ("Too many terminals are open for %s", app_id);
        }

        var handle = next_handle++;
        open_handles[handle] = app_id;

        if (open_tab == null || !open_tab (app_id, build_command (app_id, argv), handle)) {
            open_handles.remove (handle);
            throw new DBusError.FAILED ("Could not open a terminal");
        }

        return handle;
    }

    /** The terminal reports a wait status (7 << 8 for `exit 7`); callers want the shell's usual number. */
    public static int decode_wait_status (int status) {
        if (Process.if_exited (status)) {
            return Process.exit_status (status);
        }

        if (Process.if_signaled (status)) {
            return 128 + Process.term_sig (status);
        }

        return status;
    }

    /** Called by the window when the tab's program ended. */
    [DBus (visible = false)]
    public void finish (uint handle, int status) {
        if (open_handles.remove (handle)) {
            exited (handle, status);
        }
    }

    private uint count_open (string app_id) {
        uint count = 0;
        open_handles.foreach ((handle, owner) => {
            if (owner == app_id) {
                count++;
            }
        });

        return count;
    }

    /** Refuses what the caller must not be able to say. Public for tests. */
    public static void validate (string[] argv) throws Error {
        if (argv.length == 0 || argv.length > MAX_ARGS) {
            throw new DBusError.INVALID_ARGS ("Between 1 and %d arguments are needed", MAX_ARGS);
        }

        if (argv[0] == "" || argv[0].has_prefix ("-")) {
            throw new DBusError.INVALID_ARGS ("The program must be a name or a path");
        }

        foreach (unowned var arg in argv) {
            if (arg.length > MAX_ARG_BYTES) {
                throw new DBusError.INVALID_ARGS ("An argument is too long");
            }
        }
    }

    /**
     * The command line run on the host. Only `--command=` and the caller's own arguments (after the app ID, where
     * `flatpak` does not read options) come from the caller. The first lines print where the program runs.
     */
    public static string[] build_command (string app_id, string[] argv) {
        string[] command = {
            "/bin/sh", "-c",
            "printf '%s\\n' \"$1\"; shift; exec \"$@\"", "sh",
            _("Running inside the sandbox of %s").printf (app_id),
            "flatpak", "run", "--command=" + argv[0], app_id
        };

        for (var i = 1; i < argv.length; i++) {
            command += argv[i];
        }

        return command;
    }
}
