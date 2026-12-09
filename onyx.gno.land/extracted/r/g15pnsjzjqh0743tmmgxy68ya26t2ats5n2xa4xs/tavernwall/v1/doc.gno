// Package tavernwall is the Tavern Wall game realm: a shared 128x128 pixel
// wall where players paint pixels, earn ale points, spend them on tools and
// upgrades, form guilds and compete over 7-day seasons. All rules and all
// state live here; the chain is the backend.
//
// State is storage-conscious: the wall is 64 lazily-allocated 16x16 chunks;
// per-player and per-guild "pixels standing" counters are maintained on every
// overpaint so season results are O(1); charges refill lazily from block time.
// User actions never delete state (the storage-deposit refund rule), so chunks
// are never shrunk or freed.
//
// Phase 3 implements: Register, Paint, PaintMany, charges, points (with the
// daily cap), overpaint + standing counters, events, the read API and a basic
// Render. Tools, upgrades, guilds, quests, invites, seasons-archive, brushes
// and the full Render pages are layered on in later phases.
package tavernwall
