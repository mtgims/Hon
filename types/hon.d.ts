// Hon's extension protocol, api 1 (docs/EXTENSIONS.md). Use with the engine's host.d.ts.

declare namespace Hon {
  /** A URL, or one with the headers it needs. */
  type Image =
    | string
    | {
        url: string;
        headers?: Record<string, string>;
        /** The file's bytes are XORed with this key (hex, or bytes), repeated. */
        xor?: string | number[];
        /** Given back to `unscramble` to put the picture together. */
        scramble?: ExtensionHost.Json;
        /** The file is encrypted: RFC 8188's aes128gcm, with this key (hex, or bytes). Needs `sealedPages`. */
        seal?: { aes128gcm: string | number[] };
        /** Give `tail` this many bytes from the file's end, up to 65536. Needs `sealedPages`. */
        tail?: number;
        /** The page's size, when the site says it. */
        width?: number;
        height?: number;
      };

  interface TailRequest {
    /** The file's last bytes, after any `seal` is undone. */
    bytes: number[];
    /** Of the whole file. */
    length: number;
    url: string;
    scramble: ExtensionHost.Json | null;
  }

  interface UnscrambleRequest {
    scramble: ExtensionHost.Json;
    /** Of the downloaded picture. */
    width: number;
    height: number;
    url: string;
  }

  interface Unscrambled {
    /** Of the finished page; defaults to the picture's. */
    width?: number;
    height?: number;
    /**
     * [sourceX, sourceY, width, height, destinationX, destinationY], copied in order. A seventh
     * number mirrors the piece (needs `sealedPages`): 1 left to right, 2 top to bottom, 3 both.
     */
    pieces: Array<[number, number, number, number, number, number] | [number, number, number, number, number, number, number]>;
  }

  /** `namespace:name` */
  type Tag = string;

  interface Chapter {
    id: string;
    title: string;
    number?: number;
    posted?: number | string;
    pages?: number;
    /** The chapter's language as a code, like `en` or `pt-br`. */
    language?: string;
    /** Who translated or uploaded it (scanlation groups). Hon lets people filter by both. */
    groups?: string[];
  }

  interface Item {
    id: string;
    title: string;
    altTitle?: string;
    /** Every other name the site lists, for finding the title on other sources (Hon 1.5). */
    altTitles?: Array<string | { title: string; lang?: string }>;
    /** Shown in lists: a small one keeps them quick. */
    thumb?: Image;
    /** The same picture larger, where the site has one, for where Hon shows it large (Hon 1.5). */
    cover?: Image;
    url?: string;
    kind?: 'gallery' | 'series' | 'image';
    pages?: number;
    tags?: Tag[];
    category?: string;
    uploader?: string;
    /** 0 to 5 */
    rating?: number;
    favorites?: number;
    /** ms since 1970, or ISO 8601 */
    posted?: number | string;
    description?: string;
    favorite?: boolean;
    blacklisted?: boolean;
    /** The newest chapters only: set to a cursor and Hon asks `chapters()` for the rest (Hon 1.4). */
    chapters?: Chapter[];
    moreChapters?: ExtensionHost.Json;
  }

  interface Query {
    text: string;
    include: Tag[];
    exclude: Tag[];
    /** A manifest sort key, or '' for the default. */
    sort: string;
    /** A manifest feed key, or '' for search. */
    feed: string;
    minPages: number;
    maxPages: number;
    /** Every manifest filter by key: the search's value, the user's default, or the manifest's. */
    filters: Record<string, ExtensionHost.Json>;
  }

  /** An option for each search, saved with it (tabs, saved searches). */
  interface Filter {
    key: string;
    type: 'toggle' | 'select' | 'multiselect' | 'number' | 'text';
    label?: string;
    help?: string;
    /** For select and multiselect. */
    options?: Array<{ value: string; label: string }>;
    /** What the site does when nobody chose. */
    default?: ExtensionHost.Json;
  }

  interface Page<C = ExtensionHost.Json> {
    items: Item[];
    /** Passed back as the cursor; null or missing on the last page. */
    next?: C | null;
    total?: number;
  }

  interface PageRequest {
    id: string;
    chapter: string | null;
    index: number;
    attempt: number;
    original: boolean;
    /** What `pages` gave for this page instead of an address. */
    later?: ExtensionHost.Json;
  }

  type Capability = 'favorites' | 'favoriteFolders' | 'editFavorites' | 'suggest' | 'blacklist';

  interface Manifest extends ExtensionHost.Manifest {
    api: 1;
    /** A square image as a base64 data: link (PNG, JPEG or WebP, at most 64 KB; 256 px is plenty). */
    icon?: string;
    /** The site's home page, for "Open site". Defaults to the first of `hosts`. */
    site?: string;
    /** Where problem reports go (https). A GitHub or GitLab repo gets a filled-in new issue. */
    support?: string;
    languages?: string[];
    /** Everything the site has is adult: Hon hides or blurs it for people who chose that (Hon 1.5). */
    adult?: boolean;
    links?: Array<{ match: string; id: string }>;
    sorts?: Array<{ key: string; label: string }>;
    feeds?: Array<{ key: string; label: string; login?: boolean }>;
    filters?: Filter[];
    /** Other extensions that know the same items by the same ids, such as a site's mirror. */
    alsoOn?: string[];
    images?: Array<{ host: string; headers: Record<string, string> }>;
    /** Hon ignores capabilities it doesn't know, so an extension can name newer ones and still run. */
    capabilities?: Capability[];
    /** Features it can't run without; an older Hon refuses it with "needs a newer Hon". */
    requires?: Array<'updates' | 'chapterPages' | 'uint8array' | 'themes' | 'selectors4' | 'imageLimits' | 'sealedPages' | 'plainBrowser'>;
    /** The site always checks browsers first (Cloudflare): show that section on the extension's page. */
    browserCheck?: boolean;
    /** The site refuses pages inside an app: the extension's web pages leave that out of their User-Agent. */
    plainBrowser?: boolean;
  }

  interface Extension<C = any> {
    manifest: Manifest;
    search(query: Query, cursor: C | null): Promise<Page<C>>;
    item(id: string): Promise<Item>;
    page?(request: PageRequest): Promise<Image>;
    pages?(request: { id: string; chapter: string | null }): Promise<Array<Image | { later: ExtensionHost.Json }>>;
    /** For images with `scramble`. */
    unscramble?(request: UnscrambleRequest): Unscrambled | Promise<Unscrambled>;
    /** For images with `tail`: how long the picture in the file is, its `xor` key and its `scramble`. */
    tail?(request: TailRequest): { length?: number; xor?: string | number[]; scramble?: ExtensionHost.Json };
    favorites?(query: { text: string; folder: string }, cursor: C | null): Promise<Page<C>>;
    favoriteFolders?(): Promise<Array<{ id: string; name: string; count?: number }>>;
    setFavorite?(request: { id: string; on: boolean; folder: string }): Promise<void>;
    suggest?(text: string): Promise<Array<{ tag: Tag; count?: number }>>;
    /**
     * Titles updated lately, newest first, for checks for new chapters (Hon 1.4): Hon reads pages
     * until it reaches `since` and asks `item` only for titles listed, or older than the list.
     */
    updates?(request: { since: number }, cursor: C | null): Promise<{ items: Array<{ id: string; updated?: number | string }>; next?: C | null }>;
    /** Chapters older than those already given, in the order `item` lists them; `next` for the page after. */
    chapters?(request: { id: string; cursor: ExtensionHost.Json }): Promise<{ chapters: Chapter[]; next?: ExtensionHost.Json | null }>;
    blacklist?(): Promise<Tag[]>;
    tests?: ExtensionHost.Tests;
  }
}
