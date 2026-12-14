# Mochi Maze

A tiny cat, two lost yarn balls, and one locked garden gate — a maze
that lives entirely on-chain on [Gno.land](https://gno.land). Every
step is a transaction; the maze, the yarn, the locked exit and the
leaderboard all live in realm state. No tokens, no custody, no
randomness to argue about: pure deterministic game logic you can read
in one file.

Built for the **Gnome Tavern Hackathon** (DoraHacks × Gno.land,
23 Nov – 18 Dec 2026).

> Unofficial project. Mochi Maze is an independent hackathon entry and
> is not affiliated with, endorsed by, or connected to Gno.land, the
> Gno team, or DoraHacks.

## How to play

```
#########
#S..#...#
#.##.#Y.#
#....#..#
#.####.##
#Y......#
#.##.#..#
#....#.E#
#########
```

1. Call `Start` to begin at the entrance (`S`).
2. Call `Move` with `up`, `down`, `left` or `right` (WASD and
   north/south/east/west also work) to step one tile. Hedge walls
   (`#`) block you — the call panics and your step count is untouched.
3. Pick up both yarn balls (`Y`). The exit gate (`E`) stays locked
   until you carry all the yarn, so the short path is a trap: you must
   detour for the second ball.
4. Finish in as few steps as you can. Your best finished run is kept
   on the leaderboard (top 10, ties broken by who arrived first).

Each call returns the board with your cat (`@`), collected yarn
removed, and your step/yarn counters — so the game is fully playable
from `gnokey` output or the realm's Actions tab.

## Why this design

- **Deterministic and verifiable.** The maze is hand-designed and
  machine-verified solvable (BFS); the optimal route is 18 steps and
  is proven end-to-end in the test suite.
- **No funds at risk.** The realm never holds or moves coins, so
  there is nothing to drain and no house bankroll to trust.
- **Caller identity done right.** Player identity comes from
  `cur.Previous().Address()` behind a live-realm guard
  (`cur.IsCurrent()`), so an intermediary realm cannot move your cat.
- **One readable file.** All logic — movement, yarn tracking, locked
  exit, leaderboard sorting, ASCII rendering — is in
  `mochi_maze.gno`, with `mochi_maze_test.gno` covering walls, locked
  exits, the optimal route, and leaderboard ordering.

## Run the tests

Requires the Gno toolchain (developed against **gno v1.8.1**):

```sh
# install the toolchain (see https://docs.gno.land for options)
gno test -v .
```

Expected: 5 tests pass (`TestStartAndWall`, `TestMoveBeforeStart`,
`TestOptimalRouteFinishes`, `TestExitLockedWithoutYarn`,
`TestLeaderboardAndStatus`).

To play locally with hot reload:

```sh
gnodev .
# open http://localhost:8888 and click into the realm
```

## Deploy to the Onyx testnet

Network: **Onyx**, chain ID `onyx-1`, RPC
`https://rpc.onyx.testnets.gno.land:443`, faucet
https://faucet.gno.land, explorer https://onyx.testnets.gno.land.
Realm paths on Onyx live under your own address namespace.

```sh
# 1. Create a dedicated testnet key (never reuse for real funds)
gnokey add mochi-dev
gnokey list            # note the g1... address

# 2. Fund it from https://faucet.gno.land (select Onyx; hCaptcha step)

# 3. Point the module at your namespace
#    in gnomod.toml: module = "gno.land/r/<g1-address>/mochi-maze"

# 4. Deploy
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<g1-address>/mochi-maze" -pkgdir . \
  -gas-fee 20000ugnot -gas-wanted 10000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  mochi-dev

# 5. Play
gnokey maketx call \
  -pkgpath "gno.land/r/<g1-address>/mochi-maze" -func Start \
  -gas-fee 10000ugnot -gas-wanted 10000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  mochi-dev
gnokey maketx call \
  -pkgpath "gno.land/r/<g1-address>/mochi-maze" -func Move -args '"down"' \
  -gas-fee 10000ugnot -gas-wanted 10000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  mochi-dev
```

Live realm: _to be filled in after deployment_
(`https://onyx.testnets.gno.land/r/<g1-address>/mochi-maze`).

## Layout

```
mochi-maze/
├── gnomod.toml          # module path (set to your namespace to deploy)
├── mochi_maze.gno       # the realm: game logic + Render page
├── mochi_maze_test.gno  # gno tests
└── README.md
```

## Roadmap (retention phase)

- Rotating maze variants (mirrored/rotated layouts per season)
- Daily challenge seed with its own leaderboard
- Cosmetic cat avatars rendered in the board output
- Mainnet deployment once the testnet season proves out

## License

MIT
