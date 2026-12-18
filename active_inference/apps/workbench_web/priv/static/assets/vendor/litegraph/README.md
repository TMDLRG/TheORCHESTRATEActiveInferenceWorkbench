# litegraph.js 0.7.18 (vendored)

The Builder's composition canvas (`/builder/...`) draws with litegraph.js. The
page loads these copies from the app, so the canvas works without a CDN.

| | |
|---|---|
| Package | `litegraph.js` 0.7.18 (npm) |
| Source | https://registry.npmjs.org/litegraph.js/-/litegraph.js-0.7.18.tgz |
| Upstream | https://github.com/jagenjo/litegraph.js |
| Licence | MIT, Copyright (C) 2013 by Javi Agenjo (see `LICENSE`, copied from the package) |

Files, byte for byte as in the npm package. The tarball's sha512 matched the
registry's `dist.integrity`,
`sha512-1WEwjOO58j4FcLX8DvsuMXM371MEq4Y+8pBr3q2pBhJ9nDkwBtBd9Gj6bxArBKhW6i42bSOyv9ybeuez6NAxoQ==`.

| File | Package path | sha384 (base64) |
|---|---|---|
| `litegraph.core.min.js` | `package/build/litegraph.core.min.js` | `uc3L53Nk7hEg1CBQbi/28P3iDt8sSQ8R4x1s3XjD3jCf4+i2MDJlqe/iqz7hxXEv` |
| `litegraph.css` | `package/css/litegraph.css` | `ARYiVAOBpxtGcCrhM11G/uIFH+5NFY0+/uPTFEEtBReBMHd7R3PVxHrgTrNUeONU` |
| `LICENSE` | `package/LICENSE` | (not served to the page) |

The layout (`lib/workbench_web/components/layouts.ex`) pins the same hashes in
the tags' `integrity` attributes, and `test/live_client_assets_test.exs` checks
the files against them. `.gitattributes` keeps git from changing their line
ends. It is the "core" build: the full one adds sample nodes that evaluate
strings as code, which the page's script policy (`PageCsp`) forbids.

To update: download the new package from the npm registry, check its integrity
against the registry, copy the two files and `LICENSE` here unchanged, and
update the version and hashes in this file, the layout and the test.
