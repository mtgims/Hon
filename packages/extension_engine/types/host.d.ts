// Types for the `host` object extensions get. The app's own protocol (what `extension` must
// provide) has its own file; this one covers the shared toolkit underneath.
// The runtime is QuickJS-ng: ES2023, no DOM, no Node, no fetch. Set "lib": ["ES2023"].

declare namespace ExtensionHost {
  type Json = null | boolean | number | string | Json[] | { [key: string]: Json };

  interface FetchOptions {
    method?: string;
    headers?: Record<string, string>;
    /** Added to the URL. Arrays repeat the key; null values are left out. */
    query?: Record<string, string | number | boolean | null | Array<string | number | boolean>>;
    /** Milliseconds, 1000 to 120000. Default 15000. */
    timeout?: number;
    /** false leaves the cookie jar out of this request. */
    cookies?: boolean;
    /** 'manual' returns 3xx responses instead of following them. */
    redirect?: 'follow' | 'manual';
    /** false returns a browser check page (Cloudflare) as it is, instead of asking the app to pass it. */
    browserCheck?: boolean;
    /** One body at most. */
    /** Text, or raw bytes as a Uint8Array (Hon 1.4). */
    body?: string | Uint8Array;
    json?: Json;
    form?: Record<string, string | number | boolean | null | Array<string | number | boolean>>;
    multipart?: Record<string, string>;
  }

  /** Strings picked from each match: 'sel' (text), 'sel@attr', ['sel'] (all hits), '' (the match). */
  type Fields = Record<string, string | [string]>;

  type Picked<F extends Fields> = { [K in keyof F]: F[K] extends [string] ? string[] : string | null };

  interface Element {
    text: string;
    html: string;
    attrs: Record<string, string>;
  }

  interface Response {
    status: number;
    /** status is 2xx */
    ok: boolean;
    /** The final URL, after redirects. */
    url: string;
    /** Lowercase names; repeated headers joined with ", ". No set-cookie. */
    headers: Record<string, string>;
    text(): Promise<string>;
    json<T = any>(): Promise<T>;
    select(selector: string): Promise<Element[]>;
    select<F extends Fields>(selector: string, fields: F): Promise<Picked<F>[]>;
    /** The body as it came: numbers 0–255 unless output names an encoding. Not for responses
     * a secret was hidden from. */
    bytes(): Promise<number[]>;
    bytes(output: Output): Promise<any>;
  }

  interface Cookie {
    name: string;
    value: string;
    /** Defaults to the URL's host only. */
    domain?: string;
    path?: string;
    secure?: boolean;
    /** Seconds from now. */
    maxAge?: number;
    /** Milliseconds since 1970. */
    expires?: number;
  }

  /** Error codes the host uses; extensions add their own through host.error. */
  type ErrorCode =
    | 'network' | 'timeout' | 'tooLarge' | 'badUrl' | 'badHeader' | 'badSelector' | 'badTarget'
    | 'pageGone' | 'badJson' | 'secretHost' | 'badCookie' | 'storageFull' | 'badKey' | 'browserCheck' | 'badCrypto'
    | 'browser' | 'hostNotListed' | 'noFile' | 'limit';

  /** Bytes in: a string (UTF-8), an encoding object, or an array of numbers 0–255. */
  type Bytes = string | { hex: string } | { base64: string } | { latin1: string } | { utf8: string } | number[] | Uint8Array | ArrayBuffer;
  /** 'uint8array' (Hon 1.4) hands bytes over without copying them through numbers. */
  type Output = 'hex' | 'base64' | 'base64url' | 'utf8' | 'latin1' | 'bytes' | 'uint8array';
  type Hash = 'md5' | 'sha1' | 'sha224' | 'sha256' | 'sha384' | 'sha512';

  interface CipherOptions {
    /** Default 'aes-cbc'. */
    algorithm?: 'aes-cbc' | 'aes-ecb' | 'aes-ctr' | 'aes-gcm';
    data: Bytes;
    /** 16, 24 or 32 bytes. */
    key?: Bytes;
    /** In place of key and iv: OpenSSL's "Salted__" format, as CryptoJS.AES with a string key. aes-cbc only. */
    passphrase?: Bytes;
    /** With passphrase, when encrypting: 8 bytes; random by default. */
    salt?: Bytes;
    /** With passphrase: key size in bytes, default 32. */
    keySize?: number;
    iv?: Bytes;
    /** cbc and ecb; default 'pkcs7'. */
    padding?: 'pkcs7' | 'none';
    /** gcm: extra authenticated data, and the tag when it isn't at the end of data. */
    aad?: Bytes;
    tag?: Bytes;
    /** Default 'base64' for encrypt, 'utf8' for decrypt. */
    output?: Output;
  }

  interface Crypto {
    /** Hex unless output says otherwise. */
    digest(algorithm: Hash, data: Bytes, output?: Output): Promise<any>;
    hmac(algorithm: Hash, key: Bytes, data: Bytes, output?: Output): Promise<any>;
    pbkdf2(options: { password: Bytes; salt: Bytes; iterations: number; length?: number; algorithm?: Hash; output?: Output }): Promise<any>;
    encrypt(options: CipherOptions): Promise<any>;
    decrypt(options: CipherOptions): Promise<any>;
    /** Converts between encodings: encode({ base64: '…' }, 'hex'). */
    encode(data: Bytes, output: Output): Promise<any>;
    random(length: number, output?: Output): Promise<any>;
    /** Undoes deflate; 'zlib' by default. Text unless output says otherwise. */
    inflate(data: Bytes, format?: 'zlib' | 'raw' | 'gzip', output?: Output): Promise<any>;
  }

  interface BrowserRunOptions {
    /** The page's address: HTTPS, on one of the manifest's hosts. */
    url: string;
    /** This page in place of loading url, as if it came from url. */
    html?: string;
    /** Evaluated in the page until it gives something other than null or undefined. */
    expression: string;
    /** Milliseconds, 1000 to 50000. Default 20000. */
    timeout?: number;
  }

  interface Browser {
    /** A value from a page the user doesn't see; null if none came in time. Over 16 MB as JSON fails (`browser`). */
    run<T = Json>(options: BrowserRunOptions): Promise<T | null>;
    /** Shows the site's own check page (HTTPS, on one of the hosts) until one of `cookies` is
     * set; then keeps those cookies and the browser's User-Agent for the site. `person`: only a
     * person's tap passes it, so it isn't tried out of sight first. */
    check(url: string, options: { cookies: string[]; person?: boolean }): Promise<void>;
  }

  interface HostError extends Error {
    code: ErrorCode | (string & {});
  }

  interface Host {
    /** HTTP errors come back as responses; failures throw a HostError. */
    /** Hashes, HMAC, PBKDF2, AES and encodings, done by the app. */
    crypto: Crypto;
    /** Real browser pages, for sites whose code only runs there. */
    browser: Browser;
    fetch(url: string, options?: FetchOptions): Promise<Response>;
    /** Parses in the app; pass a response (its page never enters JS) or an HTML string. */
    select(from: Response | string, selector: string): Promise<Element[]>;
    select<F extends Fields>(from: Response | string, selector: string, fields: F): Promise<Picked<F>[]>;
    /** The user's settings with defaults filled in. Password settings are placeholders. */
    settings: Record<string, any>;
    /** In memory, shared across engine restarts, gone when the app quits. */
    cache: {
      get<T = Json>(key: string): Promise<T | null>;
      set(key: string, value: Json, seconds?: number): Promise<void>;
    };
    /** The data files a package (.honx) brings under files/. Empty for a plain .js. */
    files: {
      /** 'utf8' (default), 'json' (parsed), 'bytes' or another Output. Missing: noFile. */
      read(path: string, output?: Output | 'json'): Promise<any>;
      /** Every path, sorted. */
      list(): Promise<string[]>;
    };
    /** Kept on the device. 5 MB per extension. */
    storage: {
      get<T = Json>(key: string): Promise<T | null>;
      /** null removes the key. */
      set(key: string, value: Json): Promise<void>;
      remove(key: string): Promise<void>;
      keys(): Promise<string[]>;
    };
    cookies: {
      /** Sign-in cookies (manifest.login.cookies) come back as placeholders. */
      get(url: string): Promise<Record<string, string>>;
      set(url: string, cookie: Cookie): Promise<void>;
      /** For url's host, or every cookie. */
      clear(url?: string): Promise<void>;
    };
    sleep(ms: number): Promise<void>;
    log(...args: unknown[]): void;
    /** `throw host.error('login', 'Sign in to see favorites')` */
    error(code: string, message?: string): HostError;
  }

  interface Setting {
    key: string;
    label?: string;
    help?: string;
    /** 'password' settings are secrets: kept in the keyring, placeholders in scripts. */
    type: 'text' | 'password' | 'toggle' | 'number' | 'select' | 'multiselect';
    default?: Json;
    options?: Array<{ value: string; label: string }>;
  }

  interface Manifest {
    /** Lowercase letters, digits, dots, dashes; never changes. */
    id: string;
    name: string;
    /** 1.2.3 */
    version: string;
    description?: string;
    settings?: Setting[];
    /** The site's documented limits: at most `requests` in any `seconds`, for a host and its
     * subdomains, or only for URL paths matching the regular expression `path`. `signedIn`:
     * true holds only while the user is signed in, false only while not. */
    /** At most `requests` in any `seconds` to `host` (one of `hosts` or `fetchHosts`). `images`:
     * the app's own requests there (page images, covers) count too; only where the site
     * documents it. */
    rateLimits?: Array<{ host: string; requests: number; seconds: number; path?: string; signedIn?: boolean; images?: boolean }>;
    /** Hosts (and subdomains) host.fetch may reach, and that may receive secrets and sign-in
     * cookies, over HTTPS. */
    hosts?: string[];
    /** More hosts (and subdomains) host.fetch may reach; they never receive secrets. */
    fetchHosts?: string[];
    login?: {
      /** The sign-in page the app opens; HTTPS, on one of hosts. */
      url?: string;
      /** The cookies that hold the sign-in. */
      cookies?: string[];
      /** Or the password settings that do, such as an API key. */
      secrets?: string[];
    };
  }

  /** Run on request; each passes unless it throws. */
  type Tests = Record<string, (this: any) => unknown | Promise<unknown>>;
}

declare const host: ExtensionHost.Host;
