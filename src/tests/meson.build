unsafe_paste_test = executable(
    'UnsafePasteTest',
    'UnsafePasteTest.vala',
    meson.project_source_root() / 'src' / 'Utils.vala',
    dependencies: [
        glib_dep,
        gtk_dep
    ],
    install: false
)

test('UnsafePaste Test', unsafe_paste_test)

launcher_test = executable(
    'LauncherTest',
    'LauncherTest.vala',
    meson.project_source_root() / 'src' / 'Launcher.vala',
    meson.project_source_root() / 'src' / 'CallerInfo.vala',
    dependencies: [
        glib_dep,
        gio_dep
    ],
    install: false
)

test('Launcher Test', launcher_test)

intent_test = executable(
    'TerminalIntentTest',
    'TerminalIntentTest.vala',
    meson.project_source_root() / 'src' / 'TerminalIntent.vala',
    dependencies: [
        glib_dep,
        gio_dep
    ],
    install: false
)

test('Terminal Intent Test', intent_test)

utils_test = executable(
    'UtilsTest',
    'UtilsTest.vala',
    meson.project_source_root() / 'src' / 'Utils.vala',
    dependencies: [
        glib_dep,
        gio_dep,
        posix_dep
    ],
    install: false
)

test('Utils Test', utils_test)
