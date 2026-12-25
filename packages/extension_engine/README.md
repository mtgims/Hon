# extension_engine

Runs JavaScript extensions in a sandbox ([qjs](../qjs), QuickJS-ng) and gives them a small
host API for the web. Each app defines what an extension must provide, such as Hon's
galleries or Shu's audiobooks. This package covers everything underneath that: loading,
limits, the network, pages and errors.

```dart
final cache = ExtensionCache();                     // one per app
final storage = FileStorage(dir);                   // one per app; flush() before quitting
final manifest = await Extension.readManifest(code);  // checks it; do this at install
final ext = Extension(
  code: code, manifest: manifest, cache: cache, storage: storage,
  settings: userSettings,         // never holds password settings
  secrets: fromKeyring,           // password settings, by key
  cookies: savedJar,              // what onCookies last gave
  onCookies: (jar) => saveToKeyring(jar),
  agents: savedAgents,            // what onAgents last gave
  onAgents: (agents) => saveToKeyring(agents),
  onBrowserCheck: (url, cookies) => showInWebView(url),  // optional; see Browser checks below
  onBrowserRun: (run) => evaluateInHiddenWebView(run),   // optional; see Browser pages below
);
final page = await ext.call('search', [query, cursor]);
ext.stop();            // interrupt now
await ext.dispose();
```

Signing in, from the app's side:
- `ext.hosts`, `ext.reach` (`hosts` plus `fetchHosts`), `ext.secretKeys`, `ext.loginCookies` and `ext.loginSecrets` come from the manifest.
- `ext.addCookies(url, cookies)` stores what a web-page sign-in (or the user pasting their
  cookies) produced, each as `{name, value, domain?, path?, secure?, expires?}`.
- `ext.signedIn` is true once every `login.cookies` cookie is set for one of `hosts`, or
  every `login.secrets` password setting is filled in.
- `ext.clearCookies()` signs out.
- Changing `settings`, `secrets` or the cookies restarts the engine.

The cookie jar holds sign-ins, so keep what `onCookies` gives with the other credentials (the
OS keyring), not in settings or exports.

Requests go through Dart's `HttpClient` unless `NetConfig.platform` gives another `Transport`
(Hon gives Cronet on Android). It must be a top-level function: each extension's isolate calls
it to make its own. It carries HTTPS only, and only without `proxy` or `trustedCertificates`;
redirects, cookies and secrets stay with the engine, which checks every hop.

With many extensions, `SharedTransport.start(make)` runs one transport on an isolate of its own
and its `factory` goes in `NetConfig.platform`: every extension then shares one engine, its
threads and its connection pool. It closes the transport when no extension has used it for a
while and makes it again on the next request.

Browser checks, from the app's side: `onBrowserCheck(url, cookies)` shows the check page in a
real browser (a web view) and returns `(cookies: [...], userAgent: '...')` once it is passed
(any of `cookies` is set; Cloudflare's or DDoS-Guard's when it is empty), or null. Throwing a `StateError` fails the request with its message, for example when the user
turned checks off. `ext.agents` and `onAgents` are the User-Agents of passed checks by host,
which the cookies depend on; `ext.agentFor(uri)` is the one the app should send when it loads
images from that site itself, and `ext.setAgent(host, ua)` sets one the user pasted.

Browser pages, from the app's side: `onBrowserRun(run)` opens `run.url` (or `run.html` as if it
came from `run.url`) in a browser page the user doesn't see, evaluates `run.expression` there
until it gives something other than null or undefined, and returns that value's JSON text, or
null once `run.timeout` passes.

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
| `host.settings` | the user's settings, with the defaults filled in. Password settings are placeholders, see below |
| `await host.cache.get(key)` / `await host.cache.set(key, value, seconds)` | an in-memory cache that outlives the engine (until the app quits) |
| `await host.files.read(path, output?)` / `await host.files.list()` | a file a package brings (see **Packages**): text by default, `'json'` parsed, `'bytes'` or another encoding. `noFile` when it isn't there |
| `await host.storage.get(key)` / `.set(key, value)` / `.remove(key)` / `.keys()` | JSON values kept on the device, across restarts (5 MB per extension) |
| `await host.cookies.get(url)` | `{name: value}` of the cookies a request to `url` would send |
| `await host.cookies.set(url, cookie)` | stores `{name, value, domain?, path?, secure?, maxAge? (s), expires? (ms)}` as if `url` had set it |
| `await host.cookies.clear(url?)` | removes the cookies for `url`'s host, or all of them |
| `await host.sleep(ms)` | |
| `await host.crypto.…` | hashes, HMAC, PBKDF2, AES, inflate and encodings; see **Crypto** |
| `await host.browser.run(options)` | a value from a hidden browser page; see **Browser pages** |
| `await host.browser.check(url, { cookies })` | shows the site's own check to the user; see **Browser checks** |
| `host.log(...)` | debug output |
| `throw host.error(code, message)` | an error the app can act on, for example `host.error('login', 'Sign in to see favorites')` |

`host.fetch` only reaches the hosts the manifest lists, and their subdomains: `hosts`, plus
`fetchHosts` for hosts that should never get secrets (a CDN, a public API). Redirects are held
to the same list. The app shows the list to the user.

```js
manifest: {
  hosts: ['example.com'],             // and its subdomains; may receive secrets
  fetchHosts: ['api.example-cdn.net'], // fetched, never sent secrets
}
```

**`fetch` options**
- `method`, `headers`, `query` (an object; arrays repeat the key), `timeout` (ms, default 15000).
- `cookies: false` to leave the cookie jar out.
- `redirect: 'manual'` to get 3xx responses back instead of following them.
- `browserCheck: false` to get a browser check page back as it is; see **Browser checks**.
- One body: `body` (a string, or a `Uint8Array` sent as it is), `json`, `form` (object) or `multipart` (object of strings).

HTTP errors are responses, not exceptions. Failures throw with a `code`:
- `network`, `timeout` or `tooLarge` (bodies are capped at 16 MB);
- `badUrl` (only http and https can be fetched);
- `hostNotListed`: the URL, or a redirect, leads to a host the manifest doesn't list;
- `secretHost`: a secret was headed somewhere other than HTTPS to `hosts`;
- `pageGone`: the app keeps your last 8 pages, so read what you need before fetching more;
- `browserCheck`: the site checks browsers first and the app could not get past it;
- `limit`: the site sent a `Retry-After` of more than 5 minutes; shorter ones are waited out.

`await response.bytes(output?)` gives the body as it came (an array of numbers, or the
encoding `output` names; see **Crypto**), unless a secret had to be hidden from it.

**`select` fields** pick strings out of each match. For example,
`{ title: '.caption', link: 'a@href', tags: ['.tag'] }` gives one object per match:
- a selector returns the trimmed text of the first hit inside the match;
- `@attr` returns an attribute instead of the text (`'a img@src, b img@src'` works too: the same
  attribute after each alternative);
- `[…]` returns every hit;
- `''` returns the match itself.

Without fields, each match comes back as `{ text, html, attrs }`. An answer over the body limit
(16 MB) fails with `tooLarge`: select less, or with fields. So do a page built so oddly that
parsing it would take far longer or far more memory than any real page, and a selector that
runs over 2 s on its page.

Selectors are CSS Selectors Level 4: besides the usual ones, `:has()`, `:is()`, `:where()`,
`:not()` with lists, and `:nth-child(2n+1 of …)`, `:nth-of-type()` and their `last` forms. State
pseudo-classes such as `:checked` and `:disabled` are not supported: use `[selected]`, `[checked]`
or `[disabled]`. Hon before 1.4 had fewer, so an extension that needs them lists `selectors4` in
`manifest.requires`.
Pages are parsed as a browser running scripts would (`<noscript>` holds text), except that a
`<template>`'s contents are selected like any children.

**Crypto**, for sites that sign requests or encrypt what they send. Bytes go in as a string
(UTF-8), `{ hex }`, `{ base64 }` (URL-safe too), `{ latin1 }`, an array of numbers, a
`Uint8Array` or an `ArrayBuffer`, and come out as `'hex'`, `'base64'`, `'base64url'`, `'utf8'`,
`'latin1'`, `'bytes'` (an array of numbers) or `'uint8array'`. Typed arrays cross between the
script and the host as they are, so prefer them for images and other big data:
- `host.crypto.digest('sha256', data, output?)`: md5, sha1, sha224, sha256, sha384, sha512.
- `host.crypto.hmac('sha256', key, data, output?)`.
- `host.crypto.pbkdf2({ password, salt, iterations, length?, algorithm?, output? })`.
- `host.crypto.encrypt({ algorithm, key, iv, data, output? })` and `decrypt(…)`: `aes-cbc`
  (the default), `aes-ecb`, `aes-ctr` or `aes-gcm` (with `aad` and `tag`), PKCS#7 padding or
  `padding: 'none'`. Encrypting gives base64 and decrypting gives text unless `output` says
  otherwise.
- A `passphrase` in place of `key` and `iv` reads and writes OpenSSL's `Salted__` format, which
  is what `CryptoJS.AES.decrypt(text, 'passphrase')` on a site does:
  `host.crypto.decrypt({ passphrase, data: { base64: text } })`.
- `host.crypto.encode(data, output)` converts between encodings; `host.crypto.random(n)`.
- `host.crypto.inflate(data, format?, output?)` undoes deflate: `'zlib'` (the default),
  `'raw'` or `'gzip'`; text out unless `output` says otherwise.

Wrong keys and changed data throw `badCrypto` with what went wrong.

**Browser checks.** When a response is Cloudflare's (or DDoS-Guard's) check page instead of the
site, the app is asked to pass it, usually by showing it to the user in a real browser. It
returns the cookies that browser then held and its User-Agent; the engine stores both, sends
the request again, and from then on sends that User-Agent to that site (unless the script sets
its own), since the clearance cookie only works with it. Checks met by several requests at
once share one pass. An app that can't pass checks, or a check that wasn't passed, fails the
request with `browserCheck`.

A site with a check of its own (a CAPTCHA page that sets a cookie) can ask for it:
`await host.browser.check('https://example.com/challenge', { cookies: ['pass'] })` shows the
page to the user and returns once one of the named cookies is set; that cookie and the
browser's User-Agent are then kept as above. The link must be HTTPS on one of the manifest's
hosts.

**Browser pages.** Some sites hide what a request needs (a signing key) behind code that only
runs in a real browser. `host.browser.run` opens a page the user doesn't see and reads a value
out of it:

```js
const key = await host.browser.run({
  url: 'https://example.com/',            // the page's address; HTTPS on one of the hosts
  html: '<script src="/key.js"></script>', // optional: this page in place of loading url
  expression: 'window.siteKey || null',   // evaluated until it isn't null or undefined
  timeout: 20000,                         // ms, 1000 to 50000; default 20000
});
```

It returns the value (JSON-safe), or null if none came in time. The page shares nothing with
the extension's cookie jar. An app that can't open such pages, such as one on Linux or
Windows, fails the call with `browser`.

**Cookies** that sites set are kept per extension and sent back automatically, including
across redirects (a POST becomes a GET on 301, 302 and 303, as in browsers). They are kept on
the device, so they survive restarts.

### Signing in and secrets

An extension that signs in declares where:

```js
manifest: {
  hosts: ['example.com'],          // and its subdomains
  login: { url: 'https://example.com/login', cookies: ['session_id', 'member_id'] },
  settings: [{ key: 'apiKey', type: 'password', label: 'API key' }],
}
```

- `login.url` is the page the app opens for the user to sign in (optional; it must be HTTPS
  and on one of `hosts`). `login.cookies` names the cookies that hold the sign-in: once they
  are all set, the user counts as signed in. Users can also paste them by hand.
- A site that signs in with a key instead names the password settings that hold it, as
  `login: { secrets: ['apiKey'] }`: the user counts as signed in once they are filled in.
- `type: 'password'` settings are secrets. The app keeps them with the user's other
  credentials, not with the settings.

Your script never sees a secret. `host.settings.apiKey` and `host.cookies.get(url).session_id`
are placeholders such as `__secret_k3v…_0__`. Put them anywhere in a request (URL, query,
header, `json`, `form`, `multipart` or `body`), and the app fills in the real value, but only
over HTTPS to one of `hosts`. Anywhere else, the request fails with `secretHost` before it is
sent. In addition:
- Sign-in cookies only travel over HTTPS.
- A redirect that leaves `hosts` drops the headers that held secrets. If the body held one,
  the redirect fails with `secretHost`.
- A placeholder can go into `host.cookies.set` only as one of the `login.cookies` (for example
  to sign in with a member id and password hash the user entered as password settings).
- Secret values that come back in a response (a page that echoes your search, for instance)
  are replaced by their placeholders. This skips sign-in cookies shorter than 16 characters,
  such as account ids, since pages show those anyway.

A password setting the user left empty is `''`.

**Rate limits** in the manifest allow at most `requests` in any `seconds`, for that host and
its subdomains, and the app enforces them whatever the script does. Add `path`, a regular
expression matched against the URL's path, for a limit that covers only some endpoints: a
request waits for every limit it falls under. At most 4 requests run at once per host.

```js
rateLimits: [
  { host: 'example.com', requests: 2, seconds: 1 },                  // the whole site
  { host: 'example.com', path: '^/api/search', requests: 10, seconds: 60 },
]
```

A site that allows more with an account or key gets two entries: `signedIn: false` holds
only while the user isn't signed in, `signedIn: true` only while they are. Each request is
counted under the sign-in of the moment it's sent.

The app's own requests to the site (page images, covers, downloads) count only against limits
marked `images: true`, and share their window with the extension's requests. Mark one only
where the site documents that its limit covers those too, with a link to where it says so:

```js
  // https://example.com/api-docs#limits: images count too
  { host: 'example.com', requests: 5, seconds: 1, images: true },
```

A limit on a host the manifest doesn't list in `hosts` or `fetchHosts` is ignored. A 429 with
`Retry-After` (seconds or a date, held to 5 minutes) holds back every request to that host,
the extension's and the app's, until then.

```js
  { host: 'example.com', path: '^/api/search', requests: 10, seconds: 60, signedIn: false },
  { host: 'example.com', path: '^/api/search', requests: 20, seconds: 60, signedIn: true },
```

Keep state in `host.cache` or `host.storage`, not in globals: the engine may restart between
calls. `host.storage.set` fails with `storageFull` past the limit.

### Packages

An extension that needs more than its script (a big tag list, a table of ids, its icon as a
file) can come as a package: a zip named `.honx` that holds

```
extension.js     the script, manifest and all
icon.png         optional (or .jpg, .webp); becomes manifest.icon when the script sets none
files/…          anything the script reads with host.files
```

Nothing else may be in it (what a Mac adds is ignored), so later parts of the format can't be
mistaken for files. At most 2000 files and 32 MB unpacked. Make one with
`dart run extension_engine:repo pack my-extension/`, which always gives the same bytes for the
same files, or with any zip tool. Apps install, update and reload a `.honx` wherever they take
a `.js`, and read it with `ExtensionPackage.fromBytes`.

### Types

`types/host.d.ts` describes `host` and the manifest for TypeScript (`"lib": ["ES2023"]`). Bundle
to one plain script, for example `esbuild src/main.ts --bundle --format=iife --target=es2023`.

### Self-tests

```js
var extension = {
  /* … */
  tests: {
    async 'search finds something'() {
      var page = await this.search({ text: 'test' });
      if (!page.items.length) throw new Error('no results');
    },
  },
};
```

The app runs them when the user asks (`ext.selfTest()`, which gives one `SelfTestResult` per
test). A test passes unless it throws. They reach the live site, so keep them few and light.

### Developing

Apps can load an extension from a file, a package's folder (packed again on every change) or a
link and reload it on every save (`watchExtension(source)` gives the file's bytes now and after
each change). Plain HTTP works from this
device and the local network, so a phone can load straight from your computer:
`python3 -m http.server` in your build folder, then `http://192.168.x.y:8000/main.js`.

### Publishing

A repo is a folder you upload anywhere that serves files over HTTPS (GitHub Pages, a raw
GitHub link, any static host). It holds the extensions and an `index.json` listing them. Sign
it, so users only ever run code you published:

```sh
dart run extension_engine:repo keygen ~/repo-key.txt   # once; keep it private, back it up
dart run extension_engine:repo build site/ --key ~/repo-key.txt --name "My extensions"
dart run extension_engine:repo check https://you.github.io/extensions/
```

Run these from this package's folder (`dart pub get` first) until it is published.
`build` reads every `.js` and `.honx` file under the folder, checks its manifest, and writes `index.json`
(with each file's SHA-256, and its manifest's `name`, `description`, `icon` and `languages` so an
app can list the repo before installing) and `index.json.sig`. An OpenSSL Ed25519 key works too
(`openssl genpkey -algorithm ed25519`).

Users add the repo's link and see the key's fingerprint. The app pins the key from then on: an
index signed by another key, or no longer signed, is refused. That keeps whoever controls the
host from swapping your code. To change keys, sign one index with the old key that lists both
in `keys`; once users have it, sign with the new one. Raise `manifest.version` to ship an
update. Unsigned repos work too, and the app says what that means.

`Repo.signer` names the key that signed the index. An app should record the keys an extension
came with and take its updates only from an index one of them signs, whichever repo serves it
(Hon does): otherwise any repo the user adds could ship a newer version of the same id.

```json
{
  "name": "My extensions",
  "keys": ["<base64 public key>"],
  "extensions": [
    { "id": "example.site", "name": "Example", "version": "1.2.0", "url": "example.js", "sha256": "…" }
  ]
}
```

From the app's side: `RepoClient().fetch(url, pinned: savedKeys)` gives the `Repo`, then
`download(entry)` gives the checked code and manifest. `compareVersions` finds updates, and
`keyFingerprint` shows a key.

#### Themes

Many sites run the same software, and one script can serve them all. A **theme** is that
script, kept once; each site is a small config. Put the theme in `themes/<id>.js` beside the
repo's files, defining

```js
var theme = {
  manifest: { id: 'madara', name: 'Madara', version: '1.4.0',
    // what a user's own site may set besides id, name, version, site and languages:
    fields: [{ key: 'path', type: 'text', label: 'Series folder', default: 'manga' }] },  // text, select, toggle or number
  extension(config) { return { manifest: { id: config.id, name: config.name, version: config.version, … }, … }; },
};
```

and its sites in `themes/<id>.sites.json`, a list of configs, each with `file`, `id`, `name`,
`version`, `site` and `languages`. `build` writes a whole `.js` for each site (for apps that
don't know themes), lists the theme in the index's `themes`, and marks each site's entry with
`theme` and its `config`. An app that knows themes downloads the theme once and runs a site as
the theme's code followed by `var extension = theme.extension(<config>);`, which must give the
config's `id` and `version`. Users can add sites of their own on a theme the same way.

`RepoEntry.theme` and `.config`, `Repo.themes`, `RepoClient.downloadTheme` and
`Extension.readThemedManifest(themeCode, config)` cover it from the app's side.

