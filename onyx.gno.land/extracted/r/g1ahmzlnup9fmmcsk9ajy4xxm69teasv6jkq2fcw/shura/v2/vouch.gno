package shura

import (
	"chain"
	"strconv"
)

const (
	maxVouchesNeeded = 3  // most vouches a room can ask of a newcomer
	maxVouchesGiven  = 10 // most people one member can vouch for in a room
)

// SetVouches sets how many vouches from members a newcomer to an Open room
// needs before they can vote. Joining and reporting stay open to everyone.
//
// Anyone can make many addresses; a vouch is a member saying "I know this is
// a separate, real person", and it stays on that member's public record. Like
// the rules, this is set before the room opens and freezes when it does.
func SetVouches(cur realm, room string, n int) {
	caller := cur.Previous().Address()
	r := mustRoom(room)
	assertOwner(r, caller)
	if r.Mode == Open {
		panic("an Open room keeps the vouch rule it opened with")
	}
	if n < 0 || n > maxVouchesNeeded {
		panic("a room can ask for 0 to " + strconv.Itoa(maxVouchesNeeded) + " vouches")
	}
	r.Vouches = n
	if n == 0 {
		r.note(caller, "Newcomers can vote as soon as they join")
	} else {
		r.note(caller, "Newcomers need "+strconv.Itoa(n)+" vouch(es) from members before they vote")
	}
	chain.Emit("VouchesSet", "room", r.Name, "vouches", strconv.Itoa(n))
}

// Vouch says the caller knows a newcomer is a real, separate person. Only
// members who can vote can vouch, so trust grows out from the room's founders.
func Vouch(cur realm, room string, member address) {
	caller := cur.Previous().Address()
	r := mustRoom(room)
	me := r.member(caller)
	if me == nil {
		panic("only members of " + r.Name + " can vouch")
	}
	if me.Pending {
		panic("you need your own vouches before you can vouch for others")
	}
	if caller == member {
		panic("you cannot vouch for yourself")
	}
	m := r.member(member)
	if m == nil {
		panic("that address is not a member of " + r.Name)
	}
	if !m.Pending {
		panic("that member can already vote")
	}
	for _, v := range m.Vouchers {
		if v == caller {
			panic("you already vouched for this member")
		}
	}
	if me.Gave >= maxVouchesGiven {
		panic("each member can vouch for at most " + strconv.Itoa(maxVouchesGiven) + " people in a room")
	}
	m.Vouchers = append(m.Vouchers, caller)
	me.Gave++
	r.note(caller, "Vouched for "+member.String())
	if len(m.Vouchers) >= r.Vouches {
		m.Pending = false
		r.note(member, "Can vote now: vouched by "+strconv.Itoa(len(m.Vouchers))+" member(s)")
	}
	chain.Emit("Vouched", "room", r.Name, "by", caller.String(), "for", member.String())
}

// canVote reports whether a member's vote counts: members who still need
// vouches can report and reply, but not judge.
func (r *Room) canVote(a address) bool {
	m := r.member(a)
	return m != nil && !m.Pending
}

// CanVote reports whether an address can vote in a room (for other realms).
func CanVote(room string, a address) bool {
	v := rooms.Get(room)
	return v != nil && v.(*Room).canVote(a)
}
