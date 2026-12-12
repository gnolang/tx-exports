# Tavern Guide

An on-chain directory of Gno.land realms. Builders register their realm, visitors rate it 1–5 stars and leave a short review, and the realm itself renders a leaderboard of what the community actually likes. There is no off-chain backend, no database, and no admin key: every rule below is enforced by the Gno code in this repository.

Built for the **Gnome Tavern Hackathon** (Gno.land, December 2026) on the **Onyx testnet** (chain `onyx-1`).

- **Live deployment:** `gno.land/r/g1hlt0hsnl6mvyu02kere6zra39ylhkr3ad8an44/tavernguide` — browse it at https://latest.testnets.gno.land/r/g1hlt0hsnl6mvyu02kere6zra39ylhkr3ad8an44/tavernguide
- **Tests:** 7/7 passing (`gno test`), `gno lint` clean, verified with Gno v1.8.0.

## Why this exists

Gno.land already has games, DeFi experiments, DAOs and tools — but a newcomer (or an AI agent) landing on the testnet has no single place to discover them or to see which ones people trust. Tavern Guide is that place: a community-curated, Sybil-resistant directory that lives entirely on-chain, so its rankings cannot be quietly edited by a website operator.

## How it works

1. **Register** — `RegisterRealm(name, realmPath, category, description)` adds a realm (`gno.land/r/...` or `gno.land/p/...`) under one of six categories: `game`, `defi`, `social`, `tool`, `dao`, `other`. A realm path can be registered only once.
2. **Rate** — `Rate(entryID, stars, review)` gives 1–5 stars plus an optional review (max 1000 chars). One rating per address per entry; rating again replaces your previous rating and adjusts the totals. **Owners cannot rate their own entry.**
3. **Update** — `UpdateEntry(entryID, category, description)` lets the owner revise the listing. Name and path are immutable, so ratings stay attached to the thing people reviewed.
4. **Withdraw** — `RemoveRating(entryID)` removes your rating and its effect on the totals.
5. **Browse** — `Render` serves four pages: home (top 10 + newest), `top` (full leaderboard), `c/{category}`, and `e/{id}` (entry page with every review). The pages are plain markdown, so both humans in gnoweb and AI agents reading `Render` output can use them.

## Ranking that resists gaming

The leaderboard score smooths each entry's average toward a 3.0-star prior with the weight of 3 ratings:

```
score = (sum*100 + 300*3) / (ratingCount + 3)
```

A single 5-star vote scores 3.50, while three ratings of 5/4/5 score 3.83 — real consensus beats a lone fan. Ties break by rating count, then by entry id. The formula is in the code (`smoothed` in `tavernguide.gno`) and covered by tests, not hidden in a backend.

User text is sanitized before rendering (newlines, pipes and link syntax are neutralized), so a review cannot inject markdown links or break the tables.

## Try it (Onyx testnet)

Get free test GNOT from the faucet: https://faucet.gno.land (pick **ONYX-1**, 100 GNOT per claim). Then, with `gnokey`:

```sh
REMOTE=https://rpc.onyx.testnets.gno.land:443
PKG=gno.land/r/g1hlt0hsnl6mvyu02kere6zra39ylhkr3ad8an44/tavernguide

# Register your realm
gnokey maketx call -pkgpath "$PKG" -func RegisterRealm \
  -args "My Realm" -args "gno.land/r/<your-address>/myrealm" \
  -args "game" -args "What it does, in one line" \
  -gas-fee 100000ugnot -gas-wanted 10000000 \
  -broadcast -chainid onyx-1 -remote "$REMOTE" yourkey

# Rate entry 1
gnokey maketx call -pkgpath "$PKG" -func Rate \
  -args 1 -args 5 -args "Tried it, works great" \
  -gas-fee 100000ugnot -gas-wanted 10000000 \
  -broadcast -chainid onyx-1 -remote "$REMOTE" yourkey

# Read the leaderboard without a wallet
gnokey query vm/qrender -data "$PKG" -remote "$REMOTE"
```

Or just open the realm in gnoweb and use the `$help` links on each page.

## Run the tests

Requires the Gno toolchain v1.8.0 (Go 1.25+). `gno test` resolves the `gno.land/p/nt/...` imports from a local Gno checkout, so run from a copy inside it:

```sh
cp -r . $GNOROOT/examples/gno.land/r/tavernguide
cd $GNOROOT/examples/gno.land/r/tavernguide
gno test . -v   # 7 tests: registration, validation, rating, re-rating,
                # removal, owner-only updates, leaderboard smoothing, rendering
gno lint .
```

## Deploy your own copy

`deploy.sh` in this repo does the whole flow: balance check, `addpkg` simulation, broadcast, funding a second key, and seeding demo entries and ratings. It uses disposable testnet keys created for this entry — generate your own with `gnokey add` and claim faucet GNOT before running it.

## Architecture

- `tavernguide.gno` — state (three AVL trees: entries, ratings, registered paths), the four crossing functions, getters, and the ranking math.
- `render.gno` — `mux` routes for home / top / category / entry pages, markdown tables, and output sanitization.
- `tavernguide_test.gno` — 7 tests covering every rule above, including exact smoothed-score values and markdown-injection sanitization.

Events (`EntryRegistered`, `EntryUpdated`, `EntryRated`, `RatingRemoved`) are emitted for indexers and agents that want to follow the guide without polling `Render`.

## Roadmap after the hackathon

- Verified-owner badge: prove you control the registered realm's deployer address.
- Category feeds and a "rising this week" board from rating timestamps.
- Mainnet deployment with the same code, plus a small static frontend that only reads `Render`.

## Disclosure

This entry was built with AI assistance (Muse, an AI agent) under the direction of the submitter. Every line was reviewed, formatted, linted and tested before submission; the code and tests are original work for this hackathon.
