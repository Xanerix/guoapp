// Test-only interposition for the macOS renderer probe; never linked into the
// app.
#include <OpenGL/CGLIOSurface.h>
#include <OpenGL/OpenGL.h>
#include <libavutil/hwcontext.h>
#include <libswscale/swscale.h>
#include <stdatomic.h>
#include <stdio.h>

static atomic_uint surface_maps, frame_downloads, software_scales;
static CGLError trace_surface(CGLContextObj ctx, GLenum target, GLenum internal,
                              GLsizei width, GLsizei height, GLenum format,
                              GLenum type, IOSurfaceRef surface, GLuint plane) {
  atomic_fetch_add(&surface_maps, 1);
  return CGLTexImageIOSurface2D(ctx, target, internal, width, height, format,
                                type, surface, plane);
}
static int trace_transfer(AVFrame *dst, const AVFrame *src, int flags) {
  atomic_fetch_add(&frame_downloads, 1);
  return av_hwframe_transfer_data(dst, src, flags);
}
static int trace_scale(struct SwsContext *ctx, const uint8_t *const src[],
                       const int stride[], int slice_y, int slice_h,
                       uint8_t *const dst[], const int dst_stride[]) {
  atomic_fetch_add(&software_scales, 1);
  return sws_scale(ctx, src, stride, slice_y, slice_h, dst, dst_stride);
}
__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *replacement;
  const void *original;
} interpositions[] = {
    {(const void *)trace_surface, (const void *)CGLTexImageIOSurface2D},
    {(const void *)trace_transfer, (const void *)av_hwframe_transfer_data},
    {(const void *)trace_scale, (const void *)sws_scale},
};
__attribute__((destructor)) static void report(void) {
  fprintf(stderr,
          "{\"iosurfaceMaps\":%u,\"hardwareFrameTransfers\":%u,"
          "\"softwareScales\":%u}\n",
          atomic_load(&surface_maps), atomic_load(&frame_downloads),
          atomic_load(&software_scales));
}
