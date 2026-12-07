#include <stdint.h>
#include <stdlib.h>

#include "avif/avif.h"

#if defined(_WIN32)
#define HON_EXPORT __declspec(dllexport)
#else
#define HON_EXPORT __attribute__((visibility("default")))
#endif

/* First frame as straight RGBA, 8 bits per channel. 0 on success; the pixels are freed with
   hon_avif_free. Larger than max_pixels (0: libavif's own limit) is refused before decoding. */
HON_EXPORT int hon_avif_decode(const uint8_t *data, size_t size, uint32_t max_pixels, int threads,
                               uint32_t *width, uint32_t *height, uint8_t **pixels) {
  *pixels = NULL;
  avifDecoder *dec = avifDecoderCreate();
  if (!dec) return AVIF_RESULT_OUT_OF_MEMORY;
  dec->maxThreads = threads > 0 ? threads : 1;
  if (max_pixels) dec->imageSizeLimit = max_pixels;
  dec->ignoreExif = AVIF_TRUE;
  dec->ignoreXMP = AVIF_TRUE;
  dec->strictFlags = AVIF_STRICT_DISABLED;
  avifResult r = avifDecoderSetIOMemory(dec, data, size);
  if (r == AVIF_RESULT_OK) r = avifDecoderParse(dec);
  if (r == AVIF_RESULT_OK) r = avifDecoderNextImage(dec);
  if (r == AVIF_RESULT_OK) {
    avifRGBImage rgb;
    avifRGBImageSetDefaults(&rgb, dec->image);
    rgb.format = AVIF_RGB_FORMAT_RGBA;
    rgb.depth = 8;
    rgb.alphaPremultiplied = AVIF_TRUE; /* what Flutter expects of raw RGBA */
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

HON_EXPORT void hon_avif_free(uint8_t *pixels) { avifFree(pixels); }

HON_EXPORT const char *hon_avif_error(int result) { return avifResultToString((avifResult)result); }
