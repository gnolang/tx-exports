# Affinity graph and lineage map: design

A social graph on gno.land where people find each other progressively and form
clusters. It is a web of **affinity, not trust**: nobody vouches for anybody, nothing
is at stake, and the only signal that counts is reciprocity. Any realm can import the
data and use it instantly, run a scoped copy in its own ecosystem, or succeed it.

Measured 2026-12-09 against `gnolang/gno` master `4c8ca19` and the `chain/onyx` tag
`5cdbc25` (what onyx-1 runs, `v1.0.0-rc.0`). Every package here passes `gno lint` and
`gno test` on both.

## The chain, who imports what

```
p/moul/cow/v0            copy-on-write AVL (existing)
p/moul/lineage/v0        smart map: layers, lifecycle, heir, snapshots, Join   <- cow
p/moul/affinity/v0       ABI only: Edge, Reader, Rich, ValidateScope, MutualOf (stdlib only)
p/moul/affinity/graph/v0 the implementation                                    <- lineage, affinity
r/moul/affinity/v1       generation 1, the canonical graph (dir gen1)          <- graph
r/moul/affinity/v2       generation 2, the richer successor (dir gen2)         <- v1, graph
r/moul/affinity/examples/reader    imports v1 only, zero state
r/moul/affinity/examples/scoped    own "example:" graph, FOLLOW-attached to v1
r/moul/affinity/examples/snapshot  a contest pinned to v1 at its deploy
r/moul/affinity/examples/iface     imports the ABI only, takes any Reader
```

## Gale-Shapley, and why it is the wrong tool here

Gale-Shapley (deferred acceptance) gives a **stable one-to-one matching on a
bipartite market** in O(n²) proposals. It is proposer-optimal, receiver-pessimal, and
strategy-proof for proposers only. Every one of its premises fails for a social
network:

| Gale-Shapley assumes | a social network has |
|---|---|
| two sides (men/women, students/schools) | one side: anybody can match anybody. That is the **stable roommates** problem, and Irving (1985) showed an instance may have **no** stable matching at all |
| one partner each | people want several links: many-to-many **b-matching** (hospitals/residents generalised) |
| complete strict preference lists | sparse, tied signals: **SMTI**, where only weak stability is tractable and maximum stable matching is NP-hard |
| one global run over a fixed population | arrivals, departures, changing minds; on chain every step must be **incremental, local and gas-bounded** |

### What we do instead

1. **Preferences come from the graph, not from lists.** Both sides of a pair rank it
   by the same number, `Mutual(a,b) = min(w(a,b), w(b,a))` when both are positive.
   Ties and sparsity are native: no edge means no preference, not "last".
2. **Incremental local deferred acceptance over k = 8 slots.** `Propose(to)` is
   accepted when both sides have a free slot or a weakest match that the pair beats;
   the displaced match is dissolved. O(k) per transaction, four match lists touched at
   most.
3. **It cannot cycle, and that is the improvement.** Because preferences derive from
   one symmetric edge weight (ties broken by the pair key, a total order both ends
   agree on), every accepted proposal replaces, at each end, an edge strictly weaker
   than the one added. The multiset of matched edges rises in a fixed total order, so
   the dynamics terminate in a **stable b-matching**: no pair would both rather have
   each other than their weakest current match. Irving's no-solution instances need
   asymmetric cyclic preferences, which this model cannot express. Gale-Shapley's
   one-shot global stability becomes stability reached by local steps, for a market
   GS does not even cover.
4. **A bump cap anyway.** Weights move. Someone flapping a weight could keep
   displacing the same victim, so a person can lose at most `MaxBumps = 4` matches to
   other people's proposals per `BumpWindow = 1000` blocks; past that their list is
   protected and the proposal is refused with the block it unlocks at. Stability is
   therefore "stable up to the cap": an honest market never reaches it.

A match whose mutual affinity drops to zero (one side lowers, removes or vetoes) is
dissolved on that write; a changed score is updated at both ends.

## The graph model

- **Edge**: `(from, to, weight -100..100, height, scope)`. Scope `""` is global; any
  other scope is `[a-z0-9:_-]{1,32}`, so it is safe as a key segment and in markdown.
  A graph has a prefix and writes only scopes starting with it (`example:`).
- **Weight 0** removes the edge (a tombstone when a parent layer holds it).
- **Negative** means keep away: excluded from suggestions (both directions),
  clusters and matches, and it vetoes the pair.
- **Writes are always for the caller.** The realm passes its verified caller.
- **Suggest(a, n)**: two mutual hops, `score(c) = Σ_b Mutual(a,b)·Mutual(b,c)/100`,
  expanding the `HopFanout = 16` strongest ties at each hop, minus everyone a declared
  anything about and anyone keeping a away. At most 256 candidates scored, whatever
  the graph's size. One-sided crushes surface nobody: reciprocity is the anti-spam.
- **Clusters**: weighted label propagation recomputed on touch. Each mutual neighbour
  votes for its label with the tie's weight, the current label gets +1 so ties do not
  flip, the strongest label wins, ties go to the smallest address. A newcomer is their
  own label. Eventually consistent and approximate: a label moves only when its owner
  writes, is written about, or calls `Refresh`.

### Storage layout and bounds

One lineage map of strings, every key `table/scope/...`:

| row | value | bound |
|---|---|---|
| `o/<scope>/<from>/<to>` | `weight:height` | `MaxOut = 64` per person per scope |
| `i/<scope>/<to>/<from>` | same | anyone can add one; `In` reads address order, limit-capped |
| `m/<scope>/<a>/<b>` | mutual | only while > 0, both directions |
| `c/<scope>/<a>` | label | absent = own address |
| `x/<scope>/<a>` | `addr:score,...;bumps@window` | k = 8 |

Strings, not structs: an encoded row costs its bytes, a stored struct ~780 B more
(EFFECTIVE_GNO.md 2.1). Measured in the extend filetest: four declared edges forming
two mutual pairs, with match lists, labels and both indexes, took **29,387 B in v1**;
the tags and one profile **5,396 B in v2**. cow costs ~2 KB per row
(EFFECTIVE_GNO.md 2.3), the price of O(1) snapshots.

Gas bounds: a `Set` rewrites at most 2 edge rows, 2 mutual rows, 2 match lists, 2
labels, and walks at most `MaxOut` rows for the degree check and per relabel. A
`Propose` touches at most 4 match lists. Every read walk is capped (`MaxOut`,
`MaxList = 64`, `HopFanout`, `MaxSuggest = 20`).

## The lineage map

`p/moul/lineage`: an ordered string map on a cow tree, with a parent, a lifecycle and
heirs. README in that package; the decisions:

```
        Pause(heir)               Freeze()
Live ---------------> Paused     Live -----------> Frozen (forever)
  ^                     |
  +------ Resume() -----+  only until the heir has acted
```

- **Paused can return to Live, until the heir acts.** Once the heir has freed or
  migrated a row, the map is partly emptied and the heir holds the rest; resuming
  would silently lose data, so it is refused. Freeze needs Live, so a map handed to an
  heir can only be frozen after a resume, which is only possible while the heir did
  nothing.
- **The heir's two powers.** `Free(key)` deletes one row. `Migrate(n)` hands over up
  to `MaxMigrate = 64` rows, lowest keys first, tombstones included, and deletes them
  in the same call; the heir `Absorb`s them in the same transaction (its own rows win;
  a tombstone is kept only while its parent still has something to mask). The heir can
  never set a value in the parent. Calling `Migrate` until it returns nothing flattens
  a chain over several bounded transactions.
- **Values are strings.** Values cross realms (Migrate, Snapshot), and a cross-realm
  pointer is a mutation handle (gno borrow rules); an immutable string is not.
- **Depth bound**: `MaxDepth = 8` layers, checked at attach time. A miss reads through
  every layer, so it is the worst-case read multiplier.
- **Reader is minimal**: `Get`, `Has`, `Iterate`, `ReverseIterate` over `[start, end)`.
  No `Size`: the merged size costs a full walk; `LocalSize` is cheap and offered.
- **No API returns a `*Map`.** Views are value types with unexported fields and no
  writing method, the shape gno's own guide asks for.

### Measured: who gets the deposit back when the heir frees parent storage

`p/moul/lineage/testdata/heir_refund.txtar`, run on a real node (integration
harness) on master `4c8ca19` and again on the onyx tag `5cdbc25`. A third account
`payer` signs the heir's transactions; every fee is a flat 1,000,000 ugnot.

| tx (signed by payer) | parent realm | heir realm | payer balance |
|---|--:|--:|--:|
| before | | | 100,000,000 |
| heir `Free(k005)` | −2,079 B, refund 207,900 | | **99,207,900** (−fee +207,900) |
| heir `Migrate(10)` | −21,109 B, refund 2,110,900 | +20,028 B, fee 2,002,800 | **98,316,000** (−fee +108,100) |

So: **the signer of the transaction that frees the bytes receives the refund**, not
the heir realm and not the parent realm; a migration settles the net (parent refund
minus heir charge) to the signer, in one `STORAGE REFUND` line. Onyx: identical
except −2,075 B / 207,500 on the Free (its object encoding differs by 4 bytes).

### Measured: may a child realm hold a reference to a clone the parent owns?

**Yes.** Same txtar: realm `holder` stores `parent.Pin()` (a Reader over an O(1) cow
clone whose nodes the parent owns) in a package variable, across transactions; the
parent then overwrites every value and later migrates half its rows away, and the pin
still reads the old values. FOLLOW across realms works the same way (examples/scoped
keeps a View of v1 in its own state, tested).

**But the bill lands on the parent.** Taking the pin charged the parent realm 741 B
(reference counts on its nodes), and the parent's next full overwrite grew it by
41,107 B instead of replacing in place: the pinned nodes stay alive, in the parent's
storage, paid by whoever writes the parent next, and the parent has no way to release
a pin it does not hold. So v1 does **not** export `Pin`: its snapshots are kept inside
v1 (`Snapshot()` returns an id, `SnapshotReader(id)` reads it), capped at
`MaxSnapshots = 32`, and the owner can `DropSnapshot`. `Map.Pin` stays in the package
for realms that pin their own maps.

## The three upgrade paths

| path | parent | child's power over it | data moves | tested in |
|---|---|---|---|---|
| **Extend** (requirement 4) | v1 live, keeps receiving writes | none: v1 accepts base writes from the ONE realm its owner registered, attributed to the signer | never | `gen2/filetests/z_extend_filetest.gno` |
| **Paused + heir** | v1 paused, names v2 | Free, Migrate, nothing else | row by row, bounded | `gen1/filetests/z_heir*.gno`, `z_stranger_free_filetest.gno` |
| **Frozen + many heirs** | v1 frozen | none | never | `gen1/filetests/z_frozen*.gno` |
| Follow vs Snapshot | v1 live | none | never | `gen1/filetests/z_follow_vs_snapshot_filetest.gno`, example tests |

### Extend, and why OriginCaller is acceptable there and nowhere else

v2 calls `v1.ExtSet(cross, to, scope, weight)`. v1 attributes the edge to
`OriginCaller()`, the transaction signer, which is the confused-deputy vector in
general. It is acceptable here because all three hold:

1. only the realm the owner registered with `AllowExtension` reaches it, read off
   the crossing frame (`cur.Previous().PkgPath()`), so no other realm can;
2. that realm was read before it was registered, and it refuses any caller that is
   not a direct user call (`IsUserCall`), so the signer **is** its caller;
3. there is no address parameter: an extension can only ever write the signer's own
   edge.

Revoking is `AllowExtension("")`.

## Decisions taken without asking

1. **Paths.** Non-`x/` as the brief names them: `p/moul/lineage/v0`,
   `p/moul/affinity/v0`, `p/moul/affinity/graph/v0`. The realms are generations of one
   upgrade chain, so they carry the brief's v1 and v2 in their module lines and live in
   `gen1/` and `gen2/` (precedent: `r/moul/x/upgrade/*/impl/gen0`, `gen1`). New p/
   packages start at v0, the repository rule.
2. **Public realms.** v1, v2, examples/reader and examples/iface are public, each with
   its reason in gnomod.toml (imported by the next generation, by the filetests that
   prove cross-realm behaviour, or taking a Reader no transaction can carry). Measured:
   a private realm "is private and cannot be imported", filetests included.
   examples/scoped and examples/snapshot stay private.
3. **Owner = deployer**, read from `OriginCaller()` in `init`, the one moment it names
   only the MsgAddPackage signer, so the same source owns itself on onyx and on
   mainnet. Under `gno test` and in filetests init runs with no transaction and
   OriginCaller is empty (measured); then the owner falls back to moul's address.
4. **iface is stateless**: its Render documents; `Teams`/`RenderTeams` take the Reader
   as an argument. Storing another realm's Reader would need a `maketx run` to set it.
5. **The bump cap protects the displaced person**, not the proposer: being bumped is
   what you did not choose.
6. **cow, not bptree**, as the brief asks: it is what makes Snapshot O(1). At ~2 KB a
   row it is the expensive choice; a lineage on bptree would be ~4x cheaper with no
   snapshots.

## Limits, said plainly

- Clusters are approximate and lag until touched. There is no member list per
  cluster (it would be an unbounded index); `Cluster(a)` is a label.
- `In` is unranked and capped: anybody can add an in-edge to anybody.
- A child graph needs a lineage-backed parent (`View.KV()`); a foreign
  `affinity.Reader` can be read and composed, not layered over.
- A pin of a non-root layer pins that layer only; pin a root for a frozen view.
- Paused v1 loses data for its own readers as the heir migrates: that is what
  retiring means. Consumers move to the heir; FOLLOW-attached heirs read the same
  answers throughout (tested).
