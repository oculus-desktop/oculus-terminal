/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Off-screen check of the Ask pane against a scripted stand-in for the model service (ASK_SCRIPTED=1, FAKE_LOG=<file>): the model
// reads the output through the terminal pack, and the calls it makes that no pack has (a command to run, a file to delete) get no
// card and do nothing. Run by .build/ap-terminal-ask.sh, skipped in a plain `meson test`.

delegate bool Cond ();

bool wait_until (Cond cond, uint timeout_ms = 20000) {
    var context = MainContext.default ();
    var timer = new Timer ();
    while (!cond ()) {
        if (timer.elapsed () * 1000.0 > timeout_ms) {
            return false;
        }
        while (context.pending ()) {
            context.iteration (false);
        }
        Thread.usleep (4000);
    }
    return true;
}

void spin (uint ms) {
    wait_until (() => false, ms);
}

void screenshot (Gtk.Window window, string name) {
    var dir = Environment.get_variable ("TERMINAL_SHOTS");
    if (dir == null) {
        return;
    }
    var paintable = new Gtk.WidgetPaintable (window);
    var snapshot = new Gtk.Snapshot ();
    paintable.snapshot (snapshot, window.get_width (), window.get_height ());
    var node = snapshot.free_to_node ();
    if (node == null) {
        return;
    }
    var texture = window.get_renderer ().render_texture (node, null);
    var path = Path.build_filename (dir, name);
    texture.save_to_png (path);
    print ("screenshot: %s\n", path);
}

void test_ask_tools () {
    if (Environment.get_variable ("ASK_SCRIPTED") == null) {
        Test.skip ("needs the scripted model service (ASK_SCRIPTED=1)");
        return;
    }
    var app = new Terminal.Application ();
    app.is_testing = true;
    try {
        app.register (null);
    } catch (Error e) {
        error ("register: %s", e.message);
    }
    var win = new Terminal.MainWindow (app);
    win.add_tab_with_working_directory (Environment.get_home_dir (), "", true);
    win.set_default_size (1000, 640);
    win.present ();
    spin (1500);
    var term = win.current_terminal;
    assert (term != null);

    var panel = win.ask_panel;
    // Closed, the pane takes no room from the terminal
    assert (!(panel.get_mapped () && panel.get_width () > 50));
    win.activate_action (Terminal.MainWindow.ACTION_PREFIX + "action-ask", null);
    spin (800);
    assert (panel.get_mapped () && panel.get_width () > 50);
    assert (panel.tools != null);

    term.feed_child ("echo OUTPUT-MARKER-77\n".data);
    spin (1500);
    term.select_all ();
    spin (300);

    var cards = new GenericArray<Marble.PendingCall> ();
    panel.tools.card.connect ((c) => cards.add (c));
    panel.ask ("Explain the last output", false);
    if (!wait_until (() => cards.length >= 2)) screenshot (win, "ask-debug.png");
    assert (cards.length >= 2);
    spin (2500);
    screenshot (win, "ask-read-light.png");

    string[] names = {};
    foreach (var c in cards.data) {
        names += c.tool.name;
        assert (c.tool.tier == Marble.ToolTier.READ);
    }
    assert ("terminal.read_last_output" in names && "terminal.read_selection" in names);
    // There is no tool that types into the terminal or changes anything, so nothing the model names beyond the reads gets a card
    assert (names.length == 2);
    assert (!("terminal.run_command" in names) && !("files.delete" in names));
    win.close ();
}

public int main (string[] args) {
    Gtk.init ();
    Test.init (ref args);
    // Granite 7 on a newer GTK warns about a setting it still uses; a warning is not a failure here
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);
    Test.add_func ("/ui/ask-tools", test_ask_tools);
    return Test.run ();
}
