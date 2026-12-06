// Opt-in macOS rendering probe. See native/darwin_mpv/README.md.
#include <OpenGL/OpenGL.h>
#include <OpenGL/gl3.h>
#include <dlfcn.h>
#include <mpv/client.h>
#include <mpv/render_gl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
static void *proc(void *ctx, const char *name) {
  return dlsym(RTLD_DEFAULT, name);
}
int main(int argc, char **argv) {
  if (argc != 3)
    return 2;
  CGLPixelFormatAttribute attrs[] = {
      kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core,
      kCGLPFAAccelerated, 0};
  CGLPixelFormatObj pf = NULL;
  GLint n = 0;
  CGLContextObj gl = NULL;
  if (CGLChoosePixelFormat(attrs, &pf, &n) || !pf ||
      CGLCreateContext(pf, NULL, &gl) || !gl)
    return 3;
  CGLSetCurrentContext(gl);
  GLuint tex, fbo;
  glGenTextures(1, &tex);
  glBindTexture(GL_TEXTURE_2D, tex);
  glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 160, 90, 0, GL_RGBA,
               GL_UNSIGNED_BYTE, NULL);
  glGenFramebuffers(1, &fbo);
  glBindFramebuffer(GL_FRAMEBUFFER, fbo);
  glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D,
                         tex, 0);
  if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE)
    return 4;
  mpv_handle *mpv = mpv_create();
  if (!mpv)
    return 5;
  mpv_set_option_string(mpv, "vo", "libmpv");
  mpv_set_option_string(mpv, "hwdec", argv[2]);
  mpv_set_option_string(mpv, "ao", "null");
  mpv_set_option_string(mpv, "terminal", "yes");
  mpv_set_option_string(mpv, "msg-level", "all=warn");
  if (mpv_initialize(mpv) < 0)
    return 6;
  mpv_opengl_init_params init = {.get_proc_address = proc};
  mpv_render_context *render = NULL;
  mpv_render_param setup[] = {
      {MPV_RENDER_PARAM_API_TYPE, MPV_RENDER_API_TYPE_OPENGL},
      {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &init},
      {0}};
  int result = mpv_render_context_create(&render, mpv, setup);
  if (result < 0) {
    fprintf(stderr, "render init: %s\n", mpv_error_string(result));
    return 7;
  }
  const char *cmd[] = {"loadfile", argv[1], NULL};
  mpv_command(mpv, cmd);
  mpv_opengl_fbo target = {
      .fbo = fbo, .w = 160, .h = 90, .internal_format = GL_RGBA8};
  int block = 0;
  mpv_render_param params[] = {{MPV_RENDER_PARAM_OPENGL_FBO, &target},
                               {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block},
                               {0}};
  int frames = 0, red = 0;
  char *decoder = NULL;
  for (int i = 0; i < 500; i++) {
    mpv_event *event = mpv_wait_event(mpv, 0);
    if (event->event_id == MPV_EVENT_END_FILE)
      break;
    if (mpv_render_context_update(render) & MPV_RENDER_UPDATE_FRAME) {
      if (mpv_render_context_render(render, params) < 0)
        return 8;
      glBindFramebuffer(GL_FRAMEBUFFER, fbo);
      unsigned char pixel[4] = {0};
      glReadPixels(80, 45, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, pixel);
      frames++;
      if (pixel[0] > 100 && pixel[1] < 90 && pixel[2] < 90)
        red++;
      if (!decoder)
        decoder = mpv_get_property_string(mpv, "hwdec-current");
    }
    usleep(10000);
  }
  char *version = mpv_get_property_string(mpv, "mpv-version");
  printf("{\"version\":\"%s\",\"file\":\"%s\",\"requested\":\"%s\",\"decoder\":"
         "\"%s\",\"frames\":%d,\"redFrames\":%d}\n",
         version, argv[1], argv[2], decoder ? decoder : "unknown", frames, red);
  const char *expected =
      strcmp(argv[2], "auto-safe") == 0 ? "videotoolbox" : argv[2];
  int decoder_ok = decoder && strcmp(decoder, expected) == 0;
  mpv_free(version);
  mpv_free(decoder);
  mpv_render_context_free(render);
  mpv_terminate_destroy(mpv);
  CGLSetCurrentContext(NULL);
  CGLDestroyContext(gl);
  CGLDestroyPixelFormat(pf);
  return frames > 0 && red > 0 && decoder_ok ? 0 : 9;
}
