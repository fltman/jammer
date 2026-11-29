# Suno through its MCP server: what was read, and a plan

Anders, 2026-11-29: "jämmer, drömmer och flimmer borde ha stöd för sunos mcp". This is groundwork only: it was read and planned on 2026-11-29, while the 0.5 scope was frozen. Nothing is built until after the release. Suno also has to answer the open questions below first, and they go to Anders through the coordinator. No code was written, no one signed in, and no call cost anything. The only network calls were unauthenticated GETs of Suno's public OAuth metadata. The-apps' PROVIDERS.md has the series-wide entry, with the correction that Suno uses a sign-in, not a key.

## What Suno's MCP server does (Suno's own pages)

- **Address and access:**
  - The server is at `https://api.suno.com/mcp`. It is a beta: "Sign up for early access to Suno MCP beta here" (suno.com/release-notes/suno-mcp-beta, 2026-10-28).
  - It is "Available on all Suno plans. Songs use your credits", and "Some features may require a paid subscription plan" (help.suno.com, article 14551361).
  - Any MCP client may connect. The setup article has an "Other AI Assistants" path that adds the same URL (article 14551425).
- **What it can do** (article 14551361; Suno lists capabilities, not tool names):
  - songs from ideas, lyrics or uploaded audio, including "your own Custom Voice";
  - "Covers, Extends, and Mashups", editing songs and adjusting sections;
  - "Split stems, upload MIDI, or convert songs and stems into MIDI";
  - Sounds (effects and loops) and Speech (beta);
  - "Play and analyze songs, exploring instruments, tempo, key, and lyric timings";
  - library, playlists, workspaces, song settings, plan and credits;
  - Visuals, on paid plans.
- **Tool names:** Suno publishes none. A count of 32 tools comes from kie.ai, which is third-party and unverified. The real schema comes from `tools/list` after signing in, which spends no credits.
- **Sign-in:**
  - "No API key". You connect "by signing in to your Suno account and approving access" (suno.com/mcp).
  - Read from the public metadata on 2026-11-29: `/.well-known/oauth-protected-resource/mcp` names the authorization server `https://studio-api-prod.suno.com/api/v2/external/oauth`. That server's metadata gives:
    - PKCE `S256`;
    - grant types `authorization_code` and `refresh_token`;
    - token endpoint auth `none` (a public client);
    - a `registration_endpoint` (dynamic client registration) and `client_id_metadata_document_supported: true`.
  - The scopes on the resource are `api:v0`, `credits:spend`, `download`, `library:read`, `library:search`, `library:write`, `offline_access` and `profile:read`. The authorization server lists more, among them `create:generate`, `create:upload` and `create:playback`.
  - So a native app can sign in with no client secret and no server of ours.
- **Price:**
  - Songs made through the MCP "use the credits on your current Suno plan, just like songs you make on suno.com". Suno publishes no price per action and no rate limits.
  - Under the series rule (the-apps SIBLINGS.md, "Okänt pris"), credits that depend on the plan are an **unknown price**. Credits may be shown as information, never as a price.
- **Results:** songs "save to your library". How audio is delivered (URLs, formats, polling) isn't described. The schema will show it.

## Suno's terms (suno.com/terms: last revised 2026-08-10, effective 2026-09-03)

- **Commercial use:**
  - Pro and Premier: Suno "assigns to you all of its right, title and interest in and to any Output", which stays "subject to these Terms of Service including any applicable commercial use restrictions".
  - Free and Basic: "you will only use such Outputs for your lawful, personal and non-commercial purposes".
  - "You may not commercially exploit Output that has not been downloaded by you through an approved channel". Commercial use follows "the download allocations for your applicable service tier (each, a "Download")".
  - Download allowances from 2026-09-03 (suno.com/blog/suno-updates-tos and suno.com/pricing): Free has 7 trial downloads in total, which are not for commercial use. Pro has 20 a month, Premier 60 and Platinum 120.
  - Remixes: "only be used for lawful, personal and non-commercial purposes, regardless of your subscription tier".
- **Copies:** "Obtaining a copy of an Output by any means other than a download channel made available by Suno is prohibited". The terms give recording and stream ripping as examples.
- **Marks:** "You agree not to remove, alter, obscure or circumvent any fingerprint, watermark or metadata Suno appends to an Output".
- **Other AI:**
  - Conduct item 10 forbids using the Services "to create, develop or improve any competing products or services" or "to power, enable or train other artificial intelligence and machine learning models, tools or technologies".
  - Item 12 forbids "data mining, robots, scraping".
  - Item 6 forbids offering goods or services "for any business purpose that is not specifically authorized". The Software clause forbids "sell, assign, sublicense".
- **Credit line:** the terms set no duty to credit Suno. Suno keeps "the right to identify to the public (both on and off the Service) that Output… was generated via the Service".
- **Enterprise users:** "If you are an enterprise user, you must contact sales".
- **No developer terms:** the terms have no MCP, API or developer section, and no separate developer terms are linked.
- **Community Guidelines (updated 2026-11-17):** they forbid "uploading copyrighted material, reproducing existing content, or using a real person's voice or likeness without permission".

## Open questions, for Suno, through Anders

These must be answered before anything is built.

1. Does a download through the MCP (scope `download`) count as an "approved channel" for commercial use?
2. Item 10: may an app's own assistant (an LLM through OpenRouter) drive the Suno tools? May a client that isn't a chat assistant use the MCP at all?
3. Early access: Anders's account has to be admitted before anything can be tried.

Not read yet: suno.com/legal/terms (the pricing page links there and it may differ from /terms), and the help articles 2416769 and 2425729 on ownership under Free.

## Plan (after the release, on Anders's answer)

- **Connection:**
  - A new module, `JammerSuno`. It holds an MCP client (Streamable HTTP, JSON-RPC) and OAuth with PKCE through `ASWebAuthenticationSession`, with dynamic client registration.
  - The refresh token goes in the Keychain under the slug `suno`.
  - `ProviderKeys` shows "signed in", never the token. The token never passes through the agent API; `settings.open` may open the pane.
- **Paid operations** (in `JammerAgent/Operations.swift`, so the guide and `/api/v1/operations` follow):
  - The operations are `suno_generate` (a description or lyrics, style, instrumental, length), `suno_extend` and `suno_cover` (from a selection, uploaded), `suno_sounds`, `suno_stems` and `suno_to_midi`.
  - All are jobs, like `separate`. Every one has `"price": null, "priceKnown": false`, so a call needs both `allowPaid` and `allowUnknownPrice`.
  - Nothing is written until the result has been downloaded.
- **Free operations:**
  - `suno_library` lists and searches the library.
  - `suno_credits` shows the balance.
  - `suno_analyze` turns tempo, key and lyric timings into markers and the tempo map, if the schema shows it costs no credits.
- **Library import:** `suno_import` puts a library song in as a track. It costs no credit but uses one of the month's downloads, so it asks like a paid action and the agent must pass `allowPaid`.
- **No deletion:** no operation deletes library songs. That is paid work, which counts as a reason in the skip table.
- **Provenance:**
  - Every clip from Suno carries a mark, like `ClonedVoiceMark`: the song id, the plan at download, and whether commercial use is allowed.
  - Export warns when the plan was Free or Basic, or when the clip is a remix.
  - Suno's chunks and tags go along on export. WAVWriter keeps foreign chunks; MP3 and the other encoded formats must be shown to keep them, or warn.
- **The window:**
  - The sheet before a paid action shows the unknown price and the credit balance, every time.
  - The test that every paid path asks covers the Suno paths.
  - Upload for cover and extend carries a line on copyright and voices, from the Community Guidelines.
- **Flimmer and Drömmer:**
  - They call Jämmer's `suno_*` operations through the sibling protocol (§2, with media back by §4) and pass `allowPaid` and `allowUnknownPrice` themselves.
  - Without Jämmer, each signs in on its own and keeps its own token in its Keychain (PROVIDERS.md rule 12).
- **Tried without paying:**
  - In tests, a fake MCP server and a fake OAuth server, with no network, built from the real `tools/list` schema.
  - Against the real Suno: sign-in, refresh, `tools/list`, the library and the balance. None of these spends credits, but they need Anders's admitted account.
  - Suno is already configured as an MCP server in Anders's Claude Code. Signing in with `/mcp` would let a session read the exact schema.
  - The first real generating call happens only on Anders's word.
- **Docs:**
  - a line in `docs/LICENSES.md`, with the service and the terms' date;
  - a manual chapter section;
  - an entry in `Config/site-features.json`.

## Sources

Suno's own pages, read 2026-11-29:
- suno.com/terms
- suno.com/blog/suno-updates-tos
- suno.com/pricing
- suno.com/community-guidelines
- suno.com/mcp
- suno.com/release-notes/suno-mcp-beta
- help.suno.com, articles 14551361, 14486145 and 14551425
- the OAuth metadata at api.suno.com/.well-known/oauth-protected-resource/mcp
- the OAuth metadata at studio-api-prod.suno.com/.well-known/oauth-authorization-server/api/v2/external/oauth

Third-party pages, unverified: kie.ai/blog/what-is-suno-mcp and mubert.com/blog/suno-mcp-server-ai-chatbot-music.
