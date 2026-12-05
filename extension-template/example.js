// @ts-check
// A Hon extension for a made-up site, example.com, with a JSON API. Copy this folder, rename
// the file, and change what the site needs. Protocol: docs/EXTENSIONS.md in the Hon repo.

const BASE = 'https://example.com';

/** @param {any} w a work as the site's API returns it @returns {Hon.Item} */
function toItem(w) {
  return {
    id: String(w.id),
    title: w.title,
    altTitle: w.original_title || undefined,
    thumb: w.cover,
    url: BASE + '/works/' + w.id,
    pages: w.page_count,
    tags: (w.tags || []).map((/** @type {any} */ t) => (t.type ? t.type + ':' : '') + t.name),
    uploader: w.uploader,
    posted: w.created_at,
  };
}

/** Fetches JSON and turns the site's failures into messages for the user. */
async function api(/** @type {string} */ path, /** @type {ExtensionHost.FetchOptions} */ options = {}) {
  const r = await host.fetch(BASE + '/api' + path, options);
  if (r.status === 404) throw host.error('notFound', 'Not found on Example');
  if (r.status === 401 || r.status === 403) throw host.error('login', 'Sign in to Example for this');
  if (r.status === 429) throw host.error('limit', 'Example asks to slow down; try again in a minute');
  if (!r.ok) throw host.error('site', 'Example answered ' + r.status);
  return r.json();
}

/** @type {Hon.Extension<number>} */
var extension = {
  manifest: {
    id: 'example.site',
    name: 'Example',
    version: '1.0.0',
    api: 1,
    description: 'Works from example.com',
    languages: ['en'],
    // The site's documented limit.
    rateLimits: [{ host: 'example.com', requests: 2, seconds: 1 }],
    links: [{ match: '^https?://(?:www\\.)?example\\.com/works/(\\d+)', id: '$1' }],
    sorts: [{ key: 'new', label: 'Newest' }, { key: 'popular', label: 'Most popular' }],
    feeds: [{ key: 'trending', label: 'Trending' }],
    capabilities: ['suggest'],
    // host.fetch only reaches these hosts and their subdomains (fetchHosts: more, never sent secrets).
    hosts: ['example.com'],
    // To sign in, say which cookies hold the sign-in:
    // login: { url: 'https://example.com/login', cookies: ['session'] },
    settings: [{ key: 'lang', type: 'select', label: 'Language', default: 'en', options: [{ value: 'en', label: 'English' }, { value: 'ja', label: 'Japanese' }] }],
  },

  async search(query, cursor) {
    const page = cursor || 1;
    const q = [query.text, ...query.include, ...query.exclude.map((t) => '-' + t)].filter(Boolean).join(' ');
    const j = await api(query.feed === 'trending' ? '/trending' : '/search', {
      query: { q, sort: query.sort || 'new', page, lang: host.settings.lang },
    });
    return { items: j.results.map(toItem), next: page < j.num_pages ? page + 1 : null, total: j.total };
  },

  async item(id) {
    return toItem(await api('/works/' + encodeURIComponent(id)));
  },

  // The site lists every page at once, so `pages` fits better than `page`.
  async pages({ id }) {
    const j = await api('/works/' + encodeURIComponent(id) + '/pages');
    return j.pages.map((/** @type {any} */ p) => p.url);
  },

  async suggest(text) {
    const j = await api('/tags/autocomplete', { query: { q: text } });
    return j.map((/** @type {any} */ t) => ({ tag: t.type + ':' + t.name, count: t.count }));
  },

  tests: {
    async 'search finds something'() {
      const r = await this.search({ text: '', include: [], exclude: [], sort: '', feed: '', minPages: 0, maxPages: 0, filters: {} }, null);
      if (!r.items.length) throw new Error('no results');
    },
    async 'a work has pages'() {
      const r = await this.search({ text: '', include: [], exclude: [], sort: '', feed: '', minPages: 0, maxPages: 0, filters: {} }, null);
      const pages = await this.pages({ id: r.items[0].id, chapter: null });
      if (!pages.length) throw new Error('no pages');
    },
  },
};
