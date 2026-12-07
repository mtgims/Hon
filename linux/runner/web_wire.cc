#include "web_wire.h"

#include <errno.h>
#include <stdint.h>
#include <string.h>
#include <sys/socket.h>

namespace {

FlStandardMessageCodec* shared_codec() {
  static FlStandardMessageCodec* codec = fl_standard_message_codec_new();
  return codec;
}

bool write_all(int fd, const uint8_t* data, size_t size) {
  while (size > 0) {
    ssize_t n = send(fd, data, size, MSG_NOSIGNAL);
    if (n < 0 && errno == EINTR) continue;
    if (n <= 0) return false;
    data += n;
    size -= static_cast<size_t>(n);
  }
  return true;
}

}  // namespace

bool wire_write(int fd, FlValue* message) {
  g_autoptr(GError) error = nullptr;
  g_autoptr(GBytes) bytes = fl_message_codec_encode_message(FL_MESSAGE_CODEC(shared_codec()), message, &error);
  if (bytes == nullptr) {
    g_warning("hon web: can't encode a message: %s", error->message);
    return true;
  }
  gsize size = 0;
  const auto* data = static_cast<const uint8_t*>(g_bytes_get_data(bytes, &size));
  uint32_t length = static_cast<uint32_t>(size);
  uint8_t head[4];
  memcpy(head, &length, 4);
  return write_all(fd, head, 4) && write_all(fd, data, size);
}

WireReader::WireReader() : buffer_(g_byte_array_new()), codec_(FL_STANDARD_MESSAGE_CODEC(g_object_ref(shared_codec()))) {}

WireReader::~WireReader() {
  g_byte_array_unref(buffer_);
  g_object_unref(codec_);
}

bool WireReader::fill(int fd) {
  uint8_t chunk[65536];
  while (true) {
    ssize_t n = recv(fd, chunk, sizeof chunk, MSG_DONTWAIT);
    if (n > 0) {
      g_byte_array_append(buffer_, chunk, static_cast<guint>(n));
      continue;
    }
    if (n < 0 && errno == EINTR) continue;
    if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return true;
    return false;  // closed, or broken
  }
}

FlValue* WireReader::next() {
  while (buffer_->len >= 4) {
    uint32_t length;
    memcpy(&length, buffer_->data, 4);
    if (buffer_->len - 4 < length) return nullptr;
    g_autoptr(GBytes) bytes = g_bytes_new(buffer_->data + 4, length);
    g_byte_array_remove_range(buffer_, 0, 4 + length);
    g_autoptr(GError) error = nullptr;
    FlValue* value = fl_message_codec_decode_message(FL_MESSAGE_CODEC(codec_), bytes, &error);
    if (value != nullptr) return value;
    g_warning("hon web: can't decode a message: %s", error->message);
  }
  return nullptr;
}
