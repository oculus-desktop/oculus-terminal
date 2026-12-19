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
        assert (e is DBusError.INVALID_ARGS);
        return true;
    }

    return false;
}

private string desktop_entry (string body) {
    try {
        string path;
        FileUtils.close (FileUtils.open_tmp ("intent-XXXXXX.desktop", out path));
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
                assert (request.commands.length == 1);
                assert (request.commands[0].argv.length == 0);
                assert (request.commands[0].working_directory == "/home/me");
                assert (!request.keep_open);
                assert (request.startup_id == null);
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
            assert (request.commands.length == 2);
            assert (request.commands[0].argv.length == 3);
            assert (request.commands[0].argv[2] == "two words");
            assert (request.commands[0].env[0] == "A=b=c");
            assert (request.commands[0].working_directory == "/home/me/src");
            assert (request.commands[1].working_directory == "/tmp");
            assert (request.keep_open);
            assert (request.startup_id == "new");
        } catch (DBusError e) {
            error (e.message);
        }
    });

    Test.add_func ("/parse/desktop-entry", () => {
        var path = desktop_entry ("[Desktop Entry]\nName=Editor\nPath=/opt/editor\nType=Application\n");
        try {
            var request = parse ({ table (), command ("working_directory", bytes ("/srv")) }, path);
            assert (request.title == "Editor");
            assert (request.commands[0].working_directory == "/opt/editor");
            assert (request.commands[1].working_directory == "/srv");
        } catch (DBusError e) {
            error (e.message);
        }

        FileUtils.unlink (path);
    });

    Test.add_func ("/parse/invalid", () => {
        assert (rejects ({ command ("env", new Variant.bytestring_array ({ "NOVALUE" })) }));
        assert (rejects ({ command ("env", new Variant.bytestring_array ({ "=x" })) }));
        assert (rejects ({ command ("exec", new Variant.string ("ls")) }));
        assert (rejects ({ command ("working_directory", new Variant.string ("/")) }));
        try {
            // "a", NUL, "b", NUL
            var embedded = Variant.parse (new VariantType ("ay"), "[0x61, 0x00, 0x62, 0x00]");
            assert (rejects ({ command ("working_directory", embedded) }));
        } catch (VariantParseError e) {
            error (e.message);
        }

        assert (rejects ({}, "relative.desktop"));
        assert (rejects ({}, "/nonexistent.desktop"));
        var path = desktop_entry ("not a key file");
        assert (rejects ({}, path));
        FileUtils.unlink (path);
    });

    Test.run ();
}
