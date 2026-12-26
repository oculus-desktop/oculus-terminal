/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

private Variant bytes (string value) {
    return new Variant.bytestring (value);
}

private HashTable<string, Variant> table () {
    return new HashTable<string, Variant> (str_hash, str_equal);
}

private HashTable<string, Variant> command (string key, Variant value) {
    var result = table ();
    result[key] = value;
    return result;
}

private Terminal.IntentRequest parse (
    HashTable<string, Variant>[] commands,
    string entry = "",
    HashTable<string, Variant>? options = null,
    HashTable<string, Variant>? platform = null
) throws DBusError {
    return Terminal.Intent.parse (commands, entry.data, options ?? table (), platform ?? table (), "/home/me");
}

private bool rejects (HashTable<string, Variant>[] commands, string entry = "") {
    try {
        parse (commands, entry);
    } catch (DBusError e) {
        assert_true (e is DBusError.INVALID_ARGS);
        return true;
    }

    return false;
}

/* The fixture of the cases that read desktop entries: a folder of its own, removed afterwards */
private string scratch;

private void scratch_up () {
    try {
        scratch = DirUtils.make_tmp ("intent-test-XXXXXX");
    } catch (FileError e) {
        error ("%s", e.message);
    }
}

private void scratch_down () {
    FileUtils.unlink (Path.build_filename (scratch, "entry.desktop"));
    DirUtils.remove (scratch);
}

private string desktop_entry (string body) {
    try {
        var path = Path.build_filename (scratch, "entry.desktop");
        FileUtils.set_contents (path, body);
        return path;
    } catch (Error e) {
        error (e.message);
    }
}

private void main (string[] args) {
    Test.init (ref args);

    Test.add_func ("/parse/nothing-is-a-shell-at-home", () => {
        try {
            foreach (var request in new Terminal.IntentRequest[] { parse ({}), parse ({ table () }) }) {
                assert_cmpint (request.commands.length, CompareOperator.EQ, 1);
                assert_cmpint (request.commands[0].argv.length, CompareOperator.EQ, 0);
                assert_cmpstr (request.commands[0].working_directory, CompareOperator.EQ, "/home/me");
                assert_false (request.keep_open);
                assert_null (request.startup_id);
            }
        } catch (DBusError e) {
            error (e.message);
        }
    });

    Test.add_func ("/parse/command", () => {
        try {
            var first = command ("exec", new Variant.bytestring_array ({ "printf", "%s", "two words" }));
            first["env"] = new Variant.bytestring_array ({ "A=b=c", "EMPTY=" });
            first["working_directory"] = bytes ("src");
            first["unknown"] = new Variant.boolean (true);
            var options = command ("keep-terminal-open", new Variant.boolean (true));
            var platform = command ("desktop-startup-id", new Variant.string ("old"));
            platform["activation-token"] = new Variant.string ("new");

            var request = parse ({ first, command ("working_directory", bytes ("/tmp")) }, "", options, platform);
            assert_cmpint (request.commands.length, CompareOperator.EQ, 2);
            assert_cmpint (request.commands[0].argv.length, CompareOperator.EQ, 3);
            assert_cmpstr (request.commands[0].argv[2], CompareOperator.EQ, "two words");
            assert_cmpstr (request.commands[0].env[0], CompareOperator.EQ, "A=b=c");
            assert_cmpstr (request.commands[0].working_directory, CompareOperator.EQ, "/home/me/src");
            assert_cmpstr (request.commands[1].working_directory, CompareOperator.EQ, "/tmp");
            assert_true (request.keep_open);
            assert_cmpstr (request.startup_id, CompareOperator.EQ, "new");
        } catch (DBusError e) {
            error (e.message);
        }
    });

    var entries = new TestSuite ("desktop-entries");
    entries.add (new TestCase ("desktop-entry", scratch_up, () => {
        var path = desktop_entry ("[Desktop Entry]\nName=Editor\nPath=/opt/editor\nType=Application\n");
        try {
            var request = parse ({ table (), command ("working_directory", bytes ("/srv")) }, path);
            assert_cmpstr (request.title, CompareOperator.EQ, "Editor");
            assert_cmpstr (request.commands[0].working_directory, CompareOperator.EQ, "/opt/editor");
            assert_cmpstr (request.commands[1].working_directory, CompareOperator.EQ, "/srv");
        } catch (DBusError e) {
            error (e.message);
        }
    }, scratch_down));

    entries.add (new TestCase ("invalid", scratch_up, () => {
        assert_true (rejects ({ command ("env", new Variant.bytestring_array ({ "NOVALUE" })) }));
        assert_true (rejects ({ command ("env", new Variant.bytestring_array ({ "=x" })) }));
        assert_true (rejects ({ command ("exec", new Variant.string ("ls")) }));
        assert_true (rejects ({ command ("working_directory", new Variant.string ("/")) }));
        try {
            // "a", NUL, "b", NUL
            var embedded = Variant.parse (new VariantType ("ay"), "[0x61, 0x00, 0x62, 0x00]");
            assert_true (rejects ({ command ("working_directory", embedded) }));
        } catch (VariantParseError e) {
            error (e.message);
        }

        assert_true (rejects ({}, "relative.desktop"));
        assert_true (rejects ({}, "/nonexistent.desktop"));
        var path = desktop_entry ("not a key file");
        assert_true (rejects ({}, path));
    }, scratch_down));
    TestSuite.get_root ().add_suite ((owned) entries);

    Test.run ();
}
