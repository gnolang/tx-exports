package brinewar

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

func load(id int) *Battle {
	b, ok := battles.Get(key(id)).(*Battle)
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

func OpenBattle(cur realm, rootHex string, inviteHashHex string) int {
	root, err := seabed.ParseHash(rootHex)
	must(err)
	var invite seabed.Hash
	private := inviteHashHex != ""
	if private {
		invite, err = seabed.ParseHash(inviteHashHex)
		must(err)
	}
	captain := cur.Previous().Address()
	enlist(captain, now())
	nextID++
	b := newBattle(nextID, captain, root, invite, private, now())
	battles.Set(key(b.ID), b)
	emit("BattleOpened", b, "captain", captain.String(), "private", strconv.FormatBool(private))
	return b.ID
}

func JoinBattle(cur realm, id int, rootHex string, secretHex string) {
	root, err := seabed.ParseHash(rootHex)
	must(err)
	secret, err := hex.DecodeString(secretHex)
	if err != nil {
		panic(ErrBadInvite)
	}
	b := load(id)
	captain := cur.Previous().Address()
	must(b.join(captain, root, secret, now()))
	enlist(captain, now())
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
	shooter := b.Shooter
	must(b.answer(captain, cell, hit, salt, proof, now()))
	emit("Answer", b, "cell", strconv.Itoa(cell), "hit", strconv.FormatBool(hit))
	if hit {
		award(b.Sides[shooter].Captain, XPHit)
	}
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
	emit("BoardRevealed", b, "captain", captain.String(), "valid", strconv.FormatBool(b.Sides[seat].Valid))
	if decided {
		settle(b)
		emit("BattleWon", b, "winner", b.Sides[b.Winner].Captain.String(), "reason", reasonName(b.Reason))
	}
}

func ClaimTimeout(cur realm, id int) {
	b := load(id)
	must(b.claimTimeout(now()))
	if b.Status == Finished {
		settle(b)
		emit("BattleWon", b, "winner", b.Sides[b.Winner].Captain.String(), "reason", reasonName(b.Reason))
		return
	}
	emit("BattleCancelled", b)
}

func Resign(cur realm, id int) {
	b := load(id)
	must(b.resign(cur.Previous().Address()))
	if b.Status == Finished {
		settle(b)
		emit("BattleWon", b, "winner", b.Sides[b.Winner].Captain.String(), "reason", reasonName(b.Reason))
		return
	}
	emit("BattleCancelled", b)
}

func reasonName(r Reason) string {
	switch r {
	case FleetSunk:
		return "fleet sunk"
	case TimedOut:
		return "opponent ran out of time"
	case RevealTimedOut:
		return "winner did not reveal the fleet in time"
	case IllegalFleet:
		return "winner's fleet was illegal"
	case Resigned:
		return "opponent struck the colours"
	case Withdrawn:
		return "withdrawn"
	default:
		return ""
	}
}
