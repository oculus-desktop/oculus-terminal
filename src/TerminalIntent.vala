/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/** One command of a LaunchCommand request. An empty `argv` means a regular shell session. */
public class Terminal.IntentCommand : Object {
    public string[] argv = {};
    /** `key=value` entries that add to the terminal's environment. */
    public string[] env = {};
    /** Absolute folder to start in. */
    public string working_directory = "";
}

public class Terminal.IntentRequest : Object {
    public IntentCommand[] commands = {};
    /** `Name` of the Desktop Entry being launched, or null. */
    public string? title = null;
    public bool keep_open = false;
    /** Activation token from the caller, or null. */
    public string? startup_id = null;
}

/**
 * The freedesktop Terminal Intent interface.
 * https://specifications.freedesktop.org/terminal-intent/latest/
 *
 * Exported on the same object path as org.freedesktop.Application. It runs any command, like the application's own
 * command line does, so it must never be reachable through the sandbox bridge's connection (see Launcher).
 */
[DBus (name = "org.freedesktop.Terminal1")]
public class Terminal.Intent : Object {
    [DBus (visible = false)]
    public delegate void Launch (IntentRequest request);

    [DBus (visible = false)]
    public Launch launch;

    // Byte strings ("ay") rather than strings: paths need not be UTF-8
    public void launch_command (
        HashTable<string, Variant>[] commands,
        uint8[] desktop_entry,
        HashTable<string, Variant> options,
        HashTable<string, Variant> platform_data
    ) throws DBusError, IOError {
        var request = parse (commands, desktop_entry, options, platform_data, Environment.get_home_dir ());
        if (launch != null) {
            launch (request);
        }
    }

    /** Checks and decodes the arguments of LaunchCommand. Unknown keys are ignored. Public for tests. */
    [DBus (visible = false)]
    public static IntentRequest parse (
        HashTable<string, Variant>[] commands,
        uint8[] desktop_entry,
        HashTable<string, Variant> options,
        HashTable<string, Variant> platform_data,
        string home
    ) throws DBusError {
        var request = new IntentRequest ();

        var entry_path = decode (desktop_entry);
        string? entry_directory = null;
        if (entry_path != "") {
            var entry = new KeyFile ();
            try {
                if (!Path.is_absolute (entry_path)) {
                    throw new KeyFileError.NOT_FOUND ("not a full path");
                }

                entry.load_from_file (entry_path, KeyFileFlags.NONE);
                if (!entry.has_group (KeyFileDesktop.GROUP)) {
                    throw new KeyFileError.GROUP_NOT_FOUND ("no [Desktop Entry] group");
                }
            } catch (Error e) {
                throw new DBusError.INVALID_ARGS ("Not a Desktop Entry: %s", entry_path.make_valid ());
            }

            try {
                request.title = entry.get_locale_string (KeyFileDesktop.GROUP, KeyFileDesktop.KEY_NAME);
            } catch (KeyFileError e) {
                debug ("Desktop Entry without a Name: %s", e.message);
            }

            try {
                entry_directory = entry.get_string (KeyFileDesktop.GROUP, KeyFileDesktop.KEY_PATH);
            } catch (KeyFileError e) {
                // Path is optional
            }
        }

        IntentCommand[] parsed = {};
        foreach (unowned var table in commands) {
            var command = new IntentCommand ();
            command.argv = decode_list (table, "exec");
            command.env = decode_list (table, "env");
            foreach (unowned var variable in command.env) {
                if (variable.index_of_char ('=') < 1) {
                    throw new DBusError.INVALID_ARGS ("Environment entries must be key=value");
                }
            }

            var directory = "";
            var value = table.lookup ("working_directory");
            if (value != null) {
                if (!value.is_of_type (VariantType.BYTESTRING)) {
                    throw new DBusError.INVALID_ARGS ("working_directory must be a byte string");
                }

                directory = decode_variant (value);
            }

            command.working_directory = resolve_directory (directory, entry_directory, home);
            parsed += command;
        }

        // No commands at all still opens a shell
        if (parsed.length == 0) {
            var command = new IntentCommand ();
            command.working_directory = resolve_directory ("", entry_directory, home);
            parsed += command;
        }

        request.commands = parsed;

        var keep_open = options.lookup ("keep-terminal-open");
        if (keep_open != null) {
            if (!keep_open.is_of_type (VariantType.BOOLEAN)) {
                throw new DBusError.INVALID_ARGS ("keep-terminal-open must be a boolean");
            }

            request.keep_open = keep_open.get_boolean ();
        }

        foreach (unowned var key in new string[] { "activation-token", "desktop-startup-id" }) {
            var token = platform_data.lookup (key);
            if (request.startup_id == null && token != null && token.is_of_type (VariantType.STRING)) {
                request.startup_id = token.get_string ();
            }
        }

        return request;
    }

    private static string resolve_directory (string requested, string? entry_directory, string home) {
        var directory = requested;
        if (directory == "" && entry_directory != null) {
            directory = entry_directory;
        }

        if (directory == "") {
            return home;
        }

        return Path.is_absolute (directory) ? directory : Path.build_filename (home, directory);
    }

    private static string[] decode_list (HashTable<string, Variant> table, string key) throws DBusError {
        string[] list = {};
        var value = table.lookup (key);
        if (value == null) {
            return list;
        }

        if (!value.is_of_type (VariantType.BYTESTRING_ARRAY)) {
            throw new DBusError.INVALID_ARGS ("%s must be an array of byte strings", key);
        }

        for (size_t i = 0; i < value.n_children (); i++) {
            list += decode_variant (value.get_child_value (i));
        }

        return list;
    }

    private static string decode_variant (Variant value) throws DBusError {
        var bytes = value.get_data_as_bytes ();
        return decode (bytes.get_data ());
    }

    /** The bytes as a string, with or without the trailing NUL the specification asks for. */
    private static string decode (uint8[] data) throws DBusError {
        var length = data.length;
        if (length > 0 && data[length - 1] == 0) {
            length--;
        }

        var builder = new StringBuilder ();
        for (var i = 0; i < length; i++) {
            if (data[i] == 0) {
                throw new DBusError.INVALID_ARGS ("Byte strings cannot contain NUL");
            }

            builder.append_c ((char) data[i]);
        }

        return builder.str;
    }
}
