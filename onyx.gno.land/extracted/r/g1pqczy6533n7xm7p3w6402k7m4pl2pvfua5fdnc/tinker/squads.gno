package tinker

import (
	"chain"
	"crypto/sha256"
	"encoding/hex"
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/seqid/v0"
)

// CreateSquad starts a squad with the caller as owner and only member.
// codeHash is the sha256 hex of the invite code the owner shares off-chain.
// stakeUgnot is fixed for the life of the squad, 0 turns stakes off.
func CreateSquad(cur realm, name, codeHash string, stakeUgnot int64) seqid.ID {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUser)
	}
	caller := prev.Address()

	name = strings.TrimSpace(name)
	n := utf8.RuneCountInString(name)
	if n < MinSquadNameLen || n > MaxSquadNameLen {
		panic(ErrBadSquadName)
	}
	if hasControlChars(name, false) {
		panic(ErrBadChars)
	}
	codeHash = mustValidCodeHash(codeHash)
	if stakeUgnot < 0 || stakeUgnot > MaxStakeUgnot {
		panic(ErrBadStake)
	}

	b := getOrCreateBuilder(caller)
	day := today()
	checkCanJoin(b, day)

	id := squadIDs.Next()
	s := &Squad{
		ID:         id,
		Name:       name,
		Owner:      caller,
		Members:    []address{caller},
		CodeHash:   codeHash,
		StakeUgnot: stakeUgnot,
		CreatedDay: day,
	}
	squads.Set(idKey(id), s)
	b.SquadID = id

	chain.Emit("SquadCreated", "squad", id.String(), "owner", caller.String(), "name", name)
	return id
}

// JoinSquad adds the caller to a squad when sha256(code) matches its code hash.
func JoinSquad(cur realm, squadID seqid.ID, code string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUser)
	}
	caller := prev.Address()

	s := mustGetSquad(squadID)
	if len(s.Members) == 0 {
		panic(ErrSquadClosed)
	}
	if hashCode(code) != s.CodeHash {
		panic(ErrWrongCode)
	}
	if len(s.Members) >= MaxMembers {
		panic(ErrSquadFull)
	}

	b := getOrCreateBuilder(caller)
	day := today()
	checkCanJoin(b, day)

	s.Members = append(s.Members, caller)
	b.SquadID = s.ID

	chain.Emit("MemberJoined", "squad", s.ID.String(), "member", caller.String())
	updateSquadDay(s, day)
}

// LeaveSquad removes the caller from their squad and starts the hop cooldown.
// When the owner leaves, the longest-standing member becomes owner. When the
// last member leaves, the squad closes for good.
func LeaveSquad(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUser)
	}
	caller := prev.Address()

	b, ok := getBuilder(caller)
	if !ok || b.SquadID == 0 {
		panic(ErrNotInSquad)
	}
	s := mustGetSquad(b.SquadID)
	day := today()

	s.removeMember(caller)
	if s.Owner == caller {
		if len(s.Members) > 0 {
			s.Owner = s.Members[0]
		} else {
			s.Owner = ""
		}
	}
	b.SquadID = 0
	b.LeftSquadDay = day

	chain.Emit("MemberLeft", "squad", s.ID.String(), "member", caller.String(), "reason", "left")
	updateSquadDay(s, day)
}

// Kick removes a member. Owner only. A kicked member gets no cooldown, since
// they didn't choose to leave.
func Kick(cur realm, member address) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUser)
	}
	caller := prev.Address()

	b, ok := getBuilder(caller)
	if !ok || b.SquadID == 0 {
		panic(ErrNotInSquad)
	}
	s := mustGetSquad(b.SquadID)
	if s.Owner != caller {
		panic(ErrNotOwner)
	}
	if member == caller {
		panic(ErrCannotKickSelf)
	}
	if !s.isMember(member) {
		panic(ErrNotMember)
	}

	s.removeMember(member)
	if mb, ok := getBuilder(member); ok {
		mb.SquadID = 0
	}

	chain.Emit("MemberLeft", "squad", s.ID.String(), "member", member.String(), "reason", "kicked")
	updateSquadDay(s, today())
}

// RotateCode replaces the invite code hash. Owner only. Old codes stop working.
func RotateCode(cur realm, codeHash string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUser)
	}
	caller := prev.Address()

	b, ok := getBuilder(caller)
	if !ok || b.SquadID == 0 {
		panic(ErrNotInSquad)
	}
	s := mustGetSquad(b.SquadID)
	if s.Owner != caller {
		panic(ErrNotOwner)
	}
	s.CodeHash = mustValidCodeHash(codeHash)
	chain.Emit("CodeRotated", "squad", s.ID.String())
}

// HashCode returns the sha256 hex of an invite code, for clients that want
// the realm's own hashing. Pure, no state.
func HashCode(code string) string { return hashCode(code) }

func hashCode(code string) string {
	sum := sha256.Sum256([]byte(code))
	return hex.EncodeToString(sum[:])
}

func mustValidCodeHash(h string) string {
	h = strings.ToLower(strings.TrimSpace(h))
	if len(h) != codeHashHexLen {
		panic(ErrBadCodeHash)
	}
	if _, err := hex.DecodeString(h); err != nil {
		panic(ErrBadCodeHash)
	}
	return h
}

// checkCanJoin enforces one squad per builder and the hop cooldown.
func checkCanJoin(b *Builder, day int64) {
	if b.SquadID != 0 {
		panic(ErrAlreadyInSquad)
	}
	if b.LeftSquadDay >= 0 && day < b.LeftSquadDay+HopCooldownDays {
		panic(ErrHopCooldown)
	}
}
