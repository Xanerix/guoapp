// This file is a part of media_kit
// (https://github.com/media-kit/media-kit).
//
// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
// All rights reserved.
// Use of this source code is governed by MIT license that can be found in the
// LICENSE file.

#include "include/media_kit_video/texture_gl.h"

#include <epoxy/gl.h>
#include <epoxy/egl.h>
#include <gdk/gdk.h>

// EGLImage extension function pointers
typedef EGLImageKHR (*PFNEGLCREATEIMAGEKHRPROC)(EGLDisplay dpy, EGLContext ctx, EGLenum target, EGLClientBuffer buffer, const EGLint *attrib_list);
typedef EGLBoolean (*PFNEGLDESTROYIMAGEKHRPROC)(EGLDisplay dpy, EGLImageKHR image);
typedef void (*PFNGLEGLIMAGETARGETTEXTURE2DOESPROC)(GLenum target, GLeglImageOES image);

// Define the extension functions
#ifndef eglCreateImageKHR
static PFNEGLCREATEIMAGEKHRPROC eglCreateImageKHR = NULL;
#endif
#ifndef eglDestroyImageKHR
static PFNEGLDESTROYIMAGEKHRPROC eglDestroyImageKHR = NULL;
#endif
#ifndef glEGLImageTargetTexture2DOES
static PFNGLEGLIMAGETARGETTEXTURE2DOESPROC glEGLImageTargetTexture2DOES = NULL;
#endif

static void init_egl_image_extensions() {
  static gboolean initialized = FALSE;
  if (!initialized) {
    eglCreateImageKHR = (PFNEGLCREATEIMAGEKHRPROC)eglGetProcAddress("eglCreateImageKHR");
    eglDestroyImageKHR = (PFNEGLDESTROYIMAGEKHRPROC)eglGetProcAddress("eglDestroyImageKHR");
    glEGLImageTargetTexture2DOES = (PFNGLEGLIMAGETARGETTEXTURE2DOESPROC)eglGetProcAddress("glEGLImageTargetTexture2DOES");
    initialized = TRUE;
  }
}

gboolean texture_gl_egl_image_supported(void) {
  init_egl_image_extensions();
  return eglCreateImageKHR != NULL && eglDestroyImageKHR != NULL &&
         glEGLImageTargetTexture2DOES != NULL;
}

struct _TextureGL {
  FlTextureGL parent_instance;
  guint32 name;              // Flutter's texture name
  guint32 fbo;               // mpv's FBO
  guint32 mpv_texture;       // mpv's texture
  EGLImageKHR egl_image;     // EGLImage for sharing between contexts
  guint32 current_width;
  guint32 current_height;
  VideoOutput* video_output;
};

G_DEFINE_TYPE(TextureGL, texture_gl, fl_texture_gl_get_type())

static void texture_gl_init(TextureGL* self) {
  self->name = 0;
  self->fbo = 0;
  self->mpv_texture = 0;
  self->egl_image = EGL_NO_IMAGE_KHR;
  self->current_width = 1;
  self->current_height = 1;
  self->video_output = NULL;
}

static void texture_gl_restore_context(EGLDisplay fallback_display,
                                       EGLDisplay prev_display,
                                       EGLSurface prev_draw,
                                       EGLSurface prev_read,
                                       EGLContext prev_context) {
  if (prev_display != EGL_NO_DISPLAY && prev_context != EGL_NO_CONTEXT) {
    eglMakeCurrent(prev_display, prev_draw, prev_read, prev_context);
  } else if (fallback_display != EGL_NO_DISPLAY) {
    eglMakeCurrent(fallback_display, EGL_NO_SURFACE, EGL_NO_SURFACE,
                   EGL_NO_CONTEXT);
  }
}

static void texture_gl_dispose(GObject* object) {
  TextureGL* self = TEXTURE_GL(object);
  VideoOutput* video_output = self->video_output;

  EGLDisplay current_display = eglGetCurrentDisplay();
  EGLContext current_context = eglGetCurrentContext();
  EGLSurface current_draw = eglGetCurrentSurface(EGL_DRAW);
  EGLSurface current_read = eglGetCurrentSurface(EGL_READ);
  GdkGLContext* gdk_context = gdk_gl_context_get_current();
  if (gdk_context != NULL) {
    g_object_ref(gdk_context);
    if (current_context == EGL_NO_CONTEXT) {
      gdk_gl_context_clear_current();
    }
  }

  if (self->name != 0) {
    if (current_context != EGL_NO_CONTEXT) {
      glDeleteTextures(1, &self->name);
    }
    self->name = 0;
  }

  if (self->egl_image != EGL_NO_IMAGE_KHR && video_output != NULL &&
      eglDestroyImageKHR != NULL) {
    EGLDisplay egl_display = video_output_get_egl_display(video_output);
    if (egl_display != EGL_NO_DISPLAY) {
      eglDestroyImageKHR(egl_display, self->egl_image);
    }
    self->egl_image = EGL_NO_IMAGE_KHR;
  }

  if (video_output != NULL) {
    EGLDisplay egl_display = video_output_get_egl_display(video_output);
    EGLContext egl_context = video_output_get_egl_context(video_output);
    EGLSurface egl_surface = video_output_get_egl_surface(video_output);

    if (egl_display != EGL_NO_DISPLAY && egl_context != EGL_NO_CONTEXT) {
      if (eglMakeCurrent(egl_display, egl_surface, egl_surface, egl_context)) {
        if (self->mpv_texture != 0) {
          glDeleteTextures(1, &self->mpv_texture);
          self->mpv_texture = 0;
        }
        if (self->fbo != 0) {
          glDeleteFramebuffers(1, &self->fbo);
          self->fbo = 0;
        }
        texture_gl_restore_context(egl_display, current_display, current_draw,
                                   current_read, current_context);
      }
    }
  }

  if (current_context == EGL_NO_CONTEXT && gdk_context != NULL) {
    gdk_gl_context_make_current(gdk_context);
  }
  g_clear_object(&gdk_context);

  self->current_width = 1;
  self->current_height = 1;
  self->video_output = NULL;
  G_OBJECT_CLASS(texture_gl_parent_class)->dispose(object);
}

static void texture_gl_class_init(TextureGLClass* klass) {
  FL_TEXTURE_GL_CLASS(klass)->populate = texture_gl_populate_texture;
  G_OBJECT_CLASS(klass)->dispose = texture_gl_dispose;
}

TextureGL* texture_gl_new(VideoOutput* video_output) {
  init_egl_image_extensions();
  TextureGL* self = TEXTURE_GL(g_object_new(texture_gl_get_type(), NULL));
  self->video_output = video_output;
  return self;
}

gboolean texture_gl_populate_texture(FlTextureGL* texture,
                                     guint32* target,
                                     guint32* name,
                                     guint32* width,
                                     guint32* height,
                                     GError** error) {
  TextureGL* self = TEXTURE_GL(texture);
  VideoOutput* video_output = self->video_output;
  if (video_output == NULL) {
    return FALSE;
  }

  EGLDisplay egl_display = video_output_get_egl_display(video_output);
  EGLContext egl_context = video_output_get_egl_context(video_output);
  EGLSurface egl_surface = video_output_get_egl_surface(video_output);
  mpv_render_context* render_context =
      video_output_get_render_context(video_output);

  gint32 required_width = (gint32)video_output_get_width(video_output);
  gint32 required_height = (gint32)video_output_get_height(video_output);

  if (required_width > 0 && required_height > 0 &&
      egl_display != EGL_NO_DISPLAY && egl_context != EGL_NO_CONTEXT &&
      render_context != NULL) {
    EGLDisplay flutter_display = eglGetCurrentDisplay();
    EGLContext flutter_context = eglGetCurrentContext();
    EGLSurface flutter_draw = eglGetCurrentSurface(EGL_DRAW);
    EGLSurface flutter_read = eglGetCurrentSurface(EGL_READ);

    gboolean first_frame =
        self->name == 0 || self->fbo == 0 || self->mpv_texture == 0;
    gboolean resize = self->current_width != (guint32)required_width ||
                      self->current_height != (guint32)required_height;

    if (first_frame || resize) {
      if (eglMakeCurrent(egl_display, egl_surface, egl_surface, egl_context)) {
        if (self->mpv_texture != 0) {
          glDeleteTextures(1, &self->mpv_texture);
          self->mpv_texture = 0;
        }
        if (self->fbo != 0) {
          glDeleteFramebuffers(1, &self->fbo);
          self->fbo = 0;
        }
        if (self->egl_image != EGL_NO_IMAGE_KHR && eglDestroyImageKHR != NULL) {
          eglDestroyImageKHR(egl_display, self->egl_image);
          self->egl_image = EGL_NO_IMAGE_KHR;
        }

        glGenFramebuffers(1, &self->fbo);
        glBindFramebuffer(GL_FRAMEBUFFER, self->fbo);

        glGenTextures(1, &self->mpv_texture);
        glBindTexture(GL_TEXTURE_2D, self->mpv_texture);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, required_width, required_height,
                     0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);

        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                               GL_TEXTURE_2D, self->mpv_texture, 0);

        EGLint egl_image_attribs[] = {EGL_NONE};
        self->egl_image =
            eglCreateImageKHR != NULL
                ? eglCreateImageKHR(
                      egl_display, egl_context, EGL_GL_TEXTURE_2D_KHR,
                      (EGLClientBuffer)(guintptr)self->mpv_texture,
                      egl_image_attribs)
                : EGL_NO_IMAGE_KHR;

        glBindFramebuffer(GL_FRAMEBUFFER, 0);
        glBindTexture(GL_TEXTURE_2D, 0);
        glFlush();

        texture_gl_restore_context(egl_display, flutter_display, flutter_draw,
                                   flutter_read, flutter_context);

        if (self->name != 0) {
          glDeleteTextures(1, &self->name);
          self->name = 0;
        }

        if (self->egl_image != EGL_NO_IMAGE_KHR &&
            glEGLImageTargetTexture2DOES != NULL) {
          glGenTextures(1, &self->name);
          glBindTexture(GL_TEXTURE_2D, self->name);
          glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
          glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
          glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
          glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
          glEGLImageTargetTexture2DOES(GL_TEXTURE_2D, self->egl_image);
          glBindTexture(GL_TEXTURE_2D, 0);

          self->current_width = (guint32)required_width;
          self->current_height = (guint32)required_height;

          video_output_notify_texture_update(video_output);
        } else {
          g_printerr(
              "media_kit: TextureGL: Failed to create EGLImage. Error: 0x%x\n",
              eglGetError());
        }
      } else {
        g_printerr(
            "media_kit: TextureGL: eglMakeCurrent failed during resize. "
            "Error: 0x%x\n",
            eglGetError());
        texture_gl_restore_context(egl_display, flutter_display, flutter_draw,
                                   flutter_read, flutter_context);
      }
    }

    if (self->fbo != 0 && self->name != 0 &&
        eglMakeCurrent(egl_display, egl_surface, egl_surface, egl_context)) {
      glBindFramebuffer(GL_FRAMEBUFFER, self->fbo);

      mpv_opengl_fbo fbo{(gint32)self->fbo, required_width, required_height, 0};
      int flip_y = 0;
      mpv_render_param params[] = {
          {MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
          {MPV_RENDER_PARAM_FLIP_Y, &flip_y},
          {MPV_RENDER_PARAM_INVALID, NULL},
      };
      mpv_render_context_render(render_context, params);

      glBindFramebuffer(GL_FRAMEBUFFER, 0);
      glFlush();

      texture_gl_restore_context(egl_display, flutter_display, flutter_draw,
                                 flutter_read, flutter_context);
    }
  }
  
  *target = GL_TEXTURE_2D;
  *name = self->name;
  *width = self->current_width;
  *height = self->current_height;
  
  if (self->name == 0) {
    // First frame not yet available - create dummy texture in Flutter's context
    glGenTextures(1, &self->name);
    glBindTexture(GL_TEXTURE_2D, self->name);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
    glBindTexture(GL_TEXTURE_2D, 0);
    *name = self->name;
    *width = 1;
    *height = 1;
  }
  
  return TRUE;
}