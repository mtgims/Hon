// A PNG far larger than it's drawn, averaged down while its rows are read: never whole in memory.
use crate::*;

/// Positions in the file are in 256ths of a pixel, for the pixels two of the small ones share.
const PART: u64 = 256;

/// Where each of `to` pixels begins in `from`, and where the last ends.
fn edges(from: usize, to: usize) -> Vec<u64> {
    (0..=to as u64).map(|i| i * from as u64 * PART / to as u64).collect()
}

/// A PNG of `size` as premultiplied RGBA of `to`, no larger either way, into `out`.
pub fn small(data: &[u8], size: (usize, usize), to: (usize, usize), out: &mut [u8]) -> i32 {
    match size.0.checked_mul(size.1) {
        Some(n) if n > 0 && n <= MAX_PIXELS => {}
        _ => return TOO_BIG,
    }
    if to.0 == 0 || to.1 == 0 || to.0 > size.0 || to.1 > size.1 || out.len() != to.0 * to.1 * 4 {
        return BAD_PIECES;
    }
    let (across, down) = (edges(size.0, to.0), edges(size.1, to.1));
    let mut sums = vec![0u64; to.0 * 4];
    let mut line = vec![0u64; to.0 * 4];
    let (mut y, mut at) = (0u64, 0);
    tall::png_rows(data, size, |row| {
        for (sum, e) in line.chunks_exact_mut(4).zip(across.windows(2)) {
            let (first, last) = ((e[0] / PART) as usize, e[1].div_ceil(PART) as usize);
            let mut all = [0u64; 4];
            for (x, px) in (first as u64..).zip(row[first * 4..last * 4].chunks_exact(4)) {
                let part = e[1].min((x + 1) * PART) - e[0].max(x * PART);
                for (a, c) in all.iter_mut().zip(px) {
                    *a += *c as u64 * part;
                }
            }
            sum.copy_from_slice(&all);
        }
        let (top, bottom) = (y * PART, (y + 1) * PART);
        y += 1;
        while at < to.1 && down[at] < bottom {
            let part = down[at + 1].min(bottom) - down[at].max(top);
            for (s, l) in sums.iter_mut().zip(&line) {
                *s += l * part;
            }
            if down[at + 1] > bottom {
                break;
            }
            let high = down[at + 1] - down[at];
            let done = &mut out[at * to.0 * 4..][..to.0 * 4];
            for ((px, s), e) in done.chunks_exact_mut(4).zip(sums.chunks_exact(4)).zip(across.windows(2)) {
                let all = (e[1] - e[0]) * high;
                for (c, s) in px.iter_mut().zip(s) {
                    *c = ((s + all / 2) / all) as u8;
                }
            }
            sums.fill(0);
            at += 1;
        }
        true
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use png::ColorType;

    fn file(size: (u32, u32), color: ColorType, px: &[u8]) -> Vec<u8> {
        let mut out = vec![];
        let mut e = png::Encoder::new(&mut out, size.0, size.1);
        e.set_color(color);
        e.write_header().unwrap().write_image_data(px).unwrap();
        out
    }

    fn shrunk(data: &[u8], size: (usize, usize), to: (usize, usize)) -> Result<Vec<u8>, i32> {
        let mut out = vec![0; to.0 * to.1 * 4];
        match small(data, size, to, &mut out) {
            OK => Ok(out),
            e => Err(e),
        }
    }

    #[test]
    fn each_pixel_is_the_average_of_those_it_covers() {
        let gray = file((4, 2), ColorType::Grayscale, &[0, 100, 10, 20, 200, 100, 30, 40]);
        assert_eq!(shrunk(&gray, (4, 2), (2, 1)).unwrap(), [100, 100, 100, 255, 25, 25, 25, 255]);
    }

    #[test]
    fn a_pixel_on_an_edge_counts_for_both_sides() {
        let gray = file((3, 3), ColorType::Grayscale, &[0, 90, 240, 0, 90, 240, 0, 90, 240]);
        // (0 + 90 / 2) / 1.5 and (90 / 2 + 240) / 1.5
        assert_eq!(shrunk(&gray, (3, 3), (2, 2)).unwrap(), [[30, 30, 30, 255], [190, 190, 190, 255]].concat().repeat(2));
        let down = file((1, 3), ColorType::Grayscale, &[0, 90, 240]);
        assert_eq!(shrunk(&down, (1, 3), (1, 2)).unwrap(), [30, 30, 30, 255, 190, 190, 190, 255]);
    }

    #[test]
    fn what_is_see_through_adds_no_color() {
        let px = file((2, 1), ColorType::Rgba, &[200, 0, 0, 255, 0, 255, 0, 0]);
        assert_eq!(shrunk(&px, (2, 1), (1, 1)).unwrap(), [100, 0, 0, 128]);
    }

    #[test]
    fn a_plain_color_stays_it_at_any_size() {
        let white = file((97, 61), ColorType::Rgb, &[255; 97 * 61 * 3]);
        for to in [(97, 61), (96, 7), (13, 60), (1, 1)] {
            assert!(shrunk(&white, (97, 61), to).unwrap().iter().all(|c| *c == 255), "{to:?}");
        }
    }

    #[test]
    fn a_broken_or_lying_file_is_refused() {
        let good = file((40, 40), ColorType::Grayscale, &(0..1600).map(|i| (i * i % 251) as u8).collect::<Vec<_>>());
        assert_eq!(shrunk(&good[..good.len() / 2], (40, 40), (4, 4)), Err(BAD_PICTURE));
        assert_eq!(shrunk(&good, (40, 39), (4, 4)), Err(BAD_PICTURE));
        assert_eq!(shrunk(&good, (40, 40), (41, 4)), Err(BAD_PIECES));
        assert_eq!(shrunk(&good, (40, 40), (0, 4)), Err(BAD_PIECES));
        assert_eq!(shrunk(&good, (1 << 20, 1 << 20), (4, 4)), Err(TOO_BIG));
        assert_eq!(shrunk(b"", (40, 40), (4, 4)), Err(BAD_PICTURE));
    }
}
