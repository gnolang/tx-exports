package emerge

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g16dhnqycg38jrqk4ek055g5djl36a9m06fukrrs/v2/emerge_elo"
)

const (
	wagerDenom        = "ugnot"
	MinWagerStake     = int64(100_000) // 0.1 GNOT minimum entry
	WagerRefundBlocks = int64(600)     // timeout after which any participant can trigger refund
)

var (
	ErrBadRoomCode      = errors.New("emerge: room code must be 2-12 alphanumeric characters")
	ErrBadMaxPlayers    = errors.New("emerge: maxPlayers must be between 2 and 10")
	ErrBadWagerStake    = errors.New("emerge: attach exact stake in ugnot (>= 100000ugnot)")
	ErrUnknownWager     = errors.New("emerge: wager room not found")
	ErrWagerClosed      = errors.New("emerge: wager room is not open")
	ErrWagerFull        = errors.New("emerge: wager room is already full")
	ErrAlreadyJoined    = errors.New("emerge: already joined this wager room")
	ErrNotParticipant   = errors.New("emerge: caller is not a participant in this wager room")
	ErrInvalidCandidate = errors.New("emerge: winner must be a joined participant")
	ErrNeedOpponent     = errors.New("emerge: at least 2 participants required to settle")
	ErrCannotCancelYet  = errors.New("emerge: active multi-player wager can only be refunded after timeout")
	ErrEscrowShortfall  = errors.New("emerge: insufficient realm escrow balance")
)

type WagerRoom struct {
	ID            int
	RoomCode      string
	Host          address
	MapID         string
	Mode          string
	Stake         int64
	MaxPlayers    int
	Pool          int64
	Participants  []address
	Votes         map[string]address // voter -> voted winner
	Status        string             // OPEN, SETTLED, REFUNDED
	Winner        address
	CreatedHeight int64
	SettledHeight int64
}

var (
	wagerRooms         []*WagerRoom
	nextWagerID        = 1
	totalWageredVolume int64
)

// CreateWagerRoom opens an escrowed GNOT wager room tied to a Emerge P2P room code.
// The host's entry stake must be attached in ugnot with the call.
func CreateWagerRoom(cur realm, roomCode, mapID, mode string, maxPlayers int) int {
	if !cur.Previous().IsUserCall() {
		panic(ErrUserCallOnly)
	}
	cleanCode := strings.ToUpper(sanitizeTag(roomCode, 12))
	if len(cleanCode) < 2 {
		panic(ErrBadRoomCode)
	}
	if !emerge_elo.IsValidMap(mapID) {
		panic(emerge_elo.ErrBadMap)
	}
	if !emerge_elo.IsValidMode(mode) {
		panic(emerge_elo.ErrBadMode)
	}
	if maxPlayers < 2 || maxPlayers > 10 {
		panic(ErrBadMaxPlayers)
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != wagerDenom || sent[0].Amount < MinWagerStake {
		panic(ErrBadWagerStake)
	}
	stake := sent[0].Amount
	caller := cur.Previous().Address()
	getOrCreatePlayer(caller)

	w := &WagerRoom{
		ID:            nextWagerID,
		RoomCode:      cleanCode,
		Host:          caller,
		MapID:         mapID,
		Mode:          mode,
		Stake:         stake,
		MaxPlayers:    maxPlayers,
		Pool:          stake,
		Participants:  []address{caller},
		Votes:         make(map[string]address),
		Status:        "OPEN",
		CreatedHeight: runtime.ChainHeight(),
	}
	nextWagerID++
	wagerRooms = append(wagerRooms, w)
	totalWageredVolume += stake

	chain.Emit(
		"WagerCreated",
		"wager_id", strconv.Itoa(w.ID),
		"room_code", cleanCode,
		"host", caller.String(),
		"stake", strconv.FormatInt(stake, 10),
	)
	return w.ID
}

// JoinWagerRoom enters an open wager room by attaching the exact entry stake in ugnot.
func JoinWagerRoom(cur realm, wagerID int) {
	if !cur.Previous().IsUserCall() {
		panic(ErrUserCallOnly)
	}
	w := mustWager(wagerID)
	if w.Status != "OPEN" {
		panic(ErrWagerClosed)
	}
	if len(w.Participants) >= w.MaxPlayers {
		panic(ErrWagerFull)
	}
	caller := cur.Previous().Address()
	if isWagerParticipant(w, caller) {
		panic(ErrAlreadyJoined)
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != wagerDenom || sent[0].Amount != w.Stake {
		panic(ErrBadWagerStake)
	}

	getOrCreatePlayer(caller)
	w.Participants = append(w.Participants, caller)
	w.Pool += w.Stake
	totalWageredVolume += w.Stake

	chain.Emit(
		"WagerJoined",
		"wager_id", strconv.Itoa(w.ID),
		"player", caller.String(),
		"pool", strconv.FormatInt(w.Pool, 10),
	)
}

// ReportWagerWinner records a participant's vote for the match winner.
// Pays out the escrowed GNOT pot automatically once majority consensus (or 1v1 opponent concession) is reached.
func ReportWagerWinner(cur realm, wagerID int, winnerAddrStr string) {
	if !cur.Previous().IsUserCall() {
		panic(ErrUserCallOnly)
	}
	w := mustWager(wagerID)
	if w.Status != "OPEN" {
		panic(ErrWagerClosed)
	}
	if len(w.Participants) < 2 {
		panic(ErrNeedOpponent)
	}
	caller := cur.Previous().Address()
	if !isWagerParticipant(w, caller) {
		panic(ErrNotParticipant)
	}
	candidate := address(strings.TrimSpace(winnerAddrStr))
	if !isWagerParticipant(w, candidate) {
		panic(ErrInvalidCandidate)
	}

	w.Votes[caller.String()] = candidate

	votesFor := 0
	for _, v := range w.Votes {
		if v == candidate {
			votesFor++
		}
	}

	conceded1v1 := len(w.Participants) == 2 && caller != candidate
	majority := votesFor*2 > len(w.Participants)

	if conceded1v1 || majority {
		payout := w.Pool
		w.Status = "SETTLED"
		w.Winner = candidate
		w.SettledHeight = runtime.ChainHeight()

		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		realmAddr := cur.Address()
		if banker_.GetCoin(realmAddr, wagerDenom) < payout {
			panic(ErrEscrowShortfall)
		}
		banker_.SendCoins(realmAddr, candidate, chain.Coins{chain.NewCoin(wagerDenom, payout)})

		chain.Emit(
			"WagerSettled",
			"wager_id", strconv.Itoa(w.ID),
			"winner", candidate.String(),
			"payout", strconv.FormatInt(payout, 10),
		)
	}
}

// CancelWagerRoom refunds stakes if the host cancels before an opponent joins,
// or if any participant triggers a timeout refund after WagerRefundBlocks.
func CancelWagerRoom(cur realm, wagerID int) {
	if !cur.Previous().IsUserCall() {
		panic(ErrUserCallOnly)
	}
	w := mustWager(wagerID)
	if w.Status != "OPEN" {
		panic(ErrWagerClosed)
	}
	caller := cur.Previous().Address()
	if !isWagerParticipant(w, caller) {
		panic(ErrNotParticipant)
	}

	soloHostCancel := len(w.Participants) == 1 && caller == w.Host
	timedOut := runtime.ChainHeight()-w.CreatedHeight >= WagerRefundBlocks
	if !soloHostCancel && !timedOut {
		panic(ErrCannotCancelYet)
	}

	w.Status = "REFUNDED"
	w.SettledHeight = runtime.ChainHeight()
	totalRefund := w.Stake * int64(len(w.Participants))

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if banker_.GetCoin(realmAddr, wagerDenom) < totalRefund {
		panic(ErrEscrowShortfall)
	}
	for _, part := range w.Participants {
		banker_.SendCoins(realmAddr, part, chain.Coins{chain.NewCoin(wagerDenom, w.Stake)})
	}

	chain.Emit(
		"WagerRefunded",
		"wager_id", strconv.Itoa(w.ID),
		"room_code", w.RoomCode,
	)
}

func WagerCount() int {
	return len(wagerRooms)
}

func TotalWageredUgnot() int64 {
	return totalWageredVolume
}

func mustWager(id int) *WagerRoom {
	for _, w := range wagerRooms {
		if w.ID == id {
			return w
		}
	}
	panic(ErrUnknownWager)
}

func isWagerParticipant(w *WagerRoom, addr address) bool {
	for _, p := range w.Participants {
		if p == addr {
			return true
		}
	}
	return false
}
