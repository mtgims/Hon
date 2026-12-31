// Small C API over QuickJS-ng for Dart FFI. C never calls into Dart: scripts post to an outbox
// that Dart drains after each call, and the interrupt check runs here against a deadline and a
// stop counter any thread can raise.

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "quickjs.h"

#if defined(__linux__)
#include <sys/resource.h>
#endif

#if defined(_WIN32)
#include <windows.h>
#define QJS_API __declspec(dllexport)
#else
#include <time.h>
#define QJS_API __attribute__((visibility("default")))
#endif

enum {
  QJS_OK = 0,
  QJS_ERROR = 1,       // the script threw; the result holds "Name: message\nstack"
  QJS_TIMEOUT = 2,     // the slice ran past its budget
  QJS_STOPPED = 3,     // the stop counter passed the stops this engine has dealt with
  QJS_OUT_OF_MEMORY = 4,
};

#define MAX_OUTBOX (64 << 20)

typedef struct {
  JSRuntime *rt;
  JSContext *ctx;
  // Only the owner raises this, from any thread; the engine stops once it passes stops_seen and
  // never writes it, so no stop gets lost to a reset. Aligned 32-bit stores are atomic on every
  // target, and a stale read only delays the stop by one poll. Points at own_stop unless the
  // owner passes memory that outlives the engine.
  volatile int32_t *stop;
  int32_t own_stop;
  int32_t stops_seen;
  // Our allocator enforces the limit, not QuickJS, so we know for sure when something was
  // refused. QuickJS reports it by building an "out of memory" error, which can fail too at
  // the limit and leave no exception at all.
  size_t mem_limit, mem_used;
  int refused;  // an allocation was refused during this slice
  int64_t budget_ns;
  int64_t deadline_ns;
  int background;
  int32_t cut;  // QJS_TIMEOUT or QJS_STOPPED when the last slice was interrupted
  uint8_t *out;
  size_t out_len, out_cap;
  int32_t out_count;
} QjsEngine;

static int64_t now_ns(void) {
#if defined(_WIN32)
  static LARGE_INTEGER freq;
  LARGE_INTEGER t;
  if (!freq.QuadPart) QueryPerformanceFrequency(&freq);
  QueryPerformanceCounter(&t);
  return (int64_t)((double)t.QuadPart * 1e9 / (double)freq.QuadPart);
#else
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000000000 + ts.tv_nsec;
#endif
}

// QuickJS polls this every few thousand operations, inside regex matching too.
static int interrupt_handler(JSContext *ctx, void *opaque) {
  QjsEngine *e = opaque;
  (void)ctx;
  if (*e->stop > e->stops_seen) {
    e->cut = QJS_STOPPED;
    return 1;
  }
  if (e->deadline_ns && now_ns() > e->deadline_ns) {
    e->cut = QJS_TIMEOUT;
    return 1;
  }
  return 0;
}

// Each block stores its size in front so the count is exact everywhere (malloc's usable size
// varies by platform). 16 bytes keeps malloc's alignment.
#define HEADER 16

static int fits(QjsEngine *e, size_t more) {
  if (!e->mem_limit || e->mem_used + more <= e->mem_limit) return 1;
  e->refused = 1;
  return 0;
}

static void *with_header(QjsEngine *e, uint8_t *b, size_t size) {
  if (!b) return NULL;
  memcpy(b, &size, sizeof size);
  e->mem_used += size + HEADER;
  return b + HEADER;
}

static void *qjs_malloc(void *opaque, size_t size) {
  QjsEngine *e = opaque;
  if (size > SIZE_MAX - HEADER || !fits(e, size + HEADER)) return NULL;
  return with_header(e, malloc(size + HEADER), size);
}

static void *qjs_calloc(void *opaque, size_t count, size_t size) {
  QjsEngine *e = opaque;
  if (size && count > (SIZE_MAX - HEADER) / size) return NULL;
  size *= count;
  if (!fits(e, size + HEADER)) return NULL;
  return with_header(e, calloc(1, size + HEADER), size);
}

static size_t block_size(const void *ptr) {
  size_t size;
  if (!ptr) return 0;
  memcpy(&size, (const uint8_t *)ptr - HEADER, sizeof size);
  return size;
}

static void qjs_free_block(void *opaque, void *ptr) {
  QjsEngine *e = opaque;
  if (!ptr) return;
  e->mem_used -= block_size(ptr) + HEADER;
  free((uint8_t *)ptr - HEADER);
}

static void *qjs_realloc(void *opaque, void *ptr, size_t size) {
  QjsEngine *e = opaque;
  size_t old;
  uint8_t *b;
  if (!ptr) return qjs_malloc(opaque, size);
  if (!size) {
    qjs_free_block(opaque, ptr);
    return NULL;
  }
  old = block_size(ptr);
  if (size > SIZE_MAX - HEADER || (size > old && !fits(e, size - old))) return NULL;
  b = realloc((uint8_t *)ptr - HEADER, size + HEADER);
  if (!b) return NULL;
  e->mem_used -= old + HEADER;
  return with_header(e, b, size);
}

static const JSMallocFunctions allocator = {qjs_calloc, qjs_malloc, qjs_free_block, qjs_realloc, block_size};

// Linux and Android only, where setpriority(0) is this thread alone and what it starts later.
// 5 still gets a fair share of a busy phone, and is below anything that draws.
static void lower_thread(void) {
#if defined(__linux__)
  static __thread int lowered;
  if (lowered) return;
  lowered = 1;
  if (getpriority(PRIO_PROCESS, 0) < 5) setpriority(PRIO_PROCESS, 0, 5);
#endif
}

// Every entry starts a slice: new deadline, and the current thread's stack, since a Dart
// isolate can move between OS threads.
static void begin(QjsEngine *e) {
  if (e->background) lower_thread();
  JS_UpdateStackTop(e->rt);
  e->cut = 0;
  e->refused = 0;
  e->deadline_ns = e->budget_ns ? now_ns() + e->budget_ns : 0;
}

static JSValue js_send(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
  QjsEngine *e = JS_GetContextOpaque(ctx);
  size_t len;
  const char *s;
  (void)this_val;
  if (argc < 1) return JS_ThrowTypeError(ctx, "send needs a string");
  s = JS_ToCStringLen(ctx, &len, argv[0]);
  if (!s) return JS_EXCEPTION;
  if (e->out_len + len + 4 > MAX_OUTBOX) {
    JS_FreeCString(ctx, s);
    return JS_ThrowRangeError(ctx, "too many unanswered messages");
  }
  if (e->out_len + len + 4 > e->out_cap) {
    size_t cap = e->out_cap ? e->out_cap : 4096;
    uint8_t *p;
    while (cap < e->out_len + len + 4) cap *= 2;
    p = realloc(e->out, cap);
    if (!p) {
      JS_FreeCString(ctx, s);
      return JS_ThrowOutOfMemory(ctx);
    }
    e->out = p;
    e->out_cap = cap;
  }
  // Little-endian length prefix, then the UTF-8 bytes.
  e->out[e->out_len++] = (uint8_t)(len & 0xff);
  e->out[e->out_len++] = (uint8_t)((len >> 8) & 0xff);
  e->out[e->out_len++] = (uint8_t)((len >> 16) & 0xff);
  e->out[e->out_len++] = (uint8_t)((len >> 24) & 0xff);
  memcpy(e->out + e->out_len, s, len);
  e->out_len += len;
  e->out_count++;
  JS_FreeCString(ctx, s);
  return JS_UNDEFINED;
}

static char *copy_out(const char *s, size_t len, int64_t *out_len) {
  char *p = malloc(len + 1);
  if (!p) return NULL;
  memcpy(p, s, len);
  p[len] = 0;
  *out_len = (int64_t)len;
  return p;
}

static char *string_of(JSContext *ctx, JSValueConst v, int64_t *out_len) {
  size_t len;
  const char *s = JS_ToCStringLen(ctx, &len, v);
  char *p;
  if (!s) {
    JS_FreeValue(ctx, JS_GetException(ctx));
    return copy_out("(unprintable value)", 19, out_len);
  }
  p = copy_out(s, len, out_len);
  JS_FreeCString(ctx, s);
  return p;
}

static int32_t failure(QjsEngine *e, char **result, int64_t *result_len) {
  JSContext *ctx = e->ctx;
  JSValue ex = JS_GetException(ctx);
  int32_t status = QJS_ERROR;
  char *msg = string_of(ctx, ex, result_len);
  if (e->cut) {
    status = e->cut;
  } else if (e->refused && (!JS_IsObject(ex) || JS_IsUncatchableError(ex))) {
    // The slice ended in an engine error after a refusal: QuickJS's uncatchable out of memory,
    // half built or not built at all. A refusal QuickJS recovered from, followed by an ordinary
    // error, stays that error.
    status = QJS_OUT_OF_MEMORY;
    free(msg);
    msg = copy_out("InternalError: out of memory", 28, result_len);
  }
  if (status == QJS_ERROR && JS_IsError(ex)) {
    JSValue stack = JS_GetPropertyStr(ctx, ex, "stack");
    if (JS_IsString(stack)) {
      int64_t slen;
      char *st = string_of(ctx, stack, &slen);
      if (st && msg) {
        char *both = malloc((size_t)(*result_len + slen + 2));
        if (both) {
          memcpy(both, msg, (size_t)*result_len);
          both[*result_len] = '\n';
          memcpy(both + *result_len + 1, st, (size_t)slen + 1);
          free(msg);
          msg = both;
          *result_len += slen + 1;
        }
      }
      free(st);
    }
    JS_FreeValue(ctx, stack);
  }
  JS_FreeValue(ctx, ex);
  *result = msg;
  return status;
}

// As JSON; undefined and functions become "null".
static int32_t success(QjsEngine *e, JSValue v, char **result, int64_t *result_len) {
  JSContext *ctx = e->ctx;
  JSValue json = JS_JSONStringify(ctx, v, JS_UNDEFINED, JS_UNDEFINED);
  JS_FreeValue(ctx, v);
  if (JS_IsException(json)) return failure(e, result, result_len);
  if (JS_IsUndefined(json)) {
    *result = copy_out("null", 4, result_len);
  } else {
    *result = string_of(ctx, json, result_len);
  }
  JS_FreeValue(ctx, json);
  return QJS_OK;
}

QJS_API const char *qjs_version(void) { return JS_GetVersion(); }

QJS_API QjsEngine *qjs_new(int64_t memory_limit, int64_t stack_size) {
  QjsEngine *e = calloc(1, sizeof(QjsEngine));
  JSValue global;
  if (!e) return NULL;
  e->stop = &e->own_stop;
  if (memory_limit > 0) e->mem_limit = (size_t)memory_limit;
  e->rt = JS_NewRuntime2(&allocator, e);
  if (!e->rt) {
    free(e);
    return NULL;
  }
  if (stack_size > 0) JS_SetMaxStackSize(e->rt, (size_t)stack_size);
  // Atomics.wait would block where no interrupt can reach it.
  JS_SetCanBlock(e->rt, false);
  JS_SetInterruptHandler(e->rt, interrupt_handler, e);
  e->ctx = JS_NewContext(e->rt);
  if (!e->ctx) {
    JS_FreeRuntime(e->rt);
    free(e);
    return NULL;
  }
  JS_SetContextOpaque(e->ctx, e);
  global = JS_GetGlobalObject(e->ctx);
  JS_SetPropertyStr(e->ctx, global, "__qjs_send", JS_NewCFunction(e->ctx, js_send, "__qjs_send", 1));
  JS_FreeValue(e->ctx, global);
  return e;
}

QJS_API void qjs_free(QjsEngine *e) {
  if (!e) return;
  JS_UpdateStackTop(e->rt);
  JS_FreeContext(e->ctx);
  JS_FreeRuntime(e->rt);
  free(e->out);
  free(e);
}

// Watch the caller's stop counter at flag instead (it must outlive qjs_free; NULL goes back to
// our own). Stops once it passes seen.
QJS_API void qjs_use_stop_flag(QjsEngine *e, int32_t *flag, int32_t seen) {
  e->stop = flag ? flag : &e->own_stop;
  e->stops_seen = seen;
}

// Budget for each slice of work (one eval, call or round of jobs); 0 = unlimited.
QJS_API void qjs_set_budget(QjsEngine *e, int64_t ms) { e->budget_ns = ms > 0 ? ms * 1000000 : 0; }

// From now on every thread that runs this engine has a lower priority, and keeps it: only for
// threads that do nothing else.
QJS_API void qjs_set_background(QjsEngine *e) { e->background = 1; }

QJS_API int32_t qjs_eval(QjsEngine *e, const char *code, int64_t len, const char *filename,
                         char **result, int64_t *result_len) {
  JSValue v;
  begin(e);
  v = JS_Eval(e->ctx, code, (size_t)len, filename, JS_EVAL_TYPE_GLOBAL);
  if (JS_IsException(v)) return failure(e, result, result_len);
  return success(e, v, result, result_len);
}

// Calls globalThis[name](...args), where args_json is a JSON array.
QJS_API int32_t qjs_call(QjsEngine *e, const char *name, const char *args_json, int64_t args_len,
                         char **result, int64_t *result_len) {
  JSContext *ctx = e->ctx;
  JSValue global, fn, args, v = JS_UNDEFINED;
  JSValue argv[32];
  int64_t n = 0, i;
  begin(e);
  global = JS_GetGlobalObject(ctx);
  fn = JS_GetPropertyStr(ctx, global, name);
  args = JS_ParseJSON(ctx, args_json, (size_t)args_len, "<args>");
  if (JS_IsException(args)) goto fail;
  if (!JS_IsFunction(ctx, fn)) {
    JS_ThrowTypeError(ctx, "%s is not a function", name);
    goto fail;
  }
  if (JS_IsArray(args)) {
    if (JS_GetLength(ctx, args, &n) < 0) goto fail;
    if (n > 32) {
      JS_ThrowRangeError(ctx, "too many arguments");
      goto fail;
    }
  }
  for (i = 0; i < n; i++) argv[i] = JS_GetPropertyInt64(ctx, args, i);
  v = JS_Call(ctx, fn, global, (int)n, argv);
  for (i = 0; i < n; i++) JS_FreeValue(ctx, argv[i]);
  JS_FreeValue(ctx, args);
  JS_FreeValue(ctx, fn);
  JS_FreeValue(ctx, global);
  if (JS_IsException(v)) return failure(e, result, result_len);
  return success(e, v, result, result_len);
fail:
  JS_FreeValue(ctx, args);
  JS_FreeValue(ctx, fn);
  JS_FreeValue(ctx, global);
  return failure(e, result, result_len);
}

enum { QJS_RAW_STRING = 1, QJS_RAW_BYTES = 2, QJS_RAW_UINT8ARRAY = 3, QJS_RAW_JSON = 4 };

// globalThis[name](...head, value), with value built straight from data: a string from UTF-8,
// an array of bytes, a Uint8Array, or the value of JSON text (which needs a 0 byte at data[len]).
// Saves writing big host answers as JSON and parsing them back.
QJS_API int32_t qjs_call_raw(QjsEngine *e, const char *name, const char *head_json, int64_t head_len,
                             int32_t kind, const uint8_t *data, int64_t len, char **result,
                             int64_t *result_len) {
  JSContext *ctx = e->ctx;
  JSValue global, fn, head, value = JS_UNDEFINED, v = JS_UNDEFINED;
  JSValue argv[8];
  int64_t n = 0, i;
  begin(e);
  global = JS_GetGlobalObject(ctx);
  fn = JS_GetPropertyStr(ctx, global, name);
  head = JS_ParseJSON(ctx, head_json, (size_t)head_len, "<head>");
  if (JS_IsException(head)) goto fail;
  if (!JS_IsFunction(ctx, fn)) {
    JS_ThrowTypeError(ctx, "%s is not a function", name);
    goto fail;
  }
  if (!JS_IsArray(head) || JS_GetLength(ctx, head, &n) < 0 || n > 7) {
    if (!JS_HasException(ctx)) JS_ThrowRangeError(ctx, "bad head");
    goto fail;
  }
  if (kind == QJS_RAW_STRING) {
    value = JS_NewStringLen(ctx, (const char *)data, (size_t)len);
  } else if (kind == QJS_RAW_BYTES) {
    // The array copies the values; ints need no freeing.
    JSValue *vals;
    if (len > INT32_MAX) {
      JS_ThrowRangeError(ctx, "too many bytes");
      goto fail;
    }
    vals = len ? js_malloc(ctx, (size_t)len * sizeof(JSValue)) : NULL;
    if (len && !vals) goto fail;
    for (i = 0; i < len; i++) vals[i] = JS_NewInt32(ctx, data[i]);
    value = JS_NewArrayFrom(ctx, (int)len, vals);
    js_free(ctx, vals);
  } else if (kind == QJS_RAW_UINT8ARRAY) {
    value = JS_NewUint8ArrayCopy(ctx, data, (size_t)len);
  } else if (kind == QJS_RAW_JSON) {
    // QuickJS reads JSON up to a 0 byte.
    if (data[len] != 0) {
      JS_ThrowTypeError(ctx, "JSON text without its 0 byte");
      goto fail;
    }
    value = JS_ParseJSON(ctx, (const char *)data, (size_t)len, "<host>");
  } else {
    JS_ThrowTypeError(ctx, "unknown kind %d", kind);
    goto fail;
  }
  if (JS_IsException(value)) goto fail;
  for (i = 0; i < n; i++) argv[i] = JS_GetPropertyInt64(ctx, head, i);
  argv[n] = value;
  v = JS_Call(ctx, fn, global, (int)n + 1, argv);
  for (i = 0; i <= n; i++) JS_FreeValue(ctx, argv[i]);
  JS_FreeValue(ctx, head);
  JS_FreeValue(ctx, fn);
  JS_FreeValue(ctx, global);
  if (JS_IsException(v)) return failure(e, result, result_len);
  return success(e, v, result, result_len);
fail:
  JS_FreeValue(ctx, head);
  JS_FreeValue(ctx, fn);
  JS_FreeValue(ctx, global);
  return failure(e, result, result_len);
}

// Runs promise jobs until none are left, in one slice. Exceptions in reactions reject their
// promises as usual; only an interrupt or running out of memory ends it early.
QJS_API int32_t qjs_run_jobs(QjsEngine *e, char **result, int64_t *result_len) {
  JSContext *pctx;
  begin(e);
  for (;;) {
    int r = JS_ExecutePendingJob(e->rt, &pctx);
    if (r == 0) break;
    if (r < 0) return failure(e, result, result_len);
  }
  *result = NULL;
  *result_len = 0;
  return QJS_OK;
}

QJS_API int32_t qjs_jobs_pending(QjsEngine *e) { return JS_IsJobPending(e->rt) ? 1 : 0; }

// Hands the outbox to the caller (free it with qjs_free_buffer) and starts a new one.
QJS_API int32_t qjs_take_messages(QjsEngine *e, uint8_t **buf, int64_t *len) {
  int32_t n = e->out_count;
  *buf = e->out;
  *len = (int64_t)e->out_len;
  e->out = NULL;
  e->out_len = e->out_cap = 0;
  e->out_count = 0;
  return n;
}

QJS_API void qjs_free_buffer(void *p) { free(p); }

QJS_API int64_t qjs_memory_used(QjsEngine *e) {
  JSMemoryUsage u;
  JS_ComputeMemoryUsage(e->rt, &u);
  return u.memory_used_size;
}

QJS_API void qjs_gc(QjsEngine *e) {
  JS_UpdateStackTop(e->rt);
  JS_RunGC(e->rt);
}
