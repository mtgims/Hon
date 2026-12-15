// The hon_html C API: pages parsed with html5ever, selected from with Servo's selectors (both
// through scraper), answers written as JSON for the script engine to read in place.
use html5ever::driver::ParseOpts;
use html5ever::interface::{Attribute, ElementFlags, NodeOrText, QualName, QuirksMode, TreeSink};
use html5ever::serialize::{SerializeOpts, TraversalScope, serialize};
use html5ever::tendril::{StrTendril, TendrilSink};
use scraper::{ElementRef, Html, HtmlTreeSink, Selector};
use std::borrow::Cow;
use std::cell::Cell;
use std::collections::HashMap;
use std::panic::{AssertUnwindSafe, catch_unwind, resume_unwind};
use std::time::{Duration, Instant};

const HON_OK: i32 = 0;
const HON_BAD_SELECTOR: i32 = 1;
const HON_NO_MEMORY: i32 = 2;
const HON_TOO_BIG: i32 = 3;
const HON_BAD_FIELDS: i32 = 4;
const HON_TOO_COMPLEX: i32 = 5;

const KEPT: usize = 256;
const MAX_FIELDS: u32 = 64;

// Some pages take quadratic time or build quadratic trees by the HTML spec's own rules (deep
// nesting, formatting elements reopened over and over). Real pages are far from it: at most 33
// levels deep and 0.06 nodes per byte. A page is given up on once it passes either budget, so one
// can't hold a worker or its memory.
const EXTRA_NODES: usize = 65536;
const MAX_NODES: usize = 1 << 20;
const BASE_TIME: Duration = Duration::from_secs(1);
const TIME_PER_BYTE: Duration = Duration::from_nanos(1000);
const SELECT_TIME: Duration = Duration::from_secs(2);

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

struct OverBudget;

// scraper's sink, checking the budgets as the tree builder works. Its slow loops walk the stack
// through elem_name and same_node, or end in creating an element, so a check there comes soon
// after any of them; going over unwinds out of the parse.
struct Budget {
    inner: HtmlTreeSink,
    nodes: Cell<usize>,
    max_nodes: usize,
    steps: Cell<u32>,
    deadline: Instant,
}

impl Budget {
    fn step(&self) {
        let n = self.steps.get().wrapping_add(1);
        self.steps.set(n);
        if n % 1024 == 0 {
            self.check_time();
        }
    }

    fn check_time(&self) {
        if Instant::now() > self.deadline {
            resume_unwind(Box::new(OverBudget));
        }
    }

    fn node(&self) {
        let n = self.nodes.get() + 1;
        self.nodes.set(n);
        if n > self.max_nodes {
            resume_unwind(Box::new(OverBudget));
        }
        self.check_time();
    }
}

impl TreeSink for Budget {
    type Handle = <HtmlTreeSink as TreeSink>::Handle;
    type Output = Html;
    type ElemName<'a> = <HtmlTreeSink as TreeSink>::ElemName<'a>;

    fn finish(self) -> Html {
        self.inner.finish()
    }
    // Errors are only collected, and nothing reads them.
    fn parse_error(&self, _msg: Cow<'static, str>) {}
    fn get_document(&self) -> Self::Handle {
        self.inner.get_document()
    }
    fn elem_name<'a>(&'a self, target: &'a Self::Handle) -> Self::ElemName<'a> {
        self.step();
        self.inner.elem_name(target)
    }
    fn create_element(&self, name: QualName, attrs: Vec<Attribute>, flags: ElementFlags) -> Self::Handle {
        self.node();
        self.inner.create_element(name, attrs, flags)
    }
    fn create_comment(&self, text: StrTendril) -> Self::Handle {
        self.node();
        self.inner.create_comment(text)
    }
    fn create_pi(&self, target: StrTendril, data: StrTendril) -> Self::Handle {
        self.node();
        self.inner.create_pi(target, data)
    }
    fn append(&self, parent: &Self::Handle, child: NodeOrText<Self::Handle>) {
        self.step();
        self.inner.append(parent, child)
    }
    fn append_based_on_parent_node(&self, element: &Self::Handle, prev: &Self::Handle, child: NodeOrText<Self::Handle>) {
        self.step();
        self.inner.append_based_on_parent_node(element, prev, child)
    }
    fn append_doctype_to_document(&self, name: StrTendril, public_id: StrTendril, system_id: StrTendril) {
        self.inner.append_doctype_to_document(name, public_id, system_id)
    }
    fn mark_script_already_started(&self, node: &Self::Handle) {
        self.inner.mark_script_already_started(node)
    }
    fn pop(&self, node: &Self::Handle) {
        self.inner.pop(node)
    }
    fn get_template_contents(&self, target: &Self::Handle) -> Self::Handle {
        self.inner.get_template_contents(target)
    }
    fn same_node(&self, x: &Self::Handle, y: &Self::Handle) -> bool {
        self.step();
        self.inner.same_node(x, y)
    }
    fn set_quirks_mode(&self, mode: QuirksMode) {
        self.inner.set_quirks_mode(mode)
    }
    fn append_before_sibling(&self, sibling: &Self::Handle, new_node: NodeOrText<Self::Handle>) {
        self.step();
        self.inner.append_before_sibling(sibling, new_node)
    }
    fn add_attrs_if_missing(&self, target: &Self::Handle, attrs: Vec<Attribute>) {
        self.inner.add_attrs_if_missing(target, attrs)
    }
    fn associate_with_form(&self, target: &Self::Handle, form: &Self::Handle, nodes: (&Self::Handle, Option<&Self::Handle>)) {
        self.inner.associate_with_form(target, form, nodes)
    }
    fn remove_from_parent(&self, target: &Self::Handle) {
        self.step();
        self.inner.remove_from_parent(target)
    }
    fn reparent_children(&self, node: &Self::Handle, new_parent: &Self::Handle) {
        self.step();
        self.inner.reparent_children(node, new_parent)
    }
    fn is_mathml_annotation_xml_integration_point(&self, handle: &Self::Handle) -> bool {
        self.inner.is_mathml_annotation_xml_integration_point(handle)
    }
    fn set_current_line(&self, line: u64) {
        self.inner.set_current_line(line)
    }
    fn allow_declarative_shadow_roots(&self, intended_parent: &Self::Handle) -> bool {
        self.inner.allow_declarative_shadow_roots(intended_parent)
    }
    fn attach_declarative_shadow(&self, location: &Self::Handle, template: &Self::Handle, attrs: &[Attribute]) -> bool {
        self.inner.attach_declarative_shadow(location, template, attrs)
    }
    fn maybe_clone_an_option_into_selectedcontent(&self, option: &Self::Handle) {
        self.inner.maybe_clone_an_option_into_selectedcontent(option)
    }
}

// None when the page went over its budget. Panics other than that pass on.
fn parse(text: &str) -> Option<Html> {
    let sink = Budget {
        inner: HtmlTreeSink::new(Html::new_document()),
        nodes: Cell::new(0),
        max_nodes: (text.len() / 4 + EXTRA_NODES).min(MAX_NODES),
        steps: Cell::new(0),
        deadline: Instant::now() + BASE_TIME + TIME_PER_BYTE * text.len() as u32,
    };
    match catch_unwind(AssertUnwindSafe(|| html5ever::parse_document(sink, ParseOpts::default()).one(text))) {
        Ok(html) => Some(html),
        Err(e) if e.is::<OverBudget>() => None,
        Err(e) => resume_unwind(e),
    }
}

// The elements under root, in document order, that match sel, until f says stop. Err when the
// select's time is up.
fn each_match<'a>(
    root: ego_tree::NodeRef<'a, scraper::Node>,
    scope: Option<ElementRef<'a>>,
    sel: &Selector,
    deadline: Instant,
    mut f: impl FnMut(ElementRef<'a>) -> bool,
) -> Result<(), i32> {
    for (n, node) in root.descendants().skip(1).enumerate() {
        if n % 64 == 63 && Instant::now() > deadline {
            return Err(HON_TOO_COMPLEX);
        }
        if let Some(e) = ElementRef::wrap(node) {
            if sel.matches_with_scope(&e, scope) && !f(e) {
                break;
            }
        }
    }
    Ok(())
}

struct Field<'a> {
    name: &'a str,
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
    fn str(&mut self) -> Option<&'a str> {
        let n = self.u32()? as usize;
        if self.p.len() < n {
            return None;
        }
        let (h, t) = self.p.split_at(n);
        self.p = t;
        std::str::from_utf8(h).ok()
    }
    fn field(&mut self) -> Option<Field<'a>> {
        let name = self.str()?;
        let (&flags, t) = self.p.split_first()?;
        self.p = t;
        let sel = self.str()?;
        let attr = if flags & 2 != 0 { Some(self.str()?) } else { None };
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
        // A byte stays free for the 0 the answer ends with.
        if self.data.len() + b.len() >= self.max {
            self.too_big = true;
            return;
        }
        self.data.extend_from_slice(b);
    }

    fn json(&mut self, s: &str) {
        const HEX: &[u8; 16] = b"0123456789abcdef";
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
                _ => self.put(&[b'\\', b'u', b'0', b'0', HEX[(c >> 4) as usize], HEX[(c & 15) as usize]]),
            }
            run = i + 1;
        }
        self.put(&b[run..]);
        self.put(b"\"");
    }

    // Trimmed as Dart's String.trim does: Unicode White_Space and the BOM.
    fn text(&mut self, e: ElementRef) {
        let s: String = e.text().collect();
        self.json(s.trim_matches(|c: char| {
            matches!(c as u32, 9..=13 | 32 | 0x85 | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029 | 0x202F | 0x205F | 0x3000 | 0xFEFF)
        }));
    }

    // As a browser running scripts writes it: <noscript> holds text, not markup to escape.
    fn html(&mut self, e: ElementRef) {
        let mut buf = Vec::new();
        let opts = SerializeOpts { scripting_enabled: true, traversal_scope: TraversalScope::IncludeNode, create_missing_parent: false };
        let _ = serialize(&mut buf, &e, opts);
        self.json(&String::from_utf8_lossy(&buf));
    }

    fn attrs(&mut self, e: ElementRef) {
        self.put(b"{");
        for (i, (name, value)) in e.value().attrs.iter().enumerate() {
            if i > 0 {
                self.put(b",");
            }
            match &name.prefix {
                Some(p) if !p.is_empty() => self.json(&format!("{p}:{}", name.local)),
                _ => self.json(&name.local),
            }
            self.put(b":");
            self.json(value);
        }
        self.put(b"}");
    }

    fn read(&mut self, e: ElementRef, f: &Field) {
        match f.attr {
            None => self.text(e),
            Some(a) => match e.value().attr(a) {
                Some(v) => self.json(v),
                None => self.put(b"null"),
            },
        }
    }
}

fn select(s: &mut Selectors, d: &Doc, selector: &str, fields: Option<&[u8]>, max: usize, bad: &mut usize) -> Result<Vec<u8>, i32> {
    let deadline = Instant::now() + SELECT_TIME;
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
    let mut matches = Vec::new();
    each_match(d.html.tree.root(), None, &main, deadline, |e| {
        matches.push(e);
        true
    })?;
    // Field selectors are compiled only when something matched, as the Dart parser read them.
    let mut lists = Vec::with_capacity(fs.len());
    if !matches.is_empty() {
        for (i, f) in fs.iter().enumerate() {
            if f.sel.is_empty() {
                lists.push(None);
            } else if let Some(l) = s.compile(f.sel) {
                lists.push(Some(l));
            } else {
                *bad = i + 1;
                return Err(HON_BAD_SELECTOR);
            }
        }
    }
    let mut o = Out { data: Vec::new(), max, too_big: false };
    o.put(b"[");
    for (m, &e) in matches.iter().enumerate() {
        if o.too_big {
            break;
        }
        if m > 0 {
            o.put(b",");
        }
        o.put(b"{");
        if fields.is_none() {
            o.put(b"\"text\":");
            o.text(e);
            o.put(b",\"html\":");
            o.html(e);
            o.put(b",\"attrs\":");
            o.attrs(e);
        }
        for (i, f) in fs.iter().enumerate() {
            if i > 0 {
                o.put(b",");
            }
            o.json(f.name);
            o.put(b":");
            match &lists[i] {
                // An empty selector: the match itself.
                None if f.all => {
                    o.put(b"[");
                    o.read(e, f);
                    o.put(b"]");
                }
                None => o.read(e, f),
                Some(l) if f.all => {
                    o.put(b"[");
                    let mut first = true;
                    each_match(*e, Some(e), l, deadline, |hit| {
                        if !first {
                            o.put(b",");
                        }
                        first = false;
                        o.read(hit, f);
                        !o.too_big
                    })?;
                    o.put(b"]");
                }
                Some(l) => {
                    let mut hit = None;
                    each_match(*e, Some(e), l, deadline, |h| {
                        hit = Some(h);
                        false
                    })?;
                    match hit {
                        Some(h) => o.read(h, f),
                        None => o.put(b"null"),
                    }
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

// A panic must not unwind into the caller: it ends the call with `fallback` instead.
fn guard<T>(fallback: T, f: impl FnOnce() -> T) -> T {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or(fallback)
}

unsafe fn bytes<'a>(p: *const u8, len: usize) -> &'a [u8] {
    if len == 0 { &[] } else { unsafe { std::slice::from_raw_parts(p, len) } }
}

/// Parses `len` bytes of UTF-8 (others become U+FFFD) into `*doc`, to free with hon_html_free.
///
/// # Safety
/// `data` points at `len` readable bytes; `doc` is writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hon_html_parse(data: *const u8, len: usize, doc: *mut *mut Doc) -> i32 {
    unsafe { *doc = std::ptr::null_mut() };
    let page = unsafe { bytes(data, len) };
    guard(HON_NO_MEMORY, || match parse(&String::from_utf8_lossy(page)) {
        Some(html) => {
            unsafe { *doc = Box::into_raw(Box::new(Doc { html })) };
            HON_OK
        }
        None => HON_TOO_COMPLEX,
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

/// Selects from `doc`. Without fields (`fields_len` 0), each match as {text, html, attrs}; with
/// them, an object of the named strings per match. Fields come packed, little-endian: a u32
/// count, then per field its name, a flags byte (1: all hits, 2: an attribute), its selector and
/// with flag 2 the attribute, each string a u32 length and UTF-8. On HON_OK, `*out` holds
/// `*out_len` bytes of JSON and a 0 byte; free it with hon_html_free_buf. On HON_BAD_SELECTOR,
/// `*out_len` is 0 for the selector, i + 1 for field i's.
///
/// # Safety
/// `sp` and `doc` are live; the other pointers point at their lengths of readable bytes, `out`
/// and `out_len` are writable.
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
        let (s, d) = unsafe { (&mut *sp, &*doc) };
        let Ok(sel) = std::str::from_utf8(unsafe { bytes(selector, selector_len) }) else {
            return HON_BAD_SELECTOR;
        };
        let fields = if fields_len == 0 { None } else { Some(unsafe { bytes(fields, fields_len) }) };
        let mut bad = 0;
        match select(s, d, sel, fields, max, &mut bad) {
            Ok(v) => {
                let p = unsafe { libc::malloc(v.len() + 1) } as *mut u8;
                if p.is_null() {
                    return HON_NO_MEMORY;
                }
                unsafe {
                    std::ptr::copy_nonoverlapping(v.as_ptr(), p, v.len());
                    *p.add(v.len()) = 0;
                    *out = p;
                    *out_len = v.len();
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
/// `buf` came from hon_html_select, or is null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hon_html_free_buf(buf: *mut u8) {
    unsafe { libc::free(buf as *mut libc::c_void) };
}

#[cfg(test)]
mod tests {
    use super::*;

    // Android gives a thread about 1 MB of stack: deep trees must not need more.
    #[test]
    fn deep_trees_fit_in_a_small_stack() {
        std::thread::Builder::new()
            .stack_size(1 << 20)
            .spawn(|| {
                let mut s = Selectors { kept: HashMap::new() };
                for page in [format!("<body>{}x", "<div>".repeat(10000)), format!("<body>{}x", "<template>".repeat(10000))] {
                    let d = Doc { html: parse(&page).expect("parses") };
                    let mut bad = 0;
                    for sel in ["body", "div:has(div)", ":is(div, template) :is(div, template)"] {
                        let _ = select(&mut s, &d, sel, None, 1 << 30, &mut bad);
                    }
                    drop(d);
                }
            })
            .unwrap()
            .join()
            .expect("no stack overflow");
    }
}
