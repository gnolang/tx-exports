package blindhat

import (
	"chain"
	"crypto/sha256"
	"strconv"
	"time"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/bhcrypto/v1"
)

// Flag re-checks one part of a change to the hat. step names the change.
// before, proof and after are the hat it built on, its proof and the hat it
// made, taken from the transactions; they must match the stored hashes.
//
// Parts: "lock" k and "mix" k (round k) of a join, "mix" k of a mix, "unlock"
// k of a leave, and "hat" for a malformed hat made by any change.
//
// If the part fails, the member who made the change is removed and barred,
// and the hat winds back to before their registration. After Start the round
// goes back to registration as in a redraw. If the part holds, the call fails
// and only the flagger's gas is spent.
func Flag(cur realm, id uint64, step uint32, part string, k int, before, proof, after []byte) {
	r := mustRound(id)
	defer r.save()
	r.mustFlaggable()
	c := r.liveChange(step)
	ref := r.ref(cur)
	if !validHat(before) || string(hashOf(ref, before)) != c.Before {
		panic("That is not the hat the change built on.")
	}
	if !validHat(after) || string(hashOf(ref, after)) != c.After {
		panic("That is not the hat the change made.")
	}
	if ph := sha256.Sum256(proof); string(ph[:]) != c.Proof {
		panic("That is not the proof the change sent.")
	}
	ctx := r.ctxAt(cur, c.Who, c.Step, c.Redraws)

	bad := false
	switch c.Kind + "/" + part {
	case kindJoin + "/hat", kindLeave + "/hat", kindMix + "/hat":
		_, ok := bhcrypto.DecodeHat(after)
		bad = !ok
	case kindJoin + "/lock":
		p, _ := bhcrypto.DecodeJoin(proof)
		if k < 0 || k >= p.Locks() {
			panic("No such lock.")
		}
		bad = !bhcrypto.VerifyLock(ctx, p.Y, k, mustCard(before, k), p.Lock(k))
	case kindJoin + "/mix":
		mustRoundIndex(k)
		p, _ := bhcrypto.DecodeJoin(proof)
		prev := mustDecode(before)
		out, ok := bhcrypto.DecodeHat(after)
		in, okIn := bhcrypto.JoinMixInput(ref, prev, c.Who.String(), p)
		bad = !ok || !okIn || !bhcrypto.VerifyMixRound(ctx, in, out, p.Mix().Commits, k, p.Mix().Opening(k))
	case kindMix + "/mix":
		mustRoundIndex(k)
		prev := mustDecode(before)
		out, ok := bhcrypto.DecodeHat(after)
		m, _ := bhcrypto.DecodeMixCall(proof, len(prev.Cards))
		bad = !ok || !bhcrypto.VerifyMixRound(ctx, prev, out, m.Commits, k, m.Opening(k))
	case kindLeave + "/unlock":
		p, _ := bhcrypto.DecodeLeave(proof)
		if k < 0 || k >= p.Unlocks() {
			panic("No such unlock.")
		}
		bad = !r.unlockHolds(ctx, c.Who, k, before, after, p)
	default:
		panic("That part cannot be flagged on a " + c.Kind + ".")
	}
	if !bad {
		panic("That part checks out. The flag does not hold.")
	}
	r.uphold(cur, c.Who, c.Kind+" "+part+" "+strconv.Itoa(k), before)
}

// FlagOpen re-checks piece k of a member's Open. pieces is the argument of
// their Open transaction.
func FlagOpen(cur realm, id uint64, who address, k int, pieces []byte) {
	r := mustRound(id)
	defer r.save()
	r.mustFlaggable()
	m := r.member(who)
	if m == nil || m.Out != "" || !m.Opened {
		panic("That member has not opened.")
	}
	if ph := sha256.Sum256(pieces); string(ph[:]) != m.Pieces {
		panic("Those are not the pieces they sent.")
	}
	n, _ := bhcrypto.PiecesSize(pieces)
	if k < 0 || k >= n {
		panic("No such piece.")
	}
	card := mustCard(r.hat, k)
	prev := mustCard(r.hat, (k-1+n)%n)
	if bhcrypto.VerifyPieceAt(r.ctx(cur, who), point(m.Y), k, r.base(), card, prev.Tag, bhcrypto.PieceAt(pieces, k)) {
		panic("That piece checks out. The flag does not hold.")
	}
	r.uphold(cur, who, "open piece "+strconv.Itoa(k), nil)
}

// unlockHolds checks unlock k and that the card it lifted came out as c2 − U,
// with c1 and the tag unchanged, at its place in the new hat.
func (r *round) unlockHolds(ctx bhcrypto.Context, who address, k int, before, after []byte, p bhcrypto.LeaveParts) bool {
	card := mustCard(before, k)
	u := p.Unlock(k)
	if !bhcrypto.VerifyUnlock(ctx, point(r.member(who).Y), k, card, u) {
		return false
	}
	if k == p.Index {
		return true
	}
	at := k
	if k > p.Index {
		at = k - 1
	}
	out, ok := bhcrypto.HatCard(after, at)
	if !ok {
		return false
	}
	U, _ := bhcrypto.DecodePoint(u[:64], false)
	return out.C1 == card.C1 && out.Tag == card.Tag && out.C2 == bhcrypto.Add(card.C2, bhcrypto.Neg(U))
}

// uphold removes and bars the offender, credits the flagger, and winds back.
func (r *round) uphold(cur realm, offender address, part string, evidence []byte) {
	by := cur.Previous().Address()
	m := r.member(offender)
	m.Out = outCheated
	r.flags = append(r.flags, flag{By: by, Offender: offender, Part: part, Time: time.Now().Unix()}.pack())
	addStats(by, func(s *record) { s.Watchdog++ })
	r.rewind(cur, m.joinPos, r.StartedAt != 0, evidence)
	chain.Emit("Flag", "id", idStr(r.ID), "offender", offender.String(), "by", by.String(), "part", part)
}

// Flags count until exchange day; after it the gifts are given.
func (r *round) mustFlaggable() {
	r.mustLive()
	if time.Now().Unix() >= r.ExchangeAt {
		panic("Flags close on exchange day.")
	}
}

func (r *round) liveChange(step uint32) *change {
	for i := 0; i < r.liveLen(); i++ {
		// A packed change starts with its step.
		at := u32At(r.live, i)
		if uint32((&unpacker{s: r.history[at]}).num()) == step {
			return unpackChange(r.history[at])
		}
	}
	panic("That change is not part of the current hat.")
}

func mustRoundIndex(k int) {
	if k < 0 || k >= bhcrypto.MixRounds {
		panic("No such mix round.")
	}
}

func mustDecode(hat []byte) bhcrypto.Hat {
	h, ok := bhcrypto.DecodeHat(hat)
	if !ok {
		panic("The hat it built on is malformed. Flag the change that made that one.")
	}
	return h
}
