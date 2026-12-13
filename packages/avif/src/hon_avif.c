#include <stdint.h>
#include <stdlib.h>

#include "avif/avif.h"

#if defined(_WIN32)
#define HON_EXPORT __declspec(dllexport)
#else
#define HON_EXPORT __attribute__((visibility("default")))
#include <sys/mman.h>
#include <sys/syscall.h>
#include <unistd.h>
#endif

/* Decodes the first frame and gets the RGBA image ready (straight rows, 8 bits per channel) for
   the caller to give it pixels. Larger than max_pixels (0: libavif's own limit) is refused before
   decoding. */
static avifResult decode(avifDecoder *dec, const uint8_t *data, size_t size, uint32_t max_pixels, int threads,
                         avifRGBImage *rgb) {
  dec->maxThreads = threads > 0 ? threads : 1;
  if (max_pixels) dec->imageSizeLimit = max_pixels;
  dec->ignoreExif = AVIF_TRUE;
  dec->ignoreXMP = AVIF_TRUE;
  dec->strictFlags = AVIF_STRICT_DISABLED;
  avifResult r = avifDecoderSetIOMemory(dec, data, size);
  if (r == AVIF_RESULT_OK) r = avifDecoderParse(dec);
  if (r == AVIF_RESULT_OK) r = avifDecoderNextImage(dec);
  if (r != AVIF_RESULT_OK) return r;
  avifRGBImageSetDefaults(rgb, dec->image);
  rgb->format = AVIF_RGB_FORMAT_RGBA;
  rgb->depth = 8;
  rgb->alphaPremultiplied = AVIF_TRUE; /* what Flutter expects of raw RGBA */
  rgb->rowBytes = rgb->width * 4;
  return AVIF_RESULT_OK;
}

/* 0 on success; the pixels are freed with hon_avif_free. */
HON_EXPORT int hon_avif_decode(const uint8_t *data, size_t size, uint32_t max_pixels, int threads,
                               uint32_t *width, uint32_t *height, uint8_t **pixels) {
  *pixels = NULL;
  avifDecoder *dec = avifDecoderCreate();
  if (!dec) return AVIF_RESULT_OUT_OF_MEMORY;
  avifRGBImage rgb;
  avifResult r = decode(dec, data, size, max_pixels, threads, &rgb);
  if (r == AVIF_RESULT_OK) {
    r = avifRGBImageAllocatePixels(&rgb);
    if (r == AVIF_RESULT_OK) r = avifImageYUVToRGB(dec->image, &rgb);
    if (r == AVIF_RESULT_OK && rgb.rowBytes != rgb.width * 4) r = AVIF_RESULT_UNKNOWN_ERROR;
    if (r == AVIF_RESULT_OK) {
      *width = rgb.width;
      *height = rgb.height;
      *pixels = rgb.pixels; /* allocated with avifAlloc, which is malloc */
    } else {
      avifRGBImageFreePixels(&rgb);
    }
  }
  avifDecoderDestroy(dec);
  return (int)r;
}

/* Like hon_avif_decode, with the pixels in an anonymous in-memory file (memfd) the caller closes
   with hon_avif_close. Flutter copies a buffer made from bytes on its UI thread, but one made
   from a file on a worker thread, and a tall page is tens of MB. Without such files (Windows,
   kernels before 3.17) it returns -1, before decoding, and *file stays -1. */
HON_EXPORT int hon_avif_decode_file(const uint8_t *data, size_t size, uint32_t max_pixels, int threads,
                                    uint32_t *width, uint32_t *height, int *file) {
  *file = -1;
#if defined(_WIN32)
  (void)data, (void)size, (void)max_pixels, (void)threads, (void)width, (void)height;
  return -1;
#else
  /* By number: bionic declares memfd_create only from API 30. 1 is MFD_CLOEXEC. */
  int fd = (int)syscall(__NR_memfd_create, "hon_avif", 1u);
  if (fd < 0) return -1;
  avifDecoder *dec = avifDecoderCreate();
  if (!dec) {
    close(fd);
    return AVIF_RESULT_OUT_OF_MEMORY;
  }
  avifRGBImage rgb;
  avifResult r = decode(dec, data, size, max_pixels, threads, &rgb);
  if (r == AVIF_RESULT_OK) {
    size_t length = (size_t)rgb.rowBytes * rgb.height;
    void *map = MAP_FAILED;
    if (ftruncate(fd, (off_t)length) != 0 ||
        (map = mmap(NULL, length, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0)) == MAP_FAILED) {
      r = AVIF_RESULT_OUT_OF_MEMORY;
    } else {
      rgb.pixels = map;
      r = avifImageYUVToRGB(dec->image, &rgb);
      munmap(map, length);
    }
    if (r == AVIF_RESULT_OK) {
      *width = rgb.width;
      *height = rgb.height;
      *file = fd;
    }
  }
  if (r != AVIF_RESULT_OK) close(fd);
  avifDecoderDestroy(dec);
  return (int)r;
#endif
}

HON_EXPORT void hon_avif_close(int file) {
#if !defined(_WIN32)
  close(file);
#else
  (void)file;
#endif
}

HON_EXPORT void hon_avif_free(uint8_t *pixels) { avifFree(pixels); }

HON_EXPORT const char *hon_avif_error(int result) { return avifResultToString((avifResult)result); }
