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
      };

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
    /** [sourceX, sourceY, width, height, destinationX, destinationY], copied in order. */
    pieces: Array<[number, number, number, number, number, number]>;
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
    thumb?: Image;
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
    chapters?: Chapter[];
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
    links?: Array<{ match: string; id: string }>;
    sorts?: Array<{ key: string; label: string }>;
    feeds?: Array<{ key: string; label: string; login?: boolean }>;
    filters?: Filter[];
    /** Other extensions that know the same items by the same ids, such as a site's mirror. */
    alsoOn?: string[];
    images?: Array<{ host: string; headers: Record<string, string> }>;
    capabilities?: Capability[];
    /** The site always checks browsers first (Cloudflare): show that section on the extension's page. */
    browserCheck?: boolean;
  }

  interface Extension<C = any> {
    manifest: Manifest;
    search(query: Query, cursor: C | null): Promise<Page<C>>;
    item(id: string): Promise<Item>;
    page?(request: PageRequest): Promise<Image>;
    pages?(request: { id: string; chapter: string | null }): Promise<Image[]>;
    /** For images with `scramble`. */
    unscramble?(request: UnscrambleRequest): Unscrambled | Promise<Unscrambled>;
    favorites?(query: { text: string; folder: string }, cursor: C | null): Promise<Page<C>>;
    favoriteFolders?(): Promise<Array<{ id: string; name: string; count?: number }>>;
    setFavorite?(request: { id: string; on: boolean; folder: string }): Promise<void>;
    suggest?(text: string): Promise<Array<{ tag: Tag; count?: number }>>;
    blacklist?(): Promise<Tag[]>;
    tests?: ExtensionHost.Tests;
  }
}
