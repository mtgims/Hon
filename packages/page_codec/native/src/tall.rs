// A page too tall for a graphics chip, decoded once into files that hold a part of its rows each.
use crate::*;
use png::{ColorType, Transformations};
use std::io::Cursor;
use zune_jpeg::JpegDecoder;
use zune_jpeg::ScanlineReadStatus;
use zune_jpeg::zune_core::bytestream::ZCursor;
use zune_jpeg::zune_core::colorspace::ColorSpace;
use zune_jpeg::zune_core::options::DecoderOptions;

const MAX_TALL: usize = 1 << 26;

/// A file, and the rows `from`..`to` of the page that go in it.
pub struct Part<'a> {
    pub file: &'a File,
    pub from: usize,
    pub to: usize,
}

struct Parts<'a> {
    parts: &'a [Part<'a>],
    line: usize,
}

impl Parts<'_> {
    /// Premultiplied RGBA rows of the page from row `y` on.
    fn put(&self, y: usize, rows: &[u8]) -> bool {
        let end = y + rows.len() / self.line;
        self.parts.iter().all(|p| {
            let (a, b) = (p.from.max(y), p.to.min(end));
            a >= b || write_at(p.file, &rows[(a - y) * self.line..(b - y) * self.line], ((a - p.from) * self.line) as u64)
        })
    }
}

/// Colors as the screen shows them, without a profile to apply.
fn usual(profile: &[u8]) -> bool {
    let has = |name: &[u8]| profile.windows(name.len()).any(|w| w == name);
    has(b"sRGB") || has(b"s\0R\0G\0B")
}

/// Whether an Exif block turns the picture.
fn turned(exif: &[u8]) -> bool {
    let b = exif.strip_prefix(b"Exif\0\0").unwrap_or(exif);
    let little = b.starts_with(b"II");
    let u16_at = |i: usize| {
        let v: [u8; 2] = b.get(i..i + 2)?.try_into().ok()?;
        Some(if little { u16::from_le_bytes(v) } else { u16::from_be_bytes(v) })
    };
    let find = || {
        let v: [u8; 4] = b.get(4..8)?.try_into().ok()?;
        let at = (if little { u32::from_le_bytes(v) } else { u32::from_be_bytes(v) }) as usize;
        (0..u16_at(at)? as usize).map(|i| at + 2 + i * 12).find(|e| u16_at(*e) == Some(0x112)).and_then(|e| u16_at(e + 8))
    };
    find().is_some_and(|way| way != 1)
}

fn jpeg(data: &[u8], size: (usize, usize), out: &Parts) -> i32 {
    let options = DecoderOptions::default().set_max_width(size.0).set_max_height(size.1).jpeg_set_out_colorspace(ColorSpace::RGBA);
    let mut d = JpegDecoder::new_with_options(ZCursor::new(data), options);
    if d.decode_headers().is_err() || d.dimensions() != Some(size) {
        return BAD_PICTURE;
    }
    if !matches!(d.input_colorspace(), Some(ColorSpace::YCbCr | ColorSpace::Luma | ColorSpace::RGB))
        || d.icc_profile().is_some_and(|p| !usual(&p))
        || d.exif().is_some_and(|e| turned(e))
    {
        return UNUSUAL;
    }
    let mut rows = d.scanline_output();
    let mut strip = vec![0u8; STRIP * out.line];
    let mut y = 0;
    while y < size.1 {
        match rows.read_scanlines(&mut strip, out.line) {
            Ok(ScanlineReadStatus::RowsProcessed { rows: n }) if n > 0 => {
                if !out.put(y, &strip[..n * out.line]) {
                    return FAILED;
                }
                y += n;
            }
            _ => return BAD_PICTURE,
        }
    }
    OK
}

fn premultiply(p: &mut [u8]) {
    let a = p[3] as u32;
    if a < 255 {
        for c in &mut p[..3] {
            *c = ((*c as u32 * a + 127) / 255) as u8;
        }
    }
}

/// Each row of a PNG of `size` in turn, as premultiplied RGBA, until `each` says no.
pub fn png_rows(data: &[u8], size: (usize, usize), mut each: impl FnMut(&[u8]) -> bool) -> i32 {
    let mut d = png::Decoder::new(Cursor::new(data));
    d.set_transformations(Transformations::normalize_to_color8() | Transformations::ALPHA);
    d.set_ignore_text_chunk(true);
    let Ok(mut r) = d.read_info() else { return BAD_PICTURE };
    let i = r.info();
    if (i.width as usize, i.height as usize) != size {
        return BAD_PICTURE;
    }
    let gamma = i.gama_chunk.map(|g| g.into_scaled());
    if i.interlaced
        || i.animation_control.is_some()
        || i.coding_independent_code_points.is_some()
        || i.icc_profile.as_ref().is_some_and(|p| !usual(p))
        || i.exif_metadata.as_ref().is_some_and(|e| turned(e))
        || i.srgb.is_none() && i.icc_profile.is_none() && gamma.is_some_and(|g| !(45000..=46000).contains(&g))
    {
        return UNUSUAL;
    }
    let gray = match r.output_color_type().0 {
        ColorType::GrayscaleAlpha => true,
        ColorType::Rgba => false,
        _ => return UNUSUAL,
    };
    let mut to = vec![0u8; size.0 * 4];
    for _ in 0..size.1 {
        let Ok(Some(row)) = r.next_row() else { return BAD_PICTURE };
        let from = row.data();
        if gray {
            for (a, b) in from.chunks_exact(2).zip(to.chunks_exact_mut(4)) {
                b.copy_from_slice(&[a[0], a[0], a[0], a[1]]);
            }
        } else {
            to.copy_from_slice(from);
        }
        to.chunks_exact_mut(4).for_each(premultiply);
        if !each(&to) {
            return FAILED;
        }
    }
    OK
}

fn png(data: &[u8], size: (usize, usize), out: &Parts) -> i32 {
    let (mut strip, mut y) = (Vec::with_capacity(STRIP * out.line), 0);
    png_rows(data, size, |row| {
        strip.extend_from_slice(row);
        y += 1;
        if y % STRIP != 0 && y < size.1 {
            return true;
        }
        let put = out.put(y - strip.len() / out.line, &strip);
        strip.clear();
        put
    })
}

fn webp(data: &[u8], size: (usize, usize), out: &Parts) -> i32 {
    if size_of(data) != Some(size) {
        return BAD_PICTURE;
    }
    // Its extended header says whether it has a profile (32), Exif (8), or moves (2).
    if data.get(12..16) == Some(b"VP8X") && data[20] & (32 | 8 | 2) != 0 {
        return UNUSUAL;
    }
    let Some(mut whole) = room(size.0 * size.1 * 4) else { return TOO_BIG };
    if !decode(data, size.0, WEBP_CSP_MODE::MODE_rgbA, &mut whole) {
        return BAD_PICTURE;
    }
    if out.put(0, &whole) { OK } else { FAILED }
}

/// `data`: a JPEG, PNG or WebP of `size`, or its premultiplied RGBA when it is `raw`.
pub fn split(data: &[u8], raw: bool, size: (usize, usize), parts: &[Part]) -> i32 {
    match size.0.checked_mul(size.1) {
        Some(n) if n > 0 && n <= MAX_TALL => {}
        _ => return TOO_BIG,
    }
    if parts.iter().any(|p| p.from >= p.to || p.to > size.1) {
        return BAD_PIECES;
    }
    let out = Parts { parts, line: size.0 * 4 };
    if raw {
        return if data.len() != size.0 * size.1 * 4 {
            BAD_PICTURE
        } else if out.put(0, data) {
            OK
        } else {
            FAILED
        };
    }
    match data {
        [0xff, 0xd8, ..] => jpeg(data, size, &out),
        [0x89, b'P', b'N', b'G', ..] => png(data, size, &out),
        [b'R', b'I', b'F', b'F', ..] => webp(data, size, &out),
        _ => BAD_PICTURE,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Seek, SeekFrom};

    fn file() -> File {
        static N: AtomicUsize = AtomicUsize::new(0);
        let path = std::env::temp_dir().join(format!("hon-tall-{}-{}", std::process::id(), N.fetch_add(1, Ordering::Relaxed)));
        let f = File::options().create_new(true).read(true).write(true).open(&path).unwrap();
        let _ = std::fs::remove_file(path);
        f
    }

    /// The rows each of `ranges` got, or why none did.
    fn cut(data: &[u8], raw: bool, size: (usize, usize), ranges: &[(usize, usize)]) -> Result<Vec<Vec<u8>>, i32> {
        let files: Vec<File> = ranges.iter().map(|_| file()).collect();
        let parts: Vec<Part> = files.iter().zip(ranges).map(|(file, r)| Part { file, from: r.0, to: r.1 }).collect();
        match split(data, raw, size, &parts) {
            OK => Ok(files
                .iter()
                .map(|mut f| {
                    let mut b = vec![];
                    f.seek(SeekFrom::Start(0)).unwrap();
                    f.read_to_end(&mut b).unwrap();
                    b
                })
                .collect()),
            e => Err(e),
        }
    }

    /// 2 wide; row y is y in red, with the alpha `alpha`.
    fn tall(height: usize, alpha: u8, more: impl Fn(&mut png::Encoder<&mut Vec<u8>>)) -> Vec<u8> {
        let mut out = vec![];
        let mut e = png::Encoder::new(&mut out, 2, height as u32);
        e.set_color(ColorType::Rgba);
        more(&mut e);
        let px: Vec<u8> = (0..height).flat_map(|y| [y as u8, 0, 0, alpha, y as u8, 0, 0, alpha]).collect();
        e.write_header().unwrap().write_image_data(&px).unwrap();
        out
    }

    #[test]
    fn each_file_gets_its_rows() {
        let got = cut(&tall(200, 255, |_| {}), false, (2, 200), &[(0, 130), (126, 200)]).unwrap();
        assert_eq!((got[0].len(), got[1].len()), (130 * 8, 74 * 8));
        assert_eq!(got[0][129 * 8..], [129, 0, 0, 255, 129, 0, 0, 255]);
        assert_eq!(got[1][..8], [126, 0, 0, 255, 126, 0, 0, 255]);
        assert_eq!(got[1][73 * 8..], [199, 0, 0, 255, 199, 0, 0, 255]);
    }

    #[test]
    fn colors_come_premultiplied() {
        let got = cut(&tall(200, 128, |_| {}), false, (2, 200), &[(0, 200)]).unwrap();
        assert_eq!(got[0][100 * 8..100 * 8 + 4], [50, 0, 0, 128]);
    }

    #[test]
    fn gray_and_few_colors_are_spread_out() {
        let mut gray = vec![];
        let mut e = png::Encoder::new(&mut gray, 8, 2);
        e.set_color(ColorType::Grayscale);
        e.set_depth(png::BitDepth::One);
        e.write_header().unwrap().write_image_data(&[0b1000_0000, 0b0000_0001]).unwrap();
        let got = cut(&gray, false, (8, 2), &[(0, 2)]).unwrap();
        assert_eq!(got[0][..8], [255, 255, 255, 255, 0, 0, 0, 255]);
        assert_eq!(got[0][60..], [255, 255, 255, 255]);
    }

    #[test]
    fn other_colors_and_moving_pictures_are_left_to_others() {
        assert_eq!(cut(&tall(9, 255, |e| e.set_source_gamma(png::ScaledFloat::from_scaled(100000))), false, (2, 9), &[(0, 9)]), Err(UNUSUAL));
        assert_eq!(cut(&tall(9, 255, |e| e.set_animated(1, 0).unwrap()), false, (2, 9), &[(0, 9)]), Err(UNUSUAL));
        assert!(cut(&tall(9, 255, |e| e.set_source_gamma(png::ScaledFloat::from_scaled(45455))), false, (2, 9), &[(0, 9)]).is_ok());
    }

    #[test]
    fn a_broken_or_lying_file_is_refused() {
        let good = tall(200, 255, |_| {});
        assert_eq!(cut(&good[..good.len() / 2], false, (2, 200), &[(0, 200)]), Err(BAD_PICTURE));
        assert_eq!(cut(&good, false, (2, 199), &[(0, 199)]), Err(BAD_PICTURE));
        assert_eq!(cut(&good, false, (2, 200), &[(0, 201)]), Err(BAD_PIECES));
        assert_eq!(cut(&good, false, (1 << 20, 1 << 20), &[(0, 9)]), Err(TOO_BIG));
        for junk in [&b""[..], b"\xff\xd8", b"\xff\xd8\xff\xe0\0\x04ab", b"RIFF\0\0\0\0WEBP", b"GIF89a"] {
            assert_eq!(cut(junk, false, (2, 200), &[(0, 200)]), Err(BAD_PICTURE));
        }
    }

    #[test]
    fn pixels_already_decoded_are_cut_too() {
        let px: Vec<u8> = (0..4u8).flat_map(|y| [y; 8]).collect();
        assert_eq!(cut(&px, true, (2, 4), &[(0, 2), (1, 4)]).unwrap(), [px[..16].to_vec(), px[8..].to_vec()]);
        assert_eq!(cut(&px[1..], true, (2, 4), &[(0, 2)]), Err(BAD_PICTURE));
    }

    #[test]
    fn a_picture_on_its_side_is_known() {
        let exif = |way: u8| [b"Exif\0\0MM\0\x2a\0\0\0\x08\0\x01\x01\x12\0\x03\0\0\0\x01\0".as_slice(), &[way, 0, 0]].concat();
        assert!(!turned(&exif(1)));
        assert!(turned(&exif(6)));
        assert!(!turned(b"MM\0\x2a\xff\xff\xff\xff"));
    }
}
