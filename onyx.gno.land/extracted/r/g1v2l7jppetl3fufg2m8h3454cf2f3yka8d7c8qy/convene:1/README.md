# Convene — on-chain event RSVPs with waitlists

**Convene is a Gno.land realm that runs event guest lists entirely on-chain.**
Create an event with a fixed capacity, share its page, and the realm keeps the
list: confirmed spots, a fair first-in-first-out waitlist, automatic promotion
when someone cancels, and organizer check-in at the door. No backend, no
database, no coins — the realm's `Render` page on gnoweb *is* the event board,
and every rule is enforced by the code, not by a host's spreadsheet.

Built for the **Gnome Tavern Hackathon** (Gno.land, DoraHacks). Target network:
**Gno.land testnet Onyx (`onyx-1`)**.

## Why this exists

Every community runs events with RSVP lists, and every list breaks the same
ways: the host edits it by hand, waitlisted people get skipped by whoever asks
loudest, and nobody can verify who actually had a spot. Convene moves the list
into a realm where the rules are public and the promotion order is mechanical:
first in, first out, in the same transaction that frees the spot.

## How it works

| Function | Who | What it does |
| --- | --- | --- |
| `CreateEvent(title, startsAt, capacity)` | anyone | Opens an event, returns its id. Title 1–80 chars, capacity 1–1000, start must be in the future. |
| `RSVP(id)` | anyone but the organizer | `confirmed` while spots remain, otherwise `waitlisted:N` with your queue position. One spot per address. |
| `CancelRSVP(id)` | guests | Removes you. If you held a confirmed spot, the first waitlisted guest is promoted in the same call. |
| `CheckIn(id, guest)` | organizer only | Marks a confirmed guest as arrived. Double check-in is rejected. |
| `CancelEvent(id)` | organizer only | Cancels the event; it takes no new RSVPs afterwards. |
| `GetEvent(id)` / `Status(id, who)` | anyone | Read-only queries for frontends and other realms. |
| `Render(path)` | gnoweb | `""` is the board with all events; `"<id>"` is one event's page with its confirmed and waitlist rosters. |

## Rules the realm enforces

- One RSVP per address per event — no duplicates, no queue jumping.
- The organizer hosts; they cannot RSVP to their own event.
- Waitlist promotion is strictly FIFO and happens atomically with the cancel.
- Only the organizer can check guests in or cancel the event.
- A cancelled event accepts no new RSVPs, and check-in stops with it.

## Run it locally

Prerequisite: the Gno toolchain, **v1.8.0**.

```sh
# Install the toolchain (precompiled binaries, sha256-verified by the installer)
curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh | sh
export PATH="$HOME/.gno/bin:$PATH"
```

> **GNOROOT note (v1.8.0 prebuilt binaries):** the release binaries have their
> `GNOROOT` baked to the CI path `/__w/gno/gno`, so `gno test` fails with
> `unable to load "/__w/gno/gno/gnovm/stdlibs"` on a clean machine. Point
> `GNOROOT` at a v1.8.0 source checkout to fix it:
>
> ```sh
> git clone --depth 1 --branch v1.8.0 https://github.com/gnolang/gno.git ~/gno-src
> export GNOROOT="$HOME/gno-src"
> ```

Then, from this directory:

```sh
gno fmt ./...
gno lint ./...   # clean
gno test ./...   # 6 tests: validation, RSVP/waitlist, promotion, check-in, cancel, render
```

Local chain with the web UI (hot reload, pre-funded dev accounts):

```sh
gnodev .   # realm served at http://localhost:8888
```

## Deploy to Onyx testnet

The realm path contains the deployer's address, so deployment is a short
runbook: create a key, fund it from the faucet, rename the module, publish,
then seed one demo event. Full commands with the exact flags are in
[DEPLOY.md](DEPLOY.md). Test GNOT comes from https://faucet.gno.land — no real
funds are involved at any step.

## Design notes

- **No coin handling on purpose.** RSVP lists don't need escrow; leaving the
  banker out removes the entire payment-attack surface. The realm never
  touches user funds.
- **Core logic is chain-free.** All rules live in plain functions that take the
  caller as a string; the exported crossing functions only read the caller from
  the realm context (`cur.Previous().Address()`) and delegate. That is why the
  test suite can exercise promotion, permissions and edge cases directly.
- **Titles are sanitized** (newlines stripped) so a crafted title cannot break
  the board's Markdown layout.
- **State is boring on purpose:** one slice of events, addresses as strings,
  a check-in map. Easy to audit, easy to reason about — which is the point of
  putting a guest list on-chain in the first place.

## License

MIT
