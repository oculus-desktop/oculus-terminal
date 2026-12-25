terminal_deps = [
    glib_dep,
    gobject_dep,
    gio_dep,
    gtk_dep,
    granite_dep,
    adwaita_dep,
    marble_dep,
    marble_core_dep,
    json_dep,
    ghostty_gtk_dep,
    posix_dep,
    linux_dep,
    m_dep
]

terminal_sources = [
    'Dialogs/ColorPreferencesDialog.vala',
    'Dialogs/ForegroundProcessDialog.vala',
    'Dialogs/UnsafePasteDialog.vala',
    'Widgets/SearchToolbar.vala',
    'Widgets/SettingsPopover.vala',
    'Widgets/TerminalView.vala',
    'Widgets/TerminalWidget.vala',
    'Widgets/ZoomOverlay.vala',
    'Application.vala',
    'CallerInfo.vala',
    'DBus.vala',
    'Launcher.vala',
    'MainWindow.vala',
    'TerminalIntent.vala',
    'Themes.vala',
    'Utils.vala',
    configure_file(
        input: 'config.vala.in',
        output: '@BASENAME@',
        configuration: conf_data
    ),
    terminal_gresource
]

executable(
    meson.project_name(),
    terminal_sources,
    dependencies: terminal_deps,
    install : true
)

# tests

# test_env = [
#     'G_TEST_SRCDIR=' + meson.current_source_dir(),
#     'G_TEST_BUILDDIR=' + meson.current_build_dir(),
#     'GSETTINGS_SCHEMA_DIR=' + meson.project_build_root() / 'data',
#     'GSETTINGS_BACKEND=memory',
#     'GIO_USE_VFS=local'
# ]

# add_test_setup(
#   'headless',
#   exe_wrapper: [ find_program('xvfb-run'), '-a', '-s', '-screen 0 1024x768x24 -noreset' ],
#   is_default: true
# )

# app_test = executable(
#     meson.project_name() + '.tests.application',
#     terminal_sources + 'tests/Application.vala',
#     dependencies: terminal_deps,
#     vala_args: [ '--define', 'TESTS']
# )

# test(
#     'Application',
#     app_test,
#     env: test_env,
#     protocol: 'tap',
#     depends: test_schemas
# )

# Off-screen Ask check against the scripted model service: run by hand (needs ASK_SCRIPTED=1 and the stand-in service), so it is
# built here but not registered as a test.
ask_smoke = executable(
    'AskSmoke',
    terminal_sources + ['tests/AskSmoke.vala'],
    dependencies: terminal_deps,
    vala_args: ['--define', 'TESTS'],
    install: false
)

# The colour and settings widgets, built from the program's sources. Only for `meson test`
appearance_test = executable(
    'AppearanceTest',
    terminal_sources + ['tests/AppearanceTest.vala'],
    dependencies: terminal_deps,
    vala_args: ['--define', 'TESTS'],
    build_by_default: false
)

test('Appearance Test', appearance_test,
    depends: test_schemas,
    env: [
        'GSETTINGS_SCHEMA_DIR=' + meson.project_build_root() / 'data',
        'GSETTINGS_BACKEND=memory',
        'LANGUAGE=C'
    ]
)

# The application, windows and tabs on a private bus. Only for `meson test`
window_test = executable(
    'WindowTest',
    terminal_sources + ['tests/WindowTest.vala'],
    dependencies: terminal_deps,
    vala_args: ['--define', 'TESTS'],
    build_by_default: false
)

test('Window Test', window_test,
    depends: test_schemas,
    env: [
        'GSETTINGS_SCHEMA_DIR=' + meson.project_build_root() / 'data',
        'GSETTINGS_BACKEND=memory',
        'LANGUAGE=C'
    ],
    timeout: 120
)

subdir('tests')
