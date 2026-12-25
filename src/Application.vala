/*
 * SPDX-License-Identifier: LGPL-3.0-or-later
 * SPDX-FileCopyrightText: 2011-2025 elementary, Inc. (https://elementary.io)
 */

public class Terminal.Application : Gtk.Application {
    public const int MINIMUM_WIDTH = 600;
    public const int MINIMUM_HEIGHT = 400;

    private string commandline = "\0"; // used to temporary hold the argument to --commandline=
    private uint dbus_id = 0;
    private uint launcher_id = 0;
    private uint intent_id = 0;
    private uint launcher_name_id = 0;
    public Launcher? launcher { get; private set; }
    private DBusConnection? launcher_connection;

    public static GLib.Settings saved_state;
    public static GLib.Settings settings;

    public bool is_testing { get; set construct; }

    public Application () {
        Object (
            application_id: "com.oculusdesktop.terminal", /* Ensures only one instance runs */
            flags: ApplicationFlags.HANDLES_COMMAND_LINE | ApplicationFlags.CAN_OVERRIDE_APP_ID
        );
    }

    construct {
        Intl.setlocale (LocaleCategory.ALL, "");
        Intl.bindtextdomain (Config.GETTEXT_PACKAGE, Config.LOCALEDIR);
        Intl.bind_textdomain_codeset (Config.GETTEXT_PACKAGE, "UTF-8");
        Intl.textdomain (Config.GETTEXT_PACKAGE);

        var act = new SimpleAction ("process-finished", VariantType.STRING);
        add_action (act);
        act.activate.connect ((parameter) => {
            unowned var window_to_present = active_window;

            unowned var terminal_id = parameter.get_string ();

            foreach (unowned var window in (List<MainWindow>) get_windows ()) {
                unowned var page = window.get_page (terminal_id);
                if (page != null) {
                    window.notebook.selected_page = page;
                    window_to_present = window;
                    break;
                }
            }

            window_to_present.present ();
        });

        add_main_option ("version", 'v', 0, OptionArg.NONE, _("Show version"), null);
        // -n flag forces a new window
        add_main_option ("new-window", 'n', 0, OptionArg.NONE, _("Open a new terminal window"), null);
        // -t flag forces a new tab
        add_main_option ("new-tab", 't', 0, OptionArg.NONE, _("Open a new terminal tab at current working directory"), null);
        // -w flag defines the working directory that the new tab/window uses
        add_main_option ("working-directory", 'w', 0, OptionArg.FILENAME, _("Set shell working directory"), "DIR");
        // -e flag is used for running single strings as a command line
        add_main_option ("execute", 'e', 0, OptionArg.FILENAME_ARRAY, _("Run a program in terminal"), "PROGRAM");
        // -m flag starts terminal in a minimized state
        add_main_option ("minimized", 'm', 0, OptionArg.NONE, _("Open terminal in a minimized state"), null);
        // -x flag is used for using the rest of the command line in the new tab/window
        add_main_option (
            "commandline", 'x', 0, OptionArg.FILENAME, _("Run remainder of line as a command in terminal"), "COMMAND"
        );
    }

    protected override bool local_command_line (ref unowned string[] args, out int exit_status) {
        bool show_help = false;

        for (uint i = 1; args[i] != null; i++) {
            if (args[i][0] != '-') {
                continue;
            }

            // skip iterating if we are printing the version or showing the help page
            if (args[i] == "--version" || args[i][1] != '-' && "v" in args[i]) {
                print ("%s %s\n", Config.PROJECT_NAME, Config.VERSION);
                exit_status = 0;
                return true;
            } else if (args[i] == "--help" || args[i][1] != '-' && "h" in args[i]) {
                show_help = true;
                break;
            }

            /* --commandline behaviour is to use the rest of the command line as a array to execve().
             * we convert theses options to "--" here, since that give us the wanted semanitcs.
             */
            if (args[i][1] == '-') {
                if (args[i][2:] == "commandline" || args[i][2:].has_prefix ("commandline")) {
                    if (args[i].length > 14) {
                        commandline = args[i].substring (14);
                    }

                    args[i] = "--";
                }
            } else if ("x" in args[i]) {
                if ("w" in args[i] || "e" in args[i]) {
                    continue; // GLib.Application will show a error in this case
                }

                if (args[i].length != 2) {
                    args[i] = args[i].replace ("x", "");
                    if (args[i + 1] == null) {
                        continue; // Nothing to run: the other letters still count
                    }

                    commandline = args[++i];
                }

                args[i] = "--";
            }

            if (args[i] == "--") {
                break;
            }
        }

        if ("--" in args || show_help) {
            add_main_option (OPTION_REMAINING, '\0', 0, OptionArg.FILENAME_ARRAY, "", _("[-- COMMAND…]"));
        }

        return base.local_command_line (ref args, out exit_status);
    }

    protected override int handle_local_options (VariantDict options) {
        unowned string working_directory;
        unowned string[] args;

        if (options.lookup ("working-directory", "^&ay", out working_directory)) {
            if (working_directory != "\0") {
                Environment.set_current_dir (
                    Utils.sanitize_path (working_directory, Environment.get_current_dir (), false)
                ); // will be sent via platform-data
                options.insert ("new-tab", "b", true);
            }

            options.remove ("working-directory");
        }

        if (options.lookup (OPTION_REMAINING, "^a&ay", out args)) {
            if (commandline != "\0") {
                commandline += " %s".printf (string.joinv (" ", args));
            } else {
                commandline = string.joinv (" ", args);
            }
        }

        if (commandline != "\0") {
            options.insert ("commandline", "^&ay", commandline.escape ());
        }

        return -1;
    }

    protected override bool dbus_register (DBusConnection connection, string object_path) throws Error {
        base.dbus_register (connection, object_path);

        var dbus = new DBus ();
        dbus_id = connection.register_object (object_path, dbus);

        var intent = new Intent ();
        intent.launch = open_intent_window;
        intent_id = connection.register_object<Intent> (object_path, intent);

        dbus.attention_requested.connect ((id, message) => {
            TerminalWidget terminal = null;
            foreach (var window in (List<MainWindow>) get_windows ()) {
                if (terminal != null) {
                    break;
                }

                terminal = window.get_terminal (id);
            }

            if (terminal == null) {
                return;
            }

            unowned var window = (MainWindow) terminal.root;
            if (terminal != window.current_terminal || !window.is_active) {
                terminal.tab_state = ATTENTION;
            }

            if (window.is_active) {
                return;
            }

            var notification_title = _("Terminal needs your attention");
            var notification = new Notification (notification_title);
            if (message.length > 0) {
                notification.set_body (message);
            }

            notification.set_icon (TerminalWidget.TabState.ATTENTION.to_icon ());
            notification.set_default_action_and_target_value ("app.process-finished", new Variant.string (id));
            send_notification ("attention-requested-%s".printf (id), notification);

            ulong tab_change_handler = 0;
            ulong focus_in_handler = 0;

            tab_change_handler = window.notify["current-terminal"].connect ((obj, pspec) => {
                withdraw_notification_for_terminal (
                    (MainWindow) obj, terminal,
                    "attention-requested-%s".printf (id),
                    { TerminalWidget.TabState.ATTENTION },
                    tab_change_handler, focus_in_handler
                );
            });

            focus_in_handler = window.notify["is-active"].connect ((obj, pspec) => {
                if (((MainWindow) obj).is_active) {
                    withdraw_notification_for_terminal (
                        (MainWindow) obj, terminal,
                        "attention-requested-%s".printf (id),
                        { TerminalWidget.TabState.ATTENTION },
                        tab_change_handler, focus_in_handler
                    );
                }
            });
        });

        dbus.finished_process.connect ((id, process, exit_status) => {
            TerminalWidget terminal = null;

            foreach (var window in (List<MainWindow>) get_windows ()) {
                if (terminal != null) {
                    break;
                }

                terminal = window.get_terminal (id);
            }

            if (terminal == null) {
                return;
            } else if (!terminal.is_init_complete ()) {
                terminal.set_init_complete ();
                return;
            }

            var notification_title = _("Process completed");
            var tab_state = TerminalWidget.TabState.COMPLETED;
            if (exit_status != 0) {
                notification_title = _("Process exited with errors");
                tab_state = ERROR;
            }

            if (terminal != ((MainWindow) terminal.root).current_terminal) {
                terminal.tab_state = tab_state;
            } else if (terminal.tab_state == WORKING) {
                terminal.tab_state = NONE;
            }

            Timeout.add (200, () => {
                if (active_window.is_active) {
                    return Source.REMOVE;
                }

                var notification = new Notification (notification_title);
                notification.set_body (process);
                notification.set_icon (tab_state.to_icon ());
                notification.set_default_action_and_target_value ("app.process-finished", new Variant.string (id));
                send_notification ("process-finished-%s".printf (id), notification);

                ulong tab_change_handler = 0;
                ulong focus_in_handler = 0;

                tab_change_handler = ((MainWindow) terminal.root).notify["current-terminal"].connect ((obj, pspec) => {
                    withdraw_notification_for_terminal (
                        (MainWindow) obj, terminal,
                        "process-finished-%s".printf (id),
                        { TerminalWidget.TabState.COMPLETED, TerminalWidget.TabState.ERROR },
                        tab_change_handler, focus_in_handler
                    );
                });

                focus_in_handler = ((MainWindow) terminal.root).notify["is-active"].connect ((obj, pspec) => {
                    if (((MainWindow) obj).is_active) {
                        withdraw_notification_for_terminal (
                            (MainWindow) obj, terminal,
                            "process-finished-%s".printf (id),
                            { TerminalWidget.TabState.COMPLETED, TerminalWidget.TabState.ERROR },
                            tab_change_handler, focus_in_handler
                        );
                    }
                });

                return Source.REMOVE;
            });
        });

        return true;
    }

    private void withdraw_notification_for_terminal (
        MainWindow window,
        TerminalWidget terminal,
        string notification_id,
        TerminalWidget.TabState[] clear_states,
        ulong tab_change_handler,
        ulong focus_in_handler
    ) {
        if (window.current_terminal != terminal) {
            return;
        }

        foreach (var state in clear_states) {
            if (terminal.tab_state == state) {
                terminal.tab_state = NONE;
                break;
            }
        }

        withdraw_notification (notification_id);

        window.disconnect (tab_change_handler);
        window.disconnect (focus_in_handler);
    }

    protected override void startup () {
        base.startup ();
        var session_bus = get_dbus_connection ();
        if (session_bus != null) {
            try {
                register_launcher ();
            } catch (Error e) {
                warning ("The sandbox launcher is not available: %s", e.message);
            }
        }

        Granite.init ();
        Adw.init ();

        saved_state = new GLib.Settings ("io.elementary.terminal.saved-state");
        settings = new GLib.Settings ("io.elementary.terminal.settings");

        new Themes (); // Start listening to gsettings to sync headerbar dark style preference

        var provider = new Gtk.CssProvider ();
        provider.load_from_resource ("/com/oculusdesktop/terminal/Application.css");

        /* Vte.Terminal itself registers its default styling with the APPLICATION priority:
         * https://gitlab.gnome.org/GNOME/vte/blob/0.68.0/src/vtegtk.cc#L844-847
         * To be able to overwrite their styles, we need to use +1.
         */
        Gtk.StyleContext.add_provider_for_display (
            Gdk.Display.get_default (),
            provider,
            Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 1
        );

        var new_window_action = new SimpleAction ("new-window", null);
        new_window_action.activate.connect (() => {
            string dir = Environment.get_home_dir ();
            var current = (MainWindow?) active_window;
            if (current != null && current.current_terminal != null) {
                dir = current.current_terminal.current_working_directory;
            }

            open_window_with_command (dir, "");
        });

        // The desktop file's actions: launchers call these by name for a D-Bus activatable app
        var desktop_new_window = new SimpleAction ("NewWindow", null);
        desktop_new_window.activate.connect (() => open_window_with_command (Environment.get_home_dir (), ""));
        add_action (desktop_new_window);

        var desktop_new_root = new SimpleAction ("NewRootWindow", null);
        desktop_new_root.activate.connect (() => {
            var window = (MainWindow?) active_window;
            if (window == null) {
                open_window_with_command (Environment.get_home_dir (), "sudo -s");
            } else {
                window.add_tab_with_working_directory (Environment.get_home_dir (), "sudo -s");
                window.present ();
            }
        });
        add_action (desktop_new_root);

        var desktop_new_toolbox = new SimpleAction ("NewToolboxWindow", null);
        desktop_new_toolbox.activate.connect (() => {
            open_window_with_command (Environment.get_home_dir (), "oculus-toolbox-enter");
        });
        add_action (desktop_new_toolbox);

        var quit_action = new SimpleAction ("quit", null);
        quit_action.activate.connect (close);

        add_action (new_window_action);
        add_action (quit_action);

        set_accels_for_action ("app.new-window", { "<Control><Shift>N" });
        set_accels_for_action ("app.quit", { "<Control><Shift>Q" });
    }

    /** Launchers call Activate, not the command line, for a D-Bus activatable app. */
    protected override void activate () {
        var window = (MainWindow?) active_window;
        if (window != null) {
            window.present ();
            return;
        }

        window = new MainWindow (this);
        window.open_saved_tabs ();
        if (window.notebook.n_pages == 0) {
            window.add_tab_with_working_directory (Environment.get_home_dir (), "", true);
        }

        window.present ();
        remember_window_geometry (window);
    }

    private void open_window_with_command (string directory, string command) {
        var is_first_window = active_window == null;
        var window = new_window_like_active ();
        window.add_tab_with_working_directory (directory, command, true);
        window.present ();
        if (is_first_window) {
            remember_window_geometry (window);
        }
    }

    /** One window per LaunchCommand call, with a tab for each command. */
    private void open_intent_window (IntentRequest request) {
        var is_first_window = active_window == null;
        var window = new_window_like_active ();
        foreach (unowned var command in request.commands) {
            window.add_intent_tab (command, request.title, request.keep_open);
        }

        // Every command can already be over by now, which closes the window
        if (window.notebook.n_pages == 0) {
            return;
        }

        if (request.startup_id != null) {
            window.startup_id = request.startup_id;
        }

        window.present ();
        if (is_first_window) {
            remember_window_geometry (window);
        }
    }

    private MainWindow new_window_like_active () {
        unowned var current = active_window;
        var window = new MainWindow (this);
        if (current != null) {
            window.set_size_request (current.width_request, current.height_request);
        }

        return window;
    }

    private void remember_window_geometry (MainWindow window) {
        /*
        * This is very finicky. Bind size after present else set_titlebar gives us bad sizes
        * Set maximize after height/width else window is min size on unmaximize
        * Bind maximize as SET else get get bad sizes
        */
        saved_state.bind ("window-height", window, "default-height", SettingsBindFlags.DEFAULT);
        saved_state.bind ("window-width", window, "default-width", SettingsBindFlags.DEFAULT);

        if (saved_state.get_boolean ("is-maximized")) {
            window.maximize ();
        }

        saved_state.bind ("is-maximized", window, "maximized", SettingsBindFlags.SET);
    }

    protected override int command_line (ApplicationCommandLine command_line) {
        unowned var options = command_line.get_options_dict ();
        var window = (MainWindow) active_window;
        var is_first_window = window == null;
        bool new_window;

        // Always restore tabs if creating first window, but no extra tab at this stage
        if (is_first_window || options.lookup ("new-window", "b", out new_window) && new_window) {
            window = new MainWindow (this);
        }

        // If a specified working directory is not requested, use the current working directory from the commandline
        unowned var working_directory = command_line.get_cwd ();
        unowned string[] commands;
        unowned string command;
        bool new_tab, minimized;

        options.lookup ("new-tab", "b", out new_tab);
        Adw.TabPage? added_page = null;

        if (options.lookup ("execute", "^a&ay", out commands)) {
            for (var i = 0; commands[i] != null; i++) {
                if (commands[i] != "\0") {
                    added_page = window.add_tab_with_working_directory (working_directory, commands[i], new_tab);
                }
            }
        } else if (options.lookup ("commandline", "^&ay", out command) && command != "\0") {
            added_page = window.add_tab_with_working_directory (working_directory, command, new_tab);
        }

        // Only try to restore saved tabs if first window and a command was not executed
        // If "execute" option or "commandline" option used also ignore any "new-tab" option
        // because these add new tab(s) already
        // Also when the window already has tabs (e.g. "Open in Terminal" while running): honour -t / -w
        if (window.notebook.n_pages == 0 || (new_tab && added_page == null)) {
            if (!new_tab && is_first_window) {
                window.open_saved_tabs ();
            }

            // Ensure at least one tab
            if (new_tab || window.notebook.n_pages == 0) {
                added_page = window.add_tab_with_working_directory (working_directory, "", new_tab);
            }
        }

        if (added_page != null) {
            window.notebook.selected_page = added_page;
        } // Else one of the restored tabs will be selected

        if (options.lookup ("minimized", "b", out minimized) && minimized) {
            window.minimize ();
        } else {
            window.present ();
        }

        if (is_first_window) {
            remember_window_geometry (window);
        }

        return 0;
    }

    /**
     * The separate bus name that sandboxed apps may be granted instead of this application's own (see Launcher).
     * It has a connection of its own: being allowed to talk to a name lets an app call every object on the connection
     * that owns it, and this application's connection has interfaces that run any command on the host.
     */
    private void register_launcher () throws Error {
        launcher_connection = new DBusConnection.for_address_sync (
            BusType.SESSION.get_address_sync (),
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION
        );
        launcher = new Launcher (launcher_connection);
        launcher_id = launcher_connection.register_object<Launcher> (Launcher.OBJECT_PATH, launcher);
        launcher.open_tab = (app_id, argv, handle) => {
            var window = (MainWindow?) active_window;
            if (window == null) {
                window = new MainWindow (this);
            }

            return window.add_bridge_tab (argv, (status) => launcher.finish (handle, status));
        };

        // Tests run next to a real Terminal and must not take its name
        if (!is_testing) {
            launcher_name_id = Bus.own_name_on_connection (
                launcher_connection, Launcher.BUS_NAME, BusNameOwnerFlags.NONE, null, null
            );
        }
    }

    protected override void dbus_unregister (DBusConnection connection, string path) {
        if (launcher_name_id != 0) {
            Bus.unown_name (launcher_name_id);
        }

        if (launcher_id != 0) {
            launcher_connection.unregister_object (launcher_id);
        }

        if (intent_id != 0) {
            connection.unregister_object (intent_id);
        }

        if (dbus_id != 0) {
            connection.unregister_object (dbus_id);
        }

        base.dbus_unregister (connection, path);
    }

    public void close () {
        // Closing a window takes it off the application's list, so walk a copy
        foreach (var window in get_windows ().copy ()) {
            window.close (); // if all windows is closed, the main loop will stop automatically.
        }
    }
}

#if !TESTS
public static int main (string[] args) {
    return new Terminal.Application ().run (args);
}
#endif
