/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// The application, its windows and tabs, on a private bus with private XDG folders and settings in memory. The user's
// shell is a stand-in that writes down the lines it is given and runs none of them.

delegate bool Cond ();

Terminal.Application app;
string tmp;
string shell_log;
string start_log;
string open_log;

void wait_for (Cond cond, string what) {
    var context = MainContext.default ();
    var timer = new Timer ();
    while (!cond ()) {
        if (timer.elapsed () > 20) {
            error ("Timed out waiting for %s", what);
        }
        while (context.pending ()) {
            context.iteration (false);
        }
        Thread.usleep (2000);
    }
}

void spin (uint ms) {
    var timer = new Timer ();
    wait_for (() => timer.elapsed () * 1000 >= ms, "time to pass");
}

string contents (string path) {
    string text;
    try {
        FileUtils.get_contents (path, out text);
    } catch (FileError e) {
        return "";
    }
    return text;
}

int count (string path, string line) {
    var found = 0;
    foreach (unowned var candidate in contents (path).split ("\n")) {
        if (candidate == line) {
            found++;
        }
    }
    return found;
}

string folder (string name) {
    var path = Path.build_filename (tmp, name);
    DirUtils.create_with_parents (path, 0700);
    return path;
}

unowned GLib.Settings settings () {
    return Terminal.Application.settings;
}

unowned GLib.Settings state () {
    return Terminal.Application.saved_state;
}

void reset () {
    foreach (unowned var each in new GLib.Settings[] { settings (), state () }) {
        string[] keys = each.settings_schema.list_keys ();
        foreach (unowned var key in keys) {
            each.reset (key);
        }
    }
    settings ().set_string ("shell", Path.build_filename (tmp, "bin", "fake-shell"));
    FileUtils.remove (shell_log);
    FileUtils.remove (start_log);
    app.is_testing = true;
}

Gtk.Widget[] find_all (Gtk.Widget from, Type type) {
    Gtk.Widget[] found = {};
    if (from.get_type ().is_a (type)) {
        found += from;
    }
    for (var child = from.get_first_child (); child != null; child = child.get_next_sibling ()) {
        foreach (var widget in find_all (child, type)) {
            found += widget;
        }
    }
    return found;
}

Gtk.Widget? toplevel_of (Type type) {
    var list = Gtk.Window.get_toplevels ();
    for (uint i = 0; i < list.get_n_items (); i++) {
        var window = (Gtk.Widget) list.get_item (i);
        if (window.get_type ().is_a (type) && window.visible) {
            return window;
        }
    }
    return null;
}

Object controller (Gtk.Widget widget, Type type, int nth = 0) {
    var list = widget.observe_controllers ();
    for (uint i = 0; i < list.get_n_items (); i++) {
        var item = list.get_item (i);
        if (item.get_type () == type && nth-- == 0) {
            return item;
        }
    }
    error ("No %s", type.name ());
}

uint windows () {
    return app.get_windows ().length ();
}

void close_all () {
    var open = new GenericArray<Gtk.Window> ();
    foreach (var window in app.get_windows ()) {
        open.add (window);
    }
    foreach (var window in open.data) {
        var main_window = window as Terminal.MainWindow;
        if (main_window != null) {
            for (var i = 0; i < main_window.notebook.n_pages; i++) {
                term_at (main_window, i).term_ps ();
            }
        }
        window.destroy ();
    }
    spin (50);
}

Terminal.TerminalWidget term_at (Terminal.MainWindow window, int i) {
    return Terminal.TerminalView.get_term_widget (window.notebook.tab_view.get_nth_page (i));
}

// Every terminal's shell is up and in its folder
void settle (Terminal.MainWindow window) {
    wait_for (() => {
        for (var i = 0; i < window.notebook.n_pages; i++) {
            if (term_at (window, i).get_shell_location () == "") {
                return false;
            }
        }
        return true;
    }, "the shells");
    spin (300);
}

Terminal.MainWindow new_window (string directory) {
    var window = new Terminal.MainWindow (app);
    window.add_tab_with_working_directory (directory, "", true);
    window.present ();
    settle (window);
    return window;
}

void run_action (Terminal.MainWindow window, string name, Variant? parameter = null) {
    window.actions.activate_action (name, parameter);
    spin (50);
}

bool press (Gtk.Widget widget, uint keyval, Gdk.ModifierType modifiers = 0) {
    Gdk.KeymapKey[] keys;
    uint code = 0;
    if (widget.get_display ().map_keyval (keyval, out keys)) {
        code = keys[0].keycode;
    }
    var key_controller = (Gtk.EventControllerKey) controller (widget, typeof (Gtk.EventControllerKey));
    var handled = key_controller.key_pressed (keyval, code, modifiers);
    key_controller.key_released (keyval, code, modifiers);
    return handled;
}

string screen (Terminal.TerminalWidget term) {
    long col, row;
    term.get_cursor_position (out col, out row);
    size_t length;
    return term.get_text_range_format (GhosttyGtk.Format.TEXT, 0, 0, row, 1000, out length) ?? "";
}

// What the person typing a command does: the terminal notes where it starts and where Return was pressed
void type_command (Terminal.TerminalWidget term, string command) {
    press (term, Gdk.Key.a);
    term.feed_child (command.data);
    spin (200);
    press (term, Gdk.Key.Return);
    term.feed_child ("\n".data);
    wait_for (() => count (shell_log, command) > 0, "the shell to get " + command);
    spin (400);
}

string clipboard_text () {
    string? text = null;
    var done = false;
    Gdk.Display.get_default ().get_clipboard ().read_text_async.begin (null, (obj, res) => {
        try {
            text = ((Gdk.Clipboard) obj).read_text_async.end (res);
        } catch (Error e) {
        }
        done = true;
    });
    wait_for (() => done, "the clipboard");
    return text ?? "";
}

Variant? call (string bus_name, string path, string iface, string method, Variant args) throws Error {
    Variant? reply = null;
    Error? failure = null;
    var done = false;
    app.get_dbus_connection ().call.begin (bus_name, path, iface, method, args, null, DBusCallFlags.NONE, -1, null, (obj, res) => {
        try {
            reply = ((DBusConnection) obj).call.end (res);
        } catch (Error e) {
            failure = e;
        }
        done = true;
    });
    wait_for (() => done, method);
    if (failure != null) {
        throw failure;
    }
    return reply;
}

void call_app (string iface, string method, Variant args) {
    try {
        call (app.get_dbus_connection ().unique_name, app.get_dbus_object_path (), iface, method, args);
    } catch (Error e) {
        error ("%s: %s", method, e.message);
    }
    spin (100);
}

// Runs the application's own reading of the command line, and hands back what it made of it
VariantDict? parse (string[] words) {
    var instance = new Terminal.Application () { application_id = "com.oculusdesktop.terminal.tests.cli" };
    VariantDict? result = null;
    instance.handle_local_options.connect_after ((options) => {
        result = options;
        return 0;
    });
    string[] args = { "terminal" };
    foreach (unowned var word in words) {
        args += word;
    }
    assert_cmpint (instance.run (args), CompareOperator.EQ, 0);
    return result;
}

string commandline_of (string[] words) {
    var value = parse (words).lookup_value ("commandline", null);
    return value == null ? "(none)" : value.get_bytestring ();
}

void test_local_command_line () {
    assert_cmpstr (commandline_of ({ "--commandline=true" }), CompareOperator.EQ, "true");
    assert_cmpstr (commandline_of ({ "--commandline", "echo", "a b" }), CompareOperator.EQ, "echo a b");
    assert_cmpstr (commandline_of ({ "--commandline=echo", "hi" }), CompareOperator.EQ, "echo hi");
    assert_cmpstr (commandline_of ({ "-x", "echo", "-e", "a\tb" }), CompareOperator.EQ, "echo -e a\\tb");
    assert_cmpstr (commandline_of ({ "-nx", "top", "-d1" }), CompareOperator.EQ, "top -d1");
    assert_cmpstr (commandline_of ({ "plain", "-t" }), CompareOperator.EQ, "(none)");

    // -x with nothing after it is no command, and the other letters still count
    var options = parse ({ "-nx" });
    assert_true (options.contains ("new-window"));
    assert_false (options.contains ("commandline"));

    // These answer at once, without opening anything
    assert_null (parse ({ "--version" }));
    assert_null (parse ({ "-v" }));

    var cwd = Environment.get_current_dir ();
    var work = folder ("cli");
    options = parse ({ "-w", work });
    assert_false (options.contains ("working-directory"));
    assert_true (options.lookup_value ("new-tab", null).get_boolean ());
    assert_cmpstr (Environment.get_current_dir (), CompareOperator.EQ, work);
    Environment.set_current_dir (cwd);
}

void test_utf8_locale () {
    string[] names = { "LC_ALL", "LC_CTYPE", "LANG" };
    string?[] before = {};
    foreach (unowned var name in names) {
        before += Environment.get_variable (name);
        Environment.unset_variable (name);
    }
    assert_cmpstr (Terminal.TerminalWidget.utf8_locale_env ()[0], CompareOperator.EQ, "LC_CTYPE=C.UTF-8");
    Environment.set_variable ("LANG", "de_DE@euro", true);
    assert_cmpstr (Terminal.TerminalWidget.utf8_locale_env ()[0], CompareOperator.EQ, "LANG=de_DE.UTF-8@euro");
    Environment.set_variable ("LC_CTYPE", "en_US.ISO-8859-1", true);
    assert_cmpstr (Terminal.TerminalWidget.utf8_locale_env ()[0], CompareOperator.EQ, "LC_CTYPE=en_US.UTF-8");
    Environment.set_variable ("LC_ALL", "fr_FR.utf8", true);
    assert_cmpint (Terminal.TerminalWidget.utf8_locale_env ().length, CompareOperator.EQ, 0);
    for (var i = 0; i < names.length; i++) {
        if (before[i] != null) {
            Environment.set_variable (names[i], before[i], true);
        } else {
            Environment.unset_variable (names[i]);
        }
    }
}

void command_line (string options, string cwd) {
    var line = (ApplicationCommandLine) Object.new (
        typeof (ApplicationCommandLine),
        "options", new Variant.parsed (options),
        "platform-data", new Variant.parsed ("{'cwd': <b'%s'>}".printf (cwd))
    );
    app.command_line (line);
    spin (100);
}

void test_command_line () {
    reset ();
    var work = folder ("remote");
    state ().set_strv ("tabs", { folder ("saved-a"), folder ("saved-b") });
    state ().set_int ("focused-tab", 1);

    // The first window brings the saved tabs back
    command_line ("@a{sv} {}", work);
    var window = (Terminal.MainWindow) app.active_window;
    assert_cmpint (window.notebook.n_pages, CompareOperator.EQ, 2);
    settle (window);
    assert_cmpstr (window.current_terminal.get_shell_location (), CompareOperator.EQ, folder ("saved-b"));

    command_line ("{'new-tab': <true>}", work);
    assert_cmpint (window.notebook.n_pages, CompareOperator.EQ, 3);
    settle (window);
    assert_cmpstr (window.current_terminal.get_shell_location (), CompareOperator.EQ, work);

    // Each program gets a tab, and is typed into its shell
    command_line ("{'execute': <[b'first', b'', b'second']>}", work);
    assert_cmpint (window.notebook.n_pages, CompareOperator.EQ, 5);
    wait_for (() => count (shell_log, "first") == 1 && count (shell_log, "second") == 1, "the programs");

    command_line ("{'commandline': <b'third'>, 'minimized': <true>}", work);
    assert_cmpint (window.notebook.n_pages, CompareOperator.EQ, 6);
    wait_for (() => count (shell_log, "third") == 1, "the command");

    // With nothing asked for, nothing is added
    command_line ("@a{sv} {}", work);
    assert_cmpint (window.notebook.n_pages, CompareOperator.EQ, 6);
    assert_cmpuint (windows (), CompareOperator.EQ, 1);

    command_line ("{'new-window': <true>}", work);
    assert_cmpuint (windows (), CompareOperator.EQ, 2);
    close_all ();
}

void test_activate_and_actions () {
    reset ();
    state ().set_boolean ("is-maximized", true);
    app.activate ();
    var window = (Terminal.MainWindow) app.active_window;
    assert_cmpint (window.notebook.n_pages, CompareOperator.EQ, 1);
    app.activate ();
    assert_cmpuint (windows (), CompareOperator.EQ, 1);
    settle (window);

    // The launcher's "New root window" adds a tab to the window there is
    app.activate_action ("NewRootWindow", null);
    wait_for (() => count (shell_log, "sudo -s") == 1, "sudo");
    assert_cmpint (window.notebook.n_pages, CompareOperator.EQ, 2);
    close_all ();

    app.activate_action ("NewRootWindow", null);
    wait_for (() => count (shell_log, "sudo -s") == 2, "sudo");
    assert_cmpuint (windows (), CompareOperator.EQ, 1);

    app.activate_action ("NewWindow", null);
    app.activate_action ("new-window", null);
    assert_cmpuint (windows (), CompareOperator.EQ, 3);
    app.activate_action ("NewToolboxWindow", null);
    assert_cmpuint (windows (), CompareOperator.EQ, 4);
    wait_for (() => count (shell_log, "oculus-toolbox-enter") == 1, "the toolbox command");

    app.activate_action ("quit", null);
    wait_for (() => windows () == 0, "every window to close");
}

void test_tabs () {
    reset ();
    var one = folder ("tabs/one");
    var two = folder ("tabs/two");
    var window = new_window (one);
    var view = window.notebook;
    assert_cmpstr (view.selected_page.title, CompareOperator.EQ, "one");

    // Asking for a folder that is already open finds its tab; a new one is opened otherwise
    var first = view.selected_page;
    assert_true (window.add_tab_with_working_directory (one) == first);
    assert_null (window.add_tab_with_working_directory (""));
    window.add_tab_with_working_directory (two);
    assert_cmpint (view.n_pages, CompareOperator.EQ, 2);
    settle (window);

    run_action (window, Terminal.MainWindow.ACTION_NEW_TAB);
    assert_cmpint (view.n_pages, CompareOperator.EQ, 3);
    settle (window);
    assert_cmpstr (window.current_terminal.get_shell_location (), CompareOperator.EQ, Environment.get_home_dir ());

    view.selected_page = first;
    spin (100);
    settings ().set_boolean ("follow-last-tab", true);
    run_action (window, Terminal.MainWindow.ACTION_NEW_TAB);
    settle (window);
    assert_cmpstr (window.current_terminal.get_shell_location (), CompareOperator.EQ, one);
    assert_cmpint (view.n_pages, CompareOperator.EQ, 4);

    run_action (window, "action-next-tab");
    assert_true (view.selected_page == first);
    run_action (window, "action-previous-tab");
    assert_cmpint (view.tab_view.get_page_position (view.selected_page), CompareOperator.EQ, 3);
    run_action (window, "action-move-tab-left");
    assert_cmpint (view.tab_view.get_page_position (view.selected_page), CompareOperator.EQ, 2);
    run_action (window, "action-move-tab-right");
    assert_cmpint (view.tab_view.get_page_position (view.selected_page), CompareOperator.EQ, 3);

    // Alt+number picks a tab, Alt+9 the last, unless that is turned off
    var alt = Gdk.ModifierType.ALT_MASK;
    assert_true (press (view, Gdk.Key.@2, alt));
    assert_cmpint (view.tab_view.get_page_position (view.selected_page), CompareOperator.EQ, 1);
    assert_true (press (view, Gdk.Key.@9, alt));
    assert_cmpint (view.tab_view.get_page_position (view.selected_page), CompareOperator.EQ, 3);
    settings ().set_boolean ("alt-changes-tab", false);
    assert_false (press (view, Gdk.Key.@2, alt));
    settings ().set_boolean ("alt-changes-tab", true);

    // Alt+0 numbers the tabs until the key is let go
    var keys = (Gtk.EventControllerKey) controller (view, typeof (Gtk.EventControllerKey));
    var title = first.title;
    assert_true (keys.key_pressed (Gdk.Key.@0, 0, alt));
    assert_cmpstr (first.title, CompareOperator.EQ, "(1) " + title);
    keys.key_released (Gdk.Key.@0, 0, alt);
    assert_cmpstr (first.title, CompareOperator.EQ, title);
    // Holding Alt does the same after a moment
    keys.key_pressed (Gdk.Key.Alt_L, 0, 0);
    wait_for (() => first.title == "(1) " + title, "the tab numbers");
    keys.key_released (Gdk.Key.Alt_L, 0, 0);
    assert_cmpstr (first.title, CompareOperator.EQ, title);

    // The tab menu only offers what can be done with the tab under it
    var last = view.tab_view.get_nth_page (3);
    view.tab_view.setup_menu (last);
    assert_false (window.get_simple_action (Terminal.MainWindow.ACTION_CLOSE_TABS_TO_RIGHT).enabled);
    assert_true (window.get_simple_action (Terminal.MainWindow.ACTION_CLOSE_OTHER_TABS).enabled);
    view.tab_view.setup_menu (first);
    assert_true (window.get_simple_action (Terminal.MainWindow.ACTION_CLOSE_TABS_TO_RIGHT).enabled);

    run_action (window, Terminal.MainWindow.ACTION_DUPLICATE_TAB);
    assert_cmpint (view.n_pages, CompareOperator.EQ, 5);
    settle (window);
    assert_cmpstr (term_at (window, 1).get_shell_location (), CompareOperator.EQ, one);

    view.tab_view.setup_menu (view.tab_view.get_nth_page (2));
    run_action (window, Terminal.MainWindow.ACTION_CLOSE_TABS_TO_RIGHT);
    wait_for (() => view.n_pages == 3, "the tabs on the right to close");
    view.tab_view.setup_menu (first);
    run_action (window, Terminal.MainWindow.ACTION_CLOSE_OTHER_TABS);
    wait_for (() => view.n_pages == 1, "the other tabs to close");

    // Closed tabs can be brought back
    Gtk.MenuButton? history = null;
    foreach (var widget in find_all (window, typeof (Gtk.MenuButton))) {
        if (widget.tooltip_text == "Closed Tabs") {
            history = (Gtk.MenuButton) widget;
        }
    }
    var menu = history.menu_model;
    assert_cmpint (menu.get_n_items (), CompareOperator.GE, 1);
    var closed = menu.get_item_attribute_value (0, Menu.ATTRIBUTE_TARGET, VariantType.STRING).get_string ();
    var entries = menu.get_n_items ();
    run_action (window, Terminal.MainWindow.ACTION_RESTORE_CLOSED_TAB, new Variant.string (closed));
    assert_cmpint (view.n_pages, CompareOperator.EQ, 2);
    settle (window);
    assert_cmpstr (window.current_terminal.get_shell_location (), CompareOperator.EQ, closed);
    assert_true (entries == 1 ? history.menu_model == null : history.menu_model.get_n_items () == entries - 1);

    // The list keeps the twenty newest, each once
    for (var i = 0; i < 25; i++) {
        view.make_restorable ("/closed/%d".printf (i));
    }
    view.make_restorable ("/closed/20");
    menu = history.menu_model;
    assert_cmpint (menu.get_n_items (), CompareOperator.EQ, 20);
    assert_cmpstr (menu.get_item_attribute_value (0, Menu.ATTRIBUTE_TARGET, VariantType.STRING).get_string (),
                   CompareOperator.EQ, "/closed/20");

    // Moving a tab to a window of its own
    view.tab_view.setup_menu (view.tab_view.get_nth_page (1));
    run_action (window, Terminal.MainWindow.ACTION_MOVE_TAB_TO_NEW_WINDOW);
    assert_cmpuint (windows (), CompareOperator.EQ, 2);
    assert_cmpint (view.n_pages, CompareOperator.EQ, 1);

    // A tab whose shell ends goes away, and the window with its last tab
    var before = windows ();
    view.tab_view.setup_menu (null);
    term_at (window, 0).feed_child ("\x04".data);
    wait_for (() => windows () == before - 1, "the window to close with its shell");
    close_all ();
}

void test_tab_names () {
    reset ();
    var window = new_window (folder ("x/deep/same"));
    window.add_tab_with_working_directory (folder ("y/deep/same"), "", true);
    window.add_tab_with_working_directory (folder ("z/other"), "", true);
    var view = window.notebook;
    // Folders of the same name are told apart by their parents, once the terminals have said where they are
    for (var i = 0; i < 3; i++) {
        view.selected_page = view.tab_view.get_nth_page (i);
        spin (200);
        term_at (window, i).feed_child ("hello\n".data);
    }
    wait_for (() => view.tab_view.get_nth_page (0).title == "x/deep/same", "the first name");
    wait_for (() => view.tab_view.get_nth_page (1).title == "y/deep/same", "the second name");
    assert_cmpstr (view.tab_view.get_nth_page (2).title, CompareOperator.EQ, "other");
    wait_for (() => window.title == folder ("z/other"), "the window title");

    // A title set by a program in the terminal wins
    term_at (window, 2).feed_child ("osc\n".data);
    wait_for (() => window.title == "Named by the program", "the program's title");
    close_all ();
}

void test_saved_tabs () {
    reset ();
    app.is_testing = false;
    var one = folder ("keep/one");
    var two = folder ("keep/two");
    var window = new_window (one);
    window.add_tab_with_working_directory (two, "", true);
    settle (window);
    term_at (window, 1).increase_font_size ();
    window.save_opened_terminals (true, true);
    assert_cmpstrv (state ().get_strv ("tabs"), { one, two });
    assert_cmpfloat (double.parse (state ().get_strv ("tab-zooms")[1]), CompareOperator.GT, 1.05);

    // Closing the window leaves the list for next time
    window.close ();
    wait_for (() => windows () == 0, "the window to close");
    assert_cmpstrv (state ().get_strv ("tabs"), { one, two });

    state ().set_strv ("tabs", { folder ("keep/gone") + "/no", one, two });
    state ().set_strv ("tab-zooms", { "1", "9", "1.5", "2" });
    state ().set_int ("focused-tab", 2);
    var restored = new Terminal.MainWindow (app);
    restored.open_saved_tabs ();
    assert_cmpint (restored.notebook.n_pages, CompareOperator.EQ, 2);
    assert_cmpfloat (term_at (restored, 0).font_scale, CompareOperator.EQ, Terminal.TerminalWidget.MAX_SCALE);
    assert_cmpfloat (term_at (restored, 1).font_scale, CompareOperator.EQ, 1.5);
    assert_cmpint (restored.notebook.tab_view.get_page_position (restored.notebook.selected_page), CompareOperator.EQ, 1);
    close_all ();

    // When none of the folders is left, one tab opens here instead
    reset ();
    state ().set_strv ("tabs", { "/nowhere/at/all" });
    restored = new Terminal.MainWindow (app);
    restored.open_saved_tabs ();
    assert_cmpint (restored.notebook.n_pages, CompareOperator.EQ, 1);
    close_all ();

    // With nothing saved there is a tab at home, and with remembering off none
    reset ();
    restored = new Terminal.MainWindow (app);
    restored.open_saved_tabs ();
    assert_cmpint (restored.notebook.n_pages, CompareOperator.EQ, 1);
    settings ().set_boolean ("remember-tabs", false);
    var other = new Terminal.MainWindow (app);
    other.open_saved_tabs ();
    assert_cmpint (other.notebook.n_pages, CompareOperator.EQ, 0);
    close_all ();
}

void test_commands_fed_to_the_shell () {
    reset ();
    var window = new_window (folder ("feed"));
    var term = window.current_terminal;

    // A folder's name is data: quotes in it must not end the word
    var odd = folder ("feed/it's; touch nothing; '");
    run_action (window, Terminal.MainWindow.ACTION_TAB_ACTIVE_SHELL, new Variant.string (odd));
    var expected = "cd %s;clear".printf (Shell.quote (odd));
    wait_for (() => count (shell_log, expected) == 1, "cd");
    run_action (window, Terminal.MainWindow.ACTION_TAB_ACTIVE_SHELL, new Variant.string ("/srv/plain"));
    wait_for (() => count (shell_log, "cd '/srv/plain';clear") == 1, "cd");

    run_action (window, Terminal.MainWindow.ACTION_TAB_RELOAD);
    wait_for (() => count (shell_log, "reset;cd '%s';clear".printf (folder ("feed"))) == 1, "reload");

    term.activate_action ("term.clear-screen", null);
    wait_for (() => count (shell_log, "clear -x") == 1, "clear");
    term.activate_action ("term.reset", null);
    wait_for (() => count (shell_log, "reset") == 1, "reset");

    var ctrl_shift = Gdk.ModifierType.CONTROL_MASK | Gdk.ModifierType.SHIFT_MASK;
    assert_true (press (term, Gdk.Key.l, ctrl_shift));
    wait_for (() => count (shell_log, "clear -x") == 2, "clear by key");
    assert_true (press (term, Gdk.Key.k, ctrl_shift));
    wait_for (() => count (shell_log, "reset") == 2, "reset by key");

    // Ctrl+Backspace deletes a word: the shell gets Escape, Delete
    term.feed_child ("bytes\n".data);
    wait_for (() => "ready" in screen (term), "raw input");
    assert_true (press (term, Gdk.Key.BackSpace, Gdk.ModifierType.CONTROL_MASK));
    wait_for (() => count (shell_log, " 1b 7f") == 1, "the word delete");

    // Dropped files arrive as quoted paths; other dropped text as it is
    var drop = (Gtk.DropTarget) controller (term, typeof (Gtk.DropTarget));
    bool taken = false;
    var value = Value (typeof (string));
    value.set_string ("file:///srv/a%20file");
    Signal.emit_by_name (drop, "drop", value, 0.0, 0.0, out taken);
    assert_true (taken);
    term.feed_child ("\n".data);
    wait_for (() => count (shell_log, "'/srv/a file' ") == 1, "the dropped path");
    value.set_string ("just words");
    Signal.emit_by_name (drop, "drop", value, 0.0, 0.0, out taken);
    term.feed_child ("\n".data);
    wait_for (() => count (shell_log, "just words") == 1, "the dropped text");
    close_all ();
}

void respond (Type type, Gtk.ResponseType response) {
    wait_for (() => toplevel_of (type) != null, "the dialog");
    ((Gtk.Dialog) toplevel_of (type)).response (response);
    spin (200);
}

void test_paste () {
    reset ();
    var window = new_window (folder ("paste"));
    var term = window.current_terminal;
    var clipboard = Gdk.Display.get_default ().get_clipboard ();

    clipboard.set_text ("harmless\n");
    term.activate_action ("term.paste", null);
    wait_for (() => count (shell_log, "harmless") == 1, "the paste");
    assert_null (toplevel_of (typeof (Terminal.UnsafePasteDialog)));

    // A risky one asks first
    clipboard.set_text ("sudo rm -f everything\n");
    var natural = Gdk.ModifierType.CONTROL_MASK;
    assert_true (press (term, Gdk.Key.v, natural));
    wait_for (() => toplevel_of (typeof (Terminal.UnsafePasteDialog)) != null, "the warning");
    var dialog = (Terminal.UnsafePasteDialog) toplevel_of (typeof (Terminal.UnsafePasteDialog));
    assert_cmpstr (dialog.text_to_paste, CompareOperator.EQ, "sudo rm -f everything");
    assert_true ("administrative" in dialog.primary_text);
    assert_true ("skip warnings" in dialog.primary_text);
    respond (typeof (Terminal.UnsafePasteDialog), Gtk.ResponseType.CANCEL);
    assert_cmpint (count (shell_log, "sudo rm -f everything"), CompareOperator.EQ, 0);

    term.activate_action ("term.paste", null);
    respond (typeof (Terminal.UnsafePasteDialog), Gtk.ResponseType.ACCEPT);
    wait_for (() => count (shell_log, "sudo rm -f everything") == 1, "the accepted paste");

    settings ().set_boolean ("unsafe-paste-alert", false);
    clipboard.set_text ("sudo trusted\n");
    term.activate_action ("term.paste", null);
    wait_for (() => count (shell_log, "sudo trusted") == 1, "the unchecked paste");
    assert_null (toplevel_of (typeof (Terminal.UnsafePasteDialog)));
    close_all ();
}

async string[] ask_source (Terminal.AskTerminalSource source) throws Error {
    var output = yield source.last_output ();
    var selection = yield source.selection ();
    return { output, selection };
}

void test_output_and_copy () {
    reset ();
    var window = new_window (folder ("output"));
    var term = window.current_terminal;
    var clipboard = Gdk.Display.get_default ().get_clipboard ();

    type_command (term, "report");
    assert_true ("ran:report" in screen (term));

    clipboard.set_text ("before");
    term.activate_action ("term.copy-output", null);
    press (term, Gdk.Key.Alt_L);
    assert_true (press (term, Gdk.Key.Alt_R) == false);
    term.activate_action ("term.copy-output", null);
    var copied = clipboard_text ();
    assert_true ("report" in copied && "ran:report" in copied);

    var source = new Terminal.AskTerminalSource (window);
    string[]? got = null;
    ask_source.begin (source, (obj, res) => {
        try {
            got = ask_source.end (res);
        } catch (Error e) {
            error (e.message);
        }
    });
    wait_for (() => got != null, "the pane's source");
    assert_true ("ran:report" in got[0]);
    assert_cmpstr (got[1], CompareOperator.EQ, "");

    term.activate_action ("term.select-all", null);
    spin (100);
    clipboard.set_text ("before");
    assert_true (press (term, Gdk.Key.c, Gdk.ModifierType.CONTROL_MASK));
    wait_for (() => "ran:report" in clipboard_text (), "the copied selection");
    clipboard.set_text ("before");
    term.activate_action ("term.copy", null);
    wait_for (() => "ran:report" in clipboard_text (), "the copied selection");

    // A very long output is cut from the front before the model sees it
    term.unselect_all ();
    type_command (term, "long");
    string? for_model = null;
    term.text_for_model.begin (false, (obj, res) => for_model = term.text_for_model.end (res));
    wait_for (() => for_model != null, "the text");
    assert_cmpint (for_model.length, CompareOperator.EQ, 8000);
    assert_true ("THE-END" in for_model);
    assert_false ("ran:long" in for_model);

    // After a resize the noted rows no longer hold
    term.height_request = term.get_height () + 1;
    for_model = null;
    term.text_for_model.begin (false, (obj, res) => for_model = term.text_for_model.end (res));
    wait_for (() => for_model != null, "the text");
    assert_cmpstr (for_model, CompareOperator.EQ, "");

    // Alt+Up is only kept from the shell before there is a command to go back to
    assert_false (press (term, Gdk.Key.Up, Gdk.ModifierType.ALT_MASK));
    term.activate_action ("term.scroll-to-command", null);
    assert_true (press (term, Gdk.Key.Up, Gdk.ModifierType.ALT_MASK));
    close_all ();
}

Gtk.PopoverMenu? context_menu (Gtk.Widget window) {
    var menus = find_all (window, typeof (Gtk.PopoverMenu));
    foreach (var menu in menus) {
        if (menu.has_css_class ("terminal-context-menu") && menu.visible) {
            return (Gtk.PopoverMenu) menu;
        }
    }
    return null;
}

void test_context_menu () {
    reset ();
    var window = new_window (folder ("menu"));
    var term = window.current_terminal;
    wait_for (() => term.current_working_directory != "" || term.get_shell_location () != "", "the folder");

    var menus_before = find_all (window, typeof (Gtk.PopoverMenu)).length;
    assert_false (press (term, Gdk.Key.Menu));
    wait_for (() => context_menu (window) != null, "the menu");
    spin (200);
    var menu = context_menu (window);
    var first = (string) menu.menu_model.get_item_attribute_value (0, Menu.ATTRIBUTE_LABEL, VariantType.STRING);
    assert_cmpstr (first, CompareOperator.EQ, "Show in Opener");
    // Its entries act on the terminal it was opened for
    assert_true (menu.activate_action ("term.open-in-browser", null));
    wait_for (() => count (open_log, folder ("menu")) == 1, "the folder to be opened");
    menu.popdown ();
    wait_for (() => find_all (window, typeof (Gtk.PopoverMenu)).length == menus_before, "the menu to be taken away");

    var long_press = (Gtk.GestureLongPress) controller (term, typeof (Gtk.GestureLongPress));
    long_press.pressed (5, 5);
    wait_for (() => context_menu (window) != null, "the menu on a long press");
    context_menu (window).popdown ();
    wait_for (() => find_all (window, typeof (Gtk.PopoverMenu)).length == menus_before, "the menu to be taken away");
    close_all ();
}

void test_zoom () {
    reset ();
    state ().set_double ("zoom", 2.0);
    // As outside the tests, where opening a tab also saves
    app.is_testing = false;
    var window = new_window (folder ("zoom"));
    var term = window.current_terminal;
    assert_cmpfloat (term.font_scale, CompareOperator.EQ, 2.0);

    var ctrl = Gdk.ModifierType.CONTROL_MASK;
    assert_true (press (term, Gdk.Key.@0, ctrl));
    assert_cmpfloat (term.font_scale, CompareOperator.EQ, 1.0);
    assert_true (press (term, Gdk.Key.plus, ctrl));
    assert_cmpfloat_with_epsilon (term.font_scale, 1.1, 0.001);
    assert_true (press (term, Gdk.Key.minus, ctrl));
    assert_true (press (term, Gdk.Key.minus, ctrl));
    assert_cmpfloat_with_epsilon (term.font_scale, 0.9, 0.001);

    // The new level is shown over the terminal and in the settings popover, whose buttons change it
    var shown = false;
    foreach (var label in find_all (window.notebook, typeof (Gtk.Label))) {
        shown = shown || ((Gtk.Label) label).label == "Zoom: 90%";
    }
    assert_true (shown);

    Terminal.SettingsPopover? popover = null;
    foreach (var widget in find_all (window, typeof (Gtk.MenuButton))) {
        var candidate = ((Gtk.MenuButton) widget).popover as Terminal.SettingsPopover;
        if (candidate != null) {
            popover = candidate;
        }
    }
    assert_true (popover.terminal == term);
    Gtk.Button[] buttons = {};
    foreach (var widget in find_all (popover, typeof (Gtk.Button))) {
        var tip = widget.tooltip_markup ?? "";
        if (tip.has_prefix ("Zoom") || tip.has_prefix ("Default zoom")) {
            buttons += (Gtk.Button) widget;
        }
    }
    assert_cmpint (buttons.length, CompareOperator.EQ, 3);
    assert_cmpstr (buttons[1].label, CompareOperator.EQ, "90%");
    buttons[2].clicked ();
    assert_cmpfloat_with_epsilon (term.font_scale, 1.0, 0.001);
    buttons[0].clicked ();
    assert_cmpfloat_with_epsilon (term.font_scale, 0.9, 0.001);
    buttons[1].clicked ();
    assert_cmpfloat (term.font_scale, CompareOperator.EQ, 1.0);

    // A new tab starts at the zoom of the one in front
    term.increase_font_size ();
    run_action (window, Terminal.MainWindow.ACTION_NEW_TAB);
    assert_cmpfloat_with_epsilon (window.current_terminal.font_scale, 1.1, 0.001);

    // The colour editor opens from the popover, once
    popover.show_theme_editor ();
    popover.show_theme_editor ();
    wait_for (() => toplevel_of (typeof (Terminal.Dialogs.ColorPreferences)) != null, "the colour editor");
    toplevel_of (typeof (Terminal.Dialogs.ColorPreferences)).destroy ();
    close_all ();
}

void test_settings_reach_terminals () {
    reset ();
    var window = new_window (folder ("prefs"));
    var term = window.current_terminal;
    var gtk = Gtk.Settings.get_default ();

    assert_false (term.audible_bell);
    settings ().set_boolean ("audible-bell", true);
    assert_true (term.audible_bell);
    settings ().set_boolean ("prefer-dark-style", false);
    assert_false (gtk.gtk_application_prefer_dark_theme);
    settings ().set_boolean ("prefer-dark-style", true);
    assert_true (gtk.gtk_application_prefer_dark_theme);
    // Following the system overrides it (no system preference here: light)
    settings ().set_boolean ("follow-system-style", true);
    assert_false (gtk.gtk_application_prefer_dark_theme);

    settings ().set_enum ("tab-bar-behavior", 1);
    assert_true (window.notebook.tab_bar.autohide);
    var width = term.get_char_width ();
    settings ().set_string ("font", "Monospace 27");
    wait_for (() => term.get_char_width () > width, "bigger letters");
    close_all ();
}

void test_search_and_fullscreen () {
    reset ();
    var window = new_window (folder ("find"));
    var term = window.current_terminal;
    term.feed_child ("needle one\nneedle two\n".data);
    wait_for (() => "ran:needle two" in screen (term), "the output");

    run_action (window, "action-search");
    var toolbar = find_all (window, typeof (Terminal.Widgets.SearchToolbar))[0];
    var entry = (Gtk.SearchEntry) find_all (toolbar, typeof (Gtk.SearchEntry))[0];
    wait_for (() => toolbar.get_mapped (), "the find bar");
    var next = window.get_simple_action (Terminal.MainWindow.ACTION_SEARCH_NEXT);
    assert_cmpint (app.get_accels_for_action ("win.action-search-next").length, CompareOperator.GT, 0);

    entry.text = "needle";
    wait_for (() => next.enabled && term.get_has_selection (), "a match");
    run_action (window, Terminal.MainWindow.ACTION_SEARCH_NEXT);
    run_action (window, Terminal.MainWindow.ACTION_SEARCH_PREVIOUS);
    assert_true (term.get_has_selection ());
    // A shorter word starts over
    entry.text = "nee";
    spin (500);
    assert_true (term.get_has_selection ());
    entry.text = "";
    wait_for (() => !next.enabled, "searching to be off");

    foreach (var widget in find_all (toolbar, typeof (Gtk.ToggleButton))) {
        var cycle = (Gtk.ToggleButton) widget;
        cycle.active = true;
        assert_cmpstr (cycle.tooltip_text, CompareOperator.EQ, "Disable cyclic search");
    }

    // Return steps through the matches and Escape closes the bar
    entry.text = "needle";
    spin (500);
    entry.grab_focus ();
    spin (100);
    assert_true (press (window, Gdk.Key.Return));
    assert_true (press (window, Gdk.Key.Return, Gdk.ModifierType.SHIFT_MASK));
    assert_false (press (window, Gdk.Key.a));
    assert_true (press (window, Gdk.Key.Escape));
    assert_false (window.get_simple_action ("action-search").state.get_boolean ());
    assert_cmpstr (entry.text, CompareOperator.EQ, "");
    assert_cmpint (app.get_accels_for_action ("win.action-search-next").length, CompareOperator.EQ, 0);
    spin (100);
    assert_false (press (window, Gdk.Key.Escape));

    // Full screen keeps only the close button, on its own side, and offers a way back. (With no window manager the window
    // never reports that it is full screen, so the way back itself is not run.)
    run_action (window, "action-fullscreen");
    var header = (Adw.HeaderBar) find_all (window, typeof (Adw.HeaderBar))[0];
    assert_true ("close" in header.decoration_layout);
    var leave = false;
    foreach (var widget in find_all (header, typeof (Gtk.Button))) {
        leave = leave || (((Gtk.Button) widget).action_name == "win.action-fullscreen" && widget.visible);
    }
    assert_true (leave);

    // Without a model service there is no Ask pane, and its key stays with the terminal
    var ask = window.get_simple_action ("action-ask");
    assert_true (ask.enabled == Marble.AiGate.get_default ().available);
    assert_cmpint (app.get_accels_for_action ("win.action-ask").length, CompareOperator.EQ, ask.enabled ? 1 : 0);
    close_all ();
}

void test_running_process () {
    reset ();
    settings ().set_string ("shell", "/bin/sh");
    var window = new_window (folder ("busy"));
    var term = window.current_terminal;
    assert_false (term.has_foreground_process ());
    term.feed_child ("sleep 60\n".data);
    wait_for (() => term.has_foreground_process (), "sleep");

    // Nothing is typed over a running program
    term.activate_action ("term.clear-screen", null);
    run_action (window, Terminal.MainWindow.ACTION_TAB_ACTIVE_SHELL, new Variant.string ("/"));

    // Closing the tab, or the window, asks first
    run_action (window, Terminal.MainWindow.ACTION_CLOSE_TAB);
    respond (typeof (Terminal.ForegroundProcessDialog), Gtk.ResponseType.CANCEL);
    assert_cmpint (window.notebook.n_pages, CompareOperator.EQ, 1);
    assert_true (term.has_foreground_process ());
    window.close ();
    respond (typeof (Terminal.ForegroundProcessDialog), Gtk.ResponseType.CANCEL);
    assert_cmpuint (windows (), CompareOperator.EQ, 1);
    assert_false ("clear -x" in screen (term));

    run_action (window, Terminal.MainWindow.ACTION_TAB_RELOAD);
    respond (typeof (Terminal.ForegroundProcessDialog), Gtk.ResponseType.CANCEL);

    // Ending it from the terminal
    term.kill_fg ();
    wait_for (() => !term.has_foreground_process (), "sleep to end");

    term.feed_child ("sleep 60\n".data);
    wait_for (() => term.has_foreground_process (), "sleep");
    window.close ();
    respond (typeof (Terminal.ForegroundProcessDialog), Gtk.ResponseType.ACCEPT);
    wait_for (() => windows () == 0, "the window to close");

    window = new_window (folder ("busy"));
    term = window.current_terminal;
    term.feed_child ("sleep 60\n".data);
    wait_for (() => term.has_foreground_process (), "sleep");
    run_action (window, Terminal.MainWindow.ACTION_CLOSE_TAB);
    respond (typeof (Terminal.ForegroundProcessDialog), Gtk.ResponseType.ACCEPT);
    wait_for (() => windows () == 0, "the tab to close");
}

void test_shell_notifications () {
    reset ();
    var window = new_window (folder ("notify/one"));
    window.add_tab_with_working_directory (folder ("notify/two"), "", true);
    settle (window);
    var view = window.notebook;
    var other = term_at (window, 0);
    view.selected_page = view.tab_view.get_nth_page (1);
    spin (100);

    var iface = "com.oculusdesktop.terminal";
    call_app (iface, "RequestAttention", new Variant ("(ss)", other.terminal_id, "look"));
    assert_true (other.tab_state == Terminal.TerminalWidget.TabState.ATTENTION);
    assert_true (view.tab_view.get_nth_page (0).needs_attention);
    // Looking at the tab settles it
    app.activate_action ("process-finished", new Variant.string (other.terminal_id));
    spin (200);
    assert_true (view.selected_page == view.tab_view.get_nth_page (0));
    assert_true (other.tab_state == Terminal.TerminalWidget.TabState.NONE);

    view.selected_page = view.tab_view.get_nth_page (1);
    spin (100);
    // The shell's first report is its own start-up, not a command
    call_app (iface, "ProcessFinished", new Variant ("(ssi)", other.terminal_id, "rc", 0));
    assert_true (other.tab_state == Terminal.TerminalWidget.TabState.NONE);
    call_app (iface, "ProcessFinished", new Variant ("(ssi)", other.terminal_id, "make", 0));
    assert_true (other.tab_state == Terminal.TerminalWidget.TabState.COMPLETED);
    assert_nonnull (view.tab_view.get_nth_page (0).icon);
    call_app (iface, "ProcessFinished", new Variant ("(ssi)", other.terminal_id, "make", 2));
    assert_true (other.tab_state == Terminal.TerminalWidget.TabState.ERROR);
    spin (400);
    view.selected_page = view.tab_view.get_nth_page (0);
    spin (200);
    assert_true (other.tab_state == Terminal.TerminalWidget.TabState.NONE);

    // In the tab in front, a finished command just stops the busy mark
    other.tab_state = WORKING;
    call_app (iface, "ProcessFinished", new Variant ("(ssi)", other.terminal_id, "make", 0));
    assert_true (other.tab_state == Terminal.TerminalWidget.TabState.NONE);

    // A terminal that is gone is ignored
    call_app (iface, "ProcessFinished", new Variant ("(ssi)", "none", "make", 0));
    call_app (iface, "RequestAttention", new Variant ("(ss)", "none", ""));
    spin (400);
    close_all ();
}

// Runs a Terminal Intent the way a launcher does, over the bus
void launch (string commands, string entry, string options) {
    call_app ("org.freedesktop.Terminal1", "LaunchCommand", new Variant (
        "(@aa{sv}@ay@a{sv}@a{sv})",
        new Variant.parsed (commands),
        new Variant.bytestring (entry),
        new Variant.parsed (options),
        new Variant.parsed ("{'activation-token': <'token'>}")
    ));
}

void test_intents () {
    reset ();
    var work = folder ("intent");
    var entry = Path.build_filename (work, "tool.desktop");
    try {
        FileUtils.set_contents (entry, "[Desktop Entry]\nType=Application\nName=The Tool\nExec=tool\n");
    } catch (FileError e) {
        error (e.message);
    }
    var marker = Path.build_filename (work, "ran");

    // A command runs without a shell, in the folder and environment asked for, and keeps the tab if told to
    launch ("[{'exec': <[b'sh', b'-c', b'echo $WHO > ran']>, 'env': <[b'WHO=intent']>, 'working_directory': <b'%s'>}]".printf (work),
            entry, "{'keep-terminal-open': <true>}");
    assert_cmpuint (windows (), CompareOperator.EQ, 1);
    var window = (Terminal.MainWindow) app.active_window;
    assert_cmpstr (window.notebook.selected_page.title, CompareOperator.EQ, "The Tool");
    assert_true (window.current_terminal.is_intent_command);
    wait_for (() => contents (marker) == "intent\n", "the command");
    wait_for (() => contents (start_log) != "", "a shell to follow it");
    assert_cmpint (window.notebook.n_pages, CompareOperator.EQ, 1);

    // Such a window does not replace the saved tabs
    app.is_testing = false;
    state ().set_strv ("tabs", { "/kept" });
    window.save_opened_terminals (true, true);
    assert_cmpstrv (state ().get_strv ("tabs"), { "/kept" });
    app.is_testing = true;
    close_all ();

    // Without keeping it open, the window goes when the command ends
    launch ("[{'exec': <[b'sleep', b'0.3']>}]", "", "@a{sv} {}");
    wait_for (() => windows () == 0, "the window to close");

    // No command is a shell, in the folder asked for
    FileUtils.remove (start_log);
    launch ("[{'working_directory': <b'%s'>}]".printf (work), "", "@a{sv} {}");
    wait_for (() => (" " + work + "\n") in contents (start_log), "the shell");
    close_all ();

    // Nothing runs anywhere else than asked
    FileUtils.remove (marker);
    launch ("[{'exec': <[b'touch', b'%s']>, 'working_directory': <b'/no/such/folder'>}]".printf (marker), "", "@a{sv} {}");
    window = (Terminal.MainWindow) app.active_window;
    wait_for (() => "Folder not found: /no/such/folder" in screen (window.current_terminal), "the message");
    assert_false (FileUtils.test (marker, FileTest.EXISTS));
    close_all ();
}

void test_sandbox_bridge () {
    reset ();
    var window = new_window (folder ("bridge"));
    var status = -1;
    assert_true (window.add_bridge_tab ({ "/bin/sh", "-c", "exit 7" }, (s) => status = s));
    assert_cmpint (window.notebook.n_pages, CompareOperator.EQ, 2);
    wait_for (() => status == 7, "the status");
    // A shell takes over so the output stays
    wait_for (() => count_lines (start_log) == 2, "the shell");

    // Closing the tab ends the program
    status = -1;
    window.add_bridge_tab ({ "sleep", "60" }, (s) => status = s);
    spin (500);
    var term = window.current_terminal;
    term.term_ps ();
    wait_for (() => status == 143, "the closed status");

    // Only sandboxed apps may use the bus name
    assert_true (app.launcher.open_tab ("org.example.App", { "true" }, 99));
    try {
        call (app.launcher.connection.unique_name, Terminal.Launcher.OBJECT_PATH, Terminal.Launcher.BUS_NAME,
              "RunInApp", new Variant.tuple ({ new Variant.strv ({ "sh" }) }));
        assert_not_reached ();
    } catch (Error e) {
        assert_true ("Only Flatpak apps" in e.message);
    }
    close_all ();
}

int count_lines (string path) {
    return contents (path).split ("\n").length - 1;
}

void test_drops_on_tabs () {
    reset ();
    var work = folder ("drops");
    var file = Path.build_filename (work, "file");
    try {
        FileUtils.set_contents (file, "x");
    } catch (FileError e) {
        error (e.message);
    }
    var window = new_window (folder ("drops/start"));
    var view = window.notebook;
    var value = Value (typeof (string));

    // Folders and files dropped on the new tab button open tabs there
    Gtk.Widget? button = null;
    foreach (var widget in find_all (window, typeof (Gtk.Button))) {
        var candidate = widget.observe_controllers ();
        for (uint i = 0; i < candidate.get_n_items (); i++) {
            if (candidate.get_item (i) is Gtk.DropTarget) {
                button = widget;
            }
        }
    }
    var target = (Gtk.DropTarget) controller (button, typeof (Gtk.DropTarget));
    value.set_string ("file://%s\r\nhttps://example.com/".printf (file));
    var taken = false;
    Signal.emit_by_name (target, "drop", value, 0.0, 0.0, out taken);
    assert_cmpint (view.n_pages, CompareOperator.EQ, 2);
    settle (window);
    assert_cmpstr (window.current_terminal.get_shell_location (), CompareOperator.EQ, work);

    // Dropped on a tab, the shell there changes folder
    value.set_string ("file://" + file);
    Signal.emit_by_name (view.tab_bar, "extra-drag-drop", view.selected_page, value, out taken);
    assert_true (taken);
    wait_for (() => count (shell_log, "cd '%s';clear".printf (work)) == 1, "cd");
    value.set_string ("https://example.com/");
    Signal.emit_by_name (view.tab_bar, "extra-drag-drop", view.selected_page, value, out taken);
    assert_false (taken);
    close_all ();
}

void write_script (string name, string body) throws Error {
    var path = Path.build_filename (tmp, "bin", name);
    FileUtils.set_contents (path, "#!/bin/sh\n" + body);
    FileUtils.chmod (path, 0700);
}

void prepare () throws Error {
    tmp = DirUtils.make_tmp ("window-test-XXXXXX");
    shell_log = Path.build_filename (tmp, "shell.log");
    start_log = Path.build_filename (tmp, "shell-starts.log");
    open_log = Path.build_filename (tmp, "open.log");
    Environment.set_variable ("HOME", folder ("home"), true);
    foreach (unowned var name in new string[] { "DATA", "CONFIG", "CACHE", "STATE" }) {
        Environment.set_variable ("XDG_%s_HOME".printf (name), folder (name.down ()), true);
    }
    Environment.set_variable ("GIO_USE_VFS", "local", true);
    folder ("bin");
    Environment.set_variable ("PATH", Path.build_filename (tmp, "bin") + ":" + Environment.get_variable ("PATH"), true);

    // Writes down what it is given. "long" prints more than the Ask pane takes, "osc" names the window.
    write_script ("fake-shell", """trap '' INT
printf '%s %s\n' "$$" "$PWD" >> '""" + start_log + """'
printf '$ '
while IFS= read -r line; do
    printf '%s\n' "$line" >> '""" + shell_log + """'
    case "$line" in
        long) printf 'ran:long\n'; i=0; while [ $i -lt 300 ]; do echo 0123456789012345678901234567890123456789; i=$((i+1)); done; echo THE-END ;;
        bytes) stty raw -echo; echo ready; dd bs=1 count=2 2>/dev/null | od -An -tx1 >> '""" + shell_log + """'; stty sane ;;
        osc) printf '\033]0;Named by the program\007' ;;
        *) printf 'ran:%s\n' "$line" ;;
    esac
    printf '$ '
done
""");
    write_script ("oculus-toolbox-enter", "echo oculus-toolbox-enter >> '" + shell_log + "'\nexec cat\n");
    write_script ("opener", "printf '%s\\n' \"$@\" >> '" + open_log + "'\n");

    var apps = folder ("data/applications");
    FileUtils.set_contents (Path.build_filename (apps, "opener.desktop"),
                            "[Desktop Entry]\nType=Application\nName=Opener\nExec=opener %U\nMimeType=inode/directory;\n");
    FileUtils.set_contents (Path.build_filename (apps, "mimeapps.list"),
                            "[Default Applications]\ninode/directory=opener.desktop\n");
}

public int main (string[] args) {
    try {
        prepare ();
    } catch (Error e) {
        error (e.message);
    }
    // Before GTK starts its threads: GTestDBus forks a watcher, and a fork of a threaded process can hang for ever,
    // holding the pipes the test runner reads
    var bus = new TestDBus (TestDBusFlags.NONE);
    var display = Environment.get_variable ("DISPLAY");
    bus.up ();
    // up () takes the display away along with the session bus
    if (display != null) {
        Environment.set_variable ("DISPLAY", display, true);
    }
    // Nor is the real system bus used: what looks for a service there finds none
    Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", bus.get_bus_address (), true);
    if (!Gtk.init_check ()) {
        Posix.system ("rm -rf " + Shell.quote (tmp));
        return 77;
    }
    Test.init (ref args);
    // Granite reports that the private bus has neither the portal nor AccountsService to ask about the style, so critical
    // messages only fail the run once the application has started
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR);

    Environment.set_current_dir (Environment.get_home_dir ());

    app = new Terminal.Application () {
        application_id = "com.oculusdesktop.terminal.tests.window",
        is_testing = true
    };
    try {
        app.register (null);
    } catch (Error e) {
        error ("register: %s", e.message);
    }
    app.hold ();
    app.get_dbus_connection ().exit_on_close = false;
    app.launcher.connection.exit_on_close = false;
    Granite.Settings.get_default ();
    spin (1000);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);

    Test.add_func ("/application/local-command-line", test_local_command_line);
    Test.add_func ("/application/command-line", test_command_line);
    Test.add_func ("/application/activate-and-actions", test_activate_and_actions);
    Test.add_func ("/terminal/utf8-locale", test_utf8_locale);
    Test.add_func ("/window/tabs", test_tabs);
    Test.add_func ("/window/tab-names", test_tab_names);
    Test.add_func ("/window/saved-tabs", test_saved_tabs);
    Test.add_func ("/terminal/commands", test_commands_fed_to_the_shell);
    Test.add_func ("/terminal/paste", test_paste);
    Test.add_func ("/terminal/output-and-copy", test_output_and_copy);
    Test.add_func ("/terminal/context-menu", test_context_menu);
    Test.add_func ("/terminal/zoom", test_zoom);
    Test.add_func ("/terminal/settings", test_settings_reach_terminals);
    Test.add_func ("/window/search-and-fullscreen", test_search_and_fullscreen);
    Test.add_func ("/terminal/running-process", test_running_process);
    Test.add_func ("/application/shell-notifications", test_shell_notifications);
    Test.add_func ("/application/intents", test_intents);
    Test.add_func ("/application/sandbox-bridge", test_sandbox_bridge);
    Test.add_func ("/window/drops-on-tabs", test_drops_on_tabs);
    var result = Test.run ();

    Posix.system ("rm -rf " + Shell.quote (tmp));
    // Leave the bus to GTestDBus's watcher, which stops it once this process is gone. Stopping it from here closes
    // connections that would end the process or keep it waiting.
    Process.exit (result);
}
