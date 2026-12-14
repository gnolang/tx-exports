package gnomine

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1tgj9yycwl2p3ckk6s6tssnsenkhz52040qlyn7/v2/minesmath"
	"gno.land/p/nt/avl/v0"
)

type GameStatus string

const (
	StatusPlaying     GameStatus = "PLAYING"
	StatusAwaitingVRF GameStatus = "AWAITING_VRF"
	StatusCashedOut   GameStatus = "CASHED_OUT"
	StatusBusted      GameStatus = "BUSTED"
	StatusRefunded    GameStatus = "REFUNDED"

	TimeoutBlocks int64 = 20 // Trustless escape hatch if house VRF oracle is offline
)

type GameRound struct {
	ID            uint64
	Player        address
	BetUgnot      int64
	MineCount     int
	ClientSeed    string
	BlockHeight   int64
	CommitID      uint64
	CommitRoot    string // Pre-committed SHA-256 hash-chain head h_0 locked before play
	CurrentHash   string // Latest verified preimage h_k (starts at h_0)
	Step          int    // Number of VRF preimages revealed so far
	PendingTile   int    // Tile awaiting VRF reveal (-1 if none)
	PendingBlock  int64  // Block height when RequestReveal was called
	RevealedMask  uint32 // Bitmask of safe tiles cleared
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
	houseOracle   address
	nextGameID    uint64 = 1
	nextCommitID  uint64 = 1
	usedCommitID  uint64 = 1
	vaultUgnot    int64  = 0
	totalLPShares int64  = 0
	totalVolume   int64  = 0
	totalGames    int64  = 0
	houseEdgeBps  int64  = minesmath.DefaultEdgeBps
	maxPayoutBps  int64  = 1500 // 15% of vault max single-game cap

	commitQueue *avl.Tree // key: zero-padded uint64 -> string (64-char hex h_0)
	gamesByID   *avl.Tree // key: zero-padded uint64 -> *GameRound
	activeGame  *avl.Tree // key: address string -> uint64
	lpShares    *avl.Tree // key: address string -> int64
	profiles    *avl.Tree // key: address string -> *PlayerProfile
)

func init(cur realm) {
	houseOracle = cur.Previous().Address()
	commitQueue = avl.NewTree()
	gamesByID = avl.NewTree()
	activeGame = avl.NewTree()
	lpShares = avl.NewTree()
	profiles = avl.NewTree()
}

// RegisterCommits pre-commits a comma-separated batch of 64-char hex SHA-256 hash-chain roots (h_0).
// Locking h_0 on-chain BEFORE players place bets guarantees the house can never alter tile outcomes.
func RegisterCommits(cur realm, commitsCSV string) int {
	if !cur.Previous().IsUserCall() {
		panic("only direct user call (maketx call) accepted")
	}
	if cur.Previous().Address() != houseOracle {
		panic("only house VRF oracle may register commits")
	}
	parts := strings.Split(commitsCSV, ",")
	added := 0
	for _, raw := range parts {
		h := strings.TrimSpace(raw)
		if len(h) != 64 {
			continue
		}
		id := nextCommitID
		nextCommitID++
		commitQueue.Set(padID(id), h)
		added++
	}
	if added == 0 {
		panic("provide at least one valid 64-char hex SHA-256 commit root")
	}
	return added
}

// CommitQueueSize returns how many unused pre-committed VRF hash-chain roots are ready on-chain.
func CommitQueueSize() int {
	if nextCommitID <= usedCommitID {
		return 0
	}
	return int(nextCommitID - usedCommitID)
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
	p.GnoPoints += sent / 10_000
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

// StartGame locks a GNOT wager and binds the round to the next pre-committed VRF hash-chain root (h_0).
// No mine layout exists on-chain yet, so neither players nor RPC observers can predict mines.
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
	if usedCommitID >= nextCommitID {
		panic("VRF commit queue empty; house oracle must refill commits")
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

	commitID := usedCommitID
	usedCommitID++
	cv := commitQueue.Get(padID(commitID))
	if cv == nil {
		panic("missing VRF commit root")
	}
	commitRoot := cv.(string)
	commitQueue.Remove(padID(commitID))

	id := nextGameID
	nextGameID++
	height := runtime.ChainHeight()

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
		CommitID:      commitID,
		CommitRoot:    commitRoot,
		CurrentHash:   commitRoot,
		Step:          0,
		PendingTile:   -1,
		PendingBlock:  0,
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

// RequestReveal commits the player's axe strike on tileIdx (0..24) and requests the next VRF preimage.
func RequestReveal(cur realm, gameID uint64, tileIdx int) string {
	if !cur.Previous().IsUserCall() {
		panic("only direct user call (maketx call) accepted")
	}
	caller := cur.Previous().Address()
	g := mustGetPlayerGame(caller, gameID)
	if g.Status != StatusPlaying {
		panic("round is not ready for a new tile pick")
	}
	if tileIdx < 0 || tileIdx >= minesmath.GridSize {
		panic("tileIdx out of bounds (0..24)")
	}
	bit := uint32(1) << uint(tileIdx)
	if (g.RevealedMask & bit) != 0 {
		panic("tile already mined")
	}
	g.PendingTile = tileIdx
	g.PendingBlock = runtime.ChainHeight()
	g.Status = StatusAwaitingVRF
	return "AWAITING_VRF"
}

// FulfillReveal verifies sha256(preimageHex) == g.CurrentHash and evaluates the pending tile
// with exact 5x5 hypergeometric odds (mineCount / remainingTiles). Permissionless because the
// SHA-256 preimage is cryptographically unforgeable.
func FulfillReveal(cur realm, gameID uint64, preimageHex string) string {
	v := gamesByID.Get(padID(gameID))
	if v == nil {
		panic("game round not found")
	}
	g := v.(*GameRound)
	if g.Status != StatusAwaitingVRF || g.PendingTile < 0 {
		panic("round is not awaiting VRF reveal")
	}
	if !minesmath.VerifyHashStep(preimageHex, g.CurrentHash) {
		panic("invalid VRF preimage: sha256(preimage) != currentHash")
	}

	tileIdx := g.PendingTile
	remainingTiles := minesmath.GridSize - g.SafeReveals

	// Advance SHA-256 hash-chain ratchet
	g.CurrentHash = preimageHex
	g.Step++
	g.PendingTile = -1

	if minesmath.EvalStepIsMine(preimageHex, g.ClientSeed, g.ID, tileIdx, remainingTiles, g.MineCount) {
		g.Status = StatusBusted
		g.HitMineTile = tileIdx
		g.MultiplierBps = 0
		g.PayoutUgnot = 0
		activeGame.Remove(g.Player.String())
		return "BUSTED"
	}

	g.RevealedMask |= uint32(1) << uint(tileIdx)
	g.SafeReveals++
	g.MultiplierBps = minesmath.CalcMultiplierBps(g.SafeReveals, g.MineCount, houseEdgeBps)
	g.Status = StatusPlaying

	p := getOrCreateProfile(g.Player)
	p.GnoPoints += int64(g.MineCount * 15)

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

// ClaimTimeoutRefund is a trustless escape hatch: if the house VRF oracle fails to fulfill
// a pending tile reveal within TimeoutBlocks, the player reclaims their wager (or current safe payout).
func ClaimTimeoutRefund(cur realm, gameID uint64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only direct user call (maketx call) accepted")
	}
	caller := cur.Previous().Address()
	g := mustGetPlayerGame(caller, gameID)
	if g.Status != StatusAwaitingVRF {
		panic("round is not awaiting VRF reveal")
	}
	if runtime.ChainHeight() < g.PendingBlock+TimeoutBlocks {
		panic("VRF timeout window not reached yet")
	}

	refund := g.BetUgnot
	if g.SafeReveals > 0 {
		earned := (g.BetUgnot * g.MultiplierBps) / minesmath.BPS
		if earned > refund {
			refund = earned
		}
	}
	if refund > vaultUgnot {
		refund = vaultUgnot
	}
	g.PayoutUgnot = refund
	g.Status = StatusRefunded
	g.PendingTile = -1
	vaultUgnot -= refund
	activeGame.Remove(g.Player.String())

	if refund > 0 {
		realmBanker := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		realmBanker.SendCoins(cur.Address(), g.Player, chain.Coins{{Denom: "ugnot", Amount: refund}})
	}
	return refund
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

// Render exposes GnoMine v2 as a live interactive gnoweb portal & per-round Commit-Reveal VRF SVG verifier!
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
	b.WriteString("# ⛏️ GnoMine v2 — Commit-Reveal VRF 5×5 On-Chain Mines on Gno.land\n\n")
	b.WriteString("> **Provably-Fair VRF:** 25-step SHA-256 Hash-Chain Commit-Reveal Ratchet (`sha256(h_k) == h_{k-1}`) with trustless `20`-block timeout escape hatch.\n\n")
	b.WriteString("| Community LP Vault | Queued VRF Commits | Total Volume | Total Rounds | House Edge |\n")
	b.WriteString("| :---: | :---: | :---: | :---: | :---: |\n")
	b.WriteString("| **" + fmtGnot(vaultUgnot) + " GNOT** | " + strconv.Itoa(CommitQueueSize()) + " | " + fmtGnot(totalVolume) + " GNOT | " + strconv.FormatInt(totalGames, 10) + " | 2.00% |\n\n")
	b.WriteString("## Recent On-Chain VRF Rounds\n\n")
	b.WriteString("| Round | Player | Mines | Safe | VRF Commit (`h_0`) | Result | Payout |\n")
	b.WriteString("| :---: | :--- | :---: | :---: | :---: | :---: | :---: |\n")

	shown := 0
	gamesByID.ReverseIterate("", "", func(_ string, v interface{}) bool {
		g := v.(*GameRound)
		b.WriteString("| [#" + strconv.FormatUint(g.ID, 10) + "](:game/" + strconv.FormatUint(g.ID, 10) + ") | `" + shortAddr(g.Player.String()) + "` | " + strconv.Itoa(g.MineCount) + " | " + strconv.Itoa(g.SafeReveals) + " | `" + g.CommitRoot[:10] + "…` | " + string(g.Status) + " | " + fmtGnot(g.PayoutUgnot) + " GNOT |\n")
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
		fill := "#272245"
		txt := "·"
		if g.HitMineTile == i {
			fill = "#dc2626"
			txt = "X"
		} else if g.PendingTile == i {
			fill = "#f59e0b"
			txt = "?"
		} else if revealed {
			fill = "#06b6d4"
			txt = "◆"
		}
		svg.WriteString(`<rect x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) + `" width="42" height="42" rx="8" fill="` + fill + `" stroke="#3b3366" stroke-width="2"/>`)
		svg.WriteString(`<text x="` + strconv.Itoa(x+21) + `" y="` + strconv.Itoa(y+26) + `" font-family="monospace" font-size="16" font-weight="bold" fill="#ffffff" text-anchor="middle">` + txt + `</text>`)
	}
	svg.WriteString(`</svg>`)

	return "# ⛏️ GnoMine v2 VRF Proof — Round #" + strconv.FormatUint(g.ID, 10) + "\n\n" +
		svg.String() + "\n\n" +
		"- **Status:** `" + string(g.Status) + "`\n" +
		"- **Bet:** " + fmtGnot(g.BetUgnot) + " GNOT · **Mines:** " + strconv.Itoa(g.MineCount) + " · **Safe Mined:** " + strconv.Itoa(g.SafeReveals) + " · **VRF Steps Verified:** " + strconv.Itoa(g.Step) + "\n" +
		"- **Pre-Committed Root (`h_0`):** `" + g.CommitRoot + "`\n" +
		"- **Latest Verified Preimage (`h_" + strconv.Itoa(g.Step) + "`):** `" + g.CurrentHash + "`\n" +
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
