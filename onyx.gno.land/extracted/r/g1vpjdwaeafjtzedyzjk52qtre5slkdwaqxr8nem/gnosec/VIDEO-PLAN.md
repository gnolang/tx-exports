# GnoSec — Demo Video Plan (2 minutes)

Target: ≤2 minutes, English voiceover or on-screen text + subtitles. Screen recording is enough — no face needed.

## Outline

**[0:00–0:20 — THE PROBLEM]**
Show a Discord screenshot / text: "audit finding posted in chat, fixed somewhere, no public record."
Voiceover: "Gno realms are immutable and public. But findings about them live in chat threads. When something gets fixed, there's no public record tying the fix to the report."

**[0:20–0:50 — THE BOARD, live on Onyx testnet]**
Screen: gnoweb page of the deployed realm.
- Render page: counts by severity and status, findings list.
- Actions tab: post a real finding (pick a real Tavern realm you actually looked at — say which one on camera).
Voiceover: "GnoSec is a realm that IS the record. Post a finding, it gets an ID. Anyone can acknowledge it. Only the reporter can mark it fixed or dismiss it."

**[0:50–1:20 — THE LIFECYCLE, on-chain]**
Screen: terminal / Actions tab, three calls in sequence.
1. `PostFinding` → returns ID.
2. `Acknowledge` → status changes to acknowledged (refresh Render page).
3. `MarkFixed` → status changes to fixed (refresh Render page).
Voiceover: "Every step is a transaction. The board you see is the chain state — not a database I control."

**[1:20–1:50 — WHAT IT IS NOT + WHY IT'S SIMPLE]**
Screen: repo README "Honest limitations" section.
Voiceover: "No coin custody, no bounties in the realm — that's a different product. Findings are append-only: a wrong finding gets dismissed, never erased. That's the point of an audit trail."

**[1:50–2:00 — CLOSE]**
Screen: repo URL + deployment link.
Voiceover: "GnoSec. The finding is on-chain, next to the code it's about. Repo and testnet deployment in the description."

## Recording checklist

- [ ] Realm deployed on Onyx and loading in gnoweb before recording
- [ ] One REAL finding prepared (a genuine observation about a real realm — not invented)
- [ ] Voiceover clear, or clean on-screen text + subtitles if no voice
- [ ] Show the terminal commands AND the Render page updating (proof it works)
- [ ] End card: repo link + `https://onyx.testnets.gno.land/r/<your-g1-address>/gnosec`
- [ ] Upload public (YouTube, unlisted is fine as long as the DoraHacks submission can view it)
