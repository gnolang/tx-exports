package mintquest

import (
	"chain/runtime"

	"gno.land/p/nt/grc20/v0"
)

// GRC20 operations. Tokens launched here are also registered in
// gno.land/r/nt/grc20reg/v0 under "<this realm path>.<symbol>", so wallets and
// other realms can discover and move them without importing this realm.

func Transfer(cur realm, symbol string, to address, amount int64) {
	l := mustGet(symbol)
	teller := l.ledger.ImpersonateTeller(cur.Previous().Address())
	checkErr(teller.Transfer(0, cur, to, amount))
}

func Approve(cur realm, symbol string, spender address, amount int64) {
	l := mustGet(symbol)
	teller := l.ledger.ImpersonateTeller(cur.Previous().Address())
	checkErr(teller.Approve(0, cur, spender, amount))
}

func TransferFrom(cur realm, symbol string, from, to address, amount int64) {
	l := mustGet(symbol)
	teller := l.ledger.ImpersonateTeller(cur.Previous().Address())
	checkErr(teller.TransferFrom(0, cur, from, to, amount))
}

// Token returns the GRC20 token of symbol, for realms that want to read it.
func Token(symbol string) *grc20.Token {
	return mustGet(symbol).token
}

func BalanceOf(symbol string, owner address) int64 {
	return mustGet(symbol).token.BalanceOf(owner)
}

func Allowance(symbol string, owner, spender address) int64 {
	return mustGet(symbol).token.Allowance(owner, spender)
}

func TotalSupply(symbol string) int64 {
	return mustGet(symbol).token.TotalSupply()
}

// Read views. They return plain copies so vm/qeval_json can encode them inline.

type LaunchView struct {
	Symbol        string
	Name          string
	Creator       string
	Decimals      int
	MaxSupply     int64
	Minted        int64
	Remaining     int64
	Reward        int64
	CreatorShare  int64
	MaxPerAddress int64
	Cooldown      int64
	PuzzleSize    int
	PuzzleDepth   int
	CreatedAt     int64
	StartAt       int64
	Solves        int64
	Miners        int
}

type ChallengeView struct {
	Symbol      string
	Address     string
	Epoch       int64
	Height      int64
	ExpiresAt   int64 // first block at which the solution is no longer accepted
	Size        int
	Tiles       string // comma separated, row-major, 0 is empty
	MaxMoves    int
	NextSolveAt int64 // first block at which this address may solve again
	Minted      int64 // already minted by this address
	CanSolve    bool
	Reason      string // why CanSolve is false
}

type MinerView struct {
	Address    string
	Solves     int64
	Minted     int64
	LastHeight int64
	BestMoves  int
}

type SolveView struct {
	Address string
	Amount  int64
	Moves   int
	Height  int64
}

func LaunchCount() int {
	return len(order)
}

// ListLaunches returns launches newest first.
func ListLaunches(offset, limit int) []LaunchView {
	if offset < 0 || limit <= 0 {
		return nil
	}
	if limit > 50 {
		limit = 50
	}
	out := []LaunchView{}
	for i := len(order) - 1 - offset; i >= 0 && len(out) < limit; i-- {
		out = append(out, mustGet(order[i]).view())
	}
	return out
}

func GetLaunch(symbol string) LaunchView {
	return mustGet(symbol).view()
}

// Challenge returns the puzzle addr must solve next for symbol, for the
// current epoch, plus whether a solution would be accepted right now.
func Challenge(symbol string, addr address) ChallengeView {
	l := mustGet(symbol)
	height := runtime.ChainHeight()
	epoch := height / EpochBlocks

	m := l.getMiner(addr)
	var solves, minted, nextAt int64
	if m != nil {
		solves, minted = m.solves, m.minted
		nextAt = m.lastHeight + l.cooldown
	}
	if nextAt < l.startAt {
		nextAt = l.startAt
	}

	v := ChallengeView{
		Symbol:      l.symbol,
		Address:     addr.String(),
		Epoch:       epoch,
		Height:      height,
		ExpiresAt:   (epoch + 2) * EpochBlocks,
		Size:        l.size,
		MaxMoves:    MaxMoves,
		NextSolveAt: nextAt,
		Minted:      minted,
		CanSolve:    true,
	}
	switch {
	case !addr.IsValid():
		v.CanSolve, v.Reason = false, "invalid address"
	case l.remaining() <= 0:
		v.CanSolve, v.Reason = false, "fully minted"
	case height < l.startAt:
		v.CanSolve, v.Reason = false, "minting has not opened yet"
	case l.maxPerAddr > 0 && minted >= l.maxPerAddr:
		v.CanSolve, v.Reason = false, "per-address cap reached"
	case height < nextAt:
		v.CanSolve, v.Reason = false, "cooldown active"
	}
	if addr.IsValid() {
		v.Tiles = l.board(addr, solves, epoch).Encode()
	}
	return v
}

func GetMiner(symbol string, addr address) MinerView {
	m := mustGet(symbol).getMiner(addr)
	if m == nil {
		return MinerView{Address: addr.String()}
	}
	return m.view()
}

func Leaderboard(symbol string) []MinerView {
	l := mustGet(symbol)
	out := make([]MinerView, len(l.leaderboard))
	for i, m := range l.leaderboard {
		out[i] = m.view()
	}
	return out
}

func RecentSolves(symbol string) []SolveView {
	l := mustGet(symbol)
	out := make([]SolveView, len(l.recent))
	for i, r := range l.recent {
		out[i] = SolveView{Address: r.addr.String(), Amount: r.amount, Moves: r.moves, Height: r.height}
	}
	return out
}

func (l *launch) view() LaunchView {
	minted := l.token.TotalSupply()
	return LaunchView{
		Symbol:        l.symbol,
		Name:          l.name,
		Creator:       l.creator.String(),
		Decimals:      Decimals,
		MaxSupply:     l.maxSupply,
		Minted:        minted,
		Remaining:     l.maxSupply - minted,
		Reward:        l.reward,
		CreatorShare:  l.creatorShare,
		MaxPerAddress: l.maxPerAddr,
		Cooldown:      l.cooldown,
		PuzzleSize:    l.size,
		PuzzleDepth:   l.depth,
		CreatedAt:     l.createdAt,
		StartAt:       l.startAt,
		Solves:        l.solves,
		Miners:        l.miners.Size(),
	}
}

func (m *miner) view() MinerView {
	return MinerView{
		Address:    m.addr.String(),
		Solves:     m.solves,
		Minted:     m.minted,
		LastHeight: m.lastHeight,
		BestMoves:  m.bestMoves,
	}
}
