// Trial: the hon_html C API of packages/lexbor, on html5ever + selectors (through scraper).
use html5ever::serialize::{SerializeOpts, TraversalScope, serialize};
use scraper::{ElementRef, Html, Selector};
use std::collections::HashMap;
use std::panic::{AssertUnwindSafe, catch_unwind};

const HON_OK: i32 = 0;
const HON_BAD_SELECTOR: i32 = 1;
const HON_NO_MEMORY: i32 = 2;
const HON_TOO_BIG: i32 = 3;
const HON_BAD_FIELDS: i32 = 4;
const KEPT: usize = 256;
const MAX_FIELDS: u32 = 64;

pub struct Doc {
    html: Html,
}

pub struct Selectors {
    kept: HashMap<Box<str>, Option<Selector>>,
}

impl Selectors {
    fn compile(&mut self, s: &str) -> Option<Selector> {
        if let Some(k) = self.kept.get(s) {
            return k.clone();
        }
        if self.kept.len() >= KEPT {
            self.kept.clear();
        }
        let sel = Selector::parse(s).ok();
        self.kept.insert(s.into(), sel.clone());
        sel
    }
}

struct Field<'a> {
    name: &'a [u8],
    all: bool,
    sel: &'a str,
    attr: Option<&'a str>,
}

struct Reader<'a> {
    p: &'a [u8],
}

impl<'a> Reader<'a> {
    fn u32(&mut self) -> Option<u32> {
        let (h, t) = self.p.split_first_chunk::<4>()?;
        self.p = t;
        Some(u32::from_le_bytes(*h))
    }
    fn bytes(&mut self) -> Option<&'a [u8]> {
        let n = self.u32()? as usize;
        if self.p.len() < n {
            return None;
        }
        let (h, t) = self.p.split_at(n);
        self.p = t;
        Some(h)
    }
    fn u8(&mut self) -> Option<u8> {
        let (h, t) = self.p.split_first()?;
        self.p = t;
        Some(*h)
    }
    fn field(&mut self) -> Option<Field<'a>> {
        let name = self.bytes()?;
        let flags = self.u8()?;
        let sel = std::str::from_utf8(self.bytes()?).ok()?;
        let attr = if flags & 2 != 0 { Some(std::str::from_utf8(self.bytes()?).ok()?) } else { None };
        Some(Field { name, all: flags & 1 != 0, sel, attr })
    }
}

struct Out {
    data: Vec<u8>,
    max: usize,
    too_big: bool,
}

impl Out {
    fn put(&mut self, b: &[u8]) {
        if self.too_big {
            return;
        }
        if self.data.len() + b.len() >= self.max {
            self.too_big = true;
            return;
        }
        self.data.extend_from_slice(b);
    }
    fn json(&mut self, s: &str) {
        let b = s.as_bytes();
        self.put(b"\"");
        let mut run = 0;
        for (i, &c) in b.iter().enumerate() {
            if c >= 0x20 && c != b'"' && c != b'\\' {
                continue;
            }
            self.put(&b[run..i]);
            match c {
                b'"' => self.put(b"\\\""),
                b'\\' => self.put(b"\\\\"),
                b'\n' => self.put(b"\\n"),
                b'\r' => self.put(b"\\r"),
                b'\t' => self.put(b"\\t"),
                _ => {
                    const HEX: &[u8; 16] = b"0123456789abcdef";
                    self.put(&[b'\\', b'u', b'0', b'0', HEX[(c >> 4) as usize], HEX[(c & 15) as usize]]);
                }
            }
            run = i + 1;
        }
        self.put(&b[run..]);
        self.put(b"\"");
    }
}

// Dart's String.trim set: Unicode White_Space and the BOM.
fn is_space(c: char) -> bool {
    matches!(c as u32, 9..=13 | 32 | 0x85 | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029 | 0x202F | 0x205F | 0x3000 | 0xFEFF)
}

fn put_text(o: &mut Out, e: ElementRef) {
    let mut s = String::new();
    for t in e.text() {
        s.push_str(t);
    }
    o.json(s.trim_matches(is_space));
}

// As a browser running scripts writes it: <noscript> holds text, not markup to escape.
fn outer_html(e: ElementRef) -> String {
    let mut buf = Vec::new();
    let opts = SerializeOpts { scripting_enabled: true, traversal_scope: TraversalScope::IncludeNode, create_missing_parent: false };
    let _ = serialize(&mut buf, &e, opts);
    String::from_utf8(buf).unwrap_or_default()
}

fn put_attrs(o: &mut Out, e: ElementRef) {
    o.put(b"{");
    for (i, (name, value)) in e.value().attrs.iter().enumerate() {
        if i > 0 {
            o.put(b",");
        }
        match &name.prefix {
            Some(p) if !p.is_empty() => o.json(&format!("{}:{}", p, name.local)),
            _ => o.json(&name.local),
        }
        o.put(b":");
        o.json(value);
    }
    o.put(b"}");
}

fn put_read(o: &mut Out, e: ElementRef, f: &Field) {
    match f.attr {
        None => put_text(o, e),
        Some(a) => match e.value().attr(a) {
            Some(v) => o.json(v),
            None => o.put(b"null"),
        },
    }
}

fn select(s: &mut Selectors, d: &Doc, selector: &str, fields: Option<&[u8]>, max: usize, bad: &mut usize) -> Result<Vec<u8>, i32> {
    let main = s.compile(selector).ok_or(HON_BAD_SELECTOR)?;
    let mut fs = Vec::new();
    if let Some(fields) = fields {
        let mut r = Reader { p: fields };
        let n = r.u32().ok_or(HON_BAD_FIELDS)?;
        if n > MAX_FIELDS {
            return Err(HON_BAD_FIELDS);
        }
        for _ in 0..n {
            fs.push(r.field().ok_or(HON_BAD_FIELDS)?);
        }
        if !r.p.is_empty() {
            return Err(HON_BAD_FIELDS);
        }
    }
    let matches: Vec<ElementRef> = d.html.select(&main).collect();
    let mut lists = Vec::with_capacity(fs.len());
    if !matches.is_empty() {
        for (i, f) in fs.iter().enumerate() {
            if f.sel.is_empty() {
                lists.push(None);
            } else {
                match s.compile(f.sel) {
                    Some(l) => lists.push(Some(l)),
                    None => {
                        *bad = i + 1;
                        return Err(HON_BAD_SELECTOR);
                    }
                }
            }
        }
    }
    let mut o = Out { data: Vec::new(), max, too_big: false };
    o.put(b"[");
    for (m, e) in matches.iter().enumerate() {
        if o.too_big {
            break;
        }
        if m > 0 {
            o.put(b",");
        }
        o.put(b"{");
        if fields.is_none() {
            o.put(b"\"text\":");
            put_text(&mut o, *e);
            o.put(b",\"html\":");
            o.json(&outer_html(*e));
            o.put(b",\"attrs\":");
            put_attrs(&mut o, *e);
        } else {
            for (i, f) in fs.iter().enumerate() {
                if i > 0 {
                    o.put(b",");
                }
                o.json(&String::from_utf8_lossy(f.name));
                o.put(b":");
                match &lists[i] {
                    None => {
                        if f.all {
                            o.put(b"[");
                        }
                        put_read(&mut o, *e, f);
                        if f.all {
                            o.put(b"]");
                        }
                    }
                    Some(l) if f.all => {
                        o.put(b"[");
                        for (j, hit) in e.select(l).enumerate() {
                            if j > 0 {
                                o.put(b",");
                            }
                            put_read(&mut o, hit, f);
                        }
                        o.put(b"]");
                    }
                    Some(l) => match e.select(l).next() {
                        Some(hit) => put_read(&mut o, hit, f),
                        None => o.put(b"null"),
                    },
                }
            }
        }
        o.put(b"}");
    }
    o.put(b"]");
    if o.too_big {
        return Err(HON_TOO_BIG);
    }
    Ok(o.data)
}

fn guard<T>(fallback: T, f: impl FnOnce() -> T) -> T {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or(fallback)
}

/// # Safety
/// `data` points at `len` readable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hon_html_parse(data: *const u8, len: usize) -> *mut Doc {
    guard(std::ptr::null_mut(), || {
        let bytes = if len == 0 { &[][..] } else { unsafe { std::slice::from_raw_parts(data, len) } };
        let text = String::from_utf8_lossy(bytes);
        Box::into_raw(Box::new(Doc { html: Html::parse_document(&text) }))
    })
}

/// # Safety
/// `doc` came from hon_html_parse and is freed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hon_html_free(doc: *mut Doc) {
    if !doc.is_null() {
        guard((), || drop(unsafe { Box::from_raw(doc) }));
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn hon_html_selectors_new() -> *mut Selectors {
    guard(std::ptr::null_mut(), || Box::into_raw(Box::new(Selectors { kept: HashMap::new() })))
}

/// # Safety
/// `s` came from hon_html_selectors_new and is freed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hon_html_selectors_free(s: *mut Selectors) {
    if !s.is_null() {
        guard((), || drop(unsafe { Box::from_raw(s) }));
    }
}

/// # Safety
/// Pointers as hon_html.c documents them.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hon_html_select(
    sp: *mut Selectors,
    doc: *const Doc,
    selector: *const u8,
    selector_len: usize,
    fields: *const u8,
    fields_len: usize,
    max: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    unsafe {
        *out = std::ptr::null_mut();
        *out_len = 0;
    }
    if sp.is_null() || doc.is_null() {
        return HON_NO_MEMORY;
    }
    guard(HON_NO_MEMORY, || {
        let s = unsafe { &mut *sp };
        let d = unsafe { &*doc };
        let sel_bytes = if selector_len == 0 { &[][..] } else { unsafe { std::slice::from_raw_parts(selector, selector_len) } };
        let Ok(sel) = std::str::from_utf8(sel_bytes) else { return HON_BAD_SELECTOR };
        let fields = if fields_len == 0 { None } else { Some(unsafe { std::slice::from_raw_parts(fields, fields_len) }) };
        let mut bad = 0;
        match select(s, d, sel, fields, max, &mut bad) {
            Ok(v) => {
                let n = v.len();
                let p = unsafe { libc::malloc(n + 1) } as *mut u8;
                if p.is_null() {
                    return HON_NO_MEMORY;
                }
                unsafe {
                    std::ptr::copy_nonoverlapping(v.as_ptr(), p, n);
                    *p.add(n) = 0;
                    *out = p;
                    *out_len = n;
                }
                HON_OK
            }
            Err(rc) => {
                if rc == HON_BAD_SELECTOR {
                    unsafe { *out_len = bad };
                }
                rc
            }
        }
    })
}

/// # Safety
/// `buf` came from hon_html_select.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hon_html_free_buf(buf: *mut u8) {
    unsafe { libc::free(buf as *mut libc::c_void) };
}
