package tinker

import (
	"chain"
	"chain/runtime"

	"gno.land/p/nt/seqid/v0"
)

const (
	ReactFire     uint8 = 1
	ReactEyes     uint8 = 2
	ReactQuestion uint8 = 3

	MaxCommentsPerLog       = 20
	MaxCommentsPerAuthorDay = 30
)

// Confirm vouches for a squadmate's log. On a verified log it also counts
// toward the ship. The thumbs-up in the app maps here.
func Confirm(cur realm, logID seqid.ID) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUser)
	}
	caller := prev.Address()

	l := mustGetLog(logID)
	mustSameSquad(caller, l)
	if l.Author == caller {
		panic(ErrSelfConfirm)
	}
	if l.Confirmers.Has(caller.String()) {
		panic(ErrAlreadyConfirmed)
	}
	var sh *Ship
	if l.ShipID != 0 {
		sh, _ = getShip(l.ShipID)
		if sh != nil && sh.Pending {
			panic(ErrShipPending)
		}
	}

	l.Confirmers.Set(caller.String(), true)
	chain.Emit("Confirmed", "log", l.ID.String(), "by", caller.String())

	if sh != nil && !sh.Confirmed {
		s := mustGetSquad(l.SquadID)
		if l.Confirmers.Size() >= confirmThreshold(len(s.Members)) {
			confirmShip(sh)
		}
	}
}

// React sets the caller's reaction on a squadmate's log. One per address per
// log, and it can be changed.
func React(cur realm, logID seqid.ID, kind uint8) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUser)
	}
	caller := prev.Address()

	if kind < ReactFire || kind > ReactQuestion {
		panic(ErrBadReaction)
	}
	l := mustGetLog(logID)
	mustSameSquad(caller, l)
	l.Reactions.Set(caller.String(), kind)
	chain.Emit("Reacted", "log", l.ID.String(), "by", caller.String(), "kind", itoa64(int64(kind)))
}

// Comment adds a short reply under a squadmate's log. The reply chips in the
// app post here.
func Comment(cur realm, logID seqid.ID, text string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUser)
	}
	caller := prev.Address()

	text = mustValidText(text)
	l := mustGetLog(logID)
	mustSameSquad(caller, l)
	if l.Comments >= MaxCommentsPerLog {
		panic(ErrTooManyComments)
	}
	dk := dayKey(caller, today())
	n := 0
	if v := commentDay.Get(dk); v != nil {
		n = v.(int)
	}
	if n >= MaxCommentsPerAuthorDay {
		panic(ErrCommentRateLimit)
	}

	l.Comments++
	comments.Set(idKey(l.ID)+":"+idKey(seqid.ID(l.Comments)), &LogComment{
		Author: caller,
		Text:   text,
		Height: runtime.ChainHeight(),
	})
	commentDay.Set(dk, n+1)
	chain.Emit("Commented", "log", l.ID.String(), "by", caller.String())
}

// confirmThreshold is how many confirms a ship needs: two, or every other
// member in a smaller squad, and never fewer than one.
func confirmThreshold(members int) int {
	t := members - 1
	if t > 2 {
		t = 2
	}
	if t < 1 {
		t = 1
	}
	return t
}

func confirmShip(sh *Ship) {
	sh.Confirmed = true
	b := getOrCreateBuilder(sh.Builder)
	b.Ships++
	if sh.DeployHeight > b.LastShipH {
		b.LastShipH = sh.DeployHeight
	}
	totalShips++
	confirmed.Set(idKey(confirmSeq.Next()), sh.ID)
	chain.Emit("ShipConfirmed", "ship", sh.ID.String(), "builder", sh.Builder.String(), "path", sh.PkgPath)
	updatePass(b)
}

func mustSameSquad(caller address, l *Log) {
	b, ok := getBuilder(caller)
	if !ok || b.SquadID == 0 || b.SquadID != l.SquadID {
		panic(ErrOtherSquad)
	}
}
