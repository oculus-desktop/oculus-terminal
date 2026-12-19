datadir = get_option('prefix') / get_option('datadir')
podir = meson.project_source_root() / 'po'

i18n.merge_file(
    type: 'desktop',
    input: meson.project_name() + '.desktop.in',
    output: '@BASENAME@',
    po_dir: podir / 'extra',
    install: true,
    install_dir: datadir / 'applications'
)

i18n.merge_file(
    type: 'desktop',
    input: 'open-pantheon-terminal-here.desktop.in',
    output: '@BASENAME@',
    po_dir: podir / 'extra',
    install: true,
    install_dir: datadir / 'applications'
)

i18n.merge_file(
    input: 'terminal.metainfo.xml.in',
    output: meson.project_name() + '.metainfo.xml',
    po_dir: podir / 'extra',
    install: true,
    install_dir: datadir / 'metainfo'
)

configure_file(
    input: meson.project_name() + '.service.in',
    output: meson.project_name() + '.service',
    configuration: configuration_data({'bindir': get_option('prefix') / get_option('bindir')}),
    install_dir: datadir / 'dbus-1' / 'services'
)

configure_file(
    input: meson.project_name() + '.Launcher.service.in',
    output: meson.project_name() + '.Launcher.service',
    configuration: configuration_data({'bindir': get_option('prefix') / get_option('bindir')}),
    install_dir: datadir / 'dbus-1' / 'services'
)

install_data(
    meson.project_name() + '.gschema.xml',
    install_dir: datadir / 'glib-2.0' / 'schemas'
)

install_data(
    'pantheon_terminal_process_completion_notifications.fish',
    install_dir: datadir / 'fish' / 'vendor_conf.d'
)

install_data(
    'enable-zsh-completion-notifications',
    install_dir: datadir / meson.project_name()
)

install_data(
    'icons' / 'oculus-toolbox-symbolic.svg',
    install_dir: datadir / 'icons' / 'hicolor' / 'symbolic' / 'status'
)

terminal_gresource = gnome.compile_resources('gresource', meson.project_name() + '.gresource.xml')

test_schemas = gnome.compile_schemas(depend_files: meson.project_name() + '.gschema.xml', build_by_default: false)

desktop_file_validate = find_program('desktop-file-validate', required: false)
if desktop_file_validate.found()
    test(
        'Validate desktop file', desktop_file_validate,
        args: meson.current_build_dir() / meson.project_name() + '.desktop'
    )

    test(
        'Validate open here desktop file', desktop_file_validate,
        args: meson.current_build_dir() / 'open-pantheon-terminal-here.desktop'
    )
endif

install_man(
    'com.oculusdesktop.terminal.1'
)
