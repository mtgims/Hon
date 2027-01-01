// The page_codec C API: a page decrypted, and a WebP decoded with its pieces put back where they
// go, into memory the caller owns, or saved as a WebP that is whole.
use aes_gcm::aead::{AeadInOut, KeyInit};
use aes_gcm::{Aes128Gcm, Nonce, Tag};
use hkdf::Hkdf;
use libwebp_sys::*;
use sha2::Sha256;
use std::alloc::{Layout, alloc_zeroed};
use std::fs::File;
use std::mem::ManuallyDrop;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::Mutex;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::{ptr, slice, thread};

mod small;
mod tall;

const OK: i32 = 0;
const BAD_SEAL: i32 = 1;
const BAD_PICTURE: i32 = 2;
const BAD_PIECES: i32 = 3;
const TOO_BIG: i32 = 4;
const FAILED: i32 = 5;
const UNUSUAL: i32 = 6;

const MAX_PIXELS: usize = 1 << 27;
const TAG: usize = 16;

/// RFC 8188, `aes128gcm`: a header (salt, record size, key id), then records of their own nonce,
/// each padded with zeros after a byte that says whether another follows.
fn unseal(sealed: &[u8], key: &[u8], out: &mut [u8]) -> Option<usize> {
    if sealed.len() < 21 {
        return None;
    }
    let (salt, rest) = sealed.split_at(16);
    let record = u32::from_be_bytes(rest[..4].try_into().ok()?) as usize;
    let body = sealed.get(21 + rest[4] as usize..)?;
    if record < TAG + 2 || body.is_empty() || out.len() < body.len() {
        return None;
    }
    let hk = Hkdf::<Sha256>::new(Some(salt), key);
    let (mut k, mut base) = ([0u8; 16], [0u8; 12]);
    hk.expand(b"Content-Encoding: aes128gcm\0", &mut k).ok()?;
    hk.expand(b"Content-Encoding: nonce\0", &mut base).ok()?;
    let cipher = Aes128Gcm::new_from_slice(&k).ok()?;

    let mut at = 0;
    let mut chunks = body.chunks(record).enumerate().peekable();
    while let Some((i, chunk)) = chunks.next() {
        if chunk.len() < TAG + 1 {
            return None;
        }
        let mut nonce = base;
        for (n, s) in nonce[4..].iter_mut().zip((i as u64).to_be_bytes()) {
            *n ^= s;
        }
        let (text, tag) = chunk.split_at(chunk.len() - TAG);
        let plain = &mut out[at..at + text.len()];
        plain.copy_from_slice(text);
        cipher
            .decrypt_inout_detached(&Nonce::from(nonce), b"", (&mut *plain).into(), &Tag::try_from(tag).ok()?)
            .ok()?;
        let end = plain.iter().rposition(|b| *b != 0)?;
        let last = if chunks.peek().is_none() { 2 } else { 1 };
        if plain[end] != last {
            return None;
        }
        at += end;
    }
    Some(at)
}

/// A piece: `w`×`h` from (`sx`, `sy`) to (`dx`, `dy`), mirrored across (1), down (2) or both (3).
struct Piece {
    sx: usize,
    sy: usize,
    w: usize,
    h: usize,
    dx: usize,
    dy: usize,
    flip: i32,
}

fn pieces(raw: &[i32], src: (usize, usize), out: (usize, usize)) -> Option<Vec<Piece>> {
    let within = |at: usize, len: usize, side: usize| at.checked_add(len).is_some_and(|end| end <= side);
    raw.chunks_exact(7)
        .map(|p| {
            let at = |i: usize| usize::try_from(p[i]).ok();
            let p = Piece { sx: at(0)?, sy: at(1)?, w: at(2)?, h: at(3)?, dx: at(4)?, dy: at(5)?, flip: p[6] };
            let fits = within(p.sx, p.w, src.0) && within(p.sy, p.h, src.1) && within(p.dx, p.w, out.0) && within(p.dy, p.h, out.1);
            (fits && p.w > 0 && p.h > 0 && (0..4).contains(&p.flip)).then_some(p)
        })
        .collect()
}

fn copy_row(from: &[u8], to: &mut [u8], mirrored: bool) {
    if mirrored {
        for (a, b) in from.chunks_exact(4).rev().zip(to.chunks_exact_mut(4)) {
            b.copy_from_slice(a);
        }
    } else {
        to.copy_from_slice(from);
    }
}

/// Rows `y`… of the page into `strip`: every piece in turn, white where none goes.
fn draw(src: &[u8], src_w: usize, pieces: &[Piece], width: usize, y: usize, strip: &mut [u8]) {
    strip.fill(255);
    let end = y + strip.len() / (width * 4);
    for p in pieces {
        for to in p.dy.max(y)..(p.dy + p.h).min(end) {
            let row = if p.flip & 2 != 0 { p.h - 1 - (to - p.dy) } else { to - p.dy };
            let (a, b) = (((p.sy + row) * src_w + p.sx) * 4, ((to - y) * width + p.dx) * 4);
            copy_row(&src[a..a + p.w * 4], &mut strip[b..b + p.w * 4], p.flip & 1 != 0);
        }
    }
}

/// Few enough rows to stay in a core's cache.
const STRIP: usize = 128;

/// Runs `work` on up to four threads, this one included; false when one of them says so.
fn together(work: impl Fn() -> bool + Sync) -> bool {
    let more = thread::available_parallelism().map_or(1, |n| n.get()).min(4) - 1;
    thread::scope(|s| {
        let others: Vec<_> = (0..more).filter_map(|_| thread::Builder::new().spawn_scoped(s, &work).ok()).collect();
        let mine = work();
        others.into_iter().fold(mine, |ok, t| t.join().unwrap_or(false) && ok)
    })
}

/// Where a finished page goes: memory of its own size, or a file from its start.
enum Out<'a> {
    Memory(&'a mut [u8]),
    File(&'a File),
}

fn write_at(file: &File, mut bytes: &[u8], mut at: u64) -> bool {
    while !bytes.is_empty() {
        #[cfg(unix)]
        let wrote = std::os::unix::fs::FileExt::write_at(file, bytes, at);
        #[cfg(windows)]
        let wrote = std::os::windows::fs::FileExt::seek_write(file, bytes, at);
        match wrote {
            Ok(n) if n > 0 => {
                bytes = &bytes[n..];
                at += n as u64;
            }
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            _ => return false,
        }
    }
    true
}

fn arrange(src: &[u8], src_w: usize, pieces: &[Piece], size: (usize, usize), out: Out) -> bool {
    let line = size.0 * 4;
    match out {
        Out::Memory(m) => {
            let strips = Mutex::new(m.chunks_mut(STRIP * line).enumerate());
            let next = || strips.lock().ok()?.next();
            together(|| {
                while let Some((i, strip)) = next() {
                    draw(src, src_w, pieces, size.0, i * STRIP, strip);
                }
                true
            })
        }
        Out::File(file) => {
            let next = AtomicUsize::new(0);
            together(|| {
                let mut strip = vec![0u8; STRIP * line];
                loop {
                    let y = next.fetch_add(STRIP, Ordering::Relaxed);
                    if y >= size.1 {
                        return true;
                    }
                    let part = &mut strip[..STRIP.min(size.1 - y) * line];
                    draw(src, src_w, pieces, size.0, y, part);
                    if !write_at(file, part, (y * line) as u64) {
                        return false;
                    }
                }
            })
        }
    }
}

/// Zeroed memory, or none when there isn't that much.
fn room(len: usize) -> Option<Vec<u8>> {
    let layout = Layout::array::<u8>(len).ok().filter(|l| l.size() > 0)?;
    unsafe {
        let at = alloc_zeroed(layout);
        (!at.is_null()).then(|| Vec::from_raw_parts(at, len, len))
    }
}

fn size_of(webp: &[u8]) -> Option<(usize, usize)> {
    let (mut w, mut h) = (0, 0);
    let ok = unsafe { WebPGetInfo(webp.as_ptr(), webp.len(), &mut w, &mut h) };
    (ok != 0 && w > 0 && h > 0).then_some((w as usize, h as usize))
}

fn decode(webp: &[u8], width: usize, mode: WEBP_CSP_MODE, out: &mut [u8]) -> bool {
    unsafe {
        let Ok(mut c) = WebPDecoderConfig::new() else { return false };
        c.options.use_threads = 1;
        c.output.colorspace = mode;
        c.output.is_external_memory = 1;
        c.output.u.RGBA = WebPRGBABuffer { rgba: out.as_mut_ptr(), stride: (width * 4) as i32, size: out.len() };
        let ok = WebPDecode(webp.as_ptr(), webp.len(), &mut c) == VP8StatusCode::VP8_STATUS_OK;
        WebPFreeDecBuffer(&mut c.output);
        ok
    }
}

fn page(webp: &[u8], raw: &[i32], size: (usize, usize), mode: WEBP_CSP_MODE, out: Out) -> i32 {
    let Some(src) = size_of(webp) else { return BAD_PICTURE };
    let pixels = |s: (usize, usize)| s.0.checked_mul(s.1).filter(|n| *n > 0 && *n <= MAX_PIXELS);
    let (Some(src_px), Some(out_px)) = (pixels(src), pixels(size)) else { return TOO_BIG };
    if matches!(&out, Out::Memory(m) if m.len() != out_px * 4) {
        return FAILED;
    }
    let Some(pieces) = pieces(raw, src, size) else { return BAD_PIECES };
    let Some(mut whole) = room(src_px * 4) else { return TOO_BIG };
    if !decode(webp, src.0, mode, &mut whole) {
        return BAD_PICTURE;
    }
    if arrange(&whole, src.0, &pieces, size, out) { OK } else { FAILED }
}

fn save(rgba: &[u8], width: i32, height: i32, quality: f32) -> Option<Vec<u8>> {
    unsafe {
        let mut config = WebPConfig::new().ok()?;
        config.quality = quality;
        config.method = 0;
        config.thread_level = 1;
        let mut picture = WebPPicture::new().ok()?;
        picture.width = width;
        picture.height = height;
        let mut writer: WebPMemoryWriter = std::mem::zeroed();
        WebPMemoryWriterInit(&mut writer);
        picture.writer = Some(WebPMemoryWrite);
        picture.custom_ptr = (&raw mut writer).cast();
        let ok = WebPPictureImportRGBA(&mut picture, rgba.as_ptr(), width * 4) != 0 && WebPEncode(&config, &mut picture) != 0;
        let file = ok.then(|| slice::from_raw_parts(writer.mem, writer.size).to_vec());
        WebPMemoryWriterClear(&mut writer);
        WebPPictureFree(&mut picture);
        file
    }
}

fn guarded(run: impl FnOnce() -> i32) -> i32 {
    catch_unwind(AssertUnwindSafe(run)).unwrap_or(FAILED)
}

/// `out` has room for `len` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hon_page_unseal(data: *const u8, len: usize, key: *const u8, key_len: usize, out: *mut u8, out_len: *mut usize) -> i32 {
    guarded(|| unsafe {
        let (data, key, out) = (slice::from_raw_parts(data, len), slice::from_raw_parts(key, key_len), slice::from_raw_parts_mut(out, len));
        match unseal(data, key, out) {
            Some(n) => {
                *out_len = n;
                OK
            }
            None => BAD_SEAL,
        }
    })
}

/// Premultiplied RGBA into `out`, `width`×`height`×4 bytes. `raw`: seven numbers for each piece.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hon_page_decode(
    data: *const u8, len: usize, raw: *const i32, raw_len: usize, width: u32, height: u32, out: *mut u8, out_len: usize,
) -> i32 {
    guarded(|| unsafe {
        let (data, raw, out) = (slice::from_raw_parts(data, len), slice::from_raw_parts(raw, raw_len), slice::from_raw_parts_mut(out, out_len));
        page(data, raw, (width as usize, height as usize), WEBP_CSP_MODE::MODE_rgbA, Out::Memory(out))
    })
}

/// An open file that stays the caller's: a descriptor, or a HANDLE on Windows.
unsafe fn opened(file: isize) -> ManuallyDrop<File> {
    #[cfg(unix)]
    let file = unsafe { <File as std::os::fd::FromRawFd>::from_raw_fd(file as i32) };
    #[cfg(windows)]
    let file = unsafe { <File as std::os::windows::io::FromRawHandle>::from_raw_handle(file as _) };
    ManuallyDrop::new(file)
}

/// As `hon_page_decode`, into an open file that stays the caller's: a descriptor, or a HANDLE on
/// Windows.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hon_page_decode_file(
    data: *const u8, len: usize, raw: *const i32, raw_len: usize, width: u32, height: u32, file: isize,
) -> i32 {
    guarded(|| unsafe {
        let (data, raw) = (slice::from_raw_parts(data, len), slice::from_raw_parts(raw, raw_len));
        let file = opened(file);
        page(data, raw, (width as usize, height as usize), WEBP_CSP_MODE::MODE_rgbA, Out::File(&file))
    })
}

/// The same page as a WebP file of its own, freed with `hon_page_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hon_page_save(
    data: *const u8, len: usize, raw: *const i32, raw_len: usize, width: u32, height: u32, quality: f32, file: *mut *mut u8, file_len: *mut usize,
) -> i32 {
    guarded(|| unsafe {
        let (data, raw) = (slice::from_raw_parts(data, len), slice::from_raw_parts(raw, raw_len));
        let size = (width as usize, height as usize);
        if size.0 > WEBP_MAX_DIMENSION as usize || size.1 > WEBP_MAX_DIMENSION as usize || size.0 * size.1 > MAX_PIXELS {
            return TOO_BIG;
        }
        let Some(mut pixels) = room(size.0 * size.1 * 4) else { return TOO_BIG };
        match page(data, raw, size, WEBP_CSP_MODE::MODE_RGBA, Out::Memory(&mut pixels)) {
            OK => {}
            e => return e,
        }
        let Some(saved) = save(&pixels, width as i32, height as i32, quality) else { return FAILED };
        let saved = saved.into_boxed_slice();
        *file_len = saved.len();
        *file = Box::into_raw(saved).cast();
        OK
    })
}

/// A JPEG, PNG or WebP of `width`×`height`, or its premultiplied RGBA when `raw` isn't 0, decoded
/// into `count` open files. `rows`: where each one's rows begin and end.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hon_page_split(
    data: *const u8, len: usize, raw: i32, width: u32, height: u32, files: *const isize, rows: *const u32, count: usize,
) -> i32 {
    guarded(|| unsafe {
        let files: Vec<_> = slice::from_raw_parts(files, count).iter().map(|f| opened(*f)).collect();
        let rows = slice::from_raw_parts(rows, count * 2);
        let parts: Vec<_> = files.iter().zip(rows.chunks_exact(2)).map(|(file, r)| tall::Part { file, from: r[0] as usize, to: r[1] as usize }).collect();
        tall::split(slice::from_raw_parts(data, len), raw != 0, (width as usize, height as usize), &parts)
    })
}

/// A PNG of `width`×`height` shrunk to `to_width`×`to_height`, as premultiplied RGBA into `out`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hon_page_small(
    data: *const u8, len: usize, width: u32, height: u32, to_width: u32, to_height: u32, out: *mut u8, out_len: usize,
) -> i32 {
    guarded(|| unsafe {
        let (data, out) = (slice::from_raw_parts(data, len), slice::from_raw_parts_mut(out, out_len));
        small::small(data, (width as usize, height as usize), (to_width as usize, to_height as usize), out)
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn hon_page_free(file: *mut u8, len: usize) {
    if !file.is_null() {
        drop(unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(file, len)) });
    }
}
