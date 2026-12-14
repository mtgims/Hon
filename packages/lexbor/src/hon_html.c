// Trial glue: parse a page with lexbor and answer a selector as JSON, the shape NetHost.select
// gives scripts today ([{text, html, attrs}]), so the two parsers can be compared.
#include <lexbor/html/html.h>
#include <lexbor/html/serialize.h>
#include <lexbor/css/css.h>
#include <lexbor/selectors/selectors.h>
#include <lexbor/dom/interfaces/attr.h>
#include <lexbor/html/interfaces/template_element.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#define HON_EXPORT __declspec(dllexport)
#else
#define HON_EXPORT __attribute__((visibility("default")))
#endif

typedef struct {
  char *data;
  size_t len, cap;
  int failed;
} buf_t;

static void put(buf_t *b, const void *d, size_t n) {
  if (b->failed) return;
  if (b->len + n > b->cap) {
    size_t cap = b->cap ? b->cap : 4096;
    while (cap < b->len + n) cap *= 2;
    char *p = realloc(b->data, cap);
    if (!p) { b->failed = 1; return; }
    b->data = p;
    b->cap = cap;
  }
  memcpy(b->data + b->len, d, n);
  b->len += n;
}

static void put_c(buf_t *b, char c) { put(b, &c, 1); }

static void put_json(buf_t *b, const lxb_char_t *s, size_t n) {
  static const char hex[] = "0123456789abcdef";
  put_c(b, '"');
  size_t run = 0;
  for (size_t i = 0; i < n; i++) {
    unsigned char c = s[i];
    if (c >= 0x20 && c != '"' && c != '\\') continue;
    put(b, s + run, i - run);
    run = i + 1;
    if (c == '"') put(b, "\\\"", 2);
    else if (c == '\\') put(b, "\\\\", 2);
    else if (c == '\n') put(b, "\\n", 2);
    else if (c == '\r') put(b, "\\r", 2);
    else if (c == '\t') put(b, "\\t", 2);
    else { char e[6] = {'\\', 'u', '0', '0', hex[c >> 4], hex[c & 15]}; put(b, e, 6); }
  }
  put(b, s + run, n - run);
  put_c(b, '"');
}

typedef struct {
  buf_t *out;
  lxb_dom_document_t *doc;
  size_t count;
} found_t;

static lxb_status_t found(lxb_dom_node_t *node, lxb_css_selector_specificity_t spec, void *ctx) {
  found_t *f = ctx;
  buf_t *b = f->out;
  if (f->count++) put_c(b, ',');
  put(b, "{\"text\":", 8);
  size_t len = 0;
  lxb_char_t *text = lxb_dom_node_text_content(node, &len);
  put_json(b, text ? text : (const lxb_char_t *)"", text ? len : 0);
  if (text) lxb_dom_document_destroy_text(f->doc, text);
  put(b, ",\"html\":", 8);
  lexbor_str_t html = {0};
  lxb_html_serialize_tree_str(node, &html);
  put_json(b, html.data ? html.data : (const lxb_char_t *)"", html.length);
  if (html.data) lexbor_str_destroy(&html, f->doc->text, false);
  put(b, ",\"attrs\":{", 10);
  int first = 1;
  if (node->type == LXB_DOM_NODE_TYPE_ELEMENT) {
    for (lxb_dom_attr_t *a = lxb_dom_element_first_attribute(lxb_dom_interface_element(node)); a; a = a->next) {
      size_t nl = 0, vl = 0;
      const lxb_char_t *name = lxb_dom_attr_qualified_name(a, &nl);
      const lxb_char_t *value = lxb_dom_attr_value(a, &vl);
      if (!first) put_c(b, ',');
      first = 0;
      put_json(b, name, nl);
      put_c(b, ':');
      put_json(b, value ? value : (const lxb_char_t *)"", value ? vl : 0);
    }
  }
  put(b, "}}", 2);
  return b->failed ? LXB_STATUS_ERROR_MEMORY_ALLOCATION : LXB_STATUS_OK;
}

// Template contents become the template's children again, as the Dart parser gave them, so
// selectors and text reach them. Iterative: pages can nest deeply.
static void open_templates(lxb_dom_node_t *root) {
  lxb_dom_node_t *n = root;
  while (n) {
    if (n->type == LXB_DOM_NODE_TYPE_ELEMENT && n->local_name == LXB_TAG_TEMPLATE && n->ns == LXB_NS_HTML) {
      lxb_html_template_element_t *t = lxb_html_interface_template(n);
      lxb_dom_node_t *c;
      while (t->content && (c = lxb_dom_interface_node(t->content)->first_child)) {
        lxb_dom_node_remove_wo_events(c);
        lxb_dom_node_insert_child_wo_events(n, c);
      }
    }
    if (n->first_child) { n = n->first_child; continue; }
    while (n && n != root && !n->next) n = n->parent;
    if (!n || n == root) break;
    n = n->next;
  }
}

HON_EXPORT void *hon_html_parse(const unsigned char *data, size_t len) {
  lxb_html_document_t *doc = lxb_html_document_create();
  if (!doc) return NULL;
  // As a browser running scripts: <noscript> holds text, like the Dart parser gave it.
  lxb_html_document_scripting_set(doc, true);
  if (lxb_html_document_parse(doc, data, len) != LXB_STATUS_OK) {
    lxb_html_document_destroy(doc);
    return NULL;
  }
  open_templates(lxb_dom_interface_node(doc));
  return doc;
}

HON_EXPORT void hon_html_free(void *doc) { lxb_html_document_destroy(doc); }

// 0: *out holds a JSON array (free it with hon_html_free_buf). 1: bad selector. 2: out of memory.
HON_EXPORT int hon_html_select(void *doc, const char *selector, size_t selector_len, char **out, size_t *out_len) {
  *out = NULL;
  *out_len = 0;
  lxb_css_parser_t *parser = lxb_css_parser_create();
  lxb_selectors_t *sel = lxb_selectors_create();
  int rc = 2;
  if (!parser || !sel || lxb_css_parser_init(parser, NULL) != LXB_STATUS_OK || lxb_selectors_init(sel) != LXB_STATUS_OK)
    goto done;
  lxb_selectors_opt_set(sel, LXB_SELECTORS_OPT_MATCH_FIRST);
  lxb_css_selector_list_t *list = lxb_css_selectors_parse(parser, (const lxb_char_t *)selector, selector_len);
  if (!list || parser->status != LXB_STATUS_OK) {
    rc = 1;
    goto done;
  }
  buf_t b = {0};
  found_t f = {&b, lxb_dom_interface_document(doc), 0};
  put_c(&b, '[');
  lxb_status_t st = lxb_selectors_find(sel, lxb_dom_interface_node(doc), list, found, &f);
  put_c(&b, ']');
  lxb_css_selector_list_destroy_memory(list);
  if (st != LXB_STATUS_OK || b.failed) {
    free(b.data);
    goto done;
  }
  *out = b.data;
  *out_len = b.len;
  rc = 0;
done:
  if (sel) lxb_selectors_destroy(sel, true);
  if (parser) lxb_css_parser_destroy(parser, true);
  return rc;
}

HON_EXPORT void hon_html_free_buf(char *buf) { free(buf); }
