# Gnoël

Twenty-four riddles, sealed guesses, and one very small VM. Gnoël is an Advent calendar for Gnomes: the organizer opens each door with a transaction, and every opened door stays playable. GnoWeb serves the calendar, a page for each riddle, its public seals, and the Nice List. The [rich app](https://moul.github.io/gno-contracts/advent/) adds the wallet flow, personal progress, and a live calendar.

[GnoWeb on Onyx](https://onyx.testnets.gno.land/r/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/advent/v3) · [Season v1 on Onyx](https://onyx.testnets.gno.land/r/g1f4k94fjje9tpeekkrnyv2qc7stwxdqp9vcfjg8/advent/v1) · [GnoWeb beta](https://gno-staging.moul.p2p.team/r/moul/advent/v1) · [Rich app beta](https://moul.github.io/gno-contracts/advent/?net=moul-dev)

## Play

Connect Adena or use a local gnokey account. Get test GNOT from the [Onyx faucet](https://onyx.testnets.gno.land/faucet). Choose an open door and type an answer. Outer ASCII whitespace is ignored. Spelling, accents, and case matter.

Each address can have one pending guess per door. A player can replace it before review. A miss allows a new guess. A solve earns one point and closes that door for the solver. The Nice List shows the first 24 scores, with address order breaking ties. A day’s solve count is the number of addresses that solved it.

## Open doors and review seals

From v3 the organizer is the fleet agent `g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv` on every chain. Publishing and corrections belong to a set of publishers, verdicts to a set of oracles, and both sets start as the fleet agent and `g1p7lnpxdq2u7dff8pt3m69h2m53kqy2h8vr94et`. Only the organizer edits them, with `AddPublisher`, `RemovePublisher`, `AddOracle` and `RemoveOracle`; `Publishers()` and `Oracles()` list them. v1 pinned one key per role, and when that key went out of reach with five doors open nobody could publish day 6: a set is so that losing one key never strands the calendar again. The companion lives in [tools/gnoel](../../../tools/gnoel). It prints commands by default and invokes gnokey interactively with `-run`.

## Carried over from v1

v3 starts closed to guesses and reviews, and the organizer copies the v1 season in. v1 is a private realm, which no realm can import, so the organizer reads its public rows over RPC and sends them verbatim; v3 checks their shape, their order and v1's solve count, and anyone can compare `Calendar()` and `Attempts(day, start)` on both realms row for row. `gnoel migrate` builds the calls and resumes where v3 stands:

```sh
go -C tools tool gnoel migrate -signer agent             # print the transactions
go -C tools tool gnoel migrate -signer agent -run -finish
```

- `MigrateDoor(row, publicKey)` opens a door from v1's `Calendar()` row: same title, clue and review time. An empty `publicKey` keeps v1's key; another re-keys the door for every guess sent from now on.
- `MigrateSeals(day, rows)` appends up to 32 rows of v1's `Attempts`, under v1's IDs, and returns how many are left. gnoel sends 8 per transaction, about 125M gas.
- `FinishMigration()` opens guesses and reviews once every door holds its seals.

**The rule for pending guesses: only seals v1 had already reviewed come over.** A guess still awaiting review on v1 was sealed for v1's realm and v1's oracle, so it does not move; that door shows as unplayed on v3 and its player sends the guess again there. Solves, misses, attempt counts of reviewed seals and the Nice List carry on unchanged. Each copied seal keeps v1 as its origin, so the rich app still dates every solve, and its first-solve bonus, from the v1 transaction that sent it.

Create a private key and its public companion outside the checkout:

```sh
go -C tools tool gnoel keygen -key /path/to/private/gnoel.pem
```

Open a door with one transaction. The tool schedules the first review one hour after the door opens. Use absolute paths because Go executes the tool from `tools/`.

```sh
go -C tools tool gnoel publish -day 1 -title 'A Tiny Runtime' \
  -clue /path/to/door-01.txt -public /path/to/private/gnoel.pem.public -run
```

For a typo in an open door, send the corrected clue as a text file. The title, review schedule, oracle key, attempts, and scores are kept.

```sh
go -C tools tool gnoel edit -day 1 -clue /path/to/door-01.txt -run
```

Keep a private solutions JSON file beside the PEM. Each entry contains the winning strings and the key used for that door. You can reuse the key across doors or rotate it for a new door.

```json
{
  "1": {"key": "gnoel.pem", "answers": ["example answer", "accepted variant"]}
}
```

Run the oracle every 15 minutes. Its first observation of each seal starts a one-hour waiting period. A replacement restarts the hour. The oracle keeps its observation timestamps alongside the private solutions file and reviews consecutive eligible guesses in order. Supply `-day N` to review only one door. Omit `-run` to inspect the proposed transactions.

```sh
go -C tools tool gnoel review -solutions /path/to/private/solutions.json -run
```

## Open doors from a plan, unattended

From 2026-12-05 the doors open by themselves, from a private plan folder the organizers edit. A script follows it, not a person and not an agent. The folder never enters this repository, because `answers.txt` is the solution. [tools/gnoel/testdata/plan](../../../tools/gnoel/testdata/plan) shows the layout with fake doors:

```
plan.toml           chain_id, rpc (ordered fallbacks), realm, signer, gnokey_home, door_key,
                    rotate_door_key, old_door_keys, timezone
days/NN/door.toml   title, status (accepted, draft or skip), optional publish_at (RFC3339)
days/NN/clue.md     the clue
days/NN/answers.txt accepted answers, one per line
```

A door without `publish_at` opens at 00:00 on its day of December, in the plan's timezone (Europe/Paris by default). `gnoel daily` reads the calendar once, publishes every due door that is `accepted` and not yet open with `door_key`, sends `UpdateClue` when an open door's clue differs from `clue.md`, then reviews the pending guesses against `answers.txt`. A due `draft` is never published and is reported; a `skip` is logged. A title cannot change on chain, so a title difference is only reported. Without `-run` it prints what it would do, and `-now` plans against another time in a dry run.

```sh
go -C tools tool gnoel plan-check -plan /path/to/plan          # table of doors, never the answers
go -C tools tool gnoel daily -plan /path/to/plan               # dry run
go -C tools tool gnoel daily -plan /path/to/plan -run          # what the timer runs
```

Each door pins its own key. `door_key` must match the key on the latest open door, unless `rotate_door_key = true`, which is how the fleet opens day 6 with a key of its own while doors 1 to 5 keep v1's. Reviews pick, per door, whichever of `door_key` and `old_door_keys` matches the key that door pins.

It exits 0 when the chain matches the plan, 1 on an error, and 2 when a human must decide (a due door that is not accepted, a title mismatch, a door key that differs without `rotate_door_key`, pending guesses on a door whose key the plan does not hold), always with a one-line summary on stderr. Running it every 15 minutes is safe: every action is decided from the chain's state. Observation times for the review window live in `$XDG_STATE_HOME/gnoel/observed.json`.

The signer must sign without a terminal. Use a dedicated key, listed with `AddPublisher` and `AddOracle`, whose passphrase is empty, and set `insecure_password_stdin = true` so gnokey reads that empty passphrase from the service's null stdin. gnoel itself never reads a passphrase. On the host that holds that key, install the pair in [tools/gnoel/systemd](../../../tools/gnoel/systemd), replace the `/path/to` placeholders, then:

```sh
mkdir -p ~/.config/systemd/user
cp tools/gnoel/systemd/gnoel-daily.service tools/gnoel/systemd/gnoel-daily.timer ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user start gnoel-daily.service && journalctl --user -u gnoel-daily -n 50
systemctl --user enable --now gnoel-daily.timer
loginctl enable-linger "$USER"
```

For the GnoDev beta, add `-chain moulstaging-1 -rpc https://rpc.gno-staging.moul.p2p.team -realm gno.land/r/moul/advent/v1`. On a paused GnoDev, a review becomes available once a new block carries a timestamp past the cutoff. Use `-signer` for your gnokey name. A terminal-only player can use `gnoel seal -day N -address g1… -answer /path/to/guess.txt`. Add `-replace` for a pending guess.

## What the public sees

The browser generates a fresh 32-byte random salt for every guess. SHA-256 binds the answer and salt to the network, realm, door, and wallet address. RSA-OAEP encrypts only the salt for the oracle, with the commitment as the OAEP label. The transaction contains the hash and ciphertext. The wallet sees those same fields.

The oracle decrypts the salt and tests the organizer’s accepted strings against the commitment. It publishes only a verdict for each ID. Anyone can read the commitments and verdicts. The oracle’s attestation is trusted. The private key can reveal the salts, so keep it and the solutions file out of Git and retain them for late guesses.

`Calendar()`, `Leaders()`, `Progress(address)`, and paginated `Attempts(day, start)` give clients a public view of the same state as GnoWeb. The oracle includes a fingerprint of each batch in its review transaction, so replacing a pending guess invalidates any review computed against the old seal.

## Versions

Each version asks [`r/moul/releases`](../releases) whether it is still the latest, under the project name `advent`. Its pages open with the registry's banner when it is not, and the home page links the [stage of every version](https://gno.land/r/moul/releases/v0:advent). From v2 on, `Publish`, `UpdateClue`, `Submit` and `ReplaceGuess` refuse once the version is past a deprecation sunset, yanked or vulnerable. `Review` only stops when the version is yanked or vulnerable, so the seals sent before a sunset still get their verdict. The role changes (`SetPublisher` and `SetOracle` in v2, the `Add` and `Remove` calls from v3) never stop, so a leaked key can be rotated on any version.

v3 replaces v1 on Onyx, where v2 never carried the game: v1's single organizer key went out of reach with doors 1 to 5 open, and v3 carried those doors over.

v0 and v1 predate the guard and cannot gain it: they are listed and labelled, and only the stage page says they are old. The project is opened by an owner call, not seeded, because the registry's code is frozen. On each chain, the address that should administer the calendar sends, in order:

```
NewProject("advent", "Gnoël, the advent calendar")
AddRelease("advent", "v0", "<v0 path>", "", "first calendar, its seals carried over to v1", "supported")
AddRelease("advent", "v1", "<v1 path>", "", "agent-managed doors, replaceable seals, first-solve points", "supported")
Deprecate("advent", "v0", "superseded by v1, which carried its seals over", <height>)
SetSuccessor("advent", "v0", "v1")
AddRelease("advent", "v2", "<v2 path>", "", "asks the registry for its banner and write guard", "draft")
```

v2 stays a draft until it carries the game. Then `SetStatus("advent", "v2", "supported", "")` makes it the latest, and `Deprecate("advent", "v1", ...)` gives v1 its sunset. On Onyx v3 takes that place: `AddRelease("advent", "v3", "<v3 path>", "", "publisher sets, the v1 season carried over", "supported")`, then `SetSuccessor("advent", "v1", "v3")`. v1 cannot read the registry, so its own pages never show the banner; the stage page and v3's home link say where the game went.

<!-- BEGIN GNOCONTRACTS FOOTER (generated by `make readmes`; do not edit below) -->

---

Part of **[moul/gno-contracts](https://github.com/moul/gno-contracts)** — moul's versioned gno.land contracts. See the repository for the full catalog, build/test tooling, and usage.

**On mainnet:** [![deployment status](https://gnoscope.com/_badges/shield/status/r/moul/advent/v2?network=mainnet)](https://gnoscope.com/realm/r/moul/advent/v2) [![transactions](https://gnoscope.com/_badges/shield/txs/r/moul/advent/v2?network=mainnet)](https://gnoscope.com/realm/r/moul/advent/v2) [![unique callers](https://gnoscope.com/_badges/shield/users/r/moul/advent/v2?network=mainnet)](https://gnoscope.com/realm/r/moul/advent/v2) [![deployed revision](https://gnoscope.com/_badges/shield/version/r/moul/advent/v2?network=mainnet)](https://gnoscope.com/realm/r/moul/advent/v2)

**Dependency graph:**

![gno.land/r/moul/advent/v2 dependency graph](https://raw.githubusercontent.com/moul/gno-contracts/main/_assets/gno.land/r/moul/advent/v2/deps.png)

> ⚠️ **Disclaimer:** provided as-is, without warranty; not security-audited. Full disclaimer: [DISCLAIMER](https://github.com/moul/gno-contracts/blob/main/DISCLAIMER.md).

<!-- END GNOCONTRACTS FOOTER -->
