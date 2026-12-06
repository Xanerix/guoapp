// This file is a part of media_kit
// (https://github.com/media-kit/media-kit).
//
// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
// All rights reserved.
// Use of this source code is governed by MIT license that can be found in the
// LICENSE file.

#include "include/media_kit_video/video_output.h"
#include "include/media_kit_video/texture_gl.h"
#include "include/media_kit_video/texture_sw.h"

#include <epoxy/egl.h>
#include <epoxy/gl.h>
#include <gdk/gdkwayland.h>
#include <gdk/gdkx.h>

#ifndef EGL_PLATFORM_X11_KHR
#define EGL_PLATFORM_X11_KHR 0x31D5
#endif
#ifndef EGL_PLATFORM_WAYLAND_KHR
#define EGL_PLATFORM_WAYLAND_KHR 0x31D8
#endif
#ifndef EGL_OPENGL_ES3_BIT
#define EGL_OPENGL_ES3_BIT 0x0040
#endif

typedef EGLDisplay (*PFNEGLGETPLATFORMDISPLAYEXTPROC)(
    EGLenum platform,
    void* native_display,
    const EGLint* attrib_list);

typedef struct {
  EGLDisplay egl_display;
  EGLSurface egl_draw;
  EGLSurface egl_read;
  EGLContext egl_context;
  GdkGLContext* gdk_context;
} SavedGLContext;

static SavedGLContext save_and_clear_gl_context(void) {
  SavedGLContext saved = {
      eglGetCurrentDisplay(),
      eglGetCurrentSurface(EGL_DRAW),
      eglGetCurrentSurface(EGL_READ),
      eglGetCurrentContext(),
      gdk_gl_context_get_current(),
  };
  if (saved.gdk_context != NULL) {
    g_object_ref(saved.gdk_context);
    if (saved.egl_context == EGL_NO_CONTEXT) {
      gdk_gl_context_clear_current();
    }
  }
  return saved;
}

static void restore_gl_context(EGLDisplay fallback_display,
                               SavedGLContext* saved) {
  if (saved->egl_display != EGL_NO_DISPLAY &&
      saved->egl_context != EGL_NO_CONTEXT) {
    eglMakeCurrent(saved->egl_display, saved->egl_draw, saved->egl_read,
                   saved->egl_context);
  } else {
    if (fallback_display != EGL_NO_DISPLAY) {
      eglMakeCurrent(fallback_display, EGL_NO_SURFACE, EGL_NO_SURFACE,
                     EGL_NO_CONTEXT);
    }
    if (saved->gdk_context != NULL) {
      gdk_gl_context_make_current(saved->gdk_context);
    }
  }
  g_clear_object(&saved->gdk_context);
}

static EGLDisplay acquire_egl_display(GdkDisplay* gdk_display) {
  EGLDisplay current = eglGetCurrentDisplay();
  if (current != EGL_NO_DISPLAY) {
    return current;
  }
  auto get_platform_display =
      (PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress(
          "eglGetPlatformDisplayEXT");
  EGLDisplay display = EGL_NO_DISPLAY;
  if (gdk_display != NULL && GDK_IS_WAYLAND_DISPLAY(gdk_display)) {
    void* wl = gdk_wayland_display_get_wl_display(gdk_display);
    if (wl != NULL) {
      if (get_platform_display != NULL) {
        display = get_platform_display(EGL_PLATFORM_WAYLAND_KHR, wl, NULL);
      }
      if (display == EGL_NO_DISPLAY) {
        display = eglGetDisplay((EGLNativeDisplayType)wl);
      }
    }
  } else if (gdk_display != NULL && GDK_IS_X11_DISPLAY(gdk_display)) {
    void* x11 = gdk_x11_display_get_xdisplay(gdk_display);
    if (x11 != NULL) {
      if (get_platform_display != NULL) {
        display = get_platform_display(EGL_PLATFORM_X11_KHR, x11, NULL);
      }
      if (display == EGL_NO_DISPLAY) {
        display = eglGetDisplay((EGLNativeDisplayType)x11);
      }
    }
  }
  if (display == EGL_NO_DISPLAY) {
    display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
  }
  if (display != EGL_NO_DISPLAY && !eglInitialize(display, NULL, NULL)) {
    return EGL_NO_DISPLAY;
  }
  return display;
}

static EGLConfig choose_egl_config(EGLDisplay display,
                                   EGLContext flutter_context,
                                   gboolean require_pbuffer) {
  EGLConfig config = NULL;
  EGLint num_configs = 0;
  if (!require_pbuffer && flutter_context != EGL_NO_CONTEXT) {
    EGLint config_id = 0;
    if (eglQueryContext(display, flutter_context, EGL_CONFIG_ID, &config_id)) {
      EGLint attribs[] = {EGL_CONFIG_ID, config_id, EGL_NONE};
      if (eglChooseConfig(display, attribs, &config, 1, &num_configs) &&
          num_configs > 0) {
        return config;
      }
    }
  }
  const EGLint surface_type =
      require_pbuffer ? EGL_PBUFFER_BIT : EGL_DONT_CARE;
  const EGLint es3_rgba[] = {
      EGL_SURFACE_TYPE, surface_type,
      EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
      EGL_RED_SIZE, 8,
      EGL_GREEN_SIZE, 8,
      EGL_BLUE_SIZE, 8,
      EGL_ALPHA_SIZE, 8,
      EGL_NONE,
  };
  if (eglChooseConfig(display, es3_rgba, &config, 1, &num_configs) &&
      num_configs > 0) {
    return config;
  }
  const EGLint es2_rgba[] = {
      EGL_SURFACE_TYPE, surface_type,
      EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
      EGL_RED_SIZE, 8,
      EGL_GREEN_SIZE, 8,
      EGL_BLUE_SIZE, 8,
      EGL_ALPHA_SIZE, 8,
      EGL_NONE,
  };
  if (eglChooseConfig(display, es2_rgba, &config, 1, &num_configs) &&
      num_configs > 0) {
    return config;
  }
  const EGLint es2_rgb[] = {
      EGL_SURFACE_TYPE, surface_type,
      EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
      EGL_RED_SIZE, 8,
      EGL_GREEN_SIZE, 8,
      EGL_BLUE_SIZE, 8,
      EGL_NONE,
  };
  if (eglChooseConfig(display, es2_rgb, &config, 1, &num_configs) &&
      num_configs > 0) {
    return config;
  }
  return NULL;
}

static EGLContext create_isolated_egl_context(EGLDisplay display,
                                              EGLConfig config) {
  const EGLint es3_attribs[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
  EGLContext context =
      eglCreateContext(display, config, EGL_NO_CONTEXT, es3_attribs);
  if (context != EGL_NO_CONTEXT) {
    return context;
  }
  const EGLint es2_attribs[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
  return eglCreateContext(display, config, EGL_NO_CONTEXT, es2_attribs);
}

struct _VideoOutput {
  GObject parent_instance;
  TextureGL* texture_gl;
  EGLDisplay egl_display; /* EGL display for mpv rendering (shared with flutter). */
  EGLContext egl_context; /* Isolated EGL context (non-shared). */
  EGLSurface egl_surface; /* Place holder surface for activating egl context */
  guint8* pixel_buffer;
  TextureSW* texture_sw;
  GMutex mutex; /* Only used in S/W rendering. */
  mpv_handle* handle;
  mpv_render_context* render_context;
  gint64 width;
  gint64 height;
  VideoOutputConfiguration configuration;
  TextureUpdateCallback texture_update_callback;
  gpointer texture_update_callback_context;
  FlTextureRegistrar* texture_registrar;
  gboolean destroyed;
};

G_DEFINE_TYPE(VideoOutput, video_output, G_TYPE_OBJECT)

static void video_output_dispose(GObject* object) {
  VideoOutput* self = VIDEO_OUTPUT(object);
  if (!self->destroyed) {
    self->destroyed = TRUE;

    if (self->render_context) {
      mpv_render_context_set_update_callback(self->render_context, NULL, NULL);
    }

    if (self->texture_gl) {
      fl_texture_registrar_unregister_texture(self->texture_registrar,
                                              FL_TEXTURE(self->texture_gl));

      SavedGLContext saved = save_and_clear_gl_context();

      if (self->render_context != NULL) {
        if (self->egl_context != EGL_NO_CONTEXT) {
          eglMakeCurrent(self->egl_display, self->egl_surface,
                         self->egl_surface, self->egl_context);
        }
        mpv_render_context_free(self->render_context);
        self->render_context = NULL;
        if (self->egl_display != EGL_NO_DISPLAY) {
          eglMakeCurrent(self->egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE,
                         EGL_NO_CONTEXT);
        }
      }

      g_clear_object(&self->texture_gl);

      if (self->egl_context != EGL_NO_CONTEXT) {
        eglDestroyContext(self->egl_display, self->egl_context);
        self->egl_context = EGL_NO_CONTEXT;
      }
      if (self->egl_surface != EGL_NO_SURFACE) {
        eglDestroySurface(self->egl_display, self->egl_surface);
        self->egl_surface = EGL_NO_SURFACE;
      }

      restore_gl_context(self->egl_display, &saved);
    }

    if (self->texture_sw) {
      fl_texture_registrar_unregister_texture(self->texture_registrar,
                                              FL_TEXTURE(self->texture_sw));
      if (self->render_context != NULL) {
        mpv_render_context_free(self->render_context);
        self->render_context = NULL;
      }
      g_clear_object(&self->texture_sw);
      g_clear_pointer(&self->pixel_buffer, g_free);
    }
  }

  G_OBJECT_CLASS(video_output_parent_class)->dispose(object);
}

static void video_output_finalize(GObject* object) {
  VideoOutput* self = VIDEO_OUTPUT(object);
  g_mutex_clear(&self->mutex);
  G_OBJECT_CLASS(video_output_parent_class)->finalize(object);
}

static void video_output_class_init(VideoOutputClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = video_output_dispose;
  G_OBJECT_CLASS(klass)->finalize = video_output_finalize;
}

static void video_output_init(VideoOutput* self) {
  self->texture_gl = NULL;
  self->egl_display = EGL_NO_DISPLAY;
  self->egl_context = EGL_NO_CONTEXT;
  self->egl_surface = EGL_NO_SURFACE;
  self->texture_sw = NULL;
  self->pixel_buffer = NULL;
  self->handle = NULL;
  self->render_context = NULL;
  self->width = 0;
  self->height = 0;
  self->configuration = VideoOutputConfiguration{};
  self->texture_update_callback = NULL;
  self->texture_update_callback_context = NULL;
  self->texture_registrar = NULL;
  self->destroyed = FALSE;
  g_mutex_init(&self->mutex);
}

VideoOutput* video_output_new(FlTextureRegistrar* texture_registrar,
                              FlView* view,
                              gint64 handle,
                              VideoOutputConfiguration configuration) {
  VideoOutput* self = VIDEO_OUTPUT(g_object_new(video_output_get_type(), NULL));
  self->texture_registrar = texture_registrar;
  self->handle = (mpv_handle*)handle;
  self->width = configuration.width;
  self->height = configuration.height;
  self->configuration = configuration;
#ifndef MPV_RENDER_API_TYPE_SW
  // MPV_RENDER_API_TYPE_SW must be available for S/W rendering.
  if (!self->configuration.enable_hardware_acceleration) {
    g_printerr("media_kit: VideoOutput: S/W rendering is not supported.\n");
  }
  self->configuration.enable_hardware_acceleration = TRUE;
#endif
  mpv_set_option_string(self->handle, "video-sync", "audio");
  // Causes frame drops with `pulse` audio output. (SlotSun/dart_simple_live#42)
  // mpv_set_option_string(self->handle, "video-timing-offset", "0");
  gboolean hardware_acceleration_supported = FALSE;
  if (self->configuration.enable_hardware_acceleration) {
    SavedGLContext saved = save_and_clear_gl_context();

    GdkDisplay* gdk_display = gdk_display_get_default();
    self->egl_display = acquire_egl_display(gdk_display);

    if (self->egl_display != EGL_NO_DISPLAY) {
      eglBindAPI(EGL_OPENGL_ES_API);
      EGLConfig config =
          choose_egl_config(self->egl_display, saved.egl_context, FALSE);

      if (config != NULL) {
        self->egl_context =
            create_isolated_egl_context(self->egl_display, config);

        if (self->egl_context != EGL_NO_CONTEXT) {
          gboolean context_current = eglMakeCurrent(
              self->egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE,
              self->egl_context);
          EGLint make_current_error =
              context_current ? EGL_SUCCESS : eglGetError();
          if (!context_current) {
            EGLConfig pbuffer_config =
                choose_egl_config(self->egl_display, EGL_NO_CONTEXT, TRUE);
            if (pbuffer_config != NULL) {
              EGLContext pbuffer_context = create_isolated_egl_context(
                  self->egl_display, pbuffer_config);
              if (pbuffer_context != EGL_NO_CONTEXT) {
                const EGLint pbuffer_attribs[] = {
                    EGL_WIDTH, 1,
                    EGL_HEIGHT, 1,
                    EGL_NONE,
                };
                EGLSurface pbuffer_surface = eglCreatePbufferSurface(
                    self->egl_display, pbuffer_config, pbuffer_attribs);
                if (pbuffer_surface != EGL_NO_SURFACE &&
                    eglMakeCurrent(self->egl_display, pbuffer_surface,
                                   pbuffer_surface, pbuffer_context)) {
                  eglDestroyContext(self->egl_display, self->egl_context);
                  self->egl_context = pbuffer_context;
                  self->egl_surface = pbuffer_surface;
                  context_current = TRUE;
                } else {
                  make_current_error = eglGetError();
                  if (pbuffer_surface != EGL_NO_SURFACE) {
                    eglDestroySurface(self->egl_display, pbuffer_surface);
                  }
                  eglDestroyContext(self->egl_display, pbuffer_context);
                }
              }
            }
          }

          if (context_current) {
            if (texture_gl_egl_image_supported()) {
              self->texture_gl = texture_gl_new(self);
              if (fl_texture_registrar_register_texture(
                      texture_registrar, FL_TEXTURE(self->texture_gl))) {
                mpv_opengl_init_params gl_init_params{
                    [](auto, auto name) {
                      return (void*)eglGetProcAddress(name);
                    },
                    NULL,
                };

                mpv_render_param params[] = {
                    {MPV_RENDER_PARAM_API_TYPE,
                     (void*)MPV_RENDER_API_TYPE_OPENGL},
                    {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS,
                     (void*)&gl_init_params},
                    {MPV_RENDER_PARAM_INVALID, (void*)0},
                    {MPV_RENDER_PARAM_INVALID, (void*)0},
                };

                if (gdk_display != NULL &&
                    GDK_IS_WAYLAND_DISPLAY(gdk_display)) {
                  params[2].type = MPV_RENDER_PARAM_WL_DISPLAY;
                  params[2].data =
                      gdk_wayland_display_get_wl_display(gdk_display);
                } else if (gdk_display != NULL &&
                           GDK_IS_X11_DISPLAY(gdk_display)) {
                  params[2].type = MPV_RENDER_PARAM_X11_DISPLAY;
                  params[2].data = gdk_x11_display_get_xdisplay(gdk_display);
                }

                if (mpv_render_context_create(&self->render_context,
                                              self->handle, params) == 0) {
                  mpv_render_context_set_update_callback(
                      self->render_context,
                      [](void* data) {
                        VideoOutput* self = (VideoOutput*)data;
                        if (self->destroyed) {
                          return;
                        }
                        fl_texture_registrar_mark_texture_frame_available(
                            self->texture_registrar,
                            FL_TEXTURE(self->texture_gl));
                      },
                      self);
                  hardware_acceleration_supported = TRUE;
                  const char* backend =
                      gdk_display != NULL && GDK_IS_WAYLAND_DISPLAY(gdk_display)
                          ? "Wayland"
                          : (gdk_display != NULL &&
                                     GDK_IS_X11_DISPLAY(gdk_display)
                                 ? "X11"
                                 : "EGL");
                  const char* version = (const char*)glGetString(GL_VERSION);
                  const char* renderer = (const char*)glGetString(GL_RENDERER);
                  g_print(
                      "media_kit: VideoOutput: H/W rendering with isolated EGL "
                      "context (%s, %s, %s).\n",
                      backend, version ? version : "unknown",
                      renderer ? renderer : "unknown");
                } else {
                  g_printerr(
                      "media_kit: VideoOutput: Failed to create "
                      "mpv_render_context.\n");
                }
              } else {
                g_printerr(
                    "media_kit: VideoOutput: Failed to register texture.\n");
              }
              if (!hardware_acceleration_supported) {
                fl_texture_registrar_unregister_texture(
                    texture_registrar, FL_TEXTURE(self->texture_gl));
                g_clear_object(&self->texture_gl);
              }
            } else {
              g_printerr(
                  "media_kit: VideoOutput: EGLImage extensions unavailable.\n");
            }
          } else {
            g_printerr(
                "media_kit: VideoOutput: Failed to make isolated EGL context "
                "current. Error: 0x%x\n",
                make_current_error);
          }

          if (!hardware_acceleration_supported) {
            if (self->egl_display != EGL_NO_DISPLAY) {
              eglMakeCurrent(self->egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE,
                             EGL_NO_CONTEXT);
            }
            if (self->egl_context != EGL_NO_CONTEXT) {
              eglDestroyContext(self->egl_display, self->egl_context);
              self->egl_context = EGL_NO_CONTEXT;
            }
            if (self->egl_surface != EGL_NO_SURFACE) {
              eglDestroySurface(self->egl_display, self->egl_surface);
              self->egl_surface = EGL_NO_SURFACE;
            }
          }
        } else {
          g_printerr(
              "media_kit: VideoOutput: Failed to create isolated EGL context. "
              "Error: 0x%x\n",
              eglGetError());
        }
      } else {
        g_printerr(
            "media_kit: VideoOutput: Could not obtain a compatible EGL "
            "config.\n");
      }
    } else {
      g_printerr("media_kit: VideoOutput: EGL display is unavailable.\n");
    }

    restore_gl_context(self->egl_display, &saved);
  }
#ifdef MPV_RENDER_API_TYPE_SW
  if (!hardware_acceleration_supported) {
    g_printerr("media_kit: VideoOutput: S/W rendering.\n");
    self->pixel_buffer = g_new0(guint8, SW_RENDERING_PIXEL_BUFFER_SIZE);
    self->texture_gl = NULL;
    self->texture_sw = texture_sw_new(self);
    if (fl_texture_registrar_register_texture(texture_registrar,
                                              FL_TEXTURE(self->texture_sw))) {
      mpv_render_param params[] = {
          {MPV_RENDER_PARAM_API_TYPE, (void*)MPV_RENDER_API_TYPE_SW},
          {MPV_RENDER_PARAM_INVALID, (void*)0},
      };
      if (mpv_render_context_create(&self->render_context, self->handle,
                                    params) == 0) {
        mpv_render_context_set_update_callback(
            self->render_context,
            [](void* data) {
              VideoOutput* self = (VideoOutput*)data;
              if (self->destroyed) {
                return;
              }
              gdk_threads_add_idle_full(
                  G_PRIORITY_DEFAULT_IDLE,
                  [](gpointer data) -> gboolean {
                    VideoOutput* self = (VideoOutput*)data;
                    if (self->destroyed) {
                      return FALSE;
                    }
                    g_mutex_lock(&self->mutex);
                    gint64 width = video_output_get_width(self);
                    gint64 height = video_output_get_height(self);
                    if (width > 0 && height > 0) {
                      gint32 size[]{(gint32)width, (gint32)height};
                      gint32 pitch = 4 * (gint32)width;
                      mpv_render_param params[]{
                          {MPV_RENDER_PARAM_SW_SIZE, size},
                          {MPV_RENDER_PARAM_SW_FORMAT, (void*)"rgb0"},
                          {MPV_RENDER_PARAM_SW_STRIDE, &pitch},
                          {MPV_RENDER_PARAM_SW_POINTER, self->pixel_buffer},
                          {MPV_RENDER_PARAM_INVALID, (void*)0},
                      };
                      mpv_render_context_render(self->render_context, params);
                      fl_texture_registrar_mark_texture_frame_available(
                          self->texture_registrar,
                          FL_TEXTURE(self->texture_sw));
                    }
                    g_mutex_unlock(&self->mutex);
                    return FALSE;
                  },
                  g_object_ref(self), g_object_unref);
            },
            self);
      }
    }
  }
#endif
  return self;
}

void video_output_set_texture_update_callback(
    VideoOutput* self,
    TextureUpdateCallback texture_update_callback,
    gpointer texture_update_callback_context) {
  self->texture_update_callback = texture_update_callback;
  self->texture_update_callback_context = texture_update_callback_context;
  // Notify initial dimensions as (1, 1) if |width| & |height| are 0 i.e.
  // texture & video frame size is based on playing file's resolution. This
  // will make sure that `Texture` widget on Flutter's widget tree is actually
  // mounted & |fl_texture_registrar_mark_texture_frame_available| actually
  // invokes the |TextureGL| or |TextureSW| callbacks. Otherwise it will be a
  // never ending deadlock where no video frames are ever rendered.
  gint64 texture_id = video_output_get_texture_id(self);
  if (self->width == 0 || self->height == 0) {
    self->texture_update_callback(texture_id, 1, 1,
                                  self->texture_update_callback_context);
  } else {
    self->texture_update_callback(texture_id, self->width, self->height,
                                  self->texture_update_callback_context);
  }
}

void video_output_set_size(VideoOutput* self, gint64 width, gint64 height) {
  // Ideally, a mutex should be used here & |video_output_get_width| +
  // |video_output_get_height|. However, that is throwing everything into a
  // deadlock. Flutter itself seems to have some synchronization mechanism in
  // rendering & platform channels AFAIK.

  // H/W
  if (self->texture_gl) {
    self->width = width;
    self->height = height;
  }
  // S/W
  if (self->texture_sw) {
    self->width = CLAMP(width, 0, SW_RENDERING_MAX_WIDTH);
    self->height = CLAMP(height, 0, SW_RENDERING_MAX_HEIGHT);
  }
}

mpv_render_context* video_output_get_render_context(VideoOutput* self) {
  return self->render_context;
}

EGLDisplay video_output_get_egl_display(VideoOutput* self) {
  return self->egl_display;
}

EGLContext video_output_get_egl_context(VideoOutput* self) {
  return self->egl_context;
}

EGLSurface video_output_get_egl_surface(VideoOutput* self) {
  return self->egl_surface;
}

guint8* video_output_get_pixel_buffer(VideoOutput* self) {
  return self->pixel_buffer;
}

gint64 video_output_get_width(VideoOutput* self) {
  // Fixed width.
  if (self->width) {
    return self->width;
  }

  // Video resolution dependent width.
  gint64 width = 0;
  gint64 height = 0;

  mpv_node params;
  mpv_get_property(self->handle, "video-out-params", MPV_FORMAT_NODE, &params);

  int64_t dw = 0, dh = 0, rotate = 0;
  if (params.format == MPV_FORMAT_NODE_MAP) {
    for (int32_t i = 0; i < params.u.list->num; i++) {
      char* key = params.u.list->keys[i];
      auto value = params.u.list->values[i];
      if (value.format == MPV_FORMAT_INT64) {
        if (strcmp(key, "dw") == 0) {
          dw = value.u.int64;
        }
        if (strcmp(key, "dh") == 0) {
          dh = value.u.int64;
        }
        if (strcmp(key, "rotate") == 0) {
          rotate = value.u.int64;
        }
      }
    }
    mpv_free_node_contents(&params);
  }

  width = rotate == 0 || rotate == 180 ? dw : dh;
  height = rotate == 0 || rotate == 180 ? dh : dw;

  if (self->texture_sw != NULL && width > 0 && height > 0) {
    double scale = 1.0;
    if (width > SW_RENDERING_MAX_WIDTH) {
      scale = (double)SW_RENDERING_MAX_WIDTH / (double)width;
    }
    if (height * scale > SW_RENDERING_MAX_HEIGHT) {
      scale = (double)SW_RENDERING_MAX_HEIGHT / (double)height;
    }
    return (gint64)(width * scale);
  }

  return width;
}

gint64 video_output_get_height(VideoOutput* self) {
  // Fixed height.
  if (self->width) {
    return self->height;
  }

  // Video resolution dependent height.
  gint64 width = 0;
  gint64 height = 0;

  mpv_node params;
  mpv_get_property(self->handle, "video-out-params", MPV_FORMAT_NODE, &params);

  int64_t dw = 0, dh = 0, rotate = 0;
  if (params.format == MPV_FORMAT_NODE_MAP) {
    for (int32_t i = 0; i < params.u.list->num; i++) {
      char* key = params.u.list->keys[i];
      auto value = params.u.list->values[i];
      if (value.format == MPV_FORMAT_INT64) {
        if (strcmp(key, "dw") == 0) {
          dw = value.u.int64;
        }
        if (strcmp(key, "dh") == 0) {
          dh = value.u.int64;
        }
        if (strcmp(key, "rotate") == 0) {
          rotate = value.u.int64;
        }
      }
    }
    mpv_free_node_contents(&params);
  }

  width = rotate == 0 || rotate == 180 ? dw : dh;
  height = rotate == 0 || rotate == 180 ? dh : dw;

  if (self->texture_sw != NULL && width > 0 && height > 0) {
    double scale = 1.0;
    if (width > SW_RENDERING_MAX_WIDTH) {
      scale = (double)SW_RENDERING_MAX_WIDTH / (double)width;
    }
    if (height * scale > SW_RENDERING_MAX_HEIGHT) {
      scale = (double)SW_RENDERING_MAX_HEIGHT / (double)height;
    }
    return (gint64)(height * scale);
  }

  return height;
}

gint64 video_output_get_texture_id(VideoOutput* self) {
  // H/W
  if (self->texture_gl) {
    return (gint64)self->texture_gl;
  }
  // S/W
  if (self->texture_sw) {
    return (gint64)self->texture_sw;
  }
  g_assert_not_reached();
  return -1;
}

void video_output_notify_texture_update(VideoOutput* self) {
  gint64 id = video_output_get_texture_id(self);
  gint64 width = video_output_get_width(self);
  gint64 height = video_output_get_height(self);
  gpointer context = self->texture_update_callback_context;
  if (self->texture_update_callback != NULL) {
    self->texture_update_callback(id, width, height, context);
  }
}
