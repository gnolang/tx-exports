// Package sects is the RealmCraft sect realm: player organizations with
// ranks (Member/Elder/Leader), reputation, contributions, achievements,
// and sect-bound technique grants.
//
// Sect techniques are registered per sect in the techniques realm's
// registry (see techniques.RegisterSectTechnique). RegisterSectTechnique
// and RevokeSectTechnique below are the ONLY user-facing registration
// entry points: leader-only, for the caller's own sect. This realm
// verifies sect existence and leader authority before calling into
// techniques, which trusts this realm's PkgPath (same trust model as the
// techniques grant path) because techniques cannot import sects (cycle).
//
// TRUST MODEL (see docs/CONTRACTS.md): user-facing functions authenticate
// the player via cur.Previous() (direct user call only). RecordAchievement
// authenticates the CALLING REALM by exact PkgPath (quests only) and trusts
// that realm to pass the true sect ID. Cross-realm calls into players and
// techniques pass the user address this realm authenticated itself. No realm
// mutates another realm's state except through these public functions.
package sects

import (
	"chain/runtime"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/techniques"
)

var (
	sects      map[int64]types.Sect
	members    map[int64]map[address]types.Member
	nextSectID int64
	// liveIDs lists live sect IDs in ascending order. ListSects pages
	// this index instead of scanning 1..nextSectID: deleted IDs are
	// never reused, so a bare range scan made every directory page pay
	// for every sect ever deleted (SOL-02).
	liveIDs []int64
	// memberOrder lists each sect's members in JOIN order (founder
	// first). ListMembersPaged pages this index instead of ranging the
	// members map, whose iteration order is unspecified (UP-10). It is
	// maintained on join/leave alongside the members map: append on
	// CreateSect/JoinSect, ordered removal on LeaveSect, whole-entry
	// delete when a sect is deleted.
	memberOrder map[int64][]address
)

func init() {
	sects = make(map[int64]types.Sect)
	members = make(map[int64]map[address]types.Member)
	nextSectID = 1
	liveIDs = make([]int64, 0)
	memberOrder = make(map[int64][]address)
}

// requireUser returns the calling user address, panicking unless this is a
// direct user call (MsgCall from an EOA).
func requireUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("sects: direct user call required")
	}
	return prev.Address()
}

// mustHaveCharacter returns the caller's player record, panicking if the
// caller has no character yet. (UP-22: one LookupPlayer call instead of
// HasPlayer + GetPlayer.)
func mustHaveCharacter(addr address) types.Player {
	p, ok := players.LookupPlayer(addr)
	if !ok {
		panic("sects: no character for this address; call CreateCharacter first")
	}
	return p
}

// mySect returns the caller's sect and membership record, panicking if the
// caller is not in a sect or has no membership record.
func mySect(me address) (types.Sect, types.Member) {
	p := mustHaveCharacter(me)
	if p.SectID == 0 {
		panic("sects: not in a sect")
	}
	s, ok := sects[p.SectID]
	if !ok {
		panic("sects: sect not found")
	}
	m, ok := members[p.SectID][me]
	if !ok {
		panic("sects: not a member of this sect")
	}
	return s, m
}

// requireLeader returns the caller's sect and membership, panicking unless
// the caller is the sect Leader.
func requireLeader(me address) (types.Sect, types.Member) {
	s, m := mySect(me)
	if m.Rank != types.RankLeader {
		panic("sects: only the sect leader can do this")
	}
	return s, m
}

// CreateSect founds a new sect for 100 XP. The founder becomes Leader.
func CreateSect(cur realm, name string, motto string) int64 {
	me := requireUser(cur)
	// UP-18: reuse mustHaveCharacter's result instead of fetching the
	// player record a second time.
	p := mustHaveCharacter(me)
	if !rules.ValidateName(name) {
		panic("sects: invalid sect name (2-24 chars, letters/digits/space/_/-)")
	}
	if !rules.ValidateMotto(motto) {
		panic("sects: invalid motto (at most 80 chars, letters/digits/space and .,!?'\")")
	}
	if p.SectID != 0 {
		panic("sects: already in a sect; leave it before founding a new one")
	}
	players.SpendXP(cross(cur), me, 100)
	id := nextSectID
	nextSectID++
	sects[id] = types.Sect{
		ID:            id,
		Name:          name,
		Motto:         motto,
		Founder:       me,
		Leader:        me,
		CreatedHeight: runtime.ChainHeight(),
		MemberCount:   1,
	}
	liveIDs = append(liveIDs, id)
	members[id] = map[address]types.Member{
		me: {
			SectID:       id,
			Addr:         me,
			Rank:         types.RankLeader,
			JoinedHeight: runtime.ChainHeight(),
		},
	}
	memberOrder[id] = []address{me}
	players.SetSect(cross(cur), me, id)
	return id
}

// JoinSect adds the caller to an existing sect as a Member.
func JoinSect(cur realm, sectID int64) {
	me := requireUser(cur)
	// UP-18: reuse mustHaveCharacter's result instead of fetching the
	// player record a second time.
	p := mustHaveCharacter(me)
	s, ok := sects[sectID]
	if !ok {
		panic("sects: sect not found")
	}
	if p.SectID != 0 {
		panic("sects: already in a sect; leave it before joining another")
	}
	if members[sectID] == nil {
		members[sectID] = make(map[address]types.Member)
	}
	members[sectID][me] = types.Member{
		SectID:       sectID,
		Addr:         me,
		Rank:         types.RankMember,
		JoinedHeight: runtime.ChainHeight(),
	}
	memberOrder[sectID] = append(memberOrder[sectID], me)
	s.MemberCount++
	sects[sectID] = s
	players.SetSect(cross(cur), me, sectID)
}

// LeaveSect removes the caller from their sect. A Leader with other members
// must transfer leadership first; the last member may leave freely, and the
// sect is then DELETED (no leaderless sect can remain: after deletion no
// one can join it, its ID is never reused, and ListSects skips it).
// This closes audit finding F-01 (Phase 2): previously a leader leaving
// last left Leader pointing at a departed address with no recovery path.
func LeaveSect(cur realm) {
	me := requireUser(cur)
	s, m := mySect(me)
	if m.Rank == types.RankLeader && s.MemberCount > 1 {
		panic("sects: transfer leadership first")
	}
	delete(members[s.ID], me)
	// Remove the member from the join-order index (ordered removal;
	// leaves are rare, so the shift is cheap).
	for i, addr := range memberOrder[s.ID] {
		if addr == me {
			memberOrder[s.ID] = append(memberOrder[s.ID][:i], memberOrder[s.ID][i+1:]...)
			break
		}
	}
	s.MemberCount--
	if s.MemberCount <= 0 {
		delete(sects, s.ID)
		delete(members, s.ID)
		delete(memberOrder, s.ID)
		// Remove the ID from the live index (ordered removal;
		// deletions are rare, so the shift is cheap).
		for i, id := range liveIDs {
			if id == s.ID {
				liveIDs = append(liveIDs[:i], liveIDs[i+1:]...)
				break
			}
		}
	} else {
		sects[s.ID] = s
	}
	players.SetSect(cross(cur), me, 0)
}

// TransferLeadership makes `to` the new Leader; the caller becomes Elder.
func TransferLeadership(cur realm, to address) {
	me := requireUser(cur)
	s, m := requireLeader(me)
	if to == me {
		panic("sects: cannot transfer leadership to yourself")
	}
	tm, ok := members[s.ID][to]
	if !ok {
		panic("sects: target is not a member of this sect")
	}
	tm.Rank = types.RankLeader
	members[s.ID][to] = tm
	m.Rank = types.RankElder
	members[s.ID][me] = m
	s.Leader = to
	sects[s.ID] = s
}

// Promote raises a Member to Elder. Leader only.
func Promote(cur realm, member address) {
	me := requireUser(cur)
	s, _ := requireLeader(me)
	tm, ok := members[s.ID][member]
	if !ok {
		panic("sects: target is not a member of this sect")
	}
	if tm.Rank != types.RankMember {
		panic("sects: only a Member can be promoted to Elder")
	}
	tm.Rank = types.RankElder
	members[s.ID][member] = tm
}

// Demote lowers an Elder to Member. Leader only.
func Demote(cur realm, member address) {
	me := requireUser(cur)
	s, _ := requireLeader(me)
	tm, ok := members[s.ID][member]
	if !ok {
		panic("sects: target is not a member of this sect")
	}
	if tm.Rank != types.RankElder {
		panic("sects: only an Elder can be demoted to Member")
	}
	tm.Rank = types.RankMember
	members[s.ID][member] = tm
}

// Contribute spends the caller's XP (10..1000) for sect reputation
// (+1 reputation per 10 XP) and records the member's contribution.
func Contribute(cur realm, xpAmt int64) {
	me := requireUser(cur)
	s, m := mySect(me)
	if xpAmt < 10 || xpAmt > 1000 {
		panic("sects: contribution must be between 10 and 1000 XP")
	}
	players.SpendXP(cross(cur), me, xpAmt)
	s.Reputation += xpAmt / 10
	sects[s.ID] = s
	m.Contribution += xpAmt
	members[s.ID][me] = m
}

// RegisterSectTechnique registers a sect-bound technique to the caller's
// own sect, so that sect may grant it and its members may learn it.
// Leader only. The techniques realm re-verifies that the technique is
// sect-bound; this realm has already verified the sect exists and the
// caller leads it. Registering an already-registered technique is an
// idempotent no-op success.
func RegisterSectTechnique(cur realm, techID string) {
	me := requireUser(cur)
	s, _ := requireLeader(me)
	techniques.RegisterSectTechnique(cross(cur), s.ID, techID)
}

// RevokeSectTechnique removes a sect-bound technique's registration from
// the caller's own sect, so that sect may no longer grant it and its
// members may no longer learn or level it (already-learned levels are
// kept). Leader only. Revoking a technique that is not registered is a
// safe no-op.
func RevokeSectTechnique(cur realm, techID string) {
	me := requireUser(cur)
	s, _ := requireLeader(me)
	techniques.RevokeSectTechnique(cross(cur), s.ID, techID)
}

// GrantSectTechnique bestows a sect-bound technique on a member of the
// caller's own sect. Caller must be Leader or Elder. Works for ANY
// technique registered to the caller's sect (see RegisterSectTechnique);
// the techniques realm re-verifies the registration itself.
func GrantSectTechnique(cur realm, memberAddr address, techID string) {
	me := requireUser(cur)
	s, m := mySect(me)
	if m.Rank < types.RankElder {
		panic("sects: only the sect leader or an elder can grant techniques")
	}
	if _, ok := members[s.ID][memberAddr]; !ok {
		panic("sects: target is not a member of this sect")
	}
	techniques.GrantTechnique(cross(cur), memberAddr, techID, s.ID)
}

// RecordAchievement records a sect achievement. Caller: quests realm ONLY.
func RecordAchievement(cur realm, sectID int64, name string) {
	if cur.Previous().PkgPath() != types.RealmQuests {
		panic("sects: unauthorized caller realm: " + cur.Previous().PkgPath())
	}
	if name == "" {
		panic("sects: achievement name required")
	}
	s, ok := sects[sectID]
	if !ok {
		panic("sects: sect not found")
	}
	s.Achievements = append(s.Achievements, name)
	if len(s.Achievements) > 20 {
		s.Achievements = s.Achievements[len(s.Achievements)-20:]
	}
	s.AchievementCount++
	s.Reputation += 5
	sects[sectID] = s
}

// --- reads ---

// GetSect returns a copy of a sect record.
func GetSect(id int64) (types.Sect, bool) {
	s, ok := sects[id]
	if !ok {
		return types.Sect{}, false
	}
	return copySect(s), true
}

// copySect deep-copies a sect (its achievements slice must not alias state).
func copySect(s types.Sect) types.Sect {
	if s.Achievements != nil {
		ach := make([]string, len(s.Achievements))
		copy(ach, s.Achievements)
		s.Achievements = ach
	}
	return s
}

// ListSects returns all sects in ID order (value copies). It pages the
// live-ID index, so deleted IDs cost nothing (SOL-02).
func ListSects() []types.Sect {
	out := make([]types.Sect, 0, len(sects))
	for _, id := range liveIDs {
		if s, ok := sects[id]; ok {
			out = append(out, copySect(s))
		}
	}
	return out
}

// validatePage panics on invalid pagination args (offset < 0 or
// limit <= 0) and clamps the limit to the shared maxPageSize, returning
// the effective limit. (UP-22: delegates to rules.ValidatePage; the
// panic wording is unchanged.)
func validatePage(offset, limit int64) int64 {
	return rules.ValidatePage(offset, limit, "sects")
}

// ListSectsPaged returns one page of sects in ID order plus the total
// sect count, so callers can page (offset beyond the end returns an
// empty page, not an error). Deleted sect IDs are skipped, never reused.
//
// Window-first (UP-01): only the requested window of the live-ID index
// is copied (copySect deep-copies achievements) — the old implementation
// copied every live sect before slicing.
func ListSectsPaged(offset, limit int64) ([]types.Sect, int64) {
	limit = validatePage(offset, limit)
	total := int64(len(liveIDs))
	start, end := rules.PageWindow(total, offset, limit)
	out := make([]types.Sect, 0, end-start)
	for _, id := range liveIDs[start:end] {
		if s, ok := sects[id]; ok {
			out = append(out, copySect(s))
		}
	}
	return out, total
}

// GetMember returns a copy of a membership record.
func GetMember(sectID int64, addr address) (types.Member, bool) {
	if mm, ok := members[sectID]; ok {
		if m, ok := mm[addr]; ok {
			return m, true
		}
	}
	return types.Member{}, false
}

// ListMembersPaged returns one page of a sect's members in JOIN order
// (founder first) plus the total member count, so callers can page
// (offset beyond the end returns an empty page, not an error). It pages
// the per-sect member-order index (UP-10), maintained on join/leave
// alongside the members map — the old detail render ranged the members
// map directly, whose iteration order is unspecified, so a sect's member
// list had no stable order at all. Member records are value copies.
// A sect that does not exist returns an empty page and total 0.
func ListMembersPaged(sectID, offset, limit int64) ([]types.Member, int64) {
	limit = validatePage(offset, limit)
	order, ok := memberOrder[sectID]
	if !ok {
		return []types.Member{}, 0
	}
	total := int64(len(order))
	start, end := rules.PageWindow(total, offset, limit)
	out := make([]types.Member, 0, end-start)
	for _, addr := range order[start:end] {
		if m, ok := members[sectID][addr]; ok {
			out = append(out, m)
		}
	}
	return out, total
}

// MemberSect returns the sect ID a player belongs to (0 if none).
func MemberSect(addr address) int64 {
	if p, ok := players.LookupPlayer(addr); ok {
		return p.SectID
	}
	return 0
}

// GetSectReputation returns a sect's reputation (panics if no such sect).
func GetSectReputation(id int64) int64 {
	s, ok := sects[id]
	if !ok {
		panic("sects: sect not found")
	}
	return s.Reputation
}

// RankName returns the display name of a member rank.
func RankName(rank int) string {
	switch rank {
	case types.RankLeader:
		return "Leader"
	case types.RankElder:
		return "Elder"
	default:
		return "Member"
	}
}
