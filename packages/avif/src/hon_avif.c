#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "avif/avif.h"

#if defined(_WIN32)
#define HON_EXPORT __declspec(dllexport)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#define HON_EXPORT __attribute__((visibility("default")))
#include <fcntl.h>
#include <sys/mman.h>
#include <unistd.h>
#if !defined(__APPLE__)
#include <sys/syscall.h>
#endif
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

/* A file that lives in memory, for Flutter to read by path: Flutter copies a buffer made from
   bytes on its UI thread, but one made from a file on a worker thread, and a tall page is tens
   of MB. Linux: an anonymous memfd. Apple has none, and Android's SELinux policy doesn't let an
   app open one by path: a file in dir, unlinked at once and opened again through its descriptor.
   Windows: a temporary file in dir (UTF-8), deleted when its last
   handle closes, crashes included; Flutter opens files sharing delete. */
static int file_open(const char *dir, intptr_t *file, char *path, size_t path_size) {
#if defined(_WIN32)
  static volatile LONG made = 0;
  for (int attempt = 0; attempt < 4; attempt++) {
    int n = snprintf(path, path_size, "%s\\hon_avif_%lu_%ld.tmp", dir, GetCurrentProcessId(), InterlockedIncrement(&made));
    if (n < 0 || (size_t)n >= path_size) return -1;
    wchar_t wide[1024];
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, wide, 1024)) return -1;
    HANDLE h = CreateFileW(wide, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                           NULL, CREATE_NEW, FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE, NULL);
    if (h != INVALID_HANDLE_VALUE) {
      *file = (intptr_t)h;
      return 0;
    }
    if (GetLastError() != ERROR_FILE_EXISTS) return -1;
  }
  return -1;
#elif defined(__APPLE__) || defined(__ANDROID__)
  int n = snprintf(path, path_size, "%s/hon_avif_pixels_XXXXXX", dir);
  if (n < 0 || (size_t)n >= path_size) return -1;
  int fd = mkstemp(path);
  if (fd < 0) return -1;
  unlink(path);
  fcntl(fd, F_SETFD, FD_CLOEXEC);
#if defined(__ANDROID__)
  n = snprintf(path, path_size, "/proc/self/fd/%d", fd);
#else
  n = snprintf(path, path_size, "/dev/fd/%d", fd);
#endif
  if (n < 0 || (size_t)n >= path_size) {
    close(fd);
    return -1;
  }
  *file = fd;
  return 0;
#else
  (void)dir;
  int fd = (int)syscall(__NR_memfd_create, "hon_avif", 1u);
  if (fd < 0) return -1;
  int n = snprintf(path, path_size, "/proc/self/fd/%d", fd);
  if (n < 0 || (size_t)n >= path_size) {
    close(fd);
    return -1;
  }
  *file = fd;
  return 0;
#endif
}

/* The file grown to length bytes and mapped for writing; NULL if that fails. */
static void *file_map(intptr_t file, size_t length) {
#if defined(_WIN32)
  HANDLE mapping = CreateFileMappingW((HANDLE)file, NULL, PAGE_READWRITE, (DWORD)((uint64_t)length >> 32),
                                      (DWORD)length, NULL);
  if (!mapping) return NULL;
  void *map = MapViewOfFile(mapping, FILE_MAP_WRITE, 0, 0, length);
  CloseHandle(mapping); /* the view keeps it open */
  return map;
#else
  if (ftruncate((int)file, (off_t)length) != 0) return NULL;
  void *map = mmap(NULL, length, PROT_READ | PROT_WRITE, MAP_SHARED, (int)file, 0);
  return map == MAP_FAILED ? NULL : map;
#endif
}

static void file_unmap(void *map, size_t length) {
#if defined(_WIN32)
  (void)length;
  UnmapViewOfFile(map);
#else
  munmap(map, length);
#endif
}

HON_EXPORT void hon_avif_close(intptr_t file) {
#if defined(_WIN32)
  CloseHandle((HANDLE)file);
#else
  close((int)file);
#endif
}

/* Like hon_avif_decode, with the pixels in a file (see file_open) that path names and the
   caller closes with hon_avif_close. Returns -1, before decoding, when no such file can be
   made. */
HON_EXPORT int hon_avif_decode_file(const uint8_t *data, size_t size, uint32_t max_pixels, int threads, const char *dir,
                                    uint32_t *width, uint32_t *height, intptr_t *file, char *path, size_t path_size) {
  if (file_open(dir, file, path, path_size) != 0) return -1;
  avifDecoder *dec = avifDecoderCreate();
  if (!dec) {
    hon_avif_close(*file);
    return AVIF_RESULT_OUT_OF_MEMORY;
  }
  avifRGBImage rgb;
  avifResult r = decode(dec, data, size, max_pixels, threads, &rgb);
  if (r == AVIF_RESULT_OK) {
    size_t length = (size_t)rgb.rowBytes * rgb.height;
    void *map = file_map(*file, length);
    if (!map) {
      r = AVIF_RESULT_OUT_OF_MEMORY;
    } else {
      rgb.pixels = map;
      r = avifImageYUVToRGB(dec->image, &rgb);
      file_unmap(map, length);
    }
    if (r == AVIF_RESULT_OK) {
      *width = rgb.width;
      *height = rgb.height;
    }
  }
  if (r != AVIF_RESULT_OK) hon_avif_close(*file);
  avifDecoderDestroy(dec);
  return (int)r;
}

/* Such a file, empty, for pixels made elsewhere; closed with hon_avif_close. */
HON_EXPORT int hon_avif_file(const char *dir, intptr_t *file, char *path, size_t path_size) {
  return file_open(dir, file, path, path_size);
}

HON_EXPORT void hon_avif_free(uint8_t *pixels) { avifFree(pixels); }

HON_EXPORT const char *hon_avif_error(int result) { return avifResultToString((avifResult)result); }
