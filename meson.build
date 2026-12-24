project(
    'com.oculusdesktop.terminal',
    'vala', 'c',
    version: '27.0',
    meson_version: '>=0.60'
)

valac = meson.get_compiler('vala')
cc = meson.get_compiler('c')

if valac.version().version_compare('<0.56')
    error('Missing required dependency: valac >= 0.56')
endif

gnome = import('gnome')
i18n = import('i18n')

glib_version = '>=2.50'
glib_dep = dependency('glib-2.0', version: glib_version)
gobject_dep = dependency('gobject-2.0', version: glib_version)
gio_dep = dependency('gio-2.0', version: glib_version)
gee_dep = dependency('gee-0.8')
gtk_dep = dependency('gtk4', version: '>=4.1')
granite_dep = dependency('granite-7', version: '>=7.7.0')
adwaita_dep = dependency('libadwaita-1', version: '>=1.5')
marble_dep = dependency('marble-7') # the Ask pane and the model service client (ADR 0041)
marble_core_dep = dependency('marble-core-1')
json_dep = dependency('json-glib-1.0') # Marble's tool API passes JSON arguments
ghostty_gtk_dep = dependency('ghostty-gtk-1', version: '>=0.1.0') # GTK4 terminal widget on libghostty-vt (Vte.Terminal API subset)
posix_dep = valac.find_library('posix')
linux_dep = valac.find_library('linux', required: false)
m_dep = cc.find_library('m', required : false)

conf_data = configuration_data()
conf_data.set_quoted('PROJECT_NAME', meson.project_name())
conf_data.set_quoted('VERSION', meson.project_version())
conf_data.set_quoted('GETTEXT_PACKAGE', meson.project_name())
conf_data.set_quoted('LOCALEDIR', get_option('prefix') / get_option('localedir'))

add_project_arguments(
    '--enable-experimental',
    language: 'vala'
)

if glib_dep.version().version_compare('>=2.73.2')
    add_project_arguments('--define', 'HAS_GLIB_2_74', language: 'vala')
endif

if linux_dep.found()
    add_project_arguments('--define', 'HAS_LINUX', language: 'vala')
endif

add_project_arguments(
    '-DGETTEXT_PACKAGE="@0@"'.format(meson.project_name()),
    language:'c'
)

subdir('po')
subdir('po/extra')
subdir('data')
subdir('src')

gnome.post_install(glib_compile_schemas: true)

# Every model action is a Marble tool (ADR 0041): Marble's lint finds app code that reacts to model output on its own.
no_app_actions = find_program('check-no-app-actions', required: false)
if no_app_actions.found()
    test('no-app-actions', no_app_actions, args: [meson.project_source_root() / 'src'],
        workdir: meson.project_source_root())
endif
