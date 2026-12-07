#ifndef RUNNER_WEB_WIRE_H_
#define RUNNER_WEB_WIRE_H_

#include <flutter_linux/flutter_linux.h>

// Messages between Hon and its web page helper process: a 4-byte length, then an FlValue in
// Flutter's standard codec. Hon to helper: ["call", seq, method, args] and ["quit"]. Helper to
// Hon: ["ok", seq, value], ["error", seq, code, message], ["none", seq] (not implemented) and
// ["event", method, page id, value].

// Blocks until all of it is written. False when the other side is gone.
bool wire_write(int fd, FlValue* message);

class WireReader {
 public:
  WireReader();
  ~WireReader();
  WireReader(const WireReader&) = delete;
  WireReader& operator=(const WireReader&) = delete;
  // Reads what is there without blocking. False once the other side closed.
  bool fill(int fd);
  // The next whole message, or null. The caller owns it.
  FlValue* next();

 private:
  GByteArray* buffer_;
  FlStandardMessageCodec* codec_;
};

#endif  // RUNNER_WEB_WIRE_H_
