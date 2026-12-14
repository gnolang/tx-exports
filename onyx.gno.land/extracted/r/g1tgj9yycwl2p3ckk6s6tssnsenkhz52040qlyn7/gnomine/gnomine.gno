package gnomine

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1tgj9yycwl2p3ckk6s6tssnsenkhz52040qlyn7/minesmath"
	"gno.land/p/nt/avl/v0"
)

type GameStatus string

const (
	StatusPlaying   GameStatus = "PLAYING"
	StatusCashedOut GameStatus = "CASHED_OUT"
	StatusBusted    GameStatus = "BUSTED"
)

type GameRound struct {
	ID            uint64
	Player        address
	BetUgnot      int64
	MineCount     int
	ClientSeed    string
	BlockHeight   int64
	MineMask      uint32
	RevealedMask  uint32
	SafeReveals   int
	HitMineTile   int
	MultiplierBps int64
	PayoutUgnot   int64
	Status        GameStatus
}

type PlayerProfile struct {
	Addr          address
	GnoPoints     int64
	TotalWagered  int64
	TotalWon      int64
	BestMultBps   int64
	GamesPlayed   int64
	Referrer      address
	ReferralCount int64
}

var (
	nextGameID    uint64 = 1
	vaultUgnot    int64  = 0
	totalLPShares int64  = 0
	totalVolume   int64  = 0
	totalGames    int64  = 0
	houseEdgeBps  int64  = minesmath.DefaultEdgeBps
	maxPayoutBps  int64  = 1500 // 15% of vault max single-game cap

	gamesByID  *avl.Tree // key: zero-padded uint64 -> *GameRound
	activeGame *avl.Tree // key: address string -> uint64
	lpShares   *avl.Tree // key: address string -> int64
	profiles   *avl.Tree // key: address string -> *PlayerProfile
)

func init() {
	gamesByID = avl.NewTree()
	activeGame = avl.NewTree()
	lpShares = avl.NewTree()
	profiles = avl.NewTree()
}

// LPDeposit allows anyone to deposit GNOT into the community-owned GnoMine House Vault.
// Only direct user calls (maketx call) are accepted so unsafe.OriginSend() is guaranteed authentic.
func LPDeposit(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only direct user call (maketx call) accepted")
	}
	caller := cur.Previous().Address()
	sentCoins := unsafe.OriginSend()
	if len(sentCoins) != 1 || sentCoins[0].Denom != "ugnot" || sentCoins[0].Amount <= 0 {
		panic("send only ugnot (> 0) to deposit into GnoMine LP Vault")
	}
	sent := sentCoins[0].Amount
	var minted int64
	if totalLPShares == 0 || vaultUgnot == 0 {
		minted = sent
	} else {
		minted = (sent * totalLPShares) / vaultUgnot
	}
	if minted <= 0 {
		panic("deposit too small")
	}
	vaultUgnot += sent
	totalLPShares += minted

	prev := getLPShares(caller)
	lpShares.Set(caller.String(), prev+minted)

	p := getOrCreateProfile(caller)
	p.GnoPoints += sent / 10_000 // LP loyalty GnoPoints
	return minted
}

// LPWithdraw burns LP shares and returns proportional ugnot from the community House Vault.
func LPWithdraw(cur realm, shares int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only direct user call (maketx call) accepted")
	}
	caller := cur.Previous().Address()
	owned := getLPShares(caller)
	if shares <= 0 || shares > owned {
		panic("invalid LP share withdrawal amount")
	}
	payout := (shares * vaultUgnot) / totalLPShares
	if payout <= 0 || payout > vaultUgnot {
		panic("insufficient vault liquidity")
	}
	vaultUgnot -= payout
	totalLPShares -= shares
	lpShares.Set(caller.String(), owned-shares)

	realmBanker := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmBanker.SendCoins(cur.Address(), caller, chain.Coins{{Denom: "ugnot", Amount: payout}})
	return payout
}

// StartGame locks a GNOT wager and opens a provably-fair 5x5 mining round.
// Only direct user calls (maketx call) are accepted so unsafe.OriginSend() is guaranteed authentic.
func StartGame(cur realm, mineCount int, clientSeed string, referrer string) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("only direct user call (maketx call) accepted")
	}
	caller := cur.Previous().Address()
	if activeGame.Has(caller.String()) {
		panic("finish or cash out your active round first")
	}
	if vaultUgnot <= 0 {
		panic("LP vault needs initial liquidity before playing")
	}
	sentCoins := unsafe.OriginSend()
	if len(sentCoins) != 1 || sentCoins[0].Denom != "ugnot" {
		panic("send only ugnot to wager")
	}
	bet := sentCoins[0].Amount
	if bet < 10_000 {
		panic("minimum bet is 0.01 GNOT (10000 ugnot)")
	}
	if mineCount < 1 || mineCount >= minesmath.GridSize {
		panic("mineCount must be between 1 and 24")
	}
	maxBet := minesmath.MaxBetForVault(vaultUgnot, maxPayoutBps)
	if maxBet > 0 && bet > maxBet {
		panic("bet exceeds vault capacity cap")
	}

	id := nextGameID
	nextGameID++
	height := runtime.ChainHeight()
	seed := "gnomine:" + strconv.FormatUint(id, 10) + ":" + caller.String() + ":" + clientSeed + ":" + strconv.FormatInt(height, 10)
	mask := minesmath.DeriveMineMask(seed, mineCount)

	vaultUgnot += bet
	totalVolume += bet
	totalGames++

	g := &GameRound{
		ID:            id,
		Player:        caller,
		BetUgnot:      bet,
		MineCount:     mineCount,
		ClientSeed:    clientSeed,
		BlockHeight:   height,
		MineMask:      mask,
		RevealedMask:  0,
		SafeReveals:   0,
		HitMineTile:   -1,
		MultiplierBps: minesmath.BPS,
		PayoutUgnot:   0,
		Status:        StatusPlaying,
	}
	gamesByID.Set(padID(id), g)
	activeGame.Set(caller.String(), id)

	p := getOrCreateProfile(caller)
	p.TotalWagered += bet
	p.GamesPlayed++
	p.GnoPoints += bet / 5_000
	if referrer != "" && p.Referrer == "" && referrer != caller.String() && address(referrer).IsValid() {
		p.Referrer = address(referrer)
		refP := getOrCreateProfile(address(referrer))
		refP.ReferralCount++
		refP.GnoPoints += 250
	}
	return id
}

// RevealTile strikes tileIdx (0..24) with the player's axe.
func RevealTile(cur realm, gameID uint64, tileIdx int) string {
	if !cur.Previous().IsUserCall() {
		panic("only direct user call (maketx call) accepted")
	}
	caller := cur.Previous().Address()
	g := mustGetPlayerGame(caller, gameID)
	if g.Status != StatusPlaying {
		panic("round is already settled")
	}
	if tileIdx < 0 || tileIdx >= minesmath.GridSize {
		panic("tileIdx out of bounds (0..24)")
	}
	bit := uint32(1) << uint(tileIdx)
	if (g.RevealedMask & bit) != 0 {
		panic("tile already mined")
	}
	g.RevealedMask |= bit

	if minesmath.IsMine(g.MineMask, tileIdx) {
		g.Status = StatusBusted
		g.HitMineTile = tileIdx
		g.MultiplierBps = 0
		g.PayoutUgnot = 0
		activeGame.Remove(caller.String())
		return "BUSTED"
	}

	g.SafeReveals++
	g.MultiplierBps = minesmath.CalcMultiplierBps(g.SafeReveals, g.MineCount, houseEdgeBps)
	p := getOrCreateProfile(caller)
	p.GnoPoints += int64(g.MineCount * 15)

	// Auto cash-out if all safe tiles cleared!
	if g.SafeReveals == minesmath.GridSize-g.MineCount {
		settleCashOut(cur, g)
		return "MAX_WIN"
	}
	return "SAFE"
}

// CashOut locks in the current multiplier and settles ugnot from the Vault to the player.
func CashOut(cur realm, gameID uint64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only direct user call (maketx call) accepted")
	}
	caller := cur.Previous().Address()
	g := mustGetPlayerGame(caller, gameID)
	if g.Status != StatusPlaying || g.SafeReveals == 0 {
		panic("mine at least 1 safe gem before cashing out")
	}
	return settleCashOut(cur, g)
}

func settleCashOut(cur realm, g *GameRound) int64 {
	payout := (g.BetUgnot * g.MultiplierBps) / minesmath.BPS
	if payout > vaultUgnot {
		payout = vaultUgnot
	}
	g.PayoutUgnot = payout
	g.Status = StatusCashedOut
	vaultUgnot -= payout
	activeGame.Remove(g.Player.String())

	p := getOrCreateProfile(g.Player)
	p.TotalWon += payout
	if g.MultiplierBps > p.BestMultBps {
		p.BestMultBps = g.MultiplierBps
	}
	p.GnoPoints += (payout * g.MultiplierBps) / 100_000_000

	if payout > 0 {
		realmBanker := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		realmBanker.SendCoins(cur.Address(), g.Player, chain.Coins{{Denom: "ugnot", Amount: payout}})
	}
	return payout
}

// Render exposes GnoMine as a live interactive gnoweb portal & per-round SVG verifier!
func Render(path string) string {
	if strings.HasPrefix(path, "game/") {
		idStr := strings.TrimPrefix(path, "game/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# GnoMine — Invalid Game ID"
		}
		v := gamesByID.Get(padID(id))
		if v == nil {
			return "# GnoMine — Round Not Found"
		}
		return renderGameProof(v.(*GameRound))
	}

	var b strings.Builder
	b.WriteString("# ⛏️ GnoMine — Provably-Fair 5×5 On-Chain Mines on Gno.land\n\n")
	b.WriteString("| Community LP Vault | Total Volume | Total Rounds | House Edge |\n")
	b.WriteString("| :---: | :---: | :---: | :---: |\n")
	b.WriteString("| **" + fmtGnot(vaultUgnot) + " GNOT** | " + fmtGnot(totalVolume) + " GNOT | " + strconv.FormatInt(totalGames, 10) + " | 2.00% |\n\n")
	b.WriteString("## Recent On-Chain Rounds\n\n")
	b.WriteString("| Round | Player | Mines | Safe | Result | Payout |\n")
	b.WriteString("| :---: | :--- | :---: | :---: | :---: | :---: |\n")

	shown := 0
	gamesByID.ReverseIterate("", "", func(_ string, v interface{}) bool {
		g := v.(*GameRound)
		b.WriteString("| [#" + strconv.FormatUint(g.ID, 10) + "](:game/" + strconv.FormatUint(g.ID, 10) + ") | `" + shortAddr(g.Player.String()) + "` | " + strconv.Itoa(g.MineCount) + " | " + strconv.Itoa(g.SafeReveals) + " | " + string(g.Status) + " | " + fmtGnot(g.PayoutUgnot) + " GNOT |\n")
		shown++
		return shown >= 10
	})
	return b.String()
}

func renderGameProof(g *GameRound) string {
	var svg strings.Builder
	svg.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 260 260" width="260" height="260">`)
	svg.WriteString(`<rect width="260" height="260" rx="16" fill="#121023"/>`)
	for i := 0; i < minesmath.GridSize; i++ {
		r := i / 5
		c := i % 5
		x := 14 + c*48
		y := 14 + r*48
		bit := uint32(1) << uint(i)
		revealed := (g.RevealedMask & bit) != 0
		isMine := minesmath.IsMine(g.MineMask, i)
		fill := "#272245"
		txt := "·"
		if g.Status != StatusPlaying {
			if isMine {
				fill = "#dc2626"
				txt = "X"
			} else if revealed {
				fill = "#06b6d4"
				txt = "◆"
			}
		} else if revealed {
			fill = "#06b6d4"
			txt = "◆"
		}
		svg.WriteString(`<rect x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) + `" width="42" height="42" rx="8" fill="` + fill + `" stroke="#3b3366" stroke-width="2"/>`)
		svg.WriteString(`<text x="` + strconv.Itoa(x+21) + `" y="` + strconv.Itoa(y+26) + `" font-family="monospace" font-size="16" font-weight="bold" fill="#ffffff" text-anchor="middle">` + txt + `</text>`)
	}
	svg.WriteString(`</svg>`)

	return "# ⛏️ GnoMine Round #" + strconv.FormatUint(g.ID, 10) + "\n\n" +
		svg.String() + "\n\n" +
		"- **Status:** `" + string(g.Status) + "`\n" +
		"- **Bet:** " + fmtGnot(g.BetUgnot) + " GNOT · **Mines:** " + strconv.Itoa(g.MineCount) + " · **Safe Mined:** " + strconv.Itoa(g.SafeReveals) + "\n" +
		"- **Block Height:** #" + strconv.FormatInt(g.BlockHeight, 10) + " · **Client Seed:** `" + g.ClientSeed + "`\n"
}

func getLPShares(addr address) int64 {
	v := lpShares.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

func getOrCreateProfile(addr address) *PlayerProfile {
	v := profiles.Get(addr.String())
	if v != nil {
		return v.(*PlayerProfile)
	}
	p := &PlayerProfile{Addr: addr}
	profiles.Set(addr.String(), p)
	return p
}

func mustGetPlayerGame(caller address, gameID uint64) *GameRound {
	v := gamesByID.Get(padID(gameID))
	if v == nil {
		panic("game round not found")
	}
	g := v.(*GameRound)
	if g.Player != caller {
		panic("not your game round")
	}
	return g
}

func padID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 12 {
		s = "0" + s
	}
	return s
}

func shortAddr(a string) string {
	if len(a) <= 12 {
		return a
	}
	return a[:7] + ".." + a[len(a)-4:]
}

func fmtGnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := (ugnot % 1_000_000) / 10_000
	if frac < 0 {
		frac = -frac
	}
	fs := strconv.FormatInt(frac, 10)
	if len(fs) == 1 {
		fs = "0" + fs
	}
	return strconv.FormatInt(whole, 10) + "." + fs
}
