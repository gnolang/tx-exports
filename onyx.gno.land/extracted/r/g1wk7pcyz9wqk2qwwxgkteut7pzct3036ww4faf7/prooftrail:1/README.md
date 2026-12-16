# ProofTrail — verifiable daily shipping, on Gno.land

> "I shipped every day for 30 days" is easy to claim after the fact and
> impossible to check. ProofTrail makes the claim verifiable.

ProofTrail is a commit–reveal daily shipping ledger for builders, written as
a single Gno realm. No backend, no database, no funds held.

## How it works

1. **Commit (morning)** — post `HashNote(note, salt)` for today:
   `sha256(len(note) + ":" + note + ":" + salt)`. The length prefix makes
   the encoding unambiguous (text cannot be shifted across the note/salt
   boundary at reveal). Salt must be at least 8 characters, or the secret
   note would be guessable from the hash. The note stays secret; the hash
   and the UTC day are fixed on-chain forever.
2. **Reveal (within 7 days)** — open `note + salt`. The realm recomputes the
   hash. A match proves the note existed on the commit day — it cannot have
   been written in hindsight.
3. **Endorse** — any other registered builder can vouch for a revealed
   entry, once per entry. Self-endorsement is rejected.
4. **Streaks** — consecutive UTC days with *revealed* entries, computed from
   realm state. An unrevealed commit never counts; it just expires.
   `Render()` is the public leaderboard on gnoweb.

One commit per builder per UTC day. Commits can never be edited or deleted.
User text is escaped before rendering (no markdown/table injection).

## API

| Function | What |
|---|---|
| `Register(name)` | Claim a unique display name (1–32 chars, case-insensitive) |
| `Commit(commitHash)` | Post today's commitment (64-char lowercase hex, from `HashNote`) |
| `Reveal(day, note, salt)` | Open a commitment (note 1–280 chars, salt ≥8 chars, ≤7 days after commit) |
| `Endorse(builderAddr, day)` | Vouch for another builder's revealed entry |
| `HashNote(note, salt)` | Read-only helper: the exact hash `Reveal` verifies |
| `Today()` | Current UTC day number |
| `GetBuilder(addr)` / `GetEntry(addr, day)` | Read views |
| `Render(path)` | Public leaderboard |

## Tests

15/15 passing with the official toolchain (gno v1.8.1), `gno lint` clean,
`gno fmt` applied. Coverage includes the commit/reveal roundtrip, reveal
window expiry, streaks (incl. yesterday grace and unrevealed commits never
counting), endorsement rules, hash-encoding ambiguity, short-salt and
blank-note rejection, case-insensitive name uniqueness, hash format edges,
and markdown/HTML escaping plus leaderboard ranking in `Render()`.

Run them (deps resolve from a local gnolang/gno checkout):

```bash
git clone --depth 1 --branch v1.8.1 https://github.com/gnolang/gno.git
cp -r prooftrail gno/examples/gno.land/r/demo/prooftrail
cd gno/examples && GNOROOT=$PWD/.. gno test -v ./gno.land/r/demo/prooftrail
```

## Status / honesty box

- [x] Realm + 15/15 tests green locally, lint clean (15 Dec 2026)
- [ ] Deployed on Gno.land testnet (Onyx) — needs a deployer key + faucet
      testnet GNOT (hCaptcha, human step). See `DEPLOY.md`.
- [ ] Demo video of the deployed realm
- [ ] DoraHacks submission

Built for the **Gnome Tavern Hackathon** (DoraHacks; submissions close
18 Dec 2026 01:00 UTC). MIT license.
