# Writing a Hon extension

Hon ships with no sites. Each site comes as an extension: one JavaScript file (or a `.honx`
package of it with its icon and data files) that runs on the user's device, in a sandbox, and tells Hon how to search the site, describe its works and fetch
their pages. This is Hon's protocol, **api 1**.

The sandbox and its `host` toolkit (fetching, reading pages, cookies, sign-in, secrets,
storage, rate limits, repos, self-tests) are shared with other apps and documented in
[`packages/extension_engine/README.md`](../packages/extension_engine/README.md). Read that
first. This page covers what Hon asks of an extension.

Types for both: [`packages/extension_engine/types/host.d.ts`](../packages/extension_engine/types/host.d.ts)
and [`types/hon.d.ts`](../types/hon.d.ts). A starting point: [`extension-template/`](../extension-template/).

Hon never filters on an extension's behalf, and an extension should not either. Return what
the site returns. What the user sees is up to the user's own rules.

## Shape

```js
var extension = {
  manifest: {
    id: 'example.site',
    name: 'Example',
    version: '1.0.0',
    api: 1,
    description: 'Galleries from example.com',
    // Square, as a data: link: PNG, JPEG or WebP, at most 64 KB. 256 px looks sharp everywhere.
    // In a package, an icon.png beside the script does the same.
    icon: 'data:image/png;base64,iVBORw0KGgo…',
    // The site's home page, for "Open site". Defaults to the first of `hosts`.
    site: 'https://example.com/',
    // Where problem reports go. A GitHub or GitLab repo gets a filled-in new issue.
    support: 'https://github.com/you/your-extensions',
    languages: ['en', 'ja'],
    // Everything on the site is adult; leave it out for a site with other things too. People who
    // chose to hide adult content don't see it; on other sites Hon goes by each item's tags.
    adult: true,

    // From the engine: settings, rateLimits, hosts, login. See its README.

    // Links Hon opens with this extension. `id` builds the item id from the match.
    links: [{ match: '^https?://(?:www\\.)?example\\.com/g/(\\d+)/([0-9a-f]+)', id: '$1/$2' }],
    // Result orders; the first is the default.
    sorts: [{ key: 'new', label: 'Newest' }, { key: 'top', label: 'Most liked' }],
    // Lists besides search. `login: true` shows a feed only once the user is signed in.
    feeds: [{ key: 'popular', label: 'Popular' }, { key: 'watched', label: 'Watched', login: true }],
    // The site's own search options, which the user sets per search; see Search.
    filters: [{ key: 'minRating', type: 'select', label: 'Minimum rating', default: '0',
                options: [{ value: '0', label: 'Any' }, { value: '4', label: '4 stars' }] }],
    // Headers Hon sends when it loads images from these hosts (and their subdomains).
    images: [{ host: 'cdn.example.com', headers: { Referer: 'https://example.com/' } }],
    // Other extensions with the same items under the same ids (a mirror); see Links.
    alsoOn: ['example.mirror'],
    // What else it can do; see below.
    capabilities: ['favorites', 'editFavorites', 'suggest', 'blacklist'],
  },

  async search(query, cursor) { return { items: [], next: null }; },
  async item(id) { return { id, title: '…' }; },
  async page({ id, chapter, index, attempt, original }) { return 'https://…/1.jpg'; },

  tests: { async 'search finds something'() { /* … */ } },
};
```

`api` is the protocol version the extension was written for. Hon refuses extensions that need
a newer one than it has.

`version` is the extension's own version, a [semantic version](https://semver.org/)
(`1.2.3`, or `1.2.3-beta.1` before a release); Hon refuses anything else. Hon offers an update
when a repo has a higher one, in SemVer order, so raise it with every change you publish:

- **Patch** (`1.2.3` → `1.2.4`): a fix, such as following a change on the site.
- **Minor** (`1.2.3` → `1.3.0`): something new that leaves what users have working: a filter,
  a feed, a setting, sign-in.
- **Major** (`1.2.3` → `2.0.0`): something users had stops working as before: item ids change
  (their library and history lose track), a setting or filter is removed or means something
  else, or the extension now needs a newer `api`. Hon asks before installing one, even when
  updates install by themselves.

Hon keeps the version before the last update, so a user can go back to it; the one they left isn't
offered again, only a higher one. `host.storage` isn't rolled back, so older code may find what
newer code wrote there.

## Items

Everything Hon shows is an item:

```js
{
  id: '123/abc',                // stable; Hon stores it and passes it back
  title: 'Title',
  altTitle: 'Original title',
  // Every other name the site lists, each a string or { title, lang }; Hon searches other
  // sources with them to find the same title there.
  altTitles: [{ title: '나 혼자만 레벨업', lang: 'ko' }, { title: 'Solo Leveling', lang: 'en' }],
  thumb: 'https://…',           // or { url, headers }; small, for lists
  // The same picture larger, if the site has one; Hon loads it only where the cover is large (Hon 1.5).
  cover: 'https://…',
  url: 'https://example.com/g/123/abc/',   // the item's page on the site
  kind: 'gallery',              // 'gallery' (default), 'series' or 'image'
  pages: 24,
  tags: ['artist:someone', 'language:english', 'tag:color'],
  category: 'Manga',
  uploader: 'name',
  rating: 4.5,                  // 0 to 5
  favorites: 120,               // how many people favorited it
  posted: 1700000000000,        // ms since 1970, or an ISO 8601 string
  description: '…',
  favorite: true,               // in the signed-in user's favorites
  blacklisted: false,           // hidden by the user's own blacklist on the site
  chapters: [{ id: 'c1', title: 'Chapter 1', number: 1, posted: …, pages: 20, language: 'en', groups: ['Some Scans'] }],
}
```

Only `id` and `title` are required. Search results may be brief. `item(id)` gives everything.

**Tags** are `namespace:name` strings. Use the site's own namespaces. A tag without one is
`tag:name`. Hon treats some namespaces specially: `language` (shown on covers, and
`translated` / `rewrite` are not languages), `artist`, `group`, `parody`, `character` and
`category`. Users write blacklist rules and searches against whatever namespaces you use, so
keep them stable.

**How a title reads:** give its kind when the site does, as `category` (`'Manhwa'`) or a
`type:` or `format:` tag (`type:manhua`, `format:long strip`). Hon opens titles whose kind has a
word from Settings › Reader › Read as manhwa (manhwa, manhua, webtoon, webcomic, long strip) in
the user's mode for those, continuous scroll unless they changed it. A site whose titles are all
strips can say so with `format:webtoon`. Otherwise a tall first page (strips) also opens that
way. Any other title whose kind has a word from Read as manga (manga, doujinshi) opens right to
left, unless they changed Reading mode for manga: a site that calls its left-to-right comics
manga turns them the wrong way.

`blacklisted` reports the user's own account blacklist on the site. Hon shows it, and hides
or blurs it only if the user chose that (Settings › Blacklist behavior).

**Series** (`kind: 'series'`) have `chapters`, and pages belong to a chapter:

- `item(id)` returns the series with every chapter, **in reading order** (first chapter first),
  even when the site lists them newest first. Search results can leave `chapters` out.
- A chapter's `id` is stable and unique within its series; `title` can be empty (Hon shows
  "Chapter 4" from `number`, or the position). Give `number` when the site has one: Hon sorts
  by it and names download folders with it. Decimals like `12.5` are fine.
- When a site lists the same chapter in several languages or from several groups, give each
  one's `language` (a code like `en`, `pt-br`) and `groups` (scanlators) instead of putting them
  in `title`: Hon shows them under the title, and people filter a series' chapters by them.
- Hon asks for a chapter's pages with `page({ id, chapter, index })` and `pages({ id, chapter })`,
  where `id` is the series and `chapter` the chapter's id. Give each chapter's `pages`, or
  implement `pages()` so Hon can count them.
- Hon keeps reading progress per chapter, offers the next chapter at the end of each one, and
  downloads a series as a folder with one folder or CBZ per chapter. Downloading a series again
  fetches only the chapters that aren't saved yet.
- **Long chapter lists** (Hon 1.4): when a site lists chapters in pages, `item(id)` can give
  only the newest ones with `moreChapters` set to a cursor. Hon shows the series at once, then
  asks `chapters({ id, cursor })` → `{ chapters, next }` for older ones until `next` is missing,
  and a check for new chapters asks only `item`. Older Hon ignores `moreChapters`, so give
  everything there unless the extension `requires: ['chapterPages']`.

## Updated titles

Checking a library for new chapters asks `item` for every followed series of the site. With
`updates({ since }, cursor)` → `{ items: [{ id, updated }], next }` (Hon 1.4), Hon first reads
the site's list of titles updated lately, newest first, and asks `item` only for the ones it
lists, or for every one checked before the list's end. `updated` is the newest chapter's date (ms
or ISO 8601). `since` is the oldest check Hon needs to cover; Hon stops reading by itself once
the dates pass it, after at most 10 pages. A list without dates still helps when it ends.

A site's "latest updates" listing is usually exactly this. A title edited lately can appear early
with an old date; Hon allows for a few.

## Search

`search(query, cursor)` returns a page of items:

```js
// query
{ text: 'free text', include: ['artist:x'], exclude: ['tag:y'], sort: 'new', feed: '', minPages: 0, maxPages: 0,
  filters: { minRating: '4' } }
// result
{ items: [Item], next: 'anything', total: 1234 }
```

- `sort` and `feed` are keys from the manifest, or `''` for the default. `feed` is `''` for a
  plain search.
- Do what the site can. Hon filters the page range itself afterwards, so a site without one
  loses nothing.
- `next` is any JSON value, for example a page number or a link. Hon passes it back as
  `cursor` for the next page. Leave it out or `null` on the last page. `total` is optional.
- The user may have set text that Hon appends to every search on this site. It arrives as
  part of `query.text`.
- `filters` are options the site's search has beyond tags, sort and pages: a minimum rating,
  which categories to show, whether to include removed works. Hon shows them in its search
  builder and saves them with each search, so one tab can ask for 4 stars and Manga only while
  another asks for everything. The user can also change the defaults for new searches. Each
  filter has a `key`, a `type` (`toggle`, `select`, `multiselect`, `number` or `text`), a
  `label`, an optional `help`, `options` (`[{ value, label }]`, for select and multiselect) and
  the `default` that matches what the site does on its own. `query.filters` always holds every
  key: the search's value, else the user's default, else yours. Values that don't fit the type
  or the options are replaced by the default, so an extension never sees one.
- Prefer filters to `settings` for anything that changes what a search returns. Settings are for
  how the extension works (servers, quality, warnings).

## Pages

Implement one of these:
- `page({ id, chapter, index, attempt, original })`: one page's image. `index` starts at 0.
  `attempt` counts retries: on 1 or more, try another server if the site has one. `original`
  asks for the full-size file when the site offers one.
- `pages({ id, chapter })`: every page at once, as an array, when the site gives the list in
  one go. Hon calls it once per work and keeps the result. Where an address or its headers hold
  only for a moment (a signature with the time in it), put `{ later: … }` in the page's place:
  Hon calls `page({ …, later })` right before each download (needs `sealedPages`).

An image is a URL string, or `{ url, headers, xor, scramble }`. Hon downloads images itself (not through the
script), adding `headers`, the manifest's `images` headers, and the extension's cookies for
that host (sign-in cookies only over HTTPS).

### Scrambled pages

Some sites hide their pages. Hon puts them back together itself, away from the screen's thread;
the picture never goes through the script. In this order:
- `seal: { aes128gcm: key }`: the file is encrypted as RFC 8188 says, with this key (hex or bytes).
- `tail`: the file ends with what it takes to read it. Hon calls `tail({ bytes, length, url, scramble })`
  with that many of its last bytes (at most 65,536) and the file's length, and it returns
  `{ length, xor, scramble }`: how long the picture is, and the two below. All three are optional.
- `xor`: the bytes of the file are XORed with this key, repeated. A hex string (`'a53c'`) or an
  array of bytes.
- `scramble`: the picture is cut into pieces and shuffled. Put whatever the extension needs to
  undo it here (a seed, a grid size, the page id); Hon calls `unscramble` with it once it has
  the picture, after undoing any `xor`:

```js
unscramble({ scramble, width, height, url }) {
  // width × height: the downloaded picture. Return where each piece goes, in order:
  // [sourceX, sourceY, width, height, destinationX, destinationY].
  var w = width / 2;
  return { pieces: [[w, 0, w, height, 0, 0], [0, 0, w, height, w, 0]] };
  // `width` and `height` in the answer set the page's size when it differs (trimmed padding).
}
```

Pieces are copied as they are (no scaling or turning); later pieces cover earlier ones. A seventh
number mirrors one: 1 left to right, 2 top to bottom, 3 both. A WebP page shows as fast as any
other, since Hon puts it together while decoding it, and is saved as WebP; PNG pages stay PNG and
the rest become high-quality JPEG, which takes longer. Give `width` and `height` with the image
when the site says them: Hon can't read an encrypted page's size from the start of its file.
`seal`, `tail` and mirrored pieces need `sealedPages` in `requires`. `unscramble` can use
`host.crypto` for the seeds and hashes these schemes rely on.

## Links

When the user pastes a link, Hon matches it against every extension's `links` and builds the
id without starting any script: `$1`, `$2`… are the regex groups. It then opens the item
through `item(id)`.

When the same work lives on two sites under the same id (a site and its mirror, or a public
and a members-only version), list the other extension's id in `alsoOn`, in both. When this
extension throws `notFound` for a work, while opening it or one of its pages, Hon offers
**Open in <other>** if that extension is installed, and the card menu always does.

## Capabilities

List them in `manifest.capabilities`. Each one asks for methods:

| capability | methods |
|---|---|
| `favorites` | `favorites({ text, folder }, cursor)` → a page like search. Needs a signed-in user |
| `favoriteFolders` | `favoriteFolders()` → `[{ id, name, count? }]`; `folder` above is one of these ids, or `''` for all |
| `editFavorites` | `setFavorite({ id, on, folder })`. `folder` is `''` when the user didn't pick one |
| `suggest` | `suggest(text)` → `[{ tag: 'ns:name', count? }]` while the user types a tag |
| `blacklist` | `blacklist()` → `['ns:name']`: the user's blacklist on the site, which they can import as their own rules |

Planned, not in api 1 yet: ratings, comments, archive downloads and reading-progress sync.

Hon ignores capability names it doesn't know (older Hon refused them), so an extension can name
newer ones and still run on older Hon. What it can't run without goes in `manifest.requires`:
`updates`, `chapterPages`, `uint8array`, `themes`, `selectors4` (selectors such as `:has()`,
see the engine README), `imageLimits` (rate limits marked `images`, which older Hon doesn't
apply to page images), `sealedPages` (encrypted pages, `tail`, `later` and mirrored pieces) or `plainBrowser` (web pages
that don't say they're inside an app). A Hon without one of them won't install it
and says to update Hon. Most extensions need none: Hon finds `updates` by the method, and older
Hon just doesn't call it.

## Themes

Sites that run the same software can share one script: see **Themes** in the engine README. A
theme's `extension(config)` builds a site from its config. Users add sites of their own on a
theme (Extensions › Add › Add a site…) and can change a site's address and the theme's
fields on its page, so read everything site-specific from `config`, never from constants.

## Signing in

Declare `hosts` and `login` (see the engine README). Hon opens `login.url` in the system's
own web view: inside the app on Android, iOS and macOS, in a window of its own on Linux
(WebKitGTK) and Windows (WebView2) (with its own User-Agent: Cloudflare
keeps re-checking a browser whose User-Agent doesn't match it), and closes it once every `login.cookies` cookie is set; it keeps every cookie the page set for
`hosts`, not only those. Where the web engine is missing (WebKitGTK isn't installed), and
always as an alternative, the user pastes the cookies.
Hon counts the user as signed in once every `login.cookies` cookie is set. A Cloudflare
clearance cookie from that page rarely helps your own requests, since Cloudflare ties it to the
browser that earned it; don't rely on it. Web views don't
report expiry, so these cookies are kept a year unless the site replaces them.

## Browser checks

When a request meets Cloudflare's (or DDoS-Guard's) "checking your browser" page, Hon shows
that page to the user in the same web view as sign-in, keeps the clearance cookie it
leaves and that browser's User-Agent (the cookie only works with it), and sends the request
again. Requests to that site, and Hon's own image downloads from it, then go as that browser.
Several requests that meet the check at once share one page. Nothing to write for it; to skip
it for one request, `host.fetch(url, { browserCheck: false })` returns the check page as a
response. Without a web engine, or with the check turned off in Settings, the request fails with the code
`browserCheck`, and the extension's page lets the user paste the cookie and User-Agent from
their own browser.

`browserCheck: true` in the manifest shows that section on the extension's page from the start,
for sites that always check.

A site with a check of its own (a CAPTCHA page of its own that sets a cookie) is passed the
same way, when the extension asks: `await host.browser.check(url, { cookies: ['name'] })`
shows that page and returns once one of the named cookies is set. Like Cloudflare's, it is tried
out of sight first. Where only a person's tap passes it, add `person: true`: Hon then goes
straight to asking the user. Never tap for them.

A site that refuses pages inside an app (Cloudflare's "you have been blocked" in Hon, while the
device's browser opens it) needs `plainBrowser: true` in the manifest, and `plainBrowser` in
`requires`: the extension's web pages then leave the marks of an app's web view out of their
User-Agent on Android. Only for a site that needs it.

## Pages the user doesn't see

Some sites hide what a request needs, such as a signing key, in code that only runs in a
browser. `await host.browser.run({ url, html?, expression, timeout? })` opens `url` (or `html`
as if it came from `url`) where the user doesn't see it, evaluates `expression` until it gives
something other than null, and returns that value. A value over 16 MB as JSON, as much as a
request may bring, fails with the code `browser`. Every platform has such pages. On Linux,
Windows and Android each one starts with the extension's own cookies for `url` (a passed
browser check, say) and skips images; Linux and Windows also skip media and fonts. On
Android, a page given one of the extension's sign-in cookies opens in a cookie store of the
extension's own, so no other extension's page sees them; other pages share one store, as on
WebView versions without profiles. On Apple devices it shares the app's web view cookies. Where the web engine is missing the call
fails with the code `browser` and a message that says what to install. See the engine
README for the details.

A site that signs in with an API key instead: declare a password setting for it and
`login: { secrets: ['apiKey'] }`. The user counts as signed in once it is filled in, and
the extension's page tells them where to enter it. When a call needs an account, `throw host.error('login', 'Sign in to see favorites')`.
Hon then offers to sign in.

## Errors

Throw `host.error(code, message)`. The message is shown to the user, so write it for them.
Codes Hon acts on:
- `login`: needs a signed-in account (or a better one);
- `notFound`: the item is gone;
- `limit`: the site's rate or quota limit; say when it resets if you know.

Anything else is shown as is.

## Checkup

Hon checks every extension the same way (Settings › Extensions › ⋯ › Check all, or Check on an
extension's page): the first two pages of the plain listing, each feed, covers, a search for a
listed title, its title page with chapters in reading order, its link read back, the first and
last page of its first chapter decoded on this device, tag suggestions, the first page of
`updates` (dated, newest first), a search with each filter set, then the extension's own
`tests`. A list that gives one name to most of its titles fails, and so do titles that open
under another name than the one listed: some sites show that to visitors they take for bots. Each step is timed. A browser check that wasn't
passed counts as blocked, not failed, and so does a site that refuses the network Hon is on
(Cloudflare's "you have been blocked", common with VPNs) or asks to slow down (`host.error('limit', …)`,
or a 429 for an image); the checkup ends there. With `support` set, a failed checkup offers to report it
there with the results attached; no cookies or keys go into a report.

So keep the plain listing (an empty `SearchQuery`) and the first chapter cheap and stable, and
put what only your site does in `tests`.

## Manners

- Respect the site: put its documented limits in `rateLimits` (per endpoint with `path` when
  the site documents them that way; `images: true` when its limit covers the page images Hon
  fetches too, with a link to where it says so), cache what you reuse
  (`host.cache`), and ask for no more than the call needs.
- A site's `Retry-After` is kept for you: `host.fetch` waits up to 5 minutes for it, and fails with
  `limit` at once when the site asks for longer.
- Prefer the site's API to its pages, and `host.select` to regexes over big pages.
- Calls time out after 60 s, and scripts may run 2 s without waiting on the host.
- Keep state in `host.cache` or `host.storage`. The engine stops when idle.
