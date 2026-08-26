# Third-Party Notices

This project contains modified Python adaptations of selected behavior from the
projects listed below. The adaptations were made for the Flask-based
`media-extractor` service; no upstream project is bundled or represented as an
unmodified copy.

## XActions

- Project: [nirholas/XActions](https://github.com/nirholas/XActions)
- Source reviewed: `api/services/videoExtractor.js`
- Snapshot reviewed: commit `25934a430391e677604c352d10c653d8acc0828b`
- License: Apache License 2.0
- Copyright: XActions contributors
- Local adaptation: the browser fallback, recursive Twitter video variant
  discovery, network-response/request capture, URL deduplication, shared browser
  lifecycle, and provider failure tracking were rewritten for Playwright Python
  and the local `TwitterResult` model. Puppeteer, guest GraphQL, cookies, login,
  and the upstream HTTP server implementation were not copied.

The complete upstream license text is retained locally in
`licenses/XActions-APACHE-2.0.txt`. The local adaptations are modified from the
upstream design and are not endorsed by the upstream authors.

## vget

- Project: [guiyumin/vget](https://github.com/guiyumin/vget)
- Source reviewed: `tauri/src-tauri/src/extractor/twitter.rs`
- Snapshot reviewed: commit `4cb325d9aaaa07f77e003511606ffd587c098d3a`
- License: Apache License 2.0
- Copyright: Copyright 2025 Yumin
- Local adaptation: the public Syndication request and response traversal were
  rewritten from Rust to Python. The placeholder `token=x` behavior was replaced
  by a locally implemented computed base-36 token. The guest GraphQL fallback and
  the Tauri application code were not copied.

The upstream license notice is retained locally in
`licenses/vget-APACHE-2.0.txt`. The local adaptations have been modified for
this project.

## FxEmbed

- Project: [FxEmbed/FxEmbed](https://github.com/FxEmbed/FxEmbed)
- Sources reviewed:
  - `packages/atmosphere/src/providers/twitter/fetch.ts`
  - `packages/atmosphere/src/providers/twitter/graphql/queries.ts`
  - `packages/atmosphere/src/helpers/media.ts`
  - `packages/atmosphere/src/types/api-schemas.ts`
  - `src/realms/api/routes.ts`
- Snapshot reviewed: commit `e504d997404983b6126c4b9357a0b540256a8ffb`
- License: MIT License
- Copyright: Copyright (c) 2022-2026 dangered wolf and FxEmbed contributors
- Local adaptation: the current public status endpoint and response shapes were
  used to implement an independent bounded `httpx` client and mapping into the
  local `TwitterResult` model. FxEmbed server code, GraphQL implementation, and
  media-processing helpers were not copied wholesale.

Permission is granted under the MIT License to use, copy, modify, merge,
publish, distribute, sublicense, and/or sell copies of the software, subject to
including the copyright and permission notice. The complete upstream license is
retained locally in `licenses/FxEmbed-MIT.txt`.
