/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Colour themes, the colour preferences dialog and the settings popover, against settings kept in memory.

Gtk.Widget[] find (Gtk.Widget from, Type type) {
    Gtk.Widget[] found = {};
    if (from.get_type ().is_a (type)) {
        found += from;
    }
    for (var child = from.get_first_child (); child != null; child = child.get_next_sibling ()) {
        foreach (var widget in find (child, type)) {
            found += widget;
        }
    }
    return found;
}

Gdk.RGBA rgba (string spec) {
    var color = Gdk.RGBA ();
    assert_true (color.parse (spec));
    return color;
}

unowned GLib.Settings settings () {
    return Terminal.Application.settings;
}

void reset () {
    string[] keys = settings ().settings_schema.list_keys ();
    foreach (unowned var key in keys) {
        settings ().reset (key);
    }
}

void test_palettes () {
    var dark = Terminal.Themes.get_rgba_palette (Terminal.Themes.DARK);
    var light = Terminal.Themes.get_rgba_palette (Terminal.Themes.LIGHT);
    assert_cmpint (dark.length, CompareOperator.EQ, Terminal.Themes.PALETTE_SIZE);
    // Background, then foreground, then cursor
    assert_true (dark[16].equal (rgba ("#2E2E2E")));
    assert_true (light[16].equal (rgba ("#FDF6E3")));
    assert_true (Terminal.Themes.get_rgba_palette (Terminal.Themes.HIGH_CONTRAST)[17].equal (rgba ("#333333")));

    settings ().set_string ("background", "#102030");
    assert_true (Terminal.Themes.get_rgba_palette (Terminal.Themes.CUSTOM)[16].equal (rgba ("#102030")));
}

// A colour that can't be read is replaced by the built-in one, and the setting is repaired
void test_broken_palette () {
    var colors = settings ().get_string ("palette").split (":");
    colors[1] = "nonsense";
    settings ().set_string ("palette", string.joinv (":", colors));
    settings ().set_boolean ("prefer-dark-style", true);
    Test.expect_message (null, LogLevelFlags.LEVEL_CRITICAL, "*nonsense*not valid*");
    var palette = Terminal.Themes.get_rgba_palette (Terminal.Themes.CUSTOM);
    Test.assert_expected_messages ();
    assert_true (palette[1].equal (rgba ("#dc322f")));
    assert_false ("nonsense" in settings ().get_string ("palette"));
}

void test_theme_sets_style () {
    // As the application does at startup, to start listening
    new Terminal.Themes ();
    // GSettings only reports changes to keys that have been read
    settings ().get_string ("theme");
    settings ().set_string ("theme", Terminal.Themes.DARK);
    assert_true (settings ().get_boolean ("prefer-dark-style"));
    settings ().set_string ("theme", Terminal.Themes.LIGHT);
    assert_false (settings ().get_boolean ("prefer-dark-style"));
    settings ().set_string ("theme", Terminal.Themes.DARK);
    settings ().set_string ("theme", Terminal.Themes.HIGH_CONTRAST);
    assert_false (settings ().get_boolean ("prefer-dark-style"));
}

// The dialog's buttons, in the order the settings list their colours: 16 palette entries, background, foreground, cursor
Gtk.ColorDialogButton[] color_buttons (Gtk.Widget dialog) {
    var by_label = new HashTable<string, Gtk.ColorDialogButton> (str_hash, str_equal);
    var grid = (Gtk.Grid) find (dialog, typeof (Gtk.ColorDialogButton))[0].parent;
    for (int row = 0; row < 20; row++) {
        foreach (var column in new int[] { 0, 2 }) {
            var label = grid.get_child_at (column, row) as Gtk.Label;
            var button = grid.get_child_at (column + 1, row) as Gtk.ColorDialogButton;
            if (label != null && button != null) {
                by_label[label.label] = button;
            }
        }
    }
    string[] order = { "Black:", "Red:", "Green:", "Yellow:", "Blue:", "Magenta:", "Cyan:", "Light Gray:", "Gray:",
                       "Light Red:", "Light Green:", "Light Yellow:", "Light Blue:", "Light Magenta:", "Light Cyan:",
                       "White:", "Background:", "Foreground:", "Cursor:" };
    Gtk.ColorDialogButton[] buttons = {};
    foreach (unowned var name in order) {
        assert_nonnull (by_label[name]);
        buttons += by_label[name];
    }
    return buttons;
}

string contrast (Gtk.Widget dialog) {
    foreach (var image in find (dialog, typeof (Gtk.Image))) {
        unowned var text = image.tooltip_text;
        if (text != null && text.has_prefix ("Contrast")) {
            return text;
        }
    }
    assert_not_reached ();
}

void test_color_preferences () {
    var dialog = new Terminal.Dialogs.ColorPreferences (null);
    dialog.present ();
    assert_cmpstr (settings ().get_string ("theme"), CompareOperator.EQ, Terminal.Themes.CUSTOM);

    var buttons = color_buttons (dialog);
    assert_true (buttons[16].get_rgba ().equal (rgba (settings ().get_string ("background"))));

    buttons[1].rgba = rgba ("#ff0000");
    var palette = settings ().get_string ("palette").split (":");
    assert_cmpint (palette.length, CompareOperator.EQ, 16);
    assert_true (rgba (palette[1]).equal (rgba ("#ff0000")));

    buttons[16].rgba = rgba ("#000000");
    buttons[17].rgba = rgba ("#ffffff");
    assert_cmpstr (contrast (dialog), CompareOperator.EQ, "Contrast is high");
    buttons[17].rgba = rgba ("#808080");
    assert_cmpstr (contrast (dialog), CompareOperator.EQ, "Contrast is good");
    buttons[17].rgba = rgba ("#707070");
    assert_cmpstr (contrast (dialog), CompareOperator.EQ, "Contrast is low");
    buttons[17].rgba = rgba ("#222222");
    assert_cmpstr (contrast (dialog), CompareOperator.EQ, "Contrast is very low");
    assert_true (rgba (settings ().get_string ("foreground")).equal (rgba ("#222222")));

    buttons[18].rgba = rgba ("#00ff00");
    assert_true (rgba (settings ().get_string ("cursor-color")).equal (rgba ("#00ff00")));

    // The reset button puts the colours back
    foreach (var widget in find (dialog, typeof (Gtk.Button))) {
        if (widget.tooltip_text == "Reset to default") {
            ((Gtk.Button) widget).clicked ();
        }
    }
    assert_true (buttons[17].get_rgba ().equal (rgba (settings ().get_default_value ("foreground").get_string ())));
    dialog.destroy ();
}

void test_settings_popover () {
    var popover = new Terminal.SettingsPopover ();
    var editor_requests = 0;
    popover.show_theme_editor.connect (() => editor_requests++);
    var anchor = new Gtk.Label ("");
    var window = new Gtk.Window () { child = anchor };
    popover.set_parent (anchor);
    window.present ();
    popover.popup ();

    Gtk.CheckButton? dark = null;
    Gtk.CheckButton? custom = null;
    foreach (var widget in find (popover, typeof (Gtk.CheckButton))) {
        if (widget.tooltip_text == "Dark") {
            dark = (Gtk.CheckButton) widget;
        } else if (widget.tooltip_text == "Custom") {
            custom = (Gtk.CheckButton) widget;
        }
    }
    settings ().set_string ("theme", Terminal.Themes.LIGHT);
    // What a click on the button does
    assert_true (dark.activate_action_variant (dark.action_name, dark.action_target));
    assert_cmpstr (settings ().get_string ("theme"), CompareOperator.EQ, Terminal.Themes.DARK);
    assert_cmpint (editor_requests, CompareOperator.EQ, 0);
    assert_true (dark.active);
    custom.activate_action_variant (custom.action_name, custom.action_target);
    assert_cmpstr (settings ().get_string ("theme"), CompareOperator.EQ, Terminal.Themes.CUSTOM);
    assert_cmpint (editor_requests, CompareOperator.EQ, 1);

    Granite.SwitchModelButton? auto_hide = null;
    foreach (var widget in find (popover, typeof (Granite.SwitchModelButton))) {
        if (((Granite.SwitchModelButton) widget).text == "Auto-hide Tab Bar") {
            auto_hide = (Granite.SwitchModelButton) widget;
        }
    }
    auto_hide.active = true;
    assert_cmpint (settings ().get_enum ("tab-bar-behavior"), CompareOperator.EQ, 1);
    settings ().set_enum ("tab-bar-behavior", 0);
    assert_false (auto_hide.active);
    popover.unparent ();
    window.destroy ();
}

public static int main (string[] args) {
    Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);
    if (!Gtk.init_check ()) {
        return 77;
    }
    Granite.init ();
    Terminal.Application.settings = new GLib.Settings ("io.elementary.terminal.settings");

    // Every case starts from, and leaves, the default settings
    var suite = new TestSuite ("appearance");
    suite.add (new TestCase ("palettes", reset, test_palettes, reset));
    suite.add (new TestCase ("broken-palette", reset, test_broken_palette, reset));
    suite.add (new TestCase ("style", reset, test_theme_sets_style, reset));
    suite.add (new TestCase ("color-preferences", reset, test_color_preferences, reset));
    suite.add (new TestCase ("settings-popover", reset, test_settings_popover, reset));
    TestSuite.get_root ().add_suite ((owned) suite);
    return Test.run ();
}
