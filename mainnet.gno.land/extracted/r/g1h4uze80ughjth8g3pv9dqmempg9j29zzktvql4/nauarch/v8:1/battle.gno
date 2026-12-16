package nauarch

import (
	"chain"
	"chain/runtime"
	"encoding/hex"
	"strconv"
	"strings"

	seabed "gno.land/p/g1h4uze80ughjth8g3pv9dqmempg9j29zzktvql4/seabed/v0"
	"gno.land/p/nt/avl/v0"
)

var (
	battles avl.Tree
	nextID  int
)

func key(id int) string {
	s := strconv.Itoa(id)
	return strings.Repeat("0", 10-len(s)) + s
}

func find(id int) (*Battle, bool) {
	if id < 1 || id > nextID {
		return nil, false
	}
	b, ok := battles.Get(key(id)).(*Battle)
	return b, ok
}

func load(id int) *Battle {
	b, ok := find(id)
	if !ok {
		panic(ErrNoGame)
	}
	return b
}

func must(err error) {
	if err != nil {
		panic(err)
	}
}

func now() int64 {
	return runtime.ChainHeight()
}

func emit(kind string, b *Battle, attrs ...string) {
	chain.Emit(kind, append([]string{"id", strconv.Itoa(b.ID)}, attrs...)...)
}

func OpenBattle(cur realm, rootHex string, inviteKeyHex string) int {
	root, err := seabed.ParseHash(rootHex)
	must(err)
	invite, err := hex.DecodeString(inviteKeyHex)
	if err != nil || (len(invite) != 0 && len(invite) != 32) {
		panic(ErrBadInvite)
	}
	captain := cur.Previous().Address()
	enlist(captain, now())
	nextID++
	b := newBattle(nextID, captain, root, invite, now())
	battles.Set(key(b.ID), b)
	track(b)
	emit("BattleOpened", b, "captain", captain.String(), "private", strconv.FormatBool(b.Private))
	return b.ID
}

func JoinBattle(cur realm, id int, rootHex string, signatureHex string) {
	root, err := seabed.ParseHash(rootHex)
	must(err)
	signature, err := hex.DecodeString(signatureHex)
	if err != nil {
		panic(ErrBadInvite)
	}
	b := load(id)
	captain := cur.Previous().Address()
	must(b.join(captain, root, signature, now()))
	enlist(captain, now())
	track(b)
	emit("BattleJoined", b, "captain", captain.String())
}

func Fire(cur realm, id int, cell int) {
	b := load(id)
	must(b.fire(cur.Previous().Address(), cell, now()))
	emit("Shot", b, "cell", strconv.Itoa(cell))
}

func Answer(cur realm, id int, cell int, hit bool, saltHex string, proofHex string, next int) {
	salt, err := seabed.ParseHash(saltHex)
	must(err)
	proof, err := seabed.ParseProof(proofHex)
	must(err)
	if hit && next != NoCell {
		panic(ErrHitKeepsTurn)
	}
	b := load(id)
	captain := cur.Previous().Address()
	must(b.answer(captain, cell, hit, salt, proof, now()))
	emit("Answer", b, "cell", strconv.Itoa(cell), "hit", strconv.FormatBool(hit))
	if b.Status == Revealing {
		emit("FleetSunk", b, "winner", b.Sides[b.Winner].Captain.String())
		return
	}
	if next == NoCell {
		return
	}
	must(b.fire(captain, next, now()))
	emit("Shot", b, "cell", strconv.Itoa(next))
}

func Reveal(cur realm, id int, cells string, saltsHex string) {
	board, err := parseCells(cells)
	must(err)
	if len(saltsHex) != seabed.Cells*64 {
		panic(seabed.ErrBadHex)
	}
	salts := make([]seabed.Hash, seabed.Cells)
	for i := range salts {
		salts[i], err = seabed.ParseHash(saltsHex[i*64 : (i+1)*64])
		must(err)
	}
	b := load(id)
	captain := cur.Previous().Address()
	decided, err := b.reveal(captain, board, salts)
	must(err)
	seat := b.seat(captain)
	charted := chart(b, seat, board)
	learn(b, seat, board, charted)
	emit("BoardRevealed", b, "captain", captain.String(), "valid", strconv.FormatBool(b.Sides[seat].Valid), "charted", strconv.FormatBool(charted))
	if decided {
		finish(b)
	}
	if b.VsNauarch && b.Status == Finished && b.Sides[1].Revealed {
		nauarchOps.Remove(key(b.ID))
	}
}

func finish(b *Battle) {
	track(b)
	settle(b)
	payout(b)
	if b.scored() {
		emit("BattleWon", b, "winner", b.Sides[b.Winner].Captain.String(), "reason", reasonName(b.Reason))
	} else {
		emit("BattleUnscored", b, "shots", strconv.Itoa(b.Shots), "reason", reasonName(b.Reason))
	}
}

func after(b *Battle, decided bool) {
	switch {
	case decided:
		finish(b)
	case b.Status == Cancelled:
		track(b)
		payout(b)
		returnFight(b)
		battles.Remove(key(b.ID))
		emit("BattleCancelled", b)
	case b.Status == Revealing:
		emit("RevealDue", b, "winner", b.Sides[b.Winner].Captain.String(), "reason", reasonName(b.Reason))
	}
}

func ClaimTimeout(cur realm, id int) {
	b := load(id)
	decided, err := b.claimTimeout(now())
	must(err)
	after(b, decided)
}

func Resign(cur realm, id int) {
	b := load(id)
	decided, err := b.resign(cur.Previous().Address(), now())
	must(err)
	after(b, decided)
}

func reasonName(r Reason) string {
	switch r {
	case FleetSunk:
		return "fleet sunk"
	case TimedOut:
		return "opponent ran out of time"
	case RevealTimedOut:
		return "opponent did not reveal the fleet in time"
	case IllegalFleet:
		return "opponent's fleet was illegal"
	case Resigned:
		return "opponent struck the colours"
	case Withdrawn:
		return "withdrawn"
	default:
		return ""
	}
}
