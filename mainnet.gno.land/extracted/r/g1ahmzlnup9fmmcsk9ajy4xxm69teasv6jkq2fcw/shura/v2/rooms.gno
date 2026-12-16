package shura

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	maxAbout   = 140
	maxQuorum  = 9
	maxMembers = 500
	maxRules   = 10
	maxRule    = 120
)

var (
	rooms     avl.Tree // name -> *Room
	roomOrder []string // names, oldest first
)

// NewRoom creates a room in Solo mode, owned by the caller.
func NewRoom(cur realm, name, about string) {
	caller := cur.Previous().Address()
	name = strings.TrimSpace(name)
	assertRoomName(name)
	if rooms.Has(name) {
		panic("room name is taken: " + name)
	}
	r := &Room{
		Name:    name,
		About:   clip(about, maxAbout),
		Owner:   caller,
		Mode:    Solo,
		Quorum:  1,
		Created: height(),
		members: avl.NewTree(),
		latest:  avl.NewTree(),
		openBy:  avl.NewTree(),
	}
	r.addMember(caller)
	r.note(caller, "Created the room in Solo mode")
	rooms.Set(name, r)
	roomOrder = append(roomOrder, name)
	chain.Emit("RoomCreated", "room", name, "owner", caller.String())
}

// Graduate moves a room forward: Solo to Council or Open, Council to Open.
// It never moves back, so an owner cannot take power back once given away.
// quorum is the number of votes on one side that decides a case (2 to 9).
func Graduate(cur realm, room, mode string, quorum int) {
	caller := cur.Previous().Address()
	r := mustRoom(room)
	assertOwner(r, caller)
	m := parseMode(mode)
	if m <= r.Mode {
		panic("a room only moves forward (Solo, then Council, then Open); this one is already " + r.Mode.String())
	}
	if quorum < 2 || quorum > maxQuorum {
		panic("quorum must be between 2 and 9, so no one decides alone")
	}
	if m == Council && r.members.Size() < quorum {
		panic("add at least " + strconv.Itoa(quorum) + " members before moving to Council")
	}
	r.Mode = m
	r.Quorum = quorum
	r.note(caller, "Moved the room to "+m.String()+": "+strconv.Itoa(quorum)+" votes decide")
	chain.Emit("RoomGraduated", "room", r.Name, "mode", m.String(), "quorum", strconv.Itoa(quorum))
}

// SetRules replaces the room's rulebook: one rule per line, up to 10.
// Reports cite a rule by its number. Rules are frozen once a room is Open,
// so nobody can change the rules under the people who judge by them.
func SetRules(cur realm, room, rules string) {
	caller := cur.Previous().Address()
	r := mustRoom(room)
	assertOwner(r, caller)
	if r.Mode == Open {
		panic("an Open room keeps the rules it opened with")
	}
	var out []string
	for _, line := range strings.Split(rules, "\n") {
		line = strings.TrimSpace(strings.TrimLeft(strings.TrimSpace(line), "0123456789.)-* "))
		if line == "" {
			continue
		}
		if len(out) == maxRules {
			panic("a room can have up to 10 rules")
		}
		out = append(out, clip(line, maxRule))
	}
	r.Rules = out
	r.note(caller, "Set "+strconv.Itoa(len(out))+" rule(s)")
	chain.Emit("RulesSet", "room", r.Name, "count", strconv.Itoa(len(out)))
}

// RuleText returns rule n of a room ("" for 0 or an unknown rule).
func (r *Room) ruleText(n int) string {
	if n < 1 || n > len(r.Rules) {
		return ""
	}
	return r.Rules[n-1]
}

// AddMember lets the owner appoint a member (Solo or Council rooms).
func AddMember(cur realm, room string, member address) {
	caller := cur.Previous().Address()
	r := mustRoom(room)
	assertOwner(r, caller)
	if r.Mode == Open {
		panic("this room is Open: people join by themselves")
	}
	if !member.IsValid() {
		panic("invalid address")
	}
	if r.isMember(member) {
		panic("already a member")
	}
	r.addMember(member)
	r.note(caller, "Added member "+member.String())
	chain.Emit("MemberAdded", "room", r.Name, "member", member.String())
}

// RemoveMember lets the owner remove a member of a Council room. It is logged
// publicly, and it cannot bring a Council below its quorum.
func RemoveMember(cur realm, room string, member address) {
	caller := cur.Previous().Address()
	r := mustRoom(room)
	assertOwner(r, caller)
	if r.Mode == Open {
		panic("this room is Open: members can only leave by themselves")
	}
	if !r.isMember(member) {
		panic("not a member")
	}
	if r.Mode == Council && r.members.Size()-1 < r.Quorum {
		panic("a Council cannot have fewer members than its quorum")
	}
	r.members.Remove(member.String())
	r.note(caller, "Removed member "+member.String())
	chain.Emit("MemberRemoved", "room", r.Name, "member", member.String())
}

// Join adds the caller to an Open room.
func Join(cur realm, room string) {
	caller := cur.Previous().Address()
	r := mustRoom(room)
	if r.Mode != Open {
		panic("this room is " + r.Mode.String() + ": members are appointed by the owner")
	}
	if r.isMember(caller) {
		panic("you are already a member")
	}
	r.addMember(caller)
	if r.Vouches > 0 {
		r.member(caller).Pending = true
		r.note(caller, "Joined; can vote after "+strconv.Itoa(r.Vouches)+" vouch(es) from members")
	} else {
		r.note(caller, "Joined")
	}
	chain.Emit("MemberJoined", "room", r.Name, "member", caller.String())
}

// Leave removes the caller from a room. The owner of a Solo room cannot leave.
func Leave(cur realm, room string) {
	caller := cur.Previous().Address()
	r := mustRoom(room)
	if !r.isMember(caller) {
		panic("you are not a member")
	}
	if r.Mode == Solo && caller == r.Owner {
		panic("the owner decides in a Solo room and cannot leave it")
	}
	if r.Mode == Council && r.members.Size()-1 < r.Quorum {
		panic("a Council cannot have fewer members than its quorum")
	}
	r.members.Remove(caller.String())
	r.note(caller, "Left")
	chain.Emit("MemberLeft", "room", r.Name, "member", caller.String())
}

// --- helpers ---

func (r *Room) addMember(a address) {
	if r.members.Size() >= maxMembers {
		panic("this room is full")
	}
	r.members.Set(a.String(), &Member{Addr: a, Since: height()})
}

func (r *Room) isMember(a address) bool { return r.members.Has(a.String()) }

func (r *Room) member(a address) *Member {
	v := r.members.Get(a.String())
	if v == nil {
		return nil
	}
	return v.(*Member)
}

func (r *Room) note(who address, what string) {
	r.history = append(r.history, Entry{At: height(), Who: who, What: what})
}

func mustRoom(name string) *Room {
	v := rooms.Get(name)
	if v == nil {
		panic("no room named " + name)
	}
	return v.(*Room)
}

func assertOwner(r *Room, a address) {
	if a != r.Owner {
		panic("only the room owner can do this")
	}
}

func parseMode(s string) Mode {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "council":
		return Council
	case "open":
		return Open
	case "solo":
		return Solo
	}
	panic("mode must be council or open")
}

func assertRoomName(name string) {
	if len(name) < 3 || len(name) > 24 {
		panic("room name must be 3 to 24 characters")
	}
	for _, c := range name {
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-'
		if !ok {
			panic("room name may use a-z, 0-9 and - only")
		}
	}
}

func height() int64 { return runtime.ChainHeight() }

// clip trims s and cuts it to max bytes without splitting a character.
func clip(s string, max int) string {
	s = strings.TrimSpace(s)
	if len(s) <= max {
		return s
	}
	out := ""
	for _, c := range s {
		if len(out)+len(string(c)) > max-3 {
			break
		}
		out += string(c)
	}
	return out + "..."
}
