/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

private bool rejects (string[] argv) {
    try {
        Terminal.Launcher.validate (argv);
    } catch (Error e) {
        return true;
    }

    return false;
}

private void main (string[] args) {
    Test.init (ref args);

    Test.add_func ("/validate/accepts-a-program", () => {
        assert (!rejects ({ "sh", "-c", "echo hi" }));
        assert (!rejects ({ "/app/bin/wine", "--version" }));
    });

    Test.add_func ("/validate/refuses", () => {
        assert (rejects ({}));
        assert (rejects ({ "" }));
        // would read as a Flatpak option in --command=
        assert (rejects ({ "--help" }));
        assert (rejects ({ "-x", "y" }));

        string[] many = {};
        for (var i = 0; i <= Terminal.Launcher.MAX_ARGS; i++) {
            many += "a";
        }
        assert (rejects (many));
        assert (rejects ({ "sh", string.nfill (Terminal.Launcher.MAX_ARG_BYTES + 1, 'a') }));
    });

    // The caller's words can end up only after the app ID, where `flatpak run` reads no options
    Test.add_func ("/command/caller-words-stay-after-the-app-id", () => {
        var command = Terminal.Launcher.build_command (
            "net.lutris.Lutris", { "sh", "--filesystem=host", "--talk-name=org.freedesktop.Flatpak" }
        );

        var app_index = -1;
        for (var i = 0; i < command.length; i++) {
            if (command[i] == "net.lutris.Lutris") {
                app_index = i;
            }
        }

        assert (app_index > 0);
        assert (command[app_index - 3] == "flatpak");
        assert (command[app_index - 2] == "run");
        assert (command[app_index - 1] == "--command=sh");
        assert (command.length == app_index + 3);
        assert (command[app_index + 1] == "--filesystem=host");
        assert (command[app_index + 2] == "--talk-name=org.freedesktop.Flatpak");

        // Nothing is read by a shell: everything after "sh" is a positional parameter
        assert (command[0] == "/bin/sh" && command[1] == "-c" && command[3] == "sh");
    });

    Test.add_func ("/status/decodes-wait-statuses", () => {
        assert (Terminal.Launcher.decode_wait_status (0) == 0);
        assert (Terminal.Launcher.decode_wait_status (7 << 8) == 7);
        assert (Terminal.Launcher.decode_wait_status (9) == 128 + 9);
    });

    Test.add_func ("/caller/reads-the-app-id", () => {
        var dir = DirUtils.make_tmp ("launcher-test-XXXXXX");
        var path = Path.build_filename (dir, ".flatpak-info");

        FileUtils.set_contents (path, "[Application]\nname=net.lutris.Lutris\nruntime=runtime/x/x86_64/27.0\n");
        assert (Terminal.CallerInfo.app_id_from_info_file (path) == "net.lutris.Lutris");

        FileUtils.set_contents (path, "[Application]\nname=not an id; rm -rf\n");
        assert (Terminal.CallerInfo.app_id_from_info_file (path) == null);

        FileUtils.set_contents (path, "[Context]\nshared=network\n");
        assert (Terminal.CallerInfo.app_id_from_info_file (path) == null);

        FileUtils.remove (path);
        assert (Terminal.CallerInfo.app_id_from_info_file (path) == null);
        DirUtils.remove (dir);
    });

    Test.run ();
}
