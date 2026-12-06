from pathlib import Path


def replace_once(text: str, before: str, after: str, filename: str) -> str:
    if text.count(before) != 1:
        raise RuntimeError(f'Unexpected mpv source layout in {filename}')
    return text.replace(before, after, 1)


def apply(source: Path) -> None:
    meson_path = source / 'meson.build'
    text = meson_path.read_text(encoding='utf-8')
    before = """vaapi_drm = dependency('libva-drm', version: '>= 1.1.0', required:
    get_option('vaapi-drm').require(libva.found() and features['drm']))
features += {'vaapi-drm': vaapi_drm.found()}
if features['vaapi-drm']
    dependencies += vaapi_drm
endif

vaapi_wayland = dependency('libva-wayland', version: '>= 1.1.0', required:
    get_option('vaapi-wayland').require(libva.found() and features['wayland']))
features += {'vaapi-wayland': vaapi_wayland.found()}
if features['vaapi-wayland']
    dependencies += vaapi_wayland
endif

vaapi_x11 = dependency('libva-x11', version: '>= 1.1.0', required:
    get_option('vaapi-x11').require(libva.found() and features['x11']))
features += {'vaapi-x11': vaapi_x11.found()}
if features['vaapi-x11']
    dependencies += vaapi_x11
    sources += files('video/out/vo_vaapi.c')
endif"""
    after = """vaapi_drm = dependency('libva-drm', version: '>= 1.1.0', required:
    get_option('vaapi-drm').require(libva.found()))
features += {'vaapi-drm': vaapi_drm.found()}
if features['vaapi-drm']
    dependencies += vaapi_drm
endif

vaapi_wayland = dependency('libva-wayland', version: '>= 1.1.0', required:
    get_option('vaapi-wayland').require(libva.found()))
features += {'vaapi-wayland': vaapi_wayland.found()}
if features['vaapi-wayland']
    dependencies += vaapi_wayland
endif

vaapi_x11 = dependency('libva-x11', version: '>= 1.1.0', required:
    get_option('vaapi-x11').require(libva.found()))
features += {'vaapi-x11': vaapi_x11.found()}
if features['vaapi-x11']
    dependencies += [vaapi_x11, dependency('x11', version: '>= 1.0.0')]
    if features['x11']
        sources += files('video/out/vo_vaapi.c')
    endif
endif"""
    text = replace_once(text, before, after, 'meson.build')

    dmabuf_before = """features += {'dmabuf-interop-gl': features['egl'] and drm.found()}
if features['dmabuf-interop-gl']
    dependencies += drm.partial_dependency(includes: true, compile_args: true)
    sources += files('video/out/hwdec/dmabuf_interop_gl.c')
endif"""
    dmabuf_after = """dmabuf_drm = drm.found() ? drm : dependency('libdrm', version: '>= 2.4.100', required: get_option('vaapi'))
features += {'dmabuf-interop-gl': features['egl'] and dmabuf_drm.found()}
if features['dmabuf-interop-gl']
    dependencies += dmabuf_drm.partial_dependency(includes: true, compile_args: true)
    sources += files('video/out/hwdec/dmabuf_interop_gl.c')
endif"""
    text = replace_once(text, dmabuf_before, dmabuf_after, 'meson.build')
    meson_path.write_text(text, encoding='utf-8')
