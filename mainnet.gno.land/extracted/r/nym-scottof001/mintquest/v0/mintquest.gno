// Package mintquest is a fair-launch token launchpad where supply can only be
// minted by solving puzzles.
//
// Anyone can Launch a GRC20 token. After launch there is no owner and no
// admin mint: the only way new tokens come into existence is Solve, which
// replays a sliding-tile puzzle on-chain. Each player gets a puzzle derived
// from (token, player, player's solve count, block epoch), so a puzzle cannot
// be reused, shared between addresses, or solved in the browser and skipped.
//
// This is "proof of play", not proof of personhood: it makes every mint cost
// a real solve, a transaction, and a cooldown, and caps what one address can
// take. It does not stop someone who runs many funded wallets with a solver.
package mintquest

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nym-scottof001/slidepuzzle/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	// Decimals of every token launched here. Launch parameters are given in
	// whole tokens and scaled by unit.
	Decimals = 6
	unit     = int64(1_000_000)

	// EpochBlocks is how long a puzzle stays valid. A solution is accepted for
	// the current or the previous epoch, so a player always has between one
	// and two epochs (~6 to 12 minutes at ~3.5s blocks) to submit it.
	EpochBlocks = int64(100)

	// MaxMoves bounds the replay cost of a solution. Humans rarely solve
	// optimally, so the bound is generous.
	MaxMoves = 600

	MaxWholeSupply     = int64(1_000_000_000_000) // 1e12 whole tokens
	MaxCreatorShareBps = 1000                     // creator premine at most 10%
	MinPuzzleSize      = 3
	MaxPuzzleSize      = 4
	MinPuzzleDepth     = 5
	MaxPuzzleDepth     = 60
	MaxCooldownBlocks  = int64(100_000)
	MaxStartDelay      = int64(20_000)

	leaderboardSize = 10
	recentSize      = 10
)

type miner struct {
	addr       address
	solves     int64
	minted     int64
	lastHeight int64
	bestMoves  int
}

type solveRecord struct {
	addr   address
	amount int64
	moves  int
	height int64
}

type launch struct {
	token  *grc20.Token
	ledger *grc20.PrivateLedger

	name    string
	symbol  string
	creator address

	maxSupply    int64 // base units
	reward       int64 // base units per solve
	creatorShare int64 // base units minted to creator at launch
	maxPerAddr   int64 // base units, 0 = no cap
	cooldown     int64 // blocks between two solves of one address

	size  int
	depth int

	createdAt int64
	startAt   int64

	solves      int64
	miners      avl.Tree // address string -> *miner
	leaderboard []*miner // top miners by minted, descending
	recent      []solveRecord
}

var (
	launches    avl.Tree // symbol -> *launch
	order       []string // symbols in launch order
	nextTokenID seqid.ID
)

// Launch creates a new puzzle-minted token. Amounts are in whole tokens.
//
//   - maxSupply: hard cap, including the creator share.
//   - rewardPerSolve: tokens minted per solved puzzle.
//   - creatorShareBps: premine for the caller in basis points (max 1000 = 10%).
//   - puzzleSize: 3 (3x3) or 4 (4x4).
//   - puzzleDepth: scramble depth, 5..60. Higher is harder.
//   - cooldownBlocks: minimum blocks between two solves of the same address.
//   - maxPerAddress: max tokens one address can mint, 0 for no cap.
//   - startDelayBlocks: blocks before minting opens, so people can see it coming.
func Launch(
	cur realm,
	name, symbol string,
	maxSupply, rewardPerSolve int64,
	creatorShareBps int,
	puzzleSize, puzzleDepth int,
	cooldownBlocks, maxPerAddress, startDelayBlocks int64,
) {
	if launches.Has(symbol) {
		panic("mintquest: symbol already launched: " + symbol)
	}
	if maxSupply < 1 || maxSupply > MaxWholeSupply {
		panic("mintquest: maxSupply must be between 1 and " + strconv.FormatInt(MaxWholeSupply, 10))
	}
	if rewardPerSolve < 1 || rewardPerSolve > maxSupply {
		panic("mintquest: rewardPerSolve must be between 1 and maxSupply")
	}
	if creatorShareBps < 0 || creatorShareBps > MaxCreatorShareBps {
		panic("mintquest: creatorShareBps must be between 0 and 1000")
	}
	if puzzleSize < MinPuzzleSize || puzzleSize > MaxPuzzleSize {
		panic("mintquest: puzzleSize must be 3 or 4")
	}
	if puzzleDepth < MinPuzzleDepth || puzzleDepth > MaxPuzzleDepth {
		panic("mintquest: puzzleDepth must be between 5 and 60")
	}
	if cooldownBlocks < 0 || cooldownBlocks > MaxCooldownBlocks {
		panic("mintquest: cooldownBlocks must be between 0 and 100000")
	}
	if maxPerAddress < 0 || (maxPerAddress > 0 && maxPerAddress < rewardPerSolve) || maxPerAddress > maxSupply {
		panic("mintquest: maxPerAddress must be 0 or between rewardPerSolve and maxSupply")
	}
	if startDelayBlocks < 0 || startDelayBlocks > MaxStartDelay {
		panic("mintquest: startDelayBlocks must be between 0 and 20000")
	}

	// NewToken validates name and symbol and panics on bad input.
	token, ledger := grc20.NewToken(name, symbol, Decimals, nextTokenID.Next(), cur)

	creator := cur.Previous().Address()
	supply := maxSupply * unit
	share := supply / 10_000 * int64(creatorShareBps)
	if share > 0 {
		checkErr(ledger.Mint(creator, share))
	}

	height := runtime.ChainHeight()
	l := &launch{
		token:        token,
		ledger:       ledger,
		name:         name,
		symbol:       symbol,
		creator:      creator,
		maxSupply:    supply,
		reward:       rewardPerSolve * unit,
		creatorShare: share,
		maxPerAddr:   maxPerAddress * unit,
		cooldown:     cooldownBlocks,
		size:         puzzleSize,
		depth:        puzzleDepth,
		createdAt:    height,
		startAt:      height + startDelayBlocks,
	}
	launches.Set(symbol, l)
	order = append(order, symbol)

	grc20reg.Register(cross(cur), token, symbol)

	chain.Emit("Launch",
		"symbol", symbol,
		"creator", creator.String(),
		"maxSupply", strconv.FormatInt(supply, 10),
		"reward", strconv.FormatInt(l.reward, 10),
		"startAt", strconv.FormatInt(l.startAt, 10),
	)
}

// Solve submits a solution for the caller's current puzzle of `symbol`.
// `epoch` is the epoch the puzzle was fetched for (see Challenge) and must be
// the current or the previous one. `moves` is the move sequence (U/D/L/R:
// the direction the empty cell moves). On success the caller is minted the
// launch's reward, clamped to what is left.
func Solve(cur realm, symbol string, epoch int64, moves string) {
	// Only a direct wallet call may mint: a realm or a MsgRun script cannot
	// loop over Solve inside one transaction.
	if !cur.Previous().IsUserCall() {
		panic("mintquest: Solve must be called directly from a wallet")
	}
	caller := cur.Previous().Address()
	l := mustGet(symbol)
	height := runtime.ChainHeight()

	if height < l.startAt {
		panic("mintquest: minting opens at block " + strconv.FormatInt(l.startAt, 10))
	}
	remaining := l.remaining()
	if remaining <= 0 {
		panic("mintquest: fully minted")
	}
	current := height / EpochBlocks
	if epoch != current && epoch != current-1 {
		panic("mintquest: puzzle expired, fetch a new one")
	}

	m := l.getMiner(caller)
	if m != nil && m.solves > 0 && height-m.lastHeight < l.cooldown {
		panic("mintquest: cooldown active until block " + strconv.FormatInt(m.lastHeight+l.cooldown, 10))
	}
	if m != nil && l.maxPerAddr > 0 && m.minted >= l.maxPerAddr {
		panic("mintquest: per-address cap reached")
	}

	var solves int64
	if m != nil {
		solves = m.solves
	}
	board := l.board(caller, solves, epoch)
	if err := slidepuzzle.Verify(board, moves, MaxMoves); err != nil {
		panic("mintquest: " + err.Error())
	}

	amount := l.reward
	if amount > remaining {
		amount = remaining
	}
	if m != nil && l.maxPerAddr > 0 && m.minted+amount > l.maxPerAddr {
		amount = l.maxPerAddr - m.minted
	}
	checkErr(l.ledger.Mint(caller, amount))

	if m == nil {
		m = &miner{addr: caller}
		l.miners.Set(caller.String(), m)
	}
	m.solves++
	m.minted += amount
	m.lastHeight = height
	if m.bestMoves == 0 || len(moves) < m.bestMoves {
		m.bestMoves = len(moves)
	}
	l.solves++
	l.updateLeaderboard(m)
	l.pushRecent(solveRecord{addr: caller, amount: amount, moves: len(moves), height: height})

	chain.Emit("Solve",
		"symbol", symbol,
		"miner", caller.String(),
		"amount", strconv.FormatInt(amount, 10),
		"moves", strconv.Itoa(len(moves)),
	)
}

// board derives the puzzle of addr for its next solve in epoch. Everything in
// the seed is fixed by the chain, so the same inputs always give the same board
// and verification needs no stored challenge.
func (l *launch) board(addr address, solves, epoch int64) slidepuzzle.Board {
	seed := l.token.ID() + "|" + addr.String() + "|" + strconv.FormatInt(solves, 10) + "|" + strconv.FormatInt(epoch, 10)
	return slidepuzzle.Generate([]byte(seed), l.size, l.depth)
}

func (l *launch) remaining() int64 {
	return l.maxSupply - l.token.TotalSupply()
}

func (l *launch) getMiner(addr address) *miner {
	v := l.miners.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*miner)
}

func (l *launch) updateLeaderboard(m *miner) {
	found := false
	for _, x := range l.leaderboard {
		if x == m {
			found = true
			break
		}
	}
	if !found {
		if len(l.leaderboard) < leaderboardSize {
			l.leaderboard = append(l.leaderboard, m)
		} else if m.minted > l.leaderboard[len(l.leaderboard)-1].minted {
			l.leaderboard[len(l.leaderboard)-1] = m
		} else {
			return
		}
	}
	// Insertion sort: the slice is tiny and almost sorted.
	lb := l.leaderboard
	for i := 1; i < len(lb); i++ {
		for j := i; j > 0 && lb[j].minted > lb[j-1].minted; j-- {
			lb[j], lb[j-1] = lb[j-1], lb[j]
		}
	}
}

func (l *launch) pushRecent(r solveRecord) {
	l.recent = append([]solveRecord{r}, l.recent...)
	if len(l.recent) > recentSize {
		l.recent = l.recent[:recentSize]
	}
}

func mustGet(symbol string) *launch {
	v := launches.Get(symbol)
	if v == nil {
		panic("mintquest: unknown token: " + symbol)
	}
	return v.(*launch)
}

func checkErr(err error) {
	if err != nil {
		panic("mintquest: " + err.Error())
	}
}
