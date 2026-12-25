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

/* A GLib fixture: a folder of its own, removed afterwards */
private string scratch;

private void scratch_up () {
    try {
        scratch = DirUtils.make_tmp ("launcher-test-XXXXXX");
    } catch (FileError e) {
        error ("%s", e.message);
    }
}

private void scratch_down () {
    DirUtils.remove (scratch);
}

private void test_reads_the_app_id () {
    try {
        var path = Path.build_filename (scratch, ".flatpak-info");

        FileUtils.set_contents (path, "[Application]\nname=net.lutris.Lutris\nruntime=runtime/x/x86_64/27.0\n");
        assert_cmpstr (Terminal.CallerInfo.app_id_from_info_file (path), CompareOperator.EQ, "net.lutris.Lutris");

        FileUtils.set_contents (path, "[Application]\nname=not an id; rm -rf\n");
        assert_null (Terminal.CallerInfo.app_id_from_info_file (path));

        FileUtils.set_contents (path, "[Context]\nshared=network\n");
        assert_null (Terminal.CallerInfo.app_id_from_info_file (path));

        FileUtils.remove (path);
        assert_null (Terminal.CallerInfo.app_id_from_info_file (path));

    } catch (FileError e) {
        error ("%s", e.message);
    }
}

private void main (string[] args) {
    Test.init (ref args);

    Test.add_func ("/validate/accepts-a-program", () => {
        assert_false (rejects ({ "sh", "-c", "echo hi" }));
        assert_false (rejects ({ "/app/bin/wine", "--version" }));
    });

    Test.add_func ("/validate/refuses", () => {
        assert_true (rejects ({}));
        assert_true (rejects ({ "" }));
        // would read as a Flatpak option in --command=
        assert_true (rejects ({ "--help" }));
        assert_true (rejects ({ "-x", "y" }));

        string[] many = {};
        for (var i = 0; i <= Terminal.Launcher.MAX_ARGS; i++) {
            many += "a";
        }
        assert_true (rejects (many));
        assert_true (rejects ({ "sh", string.nfill (Terminal.Launcher.MAX_ARG_BYTES + 1, 'a') }));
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

        assert_cmpint (app_index, CompareOperator.GT, 0);
        assert_cmpstr (command[app_index - 3], CompareOperator.EQ, "flatpak");
        assert_cmpstr (command[app_index - 2], CompareOperator.EQ, "run");
        assert_cmpstr (command[app_index - 1], CompareOperator.EQ, "--command=sh");
        assert_cmpint (command.length, CompareOperator.EQ, app_index + 3);
        assert_cmpstr (command[app_index + 1], CompareOperator.EQ, "--filesystem=host");
        assert_cmpstr (command[app_index + 2], CompareOperator.EQ, "--talk-name=org.freedesktop.Flatpak");

        // Nothing is read by a shell: everything after "sh" is a positional parameter
        assert_cmpstr (command[0], CompareOperator.EQ, "/bin/sh");
        assert_cmpstr (command[1], CompareOperator.EQ, "-c");
        assert_cmpstr (command[3], CompareOperator.EQ, "sh");
    });

    Test.add_func ("/status/decodes-wait-statuses", () => {
        assert_cmpint (Terminal.Launcher.decode_wait_status (0), CompareOperator.EQ, 0);
        assert_cmpint (Terminal.Launcher.decode_wait_status (7 << 8), CompareOperator.EQ, 7);
        assert_true (Terminal.Launcher.decode_wait_status (9) == 128 + 9);
    });

    var caller = new TestSuite ("caller");
    caller.add (new TestCase ("reads-the-app-id", scratch_up, test_reads_the_app_id, scratch_down));
    TestSuite.get_root ().add_suite ((owned) caller);

    Test.run ();
}
