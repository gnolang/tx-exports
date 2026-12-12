# DoraHacks submission draft — Tavern Guide

## Title
Tavern Guide — an on-chain directory of Gno.land realms

## Short description (for the listing card)
A community-curated directory of Gno.land realms with 1–5 star ratings, reviews, and a gaming-resistant leaderboard — computed entirely on-chain, readable by humans and AI agents alike.

## Full description

Gno.land already has games, DeFi experiments, DAOs and tools, but a newcomer landing on the testnet has no single place to discover them or see which ones people trust. Tavern Guide is that place.

Builders register their realm under one of six categories (game, defi, social, tool, dao, other). Visitors rate entries 1–5 stars and leave short reviews. The realm renders a home page with the top 10 and newest arrivals, a full leaderboard, per-category boards, and an entry page with every review — all as plain markdown from `Render`, so gnoweb users and AI agents read the same pages.

The ranking is designed to resist gaming, with every rule enforced on-chain:
- One rating per address per entry; re-rating replaces your previous vote and adjusts the totals.
- Entry owners cannot rate their own realm.
- The leaderboard smooths each average toward a 3.0-star prior (weight 3), so one 5-star vote (3.50) cannot beat three ratings of 5/4/5 (3.83).
- A realm path can be registered only once, and name/path are immutable so ratings stay attached to what people reviewed.
- User text is sanitized before rendering, so reviews cannot inject markdown links.

Events (EntryRegistered, EntryRated, EntryUpdated, RatingRemoved) let indexers and agents follow the guide without polling.

## Tech stack
- Gno (realm language), Gno.land Onyx testnet (`onyx-1`)
- `gno.land/p/nt/avl/v0` for state, `gno.land/p/nt/mux/v0` for Render routing, `gno.land/p/nt/ufmt/v0`
- Gno toolchain v1.8.0; 7/7 tests passing, `gno lint` clean

## Links
- Live deployment (Onyx testnet): https://latest.testnets.gno.land/r/g1hlt0hsnl6mvyu02kere6zra39ylhkr3ad8an44/tavernguide
- Realm path: `gno.land/r/g1hlt0hsnl6mvyu02kere6zra39ylhkr3ad8an44/tavernguide`
- Public repository: [REPO_URL — to fill after GitHub push]
- Demo video: [VIDEO_URL — to fill after upload]

## What to try in the demo
1. Open the realm home page: leaderboard, categories, newest arrivals.
2. Open an entry page and read its reviews.
3. Register a realm with the `$help` link (or the gnokey commands in the README).
4. Rate it from a second address and watch the smoothed score move.
5. Try rating your own entry — the realm rejects it.

## Disclosure
Built with AI assistance (Muse) under the submitter's direction; all code reviewed, linted and tested (7/7) before submission. Original work for this hackathon.
