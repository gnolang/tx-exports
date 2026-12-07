package ironhearth_v5

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	commitreveal "gno.land/p/g1ukmz5gwej35m3cc0xmek7y477gz8u8kwu93ezd/commitreveal_v5/v1"
	raidmath "gno.land/p/g1ukmz5gwej35m3cc0xmek7y477gz8u8kwu93ezd/raidmath_v5/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	CursedMinPlayers           = 3
	CursedMaxPlayers           = 5
	CursedMaxRounds            = 3
	CursedMinStakeUgnot        int64 = 500000
	CursedLobbyWindowBlocks    int64 = 60
	CursedCommitWindowBlocks   int64 = 20
	CursedRevealWindowBlocks   int64 = 20
	CursedVoteWindowBlocks     int64 = 15
	CursedBaseBossHPPerPlayer  int64 = 260
	CursedStrikeDamage         int64 = 140
	CursedWardDamage           int64 = 80
	CursedBetrayHeal           int64 = 100
)

type CursedPlayer struct {
	Addr              address
	Callsign          string
	StakeUgnot        int64
	DarkPactEarned    int64
	LoyalDamage       int64
	SuccessfulPacts   int
	Corruption        int
	Alive             bool
	Exiled            bool
	Slashed           bool
	LastAction        string
	VotedRound        int
	VoteTarget        string
}

type CursedRoundLog struct {
	Round            int
	StrikeCount      int
	WardCount        int
	BetrayCount      int
	TotalDamage      int64
	Healed           int64
	CaughtBetrayers  int
	ExiledCallsign   string
	BossHPAfter      int64
}

type CursedRoom struct {
	ID              int
	BossName        string
	Host            address
	MaxPlayers      int
	EntryStakeUgnot int64
	PoolUgnot       int64
	SlashPoolUgnot  int64
	BossMaxHP       int64
	BossHP          int64
	Phase           string
	Round           int
	LobbyDeadline   int64
	VoteDeadline    int64
	Players         []*CursedPlayer
	ActiveRound     *commitreveal.Round
	RoundLogs       []CursedRoundLog
	OutcomeSummary  string
}

var (
	cursedRooms      *avl.Tree
	nextCursedRoomID int
	cursedRoomIDs    []int
)

// ComputeCursedDomain returns the canonical commitreveal domain for a room and round.
func ComputeCursedDomain(roomID, round int) string {
	return "cursed:" + strconv.Itoa(roomID) + ":r" + strconv.Itoa(round)
}

func getCursedRoom(roomID int) *CursedRoom {
	if cursedRooms == nil || roomID <= 0 {
		panic("cursed room not found")
	}
	r, ok := cursedRooms.Get(strconv.Itoa(roomID)).(*CursedRoom)
	if !ok || r == nil {
		panic("cursed room not found")
	}
	return r
}

func saveCursedRoom(r *CursedRoom) {
	cursedRooms.Set(strconv.Itoa(r.ID), r)
}

func activeCursedPools() int64 {
	var total int64
	for _, id := range cursedRoomIDs {
		if r, ok := cursedRooms.Get(strconv.Itoa(id)).(*CursedRoom); ok && r != nil {
			total += r.PoolUgnot
		}
	}
	return total
}

func findCursedPlayer(r *CursedRoom, addr address) *CursedPlayer {
	for _, p := range r.Players {
		if p.Addr == addr {
			return p
		}
	}
	return nil
}

func countAliveCursedPlayers(r *CursedRoom) int {
	n := 0
	for _, p := range r.Players {
		if p.Alive {
			n++
		}
	}
	return n
}

func startCursedRound(r *CursedRoom, roundNum int, height int64) {
	r.Round = roundNum
	r.Phase = "commit"
	r.ActiveRound = commitreveal.NewRound(
		ComputeCursedDomain(r.ID, roundNum),
		height+CursedCommitWindowBlocks,
		height+CursedCommitWindowBlocks+CursedRevealWindowBlocks,
	)
	for _, p := range r.Players {
		p.VoteTarget = ""
	}
}

// CreateCursedRoom creates a new stake-backed Cursed Raid lobby.
func CreateCursedRoom(cur realm, bossName string, maxPlayers int) int {
	if !cur.Previous().IsUserCall() {
		panic("only direct user-call (maketx call) accepted")
	}
	if maxPlayers < CursedMinPlayers || maxPlayers > CursedMaxPlayers {
		panic("maxPlayers must be between 3 and 5")
	}
	stake := requireSingleUgnotSend(unsafe.OriginSend(), "cursed room requires positive ugnot stake")
	if stake < CursedMinStakeUgnot {
		panic("cursed room requires at least 500000ugnot (0.50 GNOT) stake")
	}

	caller := cur.Previous().Address()
	rp := ensureRaiderProfile(caller, "PactHost")
	recordDeposit(stake)

	nextCursedRoomID++
	id := nextCursedRoomID
	height := runtime.ChainHeight()
	cleanName := sanitizeBossName(bossName)
	if strings.TrimSpace(bossName) == "" {
		cleanName = "Dread PactFiend"
	}

	room := &CursedRoom{
		ID:              id,
		BossName:        cleanName,
		Host:            caller,
		MaxPlayers:      maxPlayers,
		EntryStakeUgnot: stake,
		PoolUgnot:       stake,
		BossMaxHP:       int64(maxPlayers) * CursedBaseBossHPPerPlayer,
		BossHP:          int64(maxPlayers) * CursedBaseBossHPPerPlayer,
		Phase:           "lobby",
		LobbyDeadline:   height + CursedLobbyWindowBlocks,
		Players: []*CursedPlayer{
			{
				Addr:       caller,
				Callsign:   rp.Callsign,
				StakeUgnot: stake,
				Alive:      true,
			},
		},
	}
	saveCursedRoom(room)
	cursedRoomIDs = append(cursedRoomIDs, id)

	chain.Emit("CursedRoomCreated",
		"room_id", strconv.Itoa(id),
		"host", caller.String(),
		"stake_ugnot", strconv.FormatInt(stake, 10),
		"max_players", strconv.Itoa(maxPlayers),
	)
	return id
}

// JoinCursedRoom enters an open Cursed Raid lobby by matching EntryStakeUgnot.
func JoinCursedRoom(cur realm, roomID int) {
	if !cur.Previous().IsUserCall() {
		panic("only direct user-call (maketx call) accepted")
	}
	room := getCursedRoom(roomID)
	if room.Phase != "lobby" {
		panic("cursed room is not open in lobby")
	}
	height := runtime.ChainHeight()
	if height > room.LobbyDeadline {
		panic("cursed room lobby expired")
	}
	caller := cur.Previous().Address()
	if findCursedPlayer(room, caller) != nil {
		panic("player already joined this cursed room")
	}
	if len(room.Players) >= room.MaxPlayers {
		panic("cursed room is already full")
	}

	stake := requireSingleUgnotSend(unsafe.OriginSend(), "cursed join requires exact ugnot stake")
	if stake != room.EntryStakeUgnot {
		panic("cursed join requires exact entry stake matching room")
	}

	rp := ensureRaiderProfile(caller, "PactRaider")
	recordDeposit(stake)

	room.PoolUgnot += stake
	room.Players = append(room.Players, &CursedPlayer{
		Addr:       caller,
		Callsign:   rp.Callsign,
		StakeUgnot: stake,
		Alive:      true,
	})

	chain.Emit("CursedPlayerJoined",
		"room_id", strconv.Itoa(room.ID),
		"player", caller.String(),
		"players", strconv.Itoa(len(room.Players)),
	)

	if len(room.Players) == room.MaxPlayers {
		startCursedRound(room, 1, height)
	}
	saveCursedRoom(room)
}

// CancelCursedRoom cancels an unstarted lobby and credits full refunds via pull-payment.
func CancelCursedRoom(cur realm, roomID int) {
	if !cur.Previous().IsUser() {
		panic("only user accounts can cancel cursed room")
	}
	rejectAttachedCoins(cur, "cancel cursed room is free: do not attach coins")
	room := getCursedRoom(roomID)
	if room.Phase != "lobby" {
		panic("only lobby rooms can be cancelled")
	}
	height := runtime.ChainHeight()
	caller := cur.Previous().Address()
	if caller != room.Host && height <= room.LobbyDeadline {
		panic("only host can cancel before lobby deadline")
	}

	refundCursedLobby(room, "cancelled", "Lobby cancelled; full stakes credited")
}

func refundCursedLobby(room *CursedRoom, phase, summary string) {
	totalPool := room.PoolUgnot
	room.PoolUgnot = 0
	var credited int64
	for i, p := range room.Players {
		amt := p.StakeUgnot
		if i == len(room.Players)-1 && credited+amt != totalPool {
			amt = totalPool - credited
		}
		if amt > 0 {
			creditClaimable(p.Addr, p.Callsign, amt)
			credited += amt
		}
		p.StakeUgnot = 0
	}
	room.Phase = phase
	room.OutcomeSummary = summary
	saveCursedRoom(room)

	chain.Emit("CursedRoomCancelled",
		"room_id", strconv.Itoa(room.ID),
		"refund_ugnot", strconv.FormatInt(totalPool, 10),
	)
}

// CommitCursedAction submits a length-prefixed SHA-256 digest for the active round.
func CommitCursedAction(cur realm, roomID int, digestHex string) {
	if !cur.Previous().IsUser() {
		panic("only user accounts can commit cursed action")
	}
	rejectAttachedCoins(cur, "commit cursed action is free: do not attach coins")
	room := getCursedRoom(roomID)
	if room.Phase != "commit" || room.ActiveRound == nil {
		panic("cursed room is not in commit phase")
	}
	caller := cur.Previous().Address()
	p := findCursedPlayer(room, caller)
	if p == nil || !p.Alive {
		panic("only alive room players can commit")
	}

	height := runtime.ChainHeight()
	room.ActiveRound.Commit(caller.String(), digestHex, height)

	chain.Emit("CursedActionCommitted",
		"room_id", strconv.Itoa(room.ID),
		"round", strconv.Itoa(room.Round),
		"player", caller.String(),
	)

	// Advance to reveal immediately once every alive player has committed.
	allCommitted := true
	for _, pl := range room.Players {
		if pl.Alive && !room.ActiveRound.HasCommitted(pl.Addr.String()) {
			allCommitted = false
			break
		}
	}
	if allCommitted {
		room.Phase = "reveal"
		room.ActiveRound.RevealDeadline = height + CursedRevealWindowBlocks
	}
	saveCursedRoom(room)
}

// RevealCursedAction reveals ("strike", "ward", or "betray") + salt against the round commitment.
func RevealCursedAction(cur realm, roomID int, action string, salt string) {
	if !cur.Previous().IsUser() {
		panic("only user accounts can reveal cursed action")
	}
	rejectAttachedCoins(cur, "reveal cursed action is free: do not attach coins")
	room := getCursedRoom(roomID)
	if room.Phase != "reveal" || room.ActiveRound == nil {
		panic("cursed room is not in reveal phase")
	}
	caller := cur.Previous().Address()
	p := findCursedPlayer(room, caller)
	if p == nil || !p.Alive {
		panic("only alive room players can reveal")
	}

	norm := strings.ToLower(strings.TrimSpace(action))
	if norm != "strike" && norm != "ward" && norm != "betray" {
		panic("invalid cursed action: choose strike, ward, or betray")
	}

	height := runtime.ChainHeight()
	room.ActiveRound.Reveal(caller.String(), norm, salt, height)

	chain.Emit("CursedActionRevealed",
		"room_id", strconv.Itoa(room.ID),
		"round", strconv.Itoa(room.Round),
		"player", caller.String(),
		"action", norm,
	)

	allRevealed := true
	for _, pl := range room.Players {
		if pl.Alive && !room.ActiveRound.HasRevealed(pl.Addr.String()) {
			allRevealed = false
			break
		}
	}
	if allRevealed {
		resolveCursedRound(room, height)
	} else {
		saveCursedRoom(room)
	}
}

func resolveCursedRound(room *CursedRoom, height int64) {
	var strikers []*CursedPlayer
	var wardens []*CursedPlayer
	var betrayers []*CursedPlayer

	for _, p := range room.Players {
		if !p.Alive {
			continue
		}
		act, ok := room.ActiveRound.RevealedPayload(p.Addr.String())
		if !ok {
			continue
		}
		p.LastAction = act
		switch act {
		case "strike":
			strikers = append(strikers, p)
		case "ward":
			wardens = append(wardens, p)
		case "betray":
			betrayers = append(betrayers, p)
		}
	}

	var totalDmg int64
	var healed int64
	caught := 0

	for _, s := range strikers {
		totalDmg += CursedStrikeDamage
		s.LoyalDamage += CursedStrikeDamage
	}
	for _, w := range wardens {
		totalDmg += CursedWardDamage
		w.LoyalDamage += CursedWardDamage
	}

	// Apply damage first, then Dark Pact resolution.
	if totalDmg > room.BossHP {
		totalDmg = room.BossHP
	}
	room.BossHP -= totalDmg

	if len(betrayers) > 0 {
		if len(wardens) > 0 {
			// Ward catches all betrayers: 50% of their stake goes to SlashPoolUgnot; Boss heal negated.
			for _, b := range betrayers {
				b.Corruption++
				caught++
				slash := raidmath.BasisPoints(b.StakeUgnot, 5000)
				if slash > 0 {
					b.StakeUgnot -= slash
					room.SlashPoolUgnot += slash
				}
			}
		} else {
			// Unwarded Dark Pact: heal Boss +100 and siphon 15% of each striker's stake.
			if room.BossHP > 0 {
				before := room.BossHP
				room.BossHP += CursedBetrayHeal
				if room.BossHP > room.BossMaxHP {
					room.BossHP = room.BossMaxHP
				}
				healed = room.BossHP - before
			}
			var siphoned int64
			for _, s := range strikers {
				drain := raidmath.BasisPoints(s.StakeUgnot, 1500)
				if drain > 0 {
					s.StakeUgnot -= drain
					siphoned += drain
				}
			}
			perBetrayer, rem := raidmath.SplitProportional(siphoned, 100, equalWeights(len(betrayers)))
			for i, b := range betrayers {
				b.SuccessfulPacts++
				b.DarkPactEarned += perBetrayer[i]
				if i == 0 {
					b.DarkPactEarned += rem
				}
			}
		}
	}

	rLog := CursedRoundLog{
		Round:           room.Round,
		StrikeCount:     len(strikers),
		WardCount:       len(wardens),
		BetrayCount:     len(betrayers),
		TotalDamage:     totalDmg,
		Healed:          healed,
		CaughtBetrayers: caught,
		BossHPAfter:     room.BossHP,
	}
	room.RoundLogs = append(room.RoundLogs, rLog)

	if room.BossHP == 0 {
		settleCursedRoom(room, "settled_loyal", "Loyalists slew the Cursed Boss!")
		return
	}
	if countAliveCursedPlayers(room) < 2 {
		finalizeAfterLastRound(room)
		return
	}

	room.Phase = "vote"
	room.VoteDeadline = height + CursedVoteWindowBlocks
	saveCursedRoom(room)
}

func equalWeights(n int) []int64 {
	w := make([]int64, n)
	for i := range w {
		w[i] = 1
	}
	return w
}

// VoteExile casts an alive player's vote to exile a suspected saboteur (or ""/"skip").
func VoteExile(cur realm, roomID int, targetAddr string) {
	if !cur.Previous().IsUser() {
		panic("only user accounts can vote exile")
	}
	rejectAttachedCoins(cur, "vote exile is free: do not attach coins")
	room := getCursedRoom(roomID)
	if room.Phase != "vote" {
		panic("cursed room is not in vote phase")
	}
	caller := cur.Previous().Address()
	voter := findCursedPlayer(room, caller)
	if voter == nil || !voter.Alive {
		panic("only alive room players can vote")
	}
	if voter.VotedRound == room.Round {
		panic("player already voted this round")
	}

	cleanTarget := strings.TrimSpace(targetAddr)
	if strings.EqualFold(cleanTarget, "skip") {
		cleanTarget = ""
	}
	if cleanTarget != "" {
		t := findCursedPlayer(room, address(cleanTarget))
		if t == nil || !t.Alive {
			panic("exile target must be an alive player in this room")
		}
	}

	voter.VotedRound = room.Round
	voter.VoteTarget = cleanTarget

	allVoted := true
	for _, pl := range room.Players {
		if pl.Alive && pl.VotedRound != room.Round {
			allVoted = false
			break
		}
	}
	if allVoted {
		resolveCursedVote(room, runtime.ChainHeight())
	} else {
		saveCursedRoom(room)
	}
}

func resolveCursedVote(room *CursedRoom, height int64) {
	alive := countAliveCursedPlayers(room)
	counts := make([]int, len(room.Players))
	for _, voter := range room.Players {
		if !voter.Alive || voter.VotedRound != room.Round || voter.VoteTarget == "" {
			continue
		}
		for idx, cand := range room.Players {
			if cand.Alive && cand.Addr.String() == voter.VoteTarget {
				counts[idx]++
				break
			}
		}
	}

	exiledName := ""
	bestIdx := -1
	bestVotes := 0
	for idx, c := range counts {
		if c > bestVotes {
			bestVotes = c
			bestIdx = idx
		}
	}
	if bestIdx >= 0 && bestVotes*2 > alive {
		target := room.Players[bestIdx]
		target.Alive = false
		target.Exiled = true
		if target.StakeUgnot > 0 {
			room.SlashPoolUgnot += target.StakeUgnot
			target.StakeUgnot = 0
		}
		if target.DarkPactEarned > 0 {
			room.SlashPoolUgnot += target.DarkPactEarned
			target.DarkPactEarned = 0
		}
		rp := ensureRaiderProfile(target.Addr, target.Callsign)
		rp.CursedSlashes++
		raiders.Set(target.Addr.String(), rp)
		exiledName = target.Callsign
	}

	if len(room.RoundLogs) > 0 && exiledName != "" {
		room.RoundLogs[len(room.RoundLogs)-1].ExiledCallsign = exiledName
	}

	if room.Round >= CursedMaxRounds || countAliveCursedPlayers(room) < 2 {
		finalizeAfterLastRound(room)
		return
	}

	startCursedRound(room, room.Round+1, height)
	saveCursedRoom(room)
}

func finalizeAfterLastRound(room *CursedRoom) {
	hasWinningBetrayer := false
	for _, p := range room.Players {
		if p.Alive && !p.Slashed && !p.Exiled && p.SuccessfulPacts > 0 {
			hasWinningBetrayer = true
			break
		}
	}
	if hasWinningBetrayer {
		settleCursedRoom(room, "settled_cursed", "Dark Pact succeeded — Betrayers claimed the pot!")
		return
	}
	settleCursedRoom(room, "settled_refund", "Boss survived without an active Dark Pact; stakes returned")
}

// ResolveCursedTimeout slashes stalled players or advances expired deadlines permissionlessly.
func ResolveCursedTimeout(cur realm, roomID int) {
	if !cur.Previous().IsUser() {
		panic("only user accounts can resolve cursed timeout")
	}
	rejectAttachedCoins(cur, "resolve cursed timeout is free: do not attach coins")
	room := getCursedRoom(roomID)
	height := runtime.ChainHeight()

	switch room.Phase {
	case "lobby":
		if height <= room.LobbyDeadline {
			panic("lobby deadline has not expired yet")
		}
		refundCursedLobby(room, "cancelled", "Lobby expired; full stakes credited")
	case "commit":
		if room.ActiveRound == nil || height <= room.ActiveRound.CommitDeadline {
			panic("commit deadline has not expired yet")
		}
		for _, p := range room.Players {
			if p.Alive && !room.ActiveRound.HasCommitted(p.Addr.String()) {
				slashStalledCursedPlayer(room, p)
			}
		}
		if countAliveCursedPlayers(room) < 2 {
			finalizeAfterLastRound(room)
			return
		}
		room.Phase = "reveal"
		room.ActiveRound.RevealDeadline = height + CursedRevealWindowBlocks
		saveCursedRoom(room)
	case "reveal":
		if room.ActiveRound == nil || height <= room.ActiveRound.RevealDeadline {
			panic("reveal deadline has not expired yet")
		}
		for _, p := range room.Players {
			if p.Alive && !room.ActiveRound.HasRevealed(p.Addr.String()) {
				slashStalledCursedPlayer(room, p)
			}
		}
		resolveCursedRound(room, height)
	case "vote":
		if height <= room.VoteDeadline {
			panic("vote deadline has not expired yet")
		}
		resolveCursedVote(room, height)
	default:
		panic("cursed room is already settled")
	}
}

func slashStalledCursedPlayer(room *CursedRoom, p *CursedPlayer) {
	p.Alive = false
	p.Slashed = true
	if p.StakeUgnot > 0 {
		room.SlashPoolUgnot += p.StakeUgnot
		p.StakeUgnot = 0
	}
	if p.DarkPactEarned > 0 {
		room.SlashPoolUgnot += p.DarkPactEarned
		p.DarkPactEarned = 0
	}
	rp := ensureRaiderProfile(p.Addr, p.Callsign)
	rp.CursedSlashes++
	raiders.Set(p.Addr.String(), rp)
}

func settleCursedRoom(room *CursedRoom, outcome string, summary string) {
	totalPool := room.PoolUgnot
	room.PoolUgnot = 0

	payouts := make([]int64, len(room.Players))
	if totalPool > 0 && len(room.Players) > 0 {
		switch outcome {
		case "settled_loyal":
			var cleanIdx []int
			var bonusPool int64
			for i, p := range room.Players {
				if p.Alive && !p.Slashed && !p.Exiled && p.Corruption == 0 {
					cleanIdx = append(cleanIdx, i)
					payouts[i] = p.StakeUgnot
				} else {
					bonusPool += p.StakeUgnot + p.DarkPactEarned
					p.StakeUgnot = 0
					p.DarkPactEarned = 0
				}
			}
			bonusPool += room.SlashPoolUgnot
			// Include any surviving un-returned DarkPactEarned from cleanIdx players (0 in practice)
			for _, idx := range cleanIdx {
				if room.Players[idx].DarkPactEarned > 0 {
					bonusPool += room.Players[idx].DarkPactEarned
					room.Players[idx].DarkPactEarned = 0
				}
			}
			if len(cleanIdx) == 0 {
				// Everyone corrupted or slashed: refund remaining pool equally across room.Players
				shares, rem := raidmath.SplitProportional(totalPool, 100, equalWeights(len(room.Players)))
				for i := range room.Players {
					payouts[i] = shares[i]
				}
				payouts[0] += rem
			} else {
				weights := make([]int64, len(cleanIdx))
				for k, idx := range cleanIdx {
					w := room.Players[idx].LoyalDamage
					if w <= 0 {
						w = 1
					}
					weights[k] = w
				}
				shares, rem := raidmath.SplitProportional(bonusPool, 100, weights)
				for k, idx := range cleanIdx {
					payouts[idx] += shares[k]
				}
				payouts[cleanIdx[0]] += rem
			}
		case "settled_cursed":
			var pactIdx []int
			for i, p := range room.Players {
				if p.Alive && !p.Slashed && !p.Exiled && p.SuccessfulPacts > 0 {
					pactIdx = append(pactIdx, i)
				}
			}
			if len(pactIdx) == 0 {
				shares, rem := raidmath.SplitProportional(totalPool, 100, equalWeights(len(room.Players)))
				for i := range room.Players {
					payouts[i] = shares[i]
				}
				payouts[0] += rem
			} else {
				weights := make([]int64, len(pactIdx))
				for k, idx := range pactIdx {
					weights[k] = int64(room.Players[idx].SuccessfulPacts)
				}
				shares, rem := raidmath.SplitProportional(totalPool, 100, weights)
				for k, idx := range pactIdx {
					payouts[idx] = shares[k]
				}
				payouts[pactIdx[0]] += rem
			}
		default:
			var activeIdx []int
			weights := make([]int64, 0, len(room.Players))
			for i, p := range room.Players {
				if !p.Slashed && !p.Exiled && p.StakeUgnot > 0 {
					activeIdx = append(activeIdx, i)
					weights = append(weights, p.StakeUgnot+p.DarkPactEarned)
				}
			}
			if len(activeIdx) == 0 {
				shares, rem := raidmath.SplitProportional(totalPool, 100, equalWeights(len(room.Players)))
				for i := range room.Players {
					payouts[i] = shares[i]
				}
				payouts[0] += rem
			} else {
				shares, rem := raidmath.SplitProportional(totalPool, 100, weights)
				for k, idx := range activeIdx {
					payouts[idx] = shares[k]
				}
				payouts[activeIdx[0]] += rem
			}
		}

		// Exact conservation guarantee: verify sum(payouts) == totalPool
		var allocated int64
		for _, amt := range payouts {
			allocated += amt
		}
		if allocated != totalPool {
			payouts[0] += totalPool - allocated
		}

		for i, p := range room.Players {
			if payouts[i] > 0 {
				rp := creditClaimable(p.Addr, p.Callsign, payouts[i])
				if outcome == "settled_loyal" && p.Alive && !p.Slashed && !p.Exiled && p.Corruption == 0 {
					rp.CursedWins++
					rp.HighestTitle = upgradeTitle(rp.HighestTitle, "Cursed Survivor")
					raiders.Set(p.Addr.String(), rp)
				} else if outcome == "settled_cursed" && p.Alive && !p.Slashed && !p.Exiled && p.SuccessfulPacts > 0 {
					rp.CursedWins++
					rp.HighestTitle = upgradeTitle(rp.HighestTitle, "Dark Pact Master")
					raiders.Set(p.Addr.String(), rp)
				}
			}
			p.StakeUgnot = 0
			p.DarkPactEarned = 0
		}
	}

	room.SlashPoolUgnot = 0
	room.Phase = outcome
	room.OutcomeSummary = summary
	saveCursedRoom(room)

	chain.Emit("CursedRoomSettled",
		"room_id", strconv.Itoa(room.ID),
		"outcome", outcome,
		"pool_ugnot", strconv.FormatInt(totalPool, 10),
	)
}

func formatCursedRoomObject(room *CursedRoom) string {
	var sb strings.Builder
	sb.WriteString("{")
	sb.WriteString(ufmt.Sprintf(`"id":%d,`, room.ID))
	sb.WriteString(`"bossName":` + jsonEscape(room.BossName) + `,`)
	sb.WriteString(`"host":` + jsonEscape(room.Host.String()) + `,`)
	sb.WriteString(ufmt.Sprintf(`"maxPlayers":%d,`, room.MaxPlayers))
	sb.WriteString(ufmt.Sprintf(`"entryStakeUgnot":%d,`, room.EntryStakeUgnot))
	sb.WriteString(ufmt.Sprintf(`"poolUgnot":%d,`, room.PoolUgnot))
	sb.WriteString(ufmt.Sprintf(`"slashPoolUgnot":%d,`, room.SlashPoolUgnot))
	sb.WriteString(ufmt.Sprintf(`"bossMaxHp":%d,`, room.BossMaxHP))
	sb.WriteString(ufmt.Sprintf(`"bossHp":%d,`, room.BossHP))
	sb.WriteString(`"phase":` + jsonEscape(room.Phase) + `,`)
	sb.WriteString(ufmt.Sprintf(`"round":%d,`, room.Round))
	sb.WriteString(ufmt.Sprintf(`"lobbyDeadline":%d,`, room.LobbyDeadline))
	sb.WriteString(ufmt.Sprintf(`"voteDeadline":%d,`, room.VoteDeadline))
	if room.ActiveRound != nil {
		sb.WriteString(`"commitDomain":` + jsonEscape(room.ActiveRound.Domain) + `,`)
		sb.WriteString(ufmt.Sprintf(`"commitDeadline":%d,`, room.ActiveRound.CommitDeadline))
		sb.WriteString(ufmt.Sprintf(`"revealDeadline":%d,`, room.ActiveRound.RevealDeadline))
		sb.WriteString(ufmt.Sprintf(`"commitCount":%d,`, room.ActiveRound.CommitCount()))
		sb.WriteString(ufmt.Sprintf(`"revealCount":%d,`, room.ActiveRound.RevealCount()))
	} else {
		sb.WriteString(`"commitDomain":"",`)
		sb.WriteString(`"commitDeadline":0,"revealDeadline":0,"commitCount":0,"revealCount":0,`)
	}
	sb.WriteString(`"outcomeSummary":` + jsonEscape(room.OutcomeSummary) + `,`)
	sb.WriteString(`"players":[`)
	for i, p := range room.Players {
		if i > 0 {
			sb.WriteByte(',')
		}
		committed := room.ActiveRound != nil && room.ActiveRound.HasCommitted(p.Addr.String())
		revealed := room.ActiveRound != nil && room.ActiveRound.HasRevealed(p.Addr.String())
		sb.WriteString("{")
		sb.WriteString(`"address":` + jsonEscape(p.Addr.String()) + `,`)
		sb.WriteString(`"callsign":` + jsonEscape(p.Callsign) + `,`)
		sb.WriteString(ufmt.Sprintf(`"stakeUgnot":%d,`, p.StakeUgnot))
		sb.WriteString(ufmt.Sprintf(`"darkPactEarned":%d,`, p.DarkPactEarned))
		sb.WriteString(ufmt.Sprintf(`"loyalDamage":%d,`, p.LoyalDamage))
		sb.WriteString(ufmt.Sprintf(`"successfulPacts":%d,`, p.SuccessfulPacts))
		sb.WriteString(ufmt.Sprintf(`"corruption":%d,`, p.Corruption))
		sb.WriteString(`"alive":` + strconv.FormatBool(p.Alive) + `,`)
		sb.WriteString(`"exiled":` + strconv.FormatBool(p.Exiled) + `,`)
		sb.WriteString(`"slashed":` + strconv.FormatBool(p.Slashed) + `,`)
		sb.WriteString(`"committed":` + strconv.FormatBool(committed) + `,`)
		sb.WriteString(`"revealed":` + strconv.FormatBool(revealed) + `,`)
		sb.WriteString(`"lastAction":` + jsonEscape(p.LastAction))
		sb.WriteString("}")
	}
	sb.WriteString(`]}`)
	return sb.String()
}

// GetCursedRoomsJSON returns a JSON array of Cursed Raid rooms (newest first).
func GetCursedRoomsJSON() string {
	var sb strings.Builder
	sb.WriteString("[")
	wrote := false
	for i := len(cursedRoomIDs) - 1; i >= 0; i-- {
		r, ok := cursedRooms.Get(strconv.Itoa(cursedRoomIDs[i])).(*CursedRoom)
		if !ok || r == nil {
			continue
		}
		if wrote {
			sb.WriteByte(',')
		}
		wrote = true
		sb.WriteString(formatCursedRoomObject(r))
	}
	sb.WriteString("]")
	return sb.String()
}

// GetCursedRoomJSON returns a JSON snapshot for a specific Cursed Raid room.
func GetCursedRoomJSON(roomID int) string {
	r := getCursedRoom(roomID)
	return formatCursedRoomObject(r)
}
