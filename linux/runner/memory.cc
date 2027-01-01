#include "memory.h"

#include <malloc.h>

#ifdef __GLIBC__
#include <pthread.h>
#include <signal.h>
#include <sys/resource.h>
#include <unistd.h>

namespace {

constexpr int kLargeBlock = 256 * 1024;
constexpr unsigned kEverySeconds = 5;
// In seconds of processor time.
constexpr double kQuiet = 1.25;
constexpr double kWork = .5;

double processor_seconds() {
  rusage used = {};
  getrusage(RUSAGE_SELF, &used);
  return used.ru_utime.tv_sec + used.ru_stime.tv_sec +
         (used.ru_utime.tv_usec + used.ru_stime.tv_usec) / 1e6;
}

// Small blocks leave gaps between those still used, which glibc keeps for good
// unless asked. Asking stops other threads' allocations meanwhile, so it waits
// until Hon is quiet after some work.
void* trim_when_quiet(void*) {
  double before = processor_seconds(), trimmed = 0;
  for (;;) {
    sleep(kEverySeconds);
    const double now = processor_seconds();
    const bool quiet = now - before < kQuiet;
    before = now;
    if (!quiet || now - trimmed < kWork) continue;
    malloc_trim(0);
    trimmed = before = processor_seconds();
  }
  return nullptr;
}

}  // namespace
#endif

void give_memory_back() {
#ifdef __GLIBC__
  // Left alone, glibc raises this limit to the size of the largest block freed
  // (up to 32 MB), and decoded pictures then come from the heaps it keeps.
  mallopt(M_MMAP_THRESHOLD, kLargeBlock);
  mallopt(M_TRIM_THRESHOLD, kLargeBlock);
  // The thread takes no signals: they're for the main one.
  sigset_t all, old;
  sigfillset(&all);
  pthread_sigmask(SIG_SETMASK, &all, &old);
  pthread_t thread;
  if (pthread_create(&thread, nullptr, trim_when_quiet, nullptr) == 0) {
    pthread_detach(thread);
  }
  pthread_sigmask(SIG_SETMASK, &old, nullptr);
#endif
}
