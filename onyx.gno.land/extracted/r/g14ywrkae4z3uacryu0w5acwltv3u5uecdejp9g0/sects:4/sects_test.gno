package sects

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/cultivation"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/techniques"
)

// NOTE on coverage: CreateSect costs 100 XP (per CONTRACTS.md §8) and a
// fresh character holds 0 XP. There is no XP-granting path reachable from
// this package's tests (players.GrantXP accepts only cultivation/quests
// callers), so no sect can be created here. The success paths of
// CreateSect/JoinSect/LeaveSect/Promote/Demote/Contribute/
// GrantSectTechnique are therefore DEFERRED to integration testing (once
// cultivation's Cultivate can fund XP). These tests cover every abort path
// reachable without a sect, plus the interrealm caller check and rendering.
// The 100 XP cost is implemented exactly per contract and is NOT lowered
// to make tests pass.
//
// UPDATE (Phase 2, per-sect technique registry): the registry tests
// appended at the end of this file DO fund XP by importing cultivation
// (Cultivate 13x = 104 XP, then CreateSect for 100 XP), so the
// CreateSect/JoinSect/GrantSectTechnique success paths are now covered
// here too, including the per-sect registration matrix. The note above
// still describes the earlier tests, which run first and keep their
// no-sect assumptions (state persists across test functions; the registry
// tests are appended last).

func TestCreateSectInsufficientXP(cur realm, t *testing.T) {
	alice := address("g1alice00000000000000000000000000000000000")
	testing.SetOriginCaller(alice)
	players.CreateCharacter(cross(cur), "Alice")
	before := len(ListSects())
	aborted := revive(func() {
		CreateSect(cross(cur), "Azure Peak", "Reach the sky.")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "insufficient XP") {
		t.Errorf("expected insufficient-XP abort, got %#v", aborted)
	}
	if len(ListSects()) != before {
		t.Errorf("expected no sect created after failed CreateSect")
	}
	if MemberSect(alice) != 0 {
		t.Errorf("expected Alice to remain sectless, got sect %d", MemberSect(alice))
	}
	if players.GetPlayer(alice).XP != 0 {
		t.Errorf("expected Alice XP unchanged at 0, got %d", players.GetPlayer(alice).XP)
	}
}

func TestCreateSectValidation(cur realm, t *testing.T) {
	bob := address("g1bob0000000000000000000000000000000000000")
	testing.SetOriginCaller(bob)
	players.CreateCharacter(cross(cur), "Bob")
	badNames := []string{"", "a", "ThisNameIsFarTooLongForTheRealm", "bad!name", " lead", "trail ", "two  spaces"}
	for _, name := range badNames {
		aborted := revive(func() {
			CreateSect(cross(cur), name, "Fine motto.")
		})
		msg, ok := aborted.(string)
		if !ok || !strings.Contains(msg, "invalid sect name") {
			t.Errorf("name %q: expected invalid-name rejection, got %#v", name, aborted)
		}
	}
	badMottos := []string{
		"This motto is far too long for any sect banner, it keeps going past eighty characters.",
		"bad@motto",
		"motto#with$symbols",
	}
	for _, motto := range badMottos {
		aborted := revive(func() {
			CreateSect(cross(cur), "Azure Peak", motto)
		})
		msg, ok := aborted.(string)
		if !ok || !strings.Contains(msg, "invalid motto") {
			t.Errorf("motto %q: expected invalid-motto rejection, got %#v", motto, aborted)
		}
	}
	if MemberSect(bob) != 0 {
		t.Errorf("expected Bob to remain sectless after rejected creates")
	}
}

func TestCreateSectNoCharacter(cur realm, t *testing.T) {
	carol := address("g1carol00000000000000000000000000000000000")
	testing.SetOriginCaller(carol)
	aborted := revive(func() {
		CreateSect(cross(cur), "Azure Peak", "Reach the sky.")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "no character") {
		t.Errorf("expected no-character abort, got %#v", aborted)
	}
}

func TestJoinSectUnknown(cur realm, t *testing.T) {
	dave := address("g1dave000000000000000000000000000000000000")
	testing.SetOriginCaller(dave)
	players.CreateCharacter(cross(cur), "Dave")
	for _, id := range []int64{0, 1, 999} {
		aborted := revive(func() {
			JoinSect(cross(cur), id)
		})
		msg, ok := aborted.(string)
		if !ok || !strings.Contains(msg, "sect not found") {
			t.Errorf("JoinSect(%d): expected sect-not-found abort, got %#v", id, aborted)
		}
	}
	if MemberSect(dave) != 0 {
		t.Errorf("expected Dave to remain sectless after rejected joins")
	}
}

func TestJoinSectNoCharacter(cur realm, t *testing.T) {
	erin := address("g1erin000000000000000000000000000000000000")
	testing.SetOriginCaller(erin)
	aborted := revive(func() {
		JoinSect(cross(cur), 1)
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "no character") {
		t.Errorf("expected no-character abort, got %#v", aborted)
	}
}

func TestLeaveSectWithoutSect(cur realm, t *testing.T) {
	frank := address("g1frank00000000000000000000000000000000000")
	testing.SetOriginCaller(frank)
	players.CreateCharacter(cross(cur), "Frank")
	aborted := revive(func() {
		LeaveSect(cross(cur))
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "not in a sect") {
		t.Errorf("expected not-in-a-sect abort, got %#v", aborted)
	}
}

func TestSectLeaderOpsWithoutSect(cur realm, t *testing.T) {
	grace := address("g1grace00000000000000000000000000000000000")
	testing.SetOriginCaller(grace)
	players.CreateCharacter(cross(cur), "Grace")
	heidi := address("g1heidi00000000000000000000000000000000000")
	cases := []struct {
		name string
		call func()
	}{
		{"TransferLeadership", func() { TransferLeadership(cross(cur), heidi) }},
		{"Promote", func() { Promote(cross(cur), heidi) }},
		{"Demote", func() { Demote(cross(cur), heidi) }},
		{"Contribute", func() { Contribute(cross(cur), 50) }},
		{"GrantSectTechnique", func() { GrantSectTechnique(cross(cur), heidi, "azure-dragon") }},
	}
	for _, c := range cases {
		aborted := revive(c.call)
		msg, ok := aborted.(string)
		if !ok || !strings.Contains(msg, "not in a sect") {
			t.Errorf("%s: expected not-in-a-sect abort, got %#v", c.name, aborted)
		}
	}
}

func TestRecordAchievementUnauthorized(cur realm, t *testing.T) {
	ivan := address("g1ivan000000000000000000000000000000000000")
	testing.SetOriginCaller(ivan)
	// A user calling RecordAchievement directly must abort: only the
	// quests realm may call it.
	aborted := revive(func() {
		RecordAchievement(cross(cur), 1, "Oathsworn")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "unauthorized caller") {
		t.Errorf("expected unauthorized-caller abort for RecordAchievement, got %#v", aborted)
	}
	// A user calling it for a nonexistent sect must still abort on the
	// caller check first, not on the sect lookup.
	aborted = revive(func() {
		RecordAchievement(cross(cur), 999, "Oathsworn")
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "unauthorized caller") {
		t.Errorf("expected unauthorized-caller abort for RecordAchievement(999), got %#v", aborted)
	}
}

func TestSectReads(cur realm, t *testing.T) {
	judy := address("g1judy000000000000000000000000000000000000")
	// No character: MemberSect is 0, GetMember is absent, GetSect is absent.
	if MemberSect(judy) != 0 {
		t.Errorf("expected MemberSect 0 for unknown address, got %d", MemberSect(judy))
	}
	if _, ok := GetSect(1); ok {
		t.Errorf("expected GetSect(1) to be absent (no sect can exist yet)")
	}
	if _, ok := GetMember(1, judy); ok {
		t.Errorf("expected GetMember to be absent for unknown sect/member")
	}
	if len(ListSects()) != 0 {
		t.Errorf("expected no sects in this test run, got %d", len(ListSects()))
	}
}

func TestRender(cur realm, t *testing.T) {
	home := Render("")
	if !strings.Contains(home, "Sects") {
		t.Errorf("home render missing title: %q", home)
	}
	if !strings.Contains(home, "No sects yet") {
		t.Errorf("home render should report no sects yet: %q", home)
	}
	detail := Render("sects/1")
	if !strings.Contains(detail, "Unknown sect") {
		t.Errorf("expected unknown-sect page for sects/1, got %q", detail)
	}
	badID := Render("sects/abc")
	if !strings.Contains(badID, "Unknown sect") {
		t.Errorf("expected unknown-sect page for sects/abc, got %q", badID)
	}
	bad := Render("nonsense/path")
	if !strings.Contains(bad, "Unknown path") {
		t.Errorf("expected unknown-path page, got %q", bad)
	}
}

// --- Per-sect technique registry tests (Phase 2) ---
//
// Helpers: founders grind 13 cultivates (104 XP) to afford CreateSect
// (100 XP). Heights are per-test bases; the cultivate cooldown is
// per-address, so bases may overlap across addresses, but distinct bases
// keep breakthrough rolls independent.

// secCultN cultivates n times for addr starting at height h, stepping 5
// blocks (the cooldown) per session.
func secCultN(cur realm, addr address, n int, h int64) {
	for i := 0; i < n; i++ {
		testing.SetOriginCaller(addr)
		testing.SetHeight(h + int64(i)*5)
		cultivation.Cultivate(cross(cur))
	}
}

// secFounder creates a character, grinds 104 XP and founds a sect.
func secFounder(cur realm, addr address, name, sectName string, h int64) int64 {
	testing.SetOriginCaller(addr)
	players.CreateCharacter(cross(cur), name)
	secCultN(cur, addr, 13, h)
	testing.SetOriginCaller(addr)
	return CreateSect(cross(cur), sectName, "Rise together")
}

// secMember creates a character and joins sectID as a Member.
func secMember(cur realm, addr address, name string, sectID int64) {
	testing.SetOriginCaller(addr)
	players.CreateCharacter(cross(cur), name)
	testing.SetOriginCaller(addr)
	JoinSect(cross(cur), sectID)
}

// secStage2 grinds a fresh character to Qi Gathering (stage 2): 7
// cultivates, breakthrough, 18 cultivates, breakthrough. Ends at XP 0,
// spirit 90. Both breakthroughs are 100% chance, so any height works.
func secStage2(cur realm, t *testing.T, addr address, h int64) {
	secCultN(cur, addr, 7, h)
	testing.SetOriginCaller(addr)
	testing.SetHeight(h + 35)
	ok, msg := cultivation.Breakthrough(cross(cur))
	if !ok {
		t.Errorf("expected first breakthrough to succeed, got %q", msg)
	}
	secCultN(cur, addr, 18, h+40)
	testing.SetOriginCaller(addr)
	testing.SetHeight(h + 130)
	ok, msg = cultivation.Breakthrough(cross(cur))
	if !ok {
		t.Errorf("expected second breakthrough to succeed, got %q", msg)
	}
	if players.GetPlayer(addr).Stage != types.StageQiGathering {
		t.Errorf("expected stage Qi Gathering, got %s", players.GetPlayer(addr).Stage.Name())
	}
}

// secMemberStage2 creates a stage-2 character and joins sectID.
func secMemberStage2(cur realm, t *testing.T, addr address, name string, sectID int64, h int64) {
	testing.SetOriginCaller(addr)
	players.CreateCharacter(cross(cur), name)
	secStage2(cur, t, addr, h)
	testing.SetOriginCaller(addr)
	JoinSect(cross(cur), sectID)
}

// secRegister registers techID to the leader's own sect as a user call.
func secRegister(cur realm, leader address, techID string) {
	testing.SetOriginCaller(leader)
	RegisterSectTechnique(cross(cur), techID)
}

// secRevoke revokes techID from the leader's own sect as a user call.
func secRevoke(cur realm, leader address, techID string) {
	testing.SetOriginCaller(leader)
	RevokeSectTechnique(cross(cur), techID)
}

// secGrant grants techID to member as a user call from leader.
func secGrant(cur realm, leader, member address, techID string) {
	testing.SetOriginCaller(leader)
	GrantSectTechnique(cross(cur), member, techID)
}

// secAbort asserts a revive-caught abort whose message contains substr.
func secAbort(t *testing.T, substr string, call func()) {
	aborted := revive(call)
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, substr) {
		t.Errorf("expected abort containing %q, got %#v", substr, aborted)
	}
}

func TestRegisterTwoSectsDifferentTechniques(cur realm, t *testing.T) {
	leadA := address("g1sraaa00000000000000000000000000000000000")
	memA := address("g1sraab00000000000000000000000000000000000")
	leadB := address("g1sraba00000000000000000000000000000000000")
	memB := address("g1srabb00000000000000000000000000000000000")
	sectA := secFounder(cur, leadA, "Sraaa", "Azure Dawn", 100000)
	sectB := secFounder(cur, leadB, "Sraba", "Crimson Dawn", 100100)
	if sectA == sectB {
		t.Fatalf("expected two distinct sect IDs, got %d twice", sectA)
	}
	secMember(cur, memA, "Sraab", sectA)
	secMember(cur, memB, "Srabb", sectB)

	// Each sect registers a DIFFERENT sect technique.
	secRegister(cur, leadA, "azure-dragon")
	secRegister(cur, leadB, "crimson-oath")
	if !techniques.IsRegistered(sectA, "azure-dragon") || techniques.IsRegistered(sectA, "crimson-oath") {
		t.Errorf("expected azure-dragon only registered to sect %d", sectA)
	}
	if !techniques.IsRegistered(sectB, "crimson-oath") || techniques.IsRegistered(sectB, "azure-dragon") {
		t.Errorf("expected crimson-oath only registered to sect %d", sectB)
	}

	// Grants work for members of the owning sect.
	secGrant(cur, leadA, memA, "azure-dragon")
	if techniques.GetLevel(memA, "azure-dragon") != 1 {
		t.Errorf("expected azure-dragon level 1 for sect A member, got %d", techniques.GetLevel(memA, "azure-dragon"))
	}
	secGrant(cur, leadB, memB, "crimson-oath")
	if techniques.GetLevel(memB, "crimson-oath") != 1 {
		t.Errorf("expected crimson-oath level 1 for sect B member, got %d", techniques.GetLevel(memB, "crimson-oath"))
	}

	// Grants fail across sects: the techniques registry rejects a
	// technique the caller's sect never registered...
	secAbort(t, "not registered to sect", func() { secGrant(cur, leadA, memA, "crimson-oath") })
	secAbort(t, "not registered to sect", func() { secGrant(cur, leadB, memB, "azure-dragon") })
	// ...and the sects layer rejects granting to a non-member.
	secAbort(t, "not a member", func() { secGrant(cur, leadA, memB, "azure-dragon") })
	secAbort(t, "not a member", func() { secGrant(cur, leadB, memA, "crimson-oath") })
	if techniques.GetLevel(memA, "crimson-oath") != 0 || techniques.GetLevel(memB, "azure-dragon") != 0 {
		t.Errorf("expected no cross-sect grants to land")
	}
}

func TestRegisterSameTechniqueTwoSects(cur realm, t *testing.T) {
	leadA := address("g1srbaa00000000000000000000000000000000000")
	memA := address("g1srbab00000000000000000000000000000000000")
	leadB := address("g1srbba00000000000000000000000000000000000")
	memB := address("g1srbbb00000000000000000000000000000000000")
	sectA := secFounder(cur, leadA, "Srbaa", "Twin Peak A", 200000)
	sectB := secFounder(cur, leadB, "Srbba", "Twin Peak B", 200100)
	secMember(cur, memA, "Srbab", sectA)
	secMember(cur, memB, "Srbbb", sectB)

	// The SAME base technique registered to two sects independently.
	secRegister(cur, leadA, "azure-dragon")
	secRegister(cur, leadB, "azure-dragon")
	if !techniques.IsRegistered(sectA, "azure-dragon") || !techniques.IsRegistered(sectB, "azure-dragon") {
		t.Errorf("expected azure-dragon registered to both sects %d and %d", sectA, sectB)
	}
	secGrant(cur, leadA, memA, "azure-dragon")
	secGrant(cur, leadB, memB, "azure-dragon")
	if techniques.GetLevel(memA, "azure-dragon") != 1 || techniques.GetLevel(memB, "azure-dragon") != 1 {
		t.Errorf("expected azure-dragon level 1 for both members, got %d / %d",
			techniques.GetLevel(memA, "azure-dragon"), techniques.GetLevel(memB, "azure-dragon"))
	}
	// Re-registering an already-registered pair is an idempotent no-op.
	secRegister(cur, leadA, "azure-dragon")
	if !techniques.IsRegistered(sectA, "azure-dragon") || techniques.GetLevel(memA, "azure-dragon") != 1 {
		t.Errorf("expected idempotent re-register to change nothing")
	}
}

func TestRegisterNonLeaderRejected(cur realm, t *testing.T) {
	lead := address("g1srcaa00000000000000000000000000000000000")
	mem := address("g1srcab00000000000000000000000000000000000")
	sect := secFounder(cur, lead, "Srcaa", "Gate Sect", 300000)
	secMember(cur, mem, "Srcab", sect)

	// A plain Member may not register.
	secAbort(t, "only the sect leader", func() { secRegister(cur, mem, "azure-dragon") })
	secAbort(t, "only the sect leader", func() { secRevoke(cur, mem, "azure-dragon") })
	// Neither may an Elder: registration is leader-only.
	testing.SetOriginCaller(lead)
	Promote(cross(cur), mem)
	secAbort(t, "only the sect leader", func() { secRegister(cur, mem, "azure-dragon") })
	if techniques.IsRegistered(sect, "azure-dragon") {
		t.Errorf("expected no registration after rejected calls")
	}
	// A sectless user may not register either.
	ghost := address("g1srcac00000000000000000000000000000000000")
	testing.SetOriginCaller(ghost)
	players.CreateCharacter(cross(cur), "Srcac")
	secAbort(t, "not in a sect", func() { secRegister(cur, ghost, "azure-dragon") })
}

func TestRegisterOpenTechniqueRejected(cur realm, t *testing.T) {
	lead := address("g1srdaa00000000000000000000000000000000000")
	sect := secFounder(cur, lead, "Srdaa", "Open Gate", 400000)
	// An open (non-sect) technique cannot be registered.
	secAbort(t, "not a sect technique", func() { secRegister(cur, lead, "ninefold-temper") })
	secAbort(t, "not a sect technique", func() { secRegister(cur, lead, "silent-mountain") })
	// Neither can an unknown technique.
	secAbort(t, "unknown technique", func() { secRegister(cur, lead, "no-such-art") })
	if techniques.IsRegistered(sect, "ninefold-temper") || techniques.IsRegistered(sect, "silent-mountain") {
		t.Errorf("expected no open technique registered")
	}
	// Revoking a pair that was never registered is a safe no-op.
	secRevoke(cur, lead, "crimson-oath")
	secRevoke(cur, lead, "crimson-oath")
	if techniques.IsRegistered(sect, "crimson-oath") {
		t.Errorf("expected crimson-oath still unregistered after no-op revokes")
	}
}

func TestRevokeRemovesGrantAbility(cur realm, t *testing.T) {
	lead := address("g1sreaa00000000000000000000000000000000000")
	mem := address("g1sreab00000000000000000000000000000000000")
	sect := secFounder(cur, lead, "Sreaa", "Revoke Sect", 500000)
	secMember(cur, mem, "Sreab", sect)
	secRegister(cur, lead, "azure-dragon")
	secGrant(cur, lead, mem, "azure-dragon")
	if techniques.GetLevel(mem, "azure-dragon") != 1 {
		t.Fatalf("setup: expected azure-dragon level 1, got %d", techniques.GetLevel(mem, "azure-dragon"))
	}
	// Revoke: the grant path now aborts, and the level already granted
	// is kept (knowledge cannot be unlearned).
	secRevoke(cur, lead, "azure-dragon")
	if techniques.IsRegistered(sect, "azure-dragon") {
		t.Errorf("expected azure-dragon unregistered after revoke")
	}
	secAbort(t, "not registered to sect", func() { secGrant(cur, lead, mem, "azure-dragon") })
	if techniques.GetLevel(mem, "azure-dragon") != 1 {
		t.Errorf("expected already-granted level 1 kept after revoke, got %d", techniques.GetLevel(mem, "azure-dragon"))
	}
	// Re-registering restores grant ability (level-up via grant).
	secRegister(cur, lead, "azure-dragon")
	secGrant(cur, lead, mem, "azure-dragon")
	if techniques.GetLevel(mem, "azure-dragon") != 2 {
		t.Errorf("expected azure-dragon level 2 after re-register + grant, got %d", techniques.GetLevel(mem, "azure-dragon"))
	}
}

func TestLeaveSectKeepsLevel(cur realm, t *testing.T) {
	lead := address("g1srfaa00000000000000000000000000000000000")
	mem := address("g1srfab00000000000000000000000000000000000")
	sect := secFounder(cur, lead, "Srfaa", "Leaving Sect", 600000)
	secMemberStage2(cur, t, mem, "Srfab", sect, 600100)
	secRegister(cur, lead, "azure-dragon")
	// Member learns the sect technique (stage 2, 35 spirit: 90 -> 55).
	testing.SetOriginCaller(mem)
	techniques.LearnTechnique(cross(cur), "azure-dragon")
	if techniques.GetLevel(mem, "azure-dragon") != 1 || players.GetPlayer(mem).Spirit != 55 {
		t.Fatalf("setup: expected azure-dragon 1 / spirit 55, got %d / %d",
			techniques.GetLevel(mem, "azure-dragon"), players.GetPlayer(mem).Spirit)
	}
	// Leave: the learned level is KEPT.
	testing.SetOriginCaller(mem)
	LeaveSect(cross(cur))
	if MemberSect(mem) != 0 {
		t.Fatalf("expected member sectless after leaving, got sect %d", MemberSect(mem))
	}
	if techniques.GetLevel(mem, "azure-dragon") != 1 {
		t.Errorf("expected learned level kept after leaving, got %d", techniques.GetLevel(mem, "azure-dragon"))
	}
	// But learning/levelling it further now panics, and no new grant
	// can arrive (not a member of the sect any more).
	secAbort(t, "bound to sect", func() {
		testing.SetOriginCaller(mem)
		techniques.LearnTechnique(cross(cur), "azure-dragon")
	})
	secAbort(t, "not a member", func() { secGrant(cur, lead, mem, "azure-dragon") })
	if techniques.GetLevel(mem, "azure-dragon") != 1 || players.GetPlayer(mem).Spirit != 55 {
		t.Errorf("expected no state change after rejected post-leave attempts")
	}
	// Open techniques are unaffected by leaving: still learnable.
	testing.SetOriginCaller(mem)
	techniques.LearnTechnique(cross(cur), "silent-mountain")
	if techniques.GetLevel(mem, "silent-mountain") != 1 || players.GetPlayer(mem).Spirit != 50 {
		t.Errorf("expected open technique still learnable after leaving, got level %d spirit %d",
			techniques.GetLevel(mem, "silent-mountain"), players.GetPlayer(mem).Spirit)
	}
	// Re-joining a sect where the technique is registered restores
	// learning (level-up, 35 spirit: 50 -> 15).
	testing.SetOriginCaller(mem)
	JoinSect(cross(cur), sect)
	testing.SetOriginCaller(mem)
	techniques.LearnTechnique(cross(cur), "azure-dragon")
	if techniques.GetLevel(mem, "azure-dragon") != 2 || players.GetPlayer(mem).Spirit != 15 {
		t.Errorf("expected learning restored after re-joining: level 2 / spirit 15, got %d / %d",
			techniques.GetLevel(mem, "azure-dragon"), players.GetPlayer(mem).Spirit)
	}
}

func TestMigrationRegistryPath(cur realm, t *testing.T) {
	lead := address("g1srgaa00000000000000000000000000000000000")
	mem := address("g1srgab00000000000000000000000000000000000")
	sect := secFounder(cur, lead, "Srgaa", "Legacy Sect", 700000)
	secMemberStage2(cur, t, mem, "Srgab", sect, 700100)

	// The static table no longer binds either sect technique to a sect:
	// SectID is 0 (legacy field) and binding lives in the registry.
	for _, id := range []string{"azure-dragon", "crimson-oath"} {
		tech, ok := techniques.GetTechnique(id)
		if !ok {
			t.Fatalf("expected %s in the library", id)
		}
		if tech.OriginRealm != types.RealmSects {
			t.Errorf("expected %s to stay sect-bound via OriginRealm, got %q", id, tech.OriginRealm)
		}
		if tech.SectID != 0 {
			t.Errorf("expected %s SectID 0 after migration, got %d", id, tech.SectID)
		}
	}
	// Both existing sect techniques are grantable/learnable via the
	// registry path once the leader registers them.
	secRegister(cur, lead, "azure-dragon")
	secRegister(cur, lead, "crimson-oath")
	secGrant(cur, lead, mem, "azure-dragon")
	secGrant(cur, lead, mem, "crimson-oath")
	if techniques.GetLevel(mem, "azure-dragon") != 1 || techniques.GetLevel(mem, "crimson-oath") != 1 {
		t.Errorf("expected both sect techniques granted at level 1, got %d / %d",
			techniques.GetLevel(mem, "azure-dragon"), techniques.GetLevel(mem, "crimson-oath"))
	}
	// Learning the registered azure-dragon works (stage 2 met); the
	// stage gate still applies to crimson-oath (needs Foundation).
	testing.SetOriginCaller(mem)
	techniques.LearnTechnique(cross(cur), "azure-dragon")
	if techniques.GetLevel(mem, "azure-dragon") != 2 {
		t.Errorf("expected azure-dragon level 2 after learning, got %d", techniques.GetLevel(mem, "azure-dragon"))
	}
	secAbort(t, "requires stage", func() {
		testing.SetOriginCaller(mem)
		techniques.LearnTechnique(cross(cur), "crimson-oath")
	})
}

// --- Phase 2 integration fixes: leadership ops, contributions, and
// last-member leave (audit F-01, F-10) ---

func TestTransferLeadershipPromoteDemote(cur realm, t *testing.T) {
	lead := address("g1slfaa00000000000000000000000000000000000")
	mem := address("g1slfab00000000000000000000000000000000000")
	sect := secFounder(cur, lead, "Slfaa", "Lead Sect", 600000)
	secMember(cur, mem, "Slfab", sect)

	// A Member cannot promote anyone (leader-only).
	secAbort(t, "only the sect leader", func() {
		testing.SetOriginCaller(mem)
		Promote(cross(cur), lead)
	})
	// Leader promotes Member -> Elder, then demotes back.
	testing.SetOriginCaller(lead)
	Promote(cross(cur), mem)
	if m, _ := GetMember(sect, mem); m.Rank != types.RankElder {
		t.Errorf("expected member promoted to Elder, got %+v", m)
	}
	secAbort(t, "only a Member can be promoted", func() {
		testing.SetOriginCaller(lead)
		Promote(cross(cur), mem)
	})
	testing.SetOriginCaller(lead)
	Demote(cross(cur), mem)
	if m, _ := GetMember(sect, mem); m.Rank != types.RankMember {
		t.Errorf("expected member demoted to Member, got %+v", m)
	}
	secAbort(t, "only an Elder can be demoted", func() {
		testing.SetOriginCaller(lead)
		Demote(cross(cur), mem)
	})
	// Transfer leadership: the old leader becomes Elder, the new
	// leader is recorded on the sect.
	testing.SetOriginCaller(lead)
	TransferLeadership(cross(cur), mem)
	if s, _ := GetSect(sect); s.Leader != mem {
		t.Errorf("expected new leader %s, got %+v", mem.String(), s)
	}
	if m, _ := GetMember(sect, lead); m.Rank != types.RankElder {
		t.Errorf("expected old leader demoted to Elder, got %+v", m)
	}
	if m, _ := GetMember(sect, mem); m.Rank != types.RankLeader {
		t.Errorf("expected new leader rank Leader, got %+v", m)
	}
	// The old leader (now Elder) can no longer transfer leadership.
	secAbort(t, "only the sect leader", func() {
		testing.SetOriginCaller(lead)
		TransferLeadership(cross(cur), lead)
	})
	// The new leader can demote the old leader to Member.
	testing.SetOriginCaller(mem)
	Demote(cross(cur), lead)
	if m, _ := GetMember(sect, lead); m.Rank != types.RankMember {
		t.Errorf("expected old leader demoted to Member, got %+v", m)
	}
}

func TestContribute(cur realm, t *testing.T) {
	lead := address("g1slfba00000000000000000000000000000000000")
	sect := secFounder(cur, lead, "Slfba", "Tithe Sect", 700000)
	// Founder holds 4 XP after founding; grind 13 more cultivates (+104).
	secCultN(cur, lead, 13, 700100)
	if p := players.GetPlayer(lead); p.XP != 108 {
		t.Fatalf("setup: expected 108 XP, got %+v", p)
	}
	// Out-of-range amounts abort; a valid amount above the balance
	// aborts on insufficient XP. Nothing is spent by the aborts.
	secAbort(t, "between 10 and 1000", func() {
		testing.SetOriginCaller(lead)
		Contribute(cross(cur), 5)
	})
	secAbort(t, "between 10 and 1000", func() {
		testing.SetOriginCaller(lead)
		Contribute(cross(cur), 2000)
	})
	secAbort(t, "insufficient XP", func() {
		testing.SetOriginCaller(lead)
		Contribute(cross(cur), 1000)
	})
	if p := players.GetPlayer(lead); p.XP != 108 {
		t.Errorf("expected XP unchanged at 108 after aborted contributions, got %d", p.XP)
	}
	// A valid contribution: 50 XP -> +5 sect reputation, +50 recorded.
	testing.SetOriginCaller(lead)
	Contribute(cross(cur), 50)
	if s, _ := GetSect(sect); s.Reputation != 5 {
		t.Errorf("expected sect reputation 5 after contributing 50 XP, got %+v", s)
	}
	if m, _ := GetMember(sect, lead); m.Contribution != 50 {
		t.Errorf("expected member contribution 50, got %+v", m)
	}
	if p := players.GetPlayer(lead); p.XP != 58 {
		t.Errorf("expected XP 58 after contributing 50, got %+v", p)
	}
}

func TestLeaderLeavesLastDeletesSect(cur realm, t *testing.T) {
	lead := address("g1slfca00000000000000000000000000000000000")
	sect := secFounder(cur, lead, "Slfca", "Last Banner", 800000)
	// A leader with other members must transfer first.
	mem := address("g1slfcb00000000000000000000000000000000000")
	secMember(cur, mem, "Slfcb", sect)
	if p := players.GetPlayer(mem); p.SectID != sect {
		t.Fatalf("setup: expected member sect %d, got %+v", sect, p)
	}
	if s, _ := GetSect(sect); s.MemberCount != 2 {
		t.Fatalf("setup: expected 2 members, got %+v", s)
	}
	// NOTE: SetOriginCaller must be set OUTSIDE the revive closure:
	// setting it inside the closure does not take effect for the
	// crossing call (the abort below got <nil> when set inside —
	// LeaveSect ran as the previously-set caller, the member, and
	// succeeded by leaving). The same pattern (set-then-revive) is
	// used by secAbort callers elsewhere via helpers.
	testing.SetOriginCaller(lead)
	secAbort(t, "transfer leadership first", func() {
		LeaveSect(cross(cur))
	})
	// The member leaves; the leader is now alone and may leave, which
	// DELETES the sect (audit F-01: no leaderless sect may remain).
	testing.SetOriginCaller(mem)
	LeaveSect(cross(cur))
	if s, _ := GetSect(sect); s.MemberCount != 1 {
		t.Errorf("expected 1 member left, got %+v", s)
	}
	testing.SetOriginCaller(lead)
	LeaveSect(cross(cur))
	if _, found := GetSect(sect); found {
		t.Errorf("expected sect %d deleted after last member left", sect)
	}
	if p := players.GetPlayer(lead); p.SectID != 0 {
		t.Errorf("expected leader sect 0 after leaving, got %+v", p)
	}
	// The deleted sect cannot be joined, and its ID is never reused.
	secAbort(t, "sect not found", func() {
		testing.SetOriginCaller(mem)
		JoinSect(cross(cur), sect)
	})
	// The founder can found again (grind 100 XP first: 4 + 104).
	secCultN(cur, lead, 13, 800100)
	testing.SetOriginCaller(lead)
	sect2 := CreateSect(cross(cur), "Second Banner", "Rise again")
	if sect2 == sect {
		t.Errorf("expected a fresh sect ID, got reused %d", sect2)
	}
	if _, found := GetSect(sect2); !found {
		t.Errorf("expected new sect %d to exist", sect2)
	}
}

func TestListSectsPaged(cur realm, t *testing.T) {
	_, totalBefore := ListSectsPaged(0, 50)
	leadA := address("g1slfda00000000000000000000000000000000000")
	leadB := address("g1slfdb00000000000000000000000000000000000")
	sectA := secFounder(cur, leadA, "Slfda", "Page Sect A", 900000)
	sectB := secFounder(cur, leadB, "Slfdb", "Page Sect B", 900100)
	page, total := ListSectsPaged(0, 50)
	if total != totalBefore+2 {
		t.Errorf("expected total %d, got %d", totalBefore+2, total)
	}
	if len(page) != int(total) {
		t.Errorf("expected first page to hold all %d sects, got %d", total, len(page))
	}
	// First/second page split by one.
	p1, _ := ListSectsPaged(total-2, 1)
	p2, _ := ListSectsPaged(total-1, 1)
	if len(p1) != 1 || len(p2) != 1 || p1[0].ID == p2[0].ID {
		t.Errorf("expected two distinct single-sect pages, got %v / %v", p1, p2)
	}
	if p1[0].ID != sectA && p1[0].ID != sectB {
		t.Errorf("expected paged sects to include the new sects, got %d", p1[0].ID)
	}
	// Offset beyond the end returns an empty page with the same total.
	empty, total2 := ListSectsPaged(total+10, 10)
	if len(empty) != 0 || total2 != total {
		t.Errorf("expected empty page + total %d beyond end, got %v / %d", total, empty, total2)
	}
	// A limit above the cap still returns everything (total < 50 here).
	all, _ := ListSectsPaged(0, 100)
	if len(all) != int(total) {
		t.Errorf("expected limit 100 to return all %d sects, got %d", total, len(all))
	}
}

// TestListSectsSkipsDeletedIDs (SOL-02): deleting a sect must remove
// it from the directory without leaving a hole that ListSects keeps
// scanning — the live list holds only live sects, in ID order, and a
// later sect still gets a fresh ID.
func TestListSectsSkipsDeletedIDs(cur realm, t *testing.T) {
	_, totalBefore := ListSectsPaged(0, 50)
	leadA := address("g1s2sa000000000000000000000000000000000000")
	leadB := address("g1s2sb000000000000000000000000000000000000")
	leadC := address("g1s2sc000000000000000000000000000000000000")
	sectA := secFounder(cur, leadA, "S2sa", "Alpha Sect", 910000)
	sectB := secFounder(cur, leadB, "S2sb", "Beta Sect", 910100)
	sectC := secFounder(cur, leadC, "S2sc", "Gamma Sect", 910200)
	// The middle founder leaves as sole member: sect B is deleted.
	testing.SetOriginCaller(leadB)
	LeaveSect(cross(cur))
	if _, found := GetSect(sectB); found {
		t.Fatalf("setup: expected sect %d deleted after last member left", sectB)
	}
	// Live list: A and C only, in ID order; total drops by one.
	live := ListSects()
	var ids []int64
	for _, s := range live {
		ids = append(ids, s.ID)
	}
	foundA, foundC, foundB := false, false, false
	for _, id := range ids {
		if id == sectA {
			foundA = true
		}
		if id == sectB {
			foundB = true
		}
		if id == sectC {
			foundC = true
		}
	}
	if !foundA || !foundC || foundB {
		t.Errorf("expected live sects to be A=%d and C=%d (no B=%d), got IDs %v", sectA, sectC, sectB, ids)
	}
	for i := 1; i < len(ids); i++ {
		if ids[i] < ids[i-1] {
			t.Errorf("expected live sect IDs in ascending order, got %v", ids)
			break
		}
	}
	page, total := ListSectsPaged(0, 50)
	if total != totalBefore+2 || len(page) != int(total) {
		t.Errorf("expected total %d with a full first page, got total %d page %d", totalBefore+2, total, len(page))
	}
	// A new sect after the deletion gets a fresh ID, never B's.
	secCultN(cur, leadB, 13, 910300)
	testing.SetOriginCaller(leadB)
	sectD := CreateSect(cross(cur), "Delta Sect", "Rise again")
	if sectD == sectB {
		t.Errorf("expected a fresh sect ID, got reused %d", sectB)
	}
	if _, found := GetSect(sectD); !found {
		t.Errorf("expected new sect %d to exist", sectD)
	}
}

// TestRenderSanitizesSectNameAndMotto (SOL-04 sibling): a sect name
// or motto with markdown emphasis must render literally in the sect
// list and detail pages, not as bold/italic.
func TestRenderSanitizesSectNameAndMotto(cur realm, t *testing.T) {
	lead := address("g1s2sm000000000000000000000000000000000000")
	testing.SetOriginCaller(lead)
	players.CreateCharacter(cross(cur), "S2sm")
	secCultN(cur, lead, 13, 920000)
	testing.SetOriginCaller(lead)
	id := CreateSect(cross(cur), "__Banner__", "Rise__together")
	for _, page := range []string{Render(""), Render("sects/" + strconv.FormatInt(id, 10))} {
		if strings.Contains(page, "__Banner__") || strings.Contains(page, "Rise__together") {
			t.Errorf("sect render left raw emphasis in place: %q", page)
		}
		if !strings.Contains(page, "''Banner''") || !strings.Contains(page, "Rise''together") {
			t.Errorf("sect render missing sanitized name/motto: %q", page)
		}
	}
}

// TestListSectsPagedWindowFirst (UP-01): pages must match the live-ID
// index window, verified against raw liveIDs (same package) for a
// matrix of offsets/limits, including edges.
func TestListSectsPagedWindowFirst(cur realm, t *testing.T) {
	_, totalBefore := ListSectsPaged(0, 50)
	secFounder(cur, address("g1wfsa0000000000000000000000000000000000000"), "Wfsa", "Window Sect A", 920000)
	secFounder(cur, address("g1wfsb0000000000000000000000000000000000000"), "Wfsb", "Window Sect B", 920100)
	secFounder(cur, address("g1wfsc0000000000000000000000000000000000000"), "Wfsc", "Window Sect C", 920200)
	total := totalBefore + 3
	for _, tc := range [][2]int64{{0, 1}, {1, 1}, {2, 1}, {0, 2}, {1, 2}, {2, 10}, {3, 10}, {0, 50}} {
		off := totalBefore + tc[0]
		lim := tc[1]
		page, tot := ListSectsPaged(off, lim)
		if tot != total {
			t.Errorf("ListSectsPaged(%d,%d): expected total %d, got %d", off, lim, total, tot)
		}
		end := off + lim
		if end > total {
			end = total
		}
		var want []int64
		if off < total {
			want = liveIDs[off:end]
		}
		if len(page) != len(want) {
			t.Errorf("ListSectsPaged(%d,%d): expected %d entries, got %d", off, lim, len(want), len(page))
			continue
		}
		for i, w := range want {
			if page[i].ID != w {
				t.Errorf("ListSectsPaged(%d,%d): entry %d expected sect #%d, got #%d", off, lim, i, w, page[i].ID)
			}
		}
	}
	// Offset exactly at the end: empty page + total, not an error.
	empty, tot := ListSectsPaged(total, 10)
	if len(empty) != 0 || tot != total {
		t.Errorf("ListSectsPaged(total,10): expected empty + total %d, got %d entries total %d", total, len(empty), tot)
	}
}

// TestListMembersPaged (UP-10): member lists must page in JOIN order
// (founder first), track leaves, and vanish with a deleted sect.
func TestListMembersPaged(cur realm, t *testing.T) {
	founder := address("g1mpfound00000000000000000000000000000000")
	memA := address("g1mpmema000000000000000000000000000000000")
	memB := address("g1mpmemb000000000000000000000000000000000")
	sectID := secFounder(cur, founder, "MpFound", "Member Pages", 200000)
	secMember(cur, memA, "MpMemA", sectID)
	secMember(cur, memB, "MpMemB", sectID)
	page, total := ListMembersPaged(sectID, 0, 50)
	if total != 3 || len(page) != 3 || page[0].Addr != founder || page[1].Addr != memA || page[2].Addr != memB {
		t.Errorf("expected join-order [founder memA memB] total 3, got %+v total %d", page, total)
	}
	p1, _ := ListMembersPaged(sectID, 0, 2)
	if len(p1) != 2 || p1[0].Addr != founder || p1[1].Addr != memA {
		t.Errorf("expected first page [founder memA], got %+v", p1)
	}
	p2, _ := ListMembersPaged(sectID, 2, 2)
	if len(p2) != 1 || p2[0].Addr != memB {
		t.Errorf("expected second page [memB], got %+v", p2)
	}
	empty, tot := ListMembersPaged(sectID, 100, 10)
	if len(empty) != 0 || tot != 3 {
		t.Errorf("expected empty page + total 3 past the end, got %d entries total %d", len(empty), tot)
	}
	// A member leaving removes them from the order; the founder stays first.
	testing.SetOriginCaller(memA)
	LeaveSect(cross(cur))
	page, total = ListMembersPaged(sectID, 0, 50)
	if total != 2 || len(page) != 2 || page[0].Addr != founder || page[1].Addr != memB {
		t.Errorf("expected join-order [founder memB] after a leave, got %+v total %d", page, total)
	}
	// The last members leaving deletes the sect — and its member index.
	testing.SetOriginCaller(memB)
	LeaveSect(cross(cur))
	testing.SetOriginCaller(founder)
	LeaveSect(cross(cur))
	if _, ok := GetSect(sectID); ok {
		t.Errorf("expected sect %d deleted after the last member left", sectID)
	}
	empty, tot = ListMembersPaged(sectID, 0, 50)
	if len(empty) != 0 || tot != 0 {
		t.Errorf("expected empty page + total 0 for a deleted sect, got %d entries total %d", len(empty), tot)
	}
}

// TestRenderSectMembersPaged (UP-10): the sect detail page must list
// members in join order with page routes, and the directory must page.
func TestRenderSectMembersPaged(cur realm, t *testing.T) {
	founder := address("g1rmpfound0000000000000000000000000000000")
	memA := address("g1rmpmema00000000000000000000000000000000")
	sectID := secFounder(cur, founder, "RmpFound", "Render Pages", 200200)
	secMember(cur, memA, "RmpMemA", sectID)
	idStr := strconv.FormatInt(sectID, 10)
	detail := Render("sects/" + idStr)
	if !strings.Contains(detail, "Showing 2 of 2 members") {
		t.Errorf("detail missing showing line: %q", detail)
	}
	// Member lines carry the rank, so the founder's line is "- `<addr>` —
	// Leader" and the joiner's "- `<addr>` — Member": the founder's line
	// must come first (the "- Leader: `<addr>`" header line above the
	// Members section does not count).
	fLine := strings.Index(detail, "- `"+founder.String()+"` — Leader")
	aLine := strings.Index(detail, "- `"+memA.String()+"` — Member")
	if fLine < 0 || aLine < 0 || fLine > aLine {
		t.Errorf("detail must list the founder before the joiner: %q", detail)
	}
	membersPage := Render("sects/" + idStr + "/members/1")
	if !strings.Contains(membersPage, "Showing 1 of 2 members") || !strings.Contains(membersPage, "- `"+memA.String()+"` — Member") || strings.Contains(membersPage, "- `"+founder.String()+"` — Leader") {
		t.Errorf("members page 2 must show only the joiner: %q", membersPage)
	}
	if !strings.Contains(membersPage, "Previous page: `sects/"+idStr+"/members/0`") {
		t.Errorf("members page 2 missing previous-page link: %q", membersPage)
	}
	far := Render("sects/" + idStr + "/members/100")
	if !strings.Contains(far, "Showing 0 of 2") || !strings.Contains(far, "past the end of") {
		t.Errorf("out-of-range members page must be an empty page with an out-of-range note: %q", far)
	}
	dir := Render("sects/page/0")
	if !strings.Contains(dir, "Render Pages") {
		t.Errorf("directory page 0 missing the sect: %q", dir)
	}
	dirFar := Render("sects/page/1000000")
	if !strings.Contains(dirFar, "Showing 0 of") || !strings.Contains(dirFar, "past the end of") {
		t.Errorf("out-of-range directory page must be an empty page with an out-of-range note: %q", dirFar)
	}
}
