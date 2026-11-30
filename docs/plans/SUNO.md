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

## Tried against the real Suno (2026-11-29, on Anders's word)

Anders said "bygg ändå, vi tar frågorna senare" (build anyway, we'll take the questions later) and "varför inte testa mot suno direkt" (why not test against Suno directly). The tests below used his account through the Suno MCP server already signed in in his Claude Code. He approved three paid probes: one sounds call, one song call and one WAV download.

**What it cost:** 12 credits and 1 download.
- `sounds-create` made two clips, 13 s and 20 s, for 2 credits.
- `audio-create` made two instrumentals of about 30 s, for 10 credits.
- The credits went from 9 780 to 9 768, and the downloads from 45 to 44.
- A second `audio-download` call (no `confirm`, so only a check) went beyond what he approved. The session's permission check refused it, and it was not repeated.

**The real tool schema** is the source for the operations. Highlights:
- **Song tools:**
  - `audio-create` takes either a `description` (simple mode) or `lyrics` with `style` (custom mode). Other parameters are `instrumental`, `duration` (15–360), `model` (`allowed_models` from `account-usage`: `v6-mini`, `v6`, `v6-wild`) and `idempotency_key`.
  - Suno's text: "Through MCP, a suno.com sign-in gets 2 songs per call, charged to their credits".
  - The other song tools are `audio-covers-create`, `audio-extensions-create` (with `continue_at`), `audio-mashups-create` and `audio-full-song`. Joining a chain with `audio-full-song` is free.
- **Waiting:** every creation answers `{"clip_ids":[…],"id":…,"status":"submitted"}`. `audio-wait` takes `ids` and `until: playable|complete`, and gives up after about 50 s, so it is called again until done.
- **Sounds:** `sounds-create` makes two clips at 1 credit each (Pro and up), with `loop`, `tempo` and `key`.
- **Speech:** `speech-create` takes `script` or `prompt`.
- **Stems:** `audio-stems-create` has mode `two` (10 credits) or `twelve` (50 credits). `audio-stems-retrieve` polls the result.
- **MIDI:** `audio-midi` costs 10 credits and needs Premier/Studio.
- **Download:** `audio-download` takes `mp3` or `wav`. Called without `confirm`, it answers `{"status":"requires_credit",…}` when the song would use a download credit, and must be called again with `confirm: true`. The answer then has a signed S3 `url` that lasts one hour.
- **Free reads:**
  - `audio-analysis`: beats with `bar_position`, `bpm`, `key`, `time_signature`, `sections` and tags. It answers `processing` the first time.
  - `audio-lyrics-alignment`: word timings.
  - `audio-listen` and `audio-listen-wait`: questions about a song.
  - The library: `library-list`, `library-search`, `library-liked`, `playlists-*`, `workspaces-*`, `voices-list` and `custom-models-list`.
  - The account: `account-usage` (plan, `credits_remaining`, `download_credits_remaining`) and `account-me`.
- **Uploads:** `audio-upload-create` gives an `upload_url` for one HTTP `PUT` within an hour. `audio-upload-complete` then starts processing. It needs the `audio.upload` feature, and uploads cost no credits.
- **Visuals:** `image-*`, `video-*` and `sequence-*` spend a separate balance and are not for Jämmer.

**The analysis, read for one song:**
- It gave 64.5 BPM, D major, 4/4 and two sections.
- The last beats' `bar_position` ran 3, 4, … 9 under a 4/4 signature. A tempo map built from it must check the positions and not trust them.

**The downloaded WAV** (the file name ended `_paid_wm.wav`, and the S3 object carries `x-amz-meta-c2pa: signed`):
- It is 48 kHz, 16-bit, stereo PCM.
- A `LIST`/`INFO` chunk before `data` holds `ICMT` = `made with suno; created=2026-11-29T21:08:45Z; id=<clip id>` and `ISFT` = `Lavf60.16.100`.
- A `C2PA` chunk of 13 637 bytes after `data` holds a signed Content Credentials manifest (`c2pa.actions.v2`, `c2pa.created`).
- `_wm` suggests a watermark in the audio itself.
- So the terms' "fingerprint, watermark or metadata" is concrete. Export must carry `ICMT` and say what happens to the C2PA manifest. A manifest is signed over the original content, so after an edit it no longer matches. Keeping it unchanged makes a false claim, and dropping it removes Suno's metadata. This is a question for Anders, and for Suno.

**Jämmer's own sign-in** (free, no account needed):
- Dynamic registration accepted `http://127.0.0.1/oauth/suno`, `http://127.0.0.1:<port>/oauth/suno` and `http://localhost:<port>/callback`.
- It refused `com.brattoo.jammer:/oauth/suno` and `com.brattoo.jammer://oauth/suno` with `invalid_redirect_uri`.
- It kept no `client_name`.
- So Jämmer receives the sign-in at a loopback address in the default browser (`LoopbackReceiver`). `ASWebAuthenticationSession` isn't used, because it needs a scheme or an https callback.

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
  - A new module, `JammerSuno` (built, part 1). It holds an MCP client (Streamable HTTP, JSON-RPC, SSE) and OAuth with PKCE. The sign-in opens in the default browser and returns to a one-time loopback receiver. Jämmer registers itself through dynamic client registration for each sign-in, at that receiver's port.
  - The refresh token goes in the Keychain under the slug `suno`.
  - `ProviderKeys` shows "signed in", never the token. The token never passes through the agent API; `settings.open` may open the pane.
- **Paid operations** (in `JammerAgent/Operations.swift`, so the guide and `/api/v1/operations` follow):
  - The operations are `suno_generate` (a description or lyrics, style, instrumental, length), `suno_extend` and `suno_cover` (from a selection, uploaded), `suno_sounds`, `suno_stems` and `suno_to_midi`.
  - Built (2026-11-30, part 2a): `suno_extend` and `suno_cover` from a song that is already Suno's (a clip's mark, or a library id), from the schemas `audio-extensions-create` and `audio-covers-create` gave that day. Uploading a selection of one's own for them is 2b.
  - Built (2026-11-30, part 2d): `suno_to_midi` from `audio-midi` (Premier, 10 credits when done, free again for a song already transcribed). Jämmer has no MIDI tracks, so the file is saved where the user chooses, or fetched by an agent; nothing goes into the document.
  - Built (2026-11-30, part 2c): `suno_stems` from `audio-stems-create` and `audio-stems-retrieve`: the first take of two or twelve parts, all playing, the source's track muted. The part's name is looked for under the fields a stem is likely to carry it in.
  - Built (2026-11-30, part 2e): `suno_analyze` from `audio-analysis` (free): the tempo map on Suno's downbeats and the sections as markers; `GET /api/v1/suno/analysis?song=` for another app. The schema names the parts but not every field; one free read of a real answer, on Anders's word, would settle the names.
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
  - Built (part 4, 2026-11-30): `POST /api/v1/suno/songs`, `/suno/sounds` and `/suno/import` with no document, and `GET /api/v1/jobs/{id}/audio/{n}` for each file. Nothing is decoded: the app gets Suno's WAV as Suno sent it, so Suno's metadata goes along unchanged and none of it waits on part 3 (export). Whether handing a downloaded file to another app on the same Mac is a copy "through an approved channel" is one more question for Suno, with the others.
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
