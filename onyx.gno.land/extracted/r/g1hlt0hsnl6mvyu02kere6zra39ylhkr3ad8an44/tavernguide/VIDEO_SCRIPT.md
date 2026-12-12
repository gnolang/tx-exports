# Demo video script — Tavern Guide (2–3 minutes)

Format: screen recording of the live realm on gnoweb (Onyx testnet) + terminal for the gnokey calls. English narration below; record voice or use TTS, burn subtitles.

## 0:00–0:20 — Hook
Screen: realm home page.
Narration: "Gno.land has games, DeFi, DAOs and tools — but where do you discover them? This is Tavern Guide: an on-chain directory of realms, with community ratings and a leaderboard that resists gaming. Everything you see is computed by the realm itself."

## 0:20–0:50 — Browse
Screen: scroll home page (top rated, categories, newest), click a category, open an entry page.
Narration: "The home page ranks realms by a smoothed score and lists the newest arrivals. Every entry page shows its rating, its reviews, and who owns it. The pages are plain markdown rendered by the realm, so AI agents can read them too."

## 0:50–1:30 — Register
Screen: terminal, run RegisterRealm for a sample realm; refresh home page.
Narration: "Registering takes one call: a name, the realm path, a category, and a description. A path can be registered only once, and the name and path can never change — so ratings always stay attached to the thing people reviewed."

## 1:30–2:10 — Rate + anti-gaming
Screen: rate the new entry 5 stars from a second key; show score 3.50. Then try rating it as the owner; show the rejection. Add two more ratings; score rises.
Narration: "One rating per address, and owners cannot rate their own realm — watch it get rejected. The leaderboard smooths scores toward three stars, so a single five-star vote scores three point five, while real consensus climbs higher. No backend decides this; the math is in the realm code."

## 2:10–2:40 — Code + tests
Screen: repo files, `gno test` output (7 passing), README.
Narration: "The realm is three files: state and ranking in tavernguide.gno, rendering in render.gno, and seven tests covering registration, rating, re-rating, removal, owner-only updates, the exact smoothing math, and markdown sanitization. All passing, lint clean."

## 2:40–3:00 — Close
Screen: home page again.
Narration: "Tavern Guide: discover Gno.land realms, rate what you tried, and trust a leaderboard nobody can quietly edit. Live now on the Onyx testnet — link in the submission."

## Recording checklist
- [ ] Realm deployed and seeded (deploy.sh) before recording
- [ ] Browser zoom ~110%, dark mode off for readability
- [ ] Terminal font large; commands pre-typed in a scratch file
- [ ] Total runtime under 3 minutes; export 1080p MP4
- [ ] Upload unlisted/public to YouTube, paste link into SUBMISSION_DRAFT.md
