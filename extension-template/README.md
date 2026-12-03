# Extension template

A working starting point for a Hon extension: [`example.js`](example.js) covers search,
details, pages, links, suggestions and self-tests for a made-up site with a JSON API.

1. Copy this folder out of the Hon repository. Hon itself never ships site extensions.
2. Rename `example.js` and change `manifest.id` (lowercase, stable forever), `name` and the
   requests to fit the site. The protocol is in [`docs/EXTENSIONS.md`](../docs/EXTENSIONS.md);
   the `host` toolkit (fetching, `host.select` for HTML pages, cookies, sign-in, secrets,
   storage) is in the [engine's README](../packages/extension_engine/README.md).
3. Editors that understand `jsconfig.json` check the code against the types. If you copied
   the folder elsewhere, copy `types/hon.d.ts` and `packages/extension_engine/types/host.d.ts`
   next to it and fix the paths.
4. Try it in Hon: Settings › Extensions › Add › Load for development, and give the file's
   path. Hon reloads it on every save. To try it on a phone, serve the folder
   (`python3 -m http.server`) and give `http://<your computer's address>:8000/example.js`.
   Run its self-tests from the extension's page.
5. Publish: put your extensions in a folder, then sign and index them with the engine's repo
   tool (see its README, "Publishing"), and upload the folder anywhere that serves HTTPS.

Prefer TypeScript? Write `.ts` with the same types and bundle to one file:
`esbuild main.ts --bundle --format=iife --target=es2023 --outfile=example.js`.
