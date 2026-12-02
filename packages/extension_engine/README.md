# extension_engine

Runs JavaScript extensions in a sandbox ([qjs](../qjs), QuickJS-ng) and gives them a small
host API for the web. Each app defines what an extension must provide, such as Hon's
galleries or Shu's audiobooks. This package covers everything underneath that: loading,
limits, the network, pages and errors.

```dart
final cache = ExtensionCache();                     // one per app
final manifest = await Extension.readManifest(code);  // checks it; do this at install
final ext = Extension(code: code, manifest: manifest, cache: cache, settings: userSettings);
final page = await ext.call('search', [query, cursor]);
ext.stop();            // interrupt now
await ext.dispose();
```

The engine starts on the first call and shuts down after two idle minutes. A call fails with
`ExtensionException`, whose `code` is one of:
- `script`, `timeout` (a call runs at most 60 s, and JS may run 2 s without yielding),
  `stopped`, `outOfMemory` (the heap limit is 64 MB) or `load`;
- whatever code the extension threw (see `host.error`).

## For extension authors

An extension is one JavaScript file (modern JS, ES2023; no DOM, no Node, no `fetch`) that sets
a global `extension`:

```js
var extension = {
  manifest: {
    id: 'example.site',          // lowercase, stable
    name: 'Example',
    version: '1.0.0',
    settings: [{ key: 'lang', type: 'text', default: 'en' }],
    rateLimits: [{ host: 'example.com', requests: 1, seconds: 2 }],  // the site's documented limits
  },
  async search(query, cursor) { /* the app's protocol says what to return */ },
};
```

Everything outside the script goes through `host`:

| call | returns |
|---|---|
| `await host.fetch(url, options?)` | a response: `status`, `ok`, `url` (after redirects), `headers`. Its page stays in the app until you ask for it |
| `await response.text()` / `await response.json()` | the body |
| `await host.select(response, selector, fields?)` | elements of the page. The app parses it, so the text never enters JS. `response.select(selector, fields?)` does the same. An HTML string works in place of the response |
| `host.settings` | the user's settings, with the defaults filled in |
| `await host.cache.get(key)` / `await host.cache.set(key, value, seconds)` | an in-memory cache that outlives the engine (until the app quits) |
| `await host.sleep(ms)` | |
| `host.log(...)` | debug output |
| `throw host.error(code, message)` | an error the app can act on, for example `host.error('login', 'Sign in to see favorites')` |

**`fetch` options**
- `method`, `headers`, `query` (an object; arrays repeat the key), `timeout` (ms, default 15000).
- `cookies: false` to leave the cookie jar out.
- `redirect: 'manual'` to get 3xx responses back instead of following them.
- One body: `body` (string), `json`, `form` (object) or `multipart` (object of strings).

HTTP errors are responses, not exceptions. Failures throw with a `code`:
- `network`, `timeout` or `tooLarge` (bodies are capped at 16 MB);
- `badUrl` (only http and https can be fetched);
- `pageGone`: the app keeps your last 8 pages, so read what you need before fetching more.

**`select` fields** pick strings out of each match. For example,
`{ title: '.caption', link: 'a@href', tags: ['.tag'] }` gives one object per match:
- a selector returns the trimmed text of the first hit inside the match;
- `@attr` returns an attribute instead of the text;
- `[…]` returns every hit;
- `''` returns the match itself.

Without fields, each match comes back as `{ text, html, attrs }`.

**Cookies** that sites set are kept per extension and sent back automatically, including
across redirects. For now they last until the app quits.

**Rate limits** in the manifest apply to that host and its subdomains, and the app enforces
them whatever the script does. At most 4 requests run at once per host.

Keep state in `host.cache`, not in globals: the engine may restart between calls.
