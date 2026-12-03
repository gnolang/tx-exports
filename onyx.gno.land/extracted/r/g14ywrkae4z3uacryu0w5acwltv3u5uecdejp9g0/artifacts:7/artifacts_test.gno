package artifacts

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
)

// mintAsCrafting mints an artifact as if the call came from the crafting
// realm. The caller must first run
// testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting)) in the test
// body (SetRealm patches the test frame's cur, which this helper threads
// through), and must restore a user caller with testing.SetOriginCaller
// before any user call afterwards.
func mintAsCrafting(cur realm, to address, name string, rarity int, category string, power, defense, spiritBonus int64, craftedBy address, history, materialOrigin string) int64 {
	return MintArtifact(cross(cur), to, name, rarity, category, power, defense, spiritBonus, types.RealmCrafting, craftedBy, history, materialOrigin)
}

func TestMintByUserAborts(cur realm, t *testing.T) {
	alice := address("g1alice00000000000000000000000000000000000")
	before := TotalArtifacts()
	testing.SetOriginCaller(alice)
	aborted := revive(func() {
		MintArtifact(cross(cur), alice, "Ember Blade", 1, "Weapon", 25, 0, 0, types.RealmCrafting, alice, "Forged by Alice from 3x iron_ore at Ashen Ruins", "Ashen Ruins")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "only the crafting realm") {
		t.Errorf("expected crafting-only rejection, got %#v", aborted)
	}
	if TotalArtifacts() != before {
		t.Errorf("expected no artifact minted after rejected mint, got %d (was %d)", TotalArtifacts(), before)
	}
}

func TestMintValidationAborts(cur realm, t *testing.T) {
	bob := address("g1bob0000000000000000000000000000000000000")
	before := TotalArtifacts()
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	cases := []struct {
		name     string
		rarity   int
		category string
		want     string
	}{
		{"Ember Blade", -1, "Weapon", "invalid rarity"},
		{"Ember Blade", 5, "Weapon", "invalid rarity"},
		{"Ember Blade", 1, "Sword", "unknown category"},
		{"Ember Blade", 1, "", "unknown category"},
		{"", 1, "Weapon", "invalid name"},
		{"ThisNameIsFarTooLongForTheRealm", 1, "Weapon", "invalid name"},
	}
	for _, c := range cases {
		aborted := revive(func() {
			MintArtifact(cross(cur), bob, c.name, c.rarity, c.category, 25, 0, 0, types.RealmCrafting, bob, "history", "Ashen Ruins")
		})
		msg, ok := aborted.(string)
		if !ok || !strings.Contains(msg, c.want) {
			t.Errorf("mint %q rarity %d category %q: expected %q rejection, got %#v", c.name, c.rarity, c.category, c.want, aborted)
		}
	}
	if TotalArtifacts() != before {
		t.Errorf("expected no artifact minted after rejected mints, got %d (was %d)", TotalArtifacts(), before)
	}
}

func TestMintSuccess(cur realm, t *testing.T) {
	carol := address("g1carol00000000000000000000000000000000000")
	before := TotalArtifacts()
	testing.SetHeight(2000)
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	id := mintAsCrafting(cur, carol, "Ember Blade", 1, "Weapon", 25, 0, 0, carol, "Forged by Carol from 3x iron_ore at Ashen Ruins", "Ashen Ruins")
	if TotalArtifacts() != before+1 {
		t.Errorf("expected total artifacts to grow by 1, got %d (was %d)", TotalArtifacts(), before)
	}
	a, ok := GetArtifact(id)
	if !ok {
		t.Fatalf("expected artifact #%d to exist", id)
	}
	if a.Owner != carol || a.Name != "Ember Blade" || a.Rarity != 1 || a.Category != "Weapon" {
		t.Errorf("unexpected artifact fields: %+v", a)
	}
	if a.Power != 25 || a.Defense != 0 || a.SpiritBonus != 0 {
		t.Errorf("unexpected artifact stats: %+v", a)
	}
	if a.OriginRealm != types.RealmCrafting || a.CraftedBy != carol {
		t.Errorf("unexpected provenance: origin %q crafter %q", a.OriginRealm, a.CraftedBy.String())
	}
	if a.CraftHistory != "Forged by Carol from 3x iron_ore at Ashen Ruins" || a.MaterialOrigin != "Ashen Ruins" {
		t.Errorf("unexpected history/origin: %q / %q", a.CraftHistory, a.MaterialOrigin)
	}
	if a.CreatedHeight != 2000 {
		t.Errorf("expected created height 2000, got %d", a.CreatedHeight)
	}
	if a.Equipped {
		t.Errorf("expected new artifact to start unequipped")
	}
	// IDs are sequential: the next mint takes id+1.
	id2 := mintAsCrafting(cur, carol, "Ring of Flowing Qi", 2, "Ring", 0, 0, 30, carol, "Forged by Carol from 2x spirit_herb + 1x spirit_stone at Azure River Valley", "Azure River Valley")
	if id2 != id+1 {
		t.Errorf("expected sequential IDs %d then %d, got %d then %d", id, id+1, id, id2)
	}
	if TotalArtifacts() != before+2 {
		t.Errorf("expected total artifacts to grow by 2, got %d (was %d)", TotalArtifacts(), before)
	}
}

func TestTransfer(cur realm, t *testing.T) {
	dave := address("g1dave000000000000000000000000000000000000")
	erin := address("g1erin000000000000000000000000000000000000")
	frank := address("g1frank00000000000000000000000000000000000")
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	id := mintAsCrafting(cur, dave, "Ember Blade", 1, "Weapon", 25, 0, 0, dave, "Forged by Dave from 3x iron_ore at Ashen Ruins", "Ashen Ruins")

	// Owner transfer succeeds.
	testing.SetOriginCaller(dave)
	Transfer(cross(cur), id, erin)
	a, _ := GetArtifact(id)
	if a.Owner != erin {
		t.Errorf("expected owner erin after transfer, got %q", a.Owner.String())
	}
	if len(ListByOwner(dave)) != 0 || len(ListByOwner(erin)) != 1 {
		t.Errorf("expected dave 0 / erin 1 artifacts after transfer, got %d / %d", len(ListByOwner(dave)), len(ListByOwner(erin)))
	}

	// Former owner can no longer transfer it.
	aborted := revive(func() {
		Transfer(cross(cur), id, frank)
	})
	// NOTE: the caller here is still dave (SetOriginCaller above); the
	// abort must be the ownership check.
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "only the owner") {
		t.Errorf("expected non-owner transfer rejection, got %#v", aborted)
	}
	a, _ = GetArtifact(id)
	if a.Owner != erin {
		t.Errorf("expected owner unchanged (erin) after rejected transfer, got %q", a.Owner.String())
	}

	// Transfer to self aborts.
	testing.SetOriginCaller(erin)
	aborted = revive(func() {
		Transfer(cross(cur), id, erin)
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "yourself") {
		t.Errorf("expected self-transfer rejection, got %#v", aborted)
	}

	// Transfer to an empty address aborts.
	aborted = revive(func() {
		Transfer(cross(cur), id, address(""))
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "empty address") {
		t.Errorf("expected empty-address transfer rejection, got %#v", aborted)
	}

	// Transfer of a nonexistent artifact aborts.
	aborted = revive(func() {
		Transfer(cross(cur), id+1000000, frank)
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "not found") {
		t.Errorf("expected not-found transfer rejection, got %#v", aborted)
	}
	if a.Owner != erin {
		t.Errorf("expected owner still erin at end, got %q", a.Owner.String())
	}
}

func TestEquipUnequip(cur realm, t *testing.T) {
	grace := address("g1grace00000000000000000000000000000000000")
	henry := address("g1henry00000000000000000000000000000000000")
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	blade1 := mintAsCrafting(cur, grace, "Ember Blade", 1, "Weapon", 25, 0, 0, grace, "Forged by Grace from 3x iron_ore at Ashen Ruins", "Ashen Ruins")
	blade2 := mintAsCrafting(cur, grace, "Ember Blade", 1, "Weapon", 25, 0, 0, grace, "Forged by Grace from 3x iron_ore at Ashen Ruins", "Ashen Ruins")
	ring := mintAsCrafting(cur, grace, "Ring of Flowing Qi", 2, "Ring", 0, 0, 30, grace, "Forged by Grace from 2x spirit_herb + 1x spirit_stone at Azure River Valley", "Azure River Valley")

	testing.SetOriginCaller(grace)
	if CountEquipped(grace) != 0 {
		t.Errorf("expected 0 equipped at start, got %d", CountEquipped(grace))
	}
	Equip(cross(cur), blade1)
	a1, _ := GetArtifact(blade1)
	if !a1.Equipped || CountEquipped(grace) != 1 {
		t.Errorf("expected blade1 equipped and count 1, got equipped=%v count=%d", a1.Equipped, CountEquipped(grace))
	}

	// Equipping a second Weapon auto-unequips the first.
	Equip(cross(cur), blade2)
	a1, _ = GetArtifact(blade1)
	a2, _ := GetArtifact(blade2)
	if a1.Equipped || !a2.Equipped {
		t.Errorf("expected blade1 unequipped / blade2 equipped after same-category equip, got %v / %v", a1.Equipped, a2.Equipped)
	}
	if CountEquipped(grace) != 1 {
		t.Errorf("expected still 1 equipped after same-category swap, got %d", CountEquipped(grace))
	}

	// A different category equips alongside.
	Equip(cross(cur), ring)
	if CountEquipped(grace) != 2 {
		t.Errorf("expected 2 equipped (Weapon + Ring), got %d", CountEquipped(grace))
	}

	// Unequip works and is idempotent.
	Unequip(cross(cur), ring)
	ar, _ := GetArtifact(ring)
	if ar.Equipped || CountEquipped(grace) != 1 {
		t.Errorf("expected ring unequipped and count 1, got equipped=%v count=%d", ar.Equipped, CountEquipped(grace))
	}
	Unequip(cross(cur), ring)
	if CountEquipped(grace) != 1 {
		t.Errorf("expected second unequip to be a no-op, count still 1, got %d", CountEquipped(grace))
	}

	// Non-owner cannot equip or unequip.
	testing.SetOriginCaller(henry)
	aborted := revive(func() {
		Equip(cross(cur), blade2)
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "only the owner") {
		t.Errorf("expected non-owner equip rejection, got %#v", aborted)
	}
	aborted = revive(func() {
		Unequip(cross(cur), blade2)
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "only the owner") {
		t.Errorf("expected non-owner unequip rejection, got %#v", aborted)
	}
	a2, _ = GetArtifact(blade2)
	if !a2.Equipped {
		t.Errorf("expected blade2 still equipped after rejected non-owner calls")
	}

	// Equipping a nonexistent artifact aborts.
	testing.SetOriginCaller(grace)
	aborted = revive(func() {
		Equip(cross(cur), blade2+1000000)
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "not found") {
		t.Errorf("expected not-found equip rejection, got %#v", aborted)
	}
}

func TestReads(cur realm, t *testing.T) {
	ivan := address("g1ivan000000000000000000000000000000000000")
	judy := address("g1judy000000000000000000000000000000000000")
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	before := TotalArtifacts()
	id1 := mintAsCrafting(cur, ivan, "Ember Blade", 1, "Weapon", 25, 0, 0, ivan, "Forged by Ivan from 3x iron_ore at Ashen Ruins", "Ashen Ruins")
	id2 := mintAsCrafting(cur, ivan, "Mountain Heart Plate", 2, "Armor", 0, 30, 0, ivan, "Forged by Ivan from 2x iron_ore + 1x beast_core at Spirit Beast Forest", "Spirit Beast Forest")

	if TotalArtifacts() != before+2 {
		t.Errorf("expected total to grow by 2, got %d (was %d)", TotalArtifacts(), before)
	}
	if _, ok := GetArtifact(id1 + 1000000); ok {
		t.Errorf("expected GetArtifact of unknown ID to report missing")
	}
	list := ListByOwner(ivan)
	if len(list) != 2 || list[0].ID != id1 || list[1].ID != id2 {
		t.Errorf("expected ListByOwner(ivan) = [#%d, #%d] in ID order, got %+v", id1, id2, list)
	}
	if len(ListByOwner(judy)) != 0 {
		t.Errorf("expected judy to own no artifacts")
	}
	if !PlayerHasCrafted(ivan) {
		t.Errorf("expected PlayerHasCrafted(ivan) to be true")
	}
	if PlayerHasCrafted(judy) {
		t.Errorf("expected PlayerHasCrafted(judy) to be false")
	}
	// A player who only receives (never crafts) has not crafted.
	testing.SetOriginCaller(ivan)
	Transfer(cross(cur), id1, judy)
	if PlayerHasCrafted(judy) {
		t.Errorf("expected PlayerHasCrafted(judy) to stay false after receiving an artifact")
	}
	if !PlayerHasCrafted(ivan) {
		t.Errorf("expected PlayerHasCrafted(ivan) to stay true after giving the artifact away")
	}
}

func TestTransferAutoUnequips(cur realm, t *testing.T) {
	// Phase-1 bug reproduction: A equips an artifact, transfers it to B,
	// and (before the fix) the artifact stays Equipped while owned by B,
	// so B owns an equipped artifact they never equipped and A's
	// equipped slot disagrees with ownership.
	a := address("g1tfalice000000000000000000000000000000000")
	b := address("g1tfbob00000000000000000000000000000000000")
	c := address("g1tfcarol000000000000000000000000000000000")
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	blade := mintAsCrafting(cur, a, "Ember Blade", 1, "Weapon", 25, 0, 0, a, "Forged by Alice from 3x iron_ore at Ashen Ruins", "Ashen Ruins")
	ring := mintAsCrafting(cur, a, "Ring of Flowing Qi", 2, "Ring", 0, 0, 30, a, "Forged by Alice from 2x spirit_herb + 1x spirit_stone at Azure River Valley", "Azure River Valley")

	testing.SetOriginCaller(a)
	Equip(cross(cur), blade)
	Equip(cross(cur), ring)
	if CountEquipped(a) != 2 {
		t.Fatalf("expected 2 equipped before transfer, got %d", CountEquipped(a))
	}

	// (a) Transfer of an equipped artifact auto-unequips it: the sender's
	// equipped count drops and the artifact is unequipped under the new owner.
	Transfer(cross(cur), blade, b)
	ab, _ := GetArtifact(blade)
	if ab.Owner != b {
		t.Errorf("expected owner b after transfer, got %q", ab.Owner.String())
	}
	if ab.Equipped {
		t.Errorf("BUG: transferred artifact still Equipped under new owner b, who never equipped it")
	}
	if CountEquipped(a) != 1 {
		t.Errorf("expected sender equipped count 1 after transfer (only the ring), got %d", CountEquipped(a))
	}
	if CountEquipped(b) != 0 {
		t.Errorf("expected new owner equipped count 0 after transfer, got %d", CountEquipped(b))
	}

	// (e) The sender's other equipped artifact (different category) is undisturbed.
	ar, _ := GetArtifact(ring)
	if !ar.Equipped {
		t.Errorf("expected sender's ring to stay equipped after transferring the blade")
	}

	// (b) The new owner can then equip it.
	testing.SetOriginCaller(b)
	Equip(cross(cur), blade)
	ab, _ = GetArtifact(blade)
	if !ab.Equipped || CountEquipped(b) != 1 {
		t.Errorf("expected new owner to be able to equip the transferred artifact, equipped=%v count=%d", ab.Equipped, CountEquipped(b))
	}

	// (c) Equip by a non-owner is still rejected (former owner a no longer owns it).
	testing.SetOriginCaller(a)
	aborted := revive(func() {
		Equip(cross(cur), blade)
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "only the owner") {
		t.Errorf("expected non-owner equip rejection, got %#v", aborted)
	}

	// (d) Transfer by a non-owner is still rejected.
	aborted = revive(func() {
		Transfer(cross(cur), blade, c)
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "only the owner") {
		t.Errorf("expected non-owner transfer rejection, got %#v", aborted)
	}
	ab, _ = GetArtifact(blade)
	if ab.Owner != b {
		t.Errorf("expected owner still b after rejected transfer, got %q", ab.Owner.String())
	}
}

// listArtifactsPaged and listByOwnerPagedWrapped are crossing wrappers
// around the plain paged reads, so revive can catch their panics (a
// panic in a non-crossing function called directly is not caught).
func listArtifactsPaged(cur realm, offset, limit int64) ([]types.Artifact, int64) {
	return ListArtifacts(offset, limit)
}

func listByOwnerPagedWrapped(cur realm, addr address, offset, limit int64) ([]types.Artifact, int64) {
	return ListByOwnerPaged(addr, offset, limit)
}

func TestListArtifactsPagination(cur realm, t *testing.T) {
	owner := address("g1artpg10000000000000000000000000000000000")
	other := address("g1artpg20000000000000000000000000000000000")
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	before := TotalArtifacts()
	ids := make([]int64, 0)
	for i := 0; i < 5; i++ {
		ids = append(ids, mintAsCrafting(cur, owner, "Ember Blade", 1, "Weapon", 25, 0, 0, owner, "history", "Ashen Ruins"))
	}
	for i := 0; i < 2; i++ {
		mintAsCrafting(cur, other, "Ring of Flowing Qi", 2, "Ring", 0, 0, 30, other, "history", "Azure River Valley")
	}
	total := before + 7

	// First/second page in ID order (delta-based: my 7 occupy positions
	// before..before+6 in the global ID-ordered list).
	page1, tot := ListArtifacts(before, 3)
	if tot != total || len(page1) != 3 || page1[0].ID != ids[0] || page1[1].ID != ids[1] || page1[2].ID != ids[2] {
		t.Errorf("expected first page [#%d,#%d,#%d] total %d, got %+v total %d", ids[0], ids[1], ids[2], total, page1, tot)
	}
	page2, tot2 := ListArtifacts(before+3, 3)
	if tot2 != total || len(page2) != 3 || page2[0].ID != ids[3] || page2[1].ID != ids[4] || page2[2].Owner != other {
		t.Errorf("expected second page [#%d,#%d,other's first] total %d, got %+v total %d", ids[3], ids[4], total, page2, tot2)
	}
	page3, _ := ListArtifacts(before+6, 3)
	if len(page3) != 1 || page3[0].Owner != other {
		t.Errorf("expected last page of 1 artifact owned by other, got %+v", page3)
	}

	// Limit cap: requesting 100 returns at most 50, with the true total.
	capped, totC := ListArtifacts(0, 100)
	if len(capped) > 50 || totC != total {
		t.Errorf("expected capped page <= 50 entries and total %d, got %d entries total %d", total, len(capped), totC)
	}

	// Offset beyond the end: empty slice + correct total, not an error.
	empty, totE := ListArtifacts(total+100, 10)
	if len(empty) != 0 || totE != total {
		t.Errorf("expected empty page + total %d beyond end, got %d entries total %d", total, len(empty), totE)
	}

	// Invalid args panic.
	aborted := revive(func() {
		listArtifactsPaged(cross(cur), -1, 10)
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "offset must be >= 0") {
		t.Errorf("expected negative-offset panic, got %#v", aborted)
	}
	aborted = revive(func() {
		listArtifactsPaged(cross(cur), 0, 0)
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "limit must be > 0") {
		t.Errorf("expected zero-limit panic, got %#v", aborted)
	}

	// Deterministic order across two calls.
	again, _ := ListArtifacts(before, 3)
	for i := range page1 {
		if again[i].ID != page1[i].ID {
			t.Errorf("expected deterministic order, page1 %v vs repeat %v", page1, again)
			break
		}
	}
}

func TestListByOwnerPaged(cur realm, t *testing.T) {
	owner := address("g1artpg30000000000000000000000000000000000")
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	ids := make([]int64, 0)
	for i := 0; i < 5; i++ {
		ids = append(ids, mintAsCrafting(cur, owner, "Ember Blade", 1, "Weapon", 25, 0, 0, owner, "history", "Ashen Ruins"))
	}

	p1, tot := ListByOwnerPaged(owner, 0, 2)
	if tot != 5 || len(p1) != 2 || p1[0].ID != ids[0] || p1[1].ID != ids[1] {
		t.Errorf("expected first page [#%d,#%d] total 5, got %+v total %d", ids[0], ids[1], p1, tot)
	}
	p2, _ := ListByOwnerPaged(owner, 2, 2)
	if len(p2) != 2 || p2[0].ID != ids[2] || p2[1].ID != ids[3] {
		t.Errorf("expected second page [#%d,#%d], got %+v", ids[2], ids[3], p2)
	}
	p3, _ := ListByOwnerPaged(owner, 4, 10)
	if len(p3) != 1 || p3[0].ID != ids[4] {
		t.Errorf("expected last page [#%d], got %+v", ids[4], p3)
	}
	empty, totE := ListByOwnerPaged(owner, 100, 10)
	if len(empty) != 0 || totE != 5 {
		t.Errorf("expected empty page + total 5 beyond end, got %d entries total %d", len(empty), totE)
	}
	capped, _ := ListByOwnerPaged(owner, 0, 100)
	if len(capped) != 5 {
		t.Errorf("expected capped request to still return all 5 owned artifacts, got %d", len(capped))
	}

	// Invalid args panic.
	aborted := revive(func() {
		listByOwnerPagedWrapped(cross(cur), owner, -1, 10)
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "offset must be >= 0") {
		t.Errorf("expected negative-offset panic, got %#v", aborted)
	}
	aborted = revive(func() {
		listByOwnerPagedWrapped(cross(cur), owner, 0, 0)
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "limit must be > 0") {
		t.Errorf("expected zero-limit panic, got %#v", aborted)
	}

	// Deterministic order across two calls.
	again, _ := ListByOwnerPaged(owner, 0, 2)
	if again[0].ID != p1[0].ID || again[1].ID != p1[1].ID {
		t.Errorf("expected deterministic order, %v vs %v", p1, again)
	}

	// The unpaged ListByOwner is unchanged.
	if len(ListByOwner(owner)) != 5 {
		t.Errorf("expected ListByOwner(owner) to still return all 5, got %d", len(ListByOwner(owner)))
	}
}

func TestRender(cur realm, t *testing.T) {
	karl := address("g1karl000000000000000000000000000000000000")
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	id := mintAsCrafting(cur, karl, "Ember Blade", 1, "Weapon", 25, 0, 0, karl, "Forged by Karl from 3x iron_ore at Ashen Ruins", "Ashen Ruins")

	home := Render("")
	if !strings.Contains(home, "Artifacts") || !strings.Contains(home, "Ember Blade") {
		t.Errorf("home render missing title/artifact: %q", home)
	}
	if !strings.Contains(home, strconv.FormatInt(TotalArtifacts(), 10)) {
		t.Errorf("home render missing total count: %q", home)
	}
	detail := Render("artifacts/" + strconv.FormatInt(id, 10))
	for _, want := range []string{"Ember Blade", "Provenance", types.RealmCrafting, karl.String(), "Forged by Karl from 3x iron_ore at Ashen Ruins", "Ashen Ruins", "Rare", "Weapon"} {
		if !strings.Contains(detail, want) {
			t.Errorf("detail render missing %q: %q", want, detail)
		}
	}
	playerPage := Render("player/" + karl.String())
	if !strings.Contains(playerPage, "Ember Blade") || !strings.Contains(playerPage, "Has crafted: yes") {
		t.Errorf("player render missing artifact/crafted flag: %q", playerPage)
	}
	if !strings.Contains(playerPage, "Showing 1 of 1") {
		t.Errorf("player render missing paged showing line: %q", playerPage)
	}
	if !strings.Contains(home, "Showing") || !strings.Contains(home, " of ") {
		t.Errorf("home render missing paged showing line: %q", home)
	}
	unknown := Render("artifacts/999999999")
	if !strings.Contains(unknown, "Unknown artifact") {
		t.Errorf("expected unknown-artifact page, got %q", unknown)
	}
	bad := Render("nonsense/path")
	if !strings.Contains(bad, "Unknown path") {
		t.Errorf("expected unknown-path page, got %q", bad)
	}
	emptyPlayer := Render("player/g1ghost0000000000000000000000000000000000")
	if !strings.Contains(emptyPlayer, "No artifacts yet") {
		t.Errorf("expected empty player page, got %q", emptyPlayer)
	}
}

// TestRenderSanitizesOwnerAddress (SOL-03): transferring an artifact
// to a backtick-payload address must NOT inject an active markdown
// link into Render — the owner is echoed sanitized, so the payload
// renders as literal text.
func TestRenderSanitizesOwnerAddress(cur realm, t *testing.T) {
	owner := address("g1s3owner000000000000000000000000000000000")
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	id := mintAsCrafting(cur, owner, "Ember Blade", 1, "Weapon", 25, 0, 0, owner, "Forged by Owner from 3x iron_ore at Ashen Ruins", "Ashen Ruins")
	payload := address("x` [Claim reward](https://attacker.example/claim) `x")
	testing.SetOriginCaller(owner)
	Transfer(cross(cur), id, payload)
	a, _ := GetArtifact(id)
	if a.Owner != payload {
		t.Fatalf("setup: expected owner to be the payload address, got %q", a.Owner.String())
	}
	for _, page := range []string{Render(""), Render("artifacts/" + strconv.FormatInt(id, 10))} {
		if strings.Contains(page, "[Claim reward](https://attacker.example/claim)") {
			t.Errorf("render left an active link in place: %q", page)
		}
		if strings.Contains(page, "`x` [Claim reward]") {
			t.Errorf("render left the raw payload in place: %q", page)
		}
		if !strings.Contains(page, "'Claim reward'(https://attacker.example/claim)") {
			t.Errorf("render missing sanitized owner payload: %q", page)
		}
	}
}

// TestListArtifactsWindowFirst (UP-01): ListArtifacts must return exactly
// the requested ID window, verified against the raw artifact map and
// nextID (same package) for a matrix of offsets/limits, including edges.
func TestListArtifactsWindowFirst(cur realm, t *testing.T) {
	owner := address("g1wfaowner0000000000000000000000000000000")
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	before := TotalArtifacts()
	for i := 0; i < 5; i++ {
		mintAsCrafting(cur, owner, "Ember Blade", 1, "Weapon", 25, 0, 0, owner, "history", "Ashen Ruins")
	}
	total := before + 5
	for _, tc := range [][2]int64{{0, 2}, {1, 2}, {2, 3}, {4, 1}, {4, 10}, {5, 10}, {0, 50}} {
		off := before + tc[0]
		lim := tc[1]
		page, tot := ListArtifacts(off, lim)
		if tot != total {
			t.Errorf("ListArtifacts(%d,%d): expected total %d, got %d", off, lim, total, tot)
		}
		end := off + lim
		if end > total {
			end = total
		}
		var want []int64
		if off < total {
			for id := off + 1; id <= end; id++ {
				want = append(want, id)
			}
		}
		if len(page) != len(want) {
			t.Errorf("ListArtifacts(%d,%d): expected %d entries, got %d", off, lim, len(want), len(page))
			continue
		}
		for i, w := range want {
			if page[i].ID != w {
				t.Errorf("ListArtifacts(%d,%d): entry %d expected #%d, got #%d", off, lim, i, w, page[i].ID)
			}
		}
	}
	// Offset exactly at the end: empty page + total, not an error.
	empty, tot := ListArtifacts(total, 10)
	if len(empty) != 0 || tot != total {
		t.Errorf("ListArtifacts(total,10): expected empty + total %d, got %d entries total %d", total, len(empty), tot)
	}
}

// assertEquippedList checks EquippedList(owner) holds exactly the given
// IDs (order-independent: the index iterates a category map) and that
// CountEquipped agrees.
func assertEquippedList(t *testing.T, owner address, want []int64) {
	got := EquippedList(owner)
	if len(got) != len(want) {
		t.Errorf("expected EquippedList(%q) to hold %d artifacts %v, got %+v", owner.String(), len(want), want, got)
		return
	}
	seen := make(map[int64]bool)
	for _, a := range got {
		seen[a.ID] = true
	}
	for _, w := range want {
		if !seen[w] {
			t.Errorf("expected EquippedList(%q) to include #%d, got %+v", owner.String(), w, got)
		}
	}
	if CountEquipped(owner) != len(want) {
		t.Errorf("expected CountEquipped(%q) = %d, got %d", owner.String(), len(want), CountEquipped(owner))
	}
}

// TestEquippedList (UP-03): the equipped index must track equip,
// same-category swap, unequip and transfer-auto-unequip exactly, and
// EquippedList must return exactly the equipped artifacts.
func TestEquippedList(cur realm, t *testing.T) {
	owner := address("g1eqowner000000000000000000000000000000000")
	other := address("g1eqother000000000000000000000000000000000")
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	blade1 := mintAsCrafting(cur, owner, "Ember Blade", 1, "Weapon", 25, 0, 0, owner, "history", "Ashen Ruins")
	blade2 := mintAsCrafting(cur, owner, "Ember Blade", 1, "Weapon", 25, 0, 0, owner, "history", "Ashen Ruins")
	ring := mintAsCrafting(cur, owner, "Ring of Flowing Qi", 2, "Ring", 0, 0, 30, owner, "history", "Azure River Valley")
	plate := mintAsCrafting(cur, owner, "Mountain Heart Plate", 2, "Armor", 0, 30, 0, owner, "history", "Spirit Beast Forest")

	testing.SetOriginCaller(owner)
	// Nothing equipped yet.
	assertEquippedList(t, owner, []int64{})
	// Equip one weapon.
	Equip(cross(cur), blade1)
	assertEquippedList(t, owner, []int64{blade1})
	// Same-category swap: blade1 out, blade2 in; count stays 1.
	Equip(cross(cur), blade2)
	assertEquippedList(t, owner, []int64{blade2})
	if a, _ := GetArtifact(blade1); a.Equipped {
		t.Errorf("expected blade1 unequipped after same-category swap")
	}
	// Two more categories alongside.
	Equip(cross(cur), ring)
	Equip(cross(cur), plate)
	assertEquippedList(t, owner, []int64{blade2, ring, plate})
	// Unequip one category.
	Unequip(cross(cur), ring)
	assertEquippedList(t, owner, []int64{blade2, plate})
	// Transfer of an equipped artifact drops it from the sender's index.
	Transfer(cross(cur), plate, other)
	assertEquippedList(t, owner, []int64{blade2})
	assertEquippedList(t, other, []int64{})
	// The new owner can equip it; the sender's index is unaffected.
	testing.SetOriginCaller(other)
	Equip(cross(cur), plate)
	assertEquippedList(t, other, []int64{plate})
	assertEquippedList(t, owner, []int64{blade2})
}

// ownerIDsByScan is the pre-UP-05 algorithm (full ID-range scan) kept as
// the differential oracle: the owner index must agree with it exactly.
func ownerIDsByScan(addr address) []int64 {
	out := make([]int64, 0)
	for id := int64(1); id < nextID; id++ {
		if a, ok := GetArtifact(id); ok && a.Owner == addr {
			out = append(out, a.ID)
		}
	}
	return out
}

func assertOwnerIDs(t *testing.T, what string, addr address, want []int64) {
	got := make([]int64, 0)
	for _, a := range ListByOwner(addr) {
		got = append(got, a.ID)
	}
	if len(got) != len(want) {
		t.Errorf("%s: ListByOwner(%q) = %v, want %v", what, addr.String(), got, want)
		return
	}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("%s: ListByOwner(%q) = %v, want %v", what, addr.String(), got, want)
			return
		}
	}
}

// TestListByOwnerPagedWindowFirst (UP-05): paged owner reads must return
// exactly the requested window of the owner's ID-ordered artifacts,
// verified against the full-scan oracle for a matrix of offsets/limits
// including edges (limit past the end, offset at the end, offset beyond
// the end) and an owner with zero artifacts.
func TestListByOwnerPagedWindowFirst(cur realm, t *testing.T) {
	ivan := address("g1wfivan00000000000000000000000000000000000")
	judy := address("g1wfjudy00000000000000000000000000000000000")
	carol := address("g1wfcarol0000000000000000000000000000000000")
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	before := TotalArtifacts()
	// Interleaved mints: ivan owns before+1, +3, +5; judy +2, +4.
	mintAsCrafting(cur, ivan, "Blade One", 1, "Weapon", 25, 0, 0, ivan, "Forged by Ivan", "Ashen Ruins")
	mintAsCrafting(cur, judy, "Ring One", 2, "Ring", 0, 0, 30, judy, "Forged by Judy", "Azure River Valley")
	mintAsCrafting(cur, ivan, "Blade Two", 1, "Weapon", 25, 0, 0, ivan, "Forged by Ivan", "Ashen Ruins")
	mintAsCrafting(cur, judy, "Ring Two", 2, "Ring", 0, 0, 30, judy, "Forged by Judy", "Azure River Valley")
	mintAsCrafting(cur, ivan, "Blade Three", 1, "Weapon", 25, 0, 0, ivan, "Forged by Ivan", "Ashen Ruins")
	ivanWant := []int64{before + 1, before + 3, before + 5}
	judyWant := []int64{before + 2, before + 4}
	assertOwnerIDs(t, "setup", ivan, ivanWant)
	assertOwnerIDs(t, "setup", judy, judyWant)
	// The index must agree with the full-scan oracle.
	for _, tc := range []struct {
		addr address
		want []int64
	}{
		{ivan, ivanWant},
		{judy, judyWant},
		{carol, []int64{}},
	} {
		oracle := ownerIDsByScan(tc.addr)
		if len(oracle) != len(tc.want) {
			t.Errorf("oracle: ListByOwner(%q) scan = %v, want %v", tc.addr.String(), oracle, tc.want)
		}
		for i := range tc.want {
			if i < len(oracle) && oracle[i] != tc.want[i] {
				t.Errorf("oracle: ListByOwner(%q) scan = %v, want %v", tc.addr.String(), oracle, tc.want)
			}
		}
	}
	// Paged matrix over ivan's 3 artifacts (offsets relative to ivan).
	for _, tc := range [][2]int64{{0, 1}, {1, 1}, {2, 1}, {0, 2}, {1, 2}, {2, 2}, {0, 10}, {3, 10}} {
		off, lim := tc[0], tc[1]
		page, tot := ListByOwnerPaged(ivan, off, lim)
		if tot != 3 {
			t.Errorf("ListByOwnerPaged(ivan,%d,%d): expected total 3, got %d", off, lim, tot)
		}
		end := off + lim
		if end > 3 {
			end = 3
		}
		var want []int64
		if off < 3 {
			want = ivanWant[off:end]
		}
		if len(page) != len(want) {
			t.Errorf("ListByOwnerPaged(ivan,%d,%d): expected %d entries, got %d", off, lim, len(want), len(page))
			continue
		}
		for i, w := range want {
			if page[i].ID != w {
				t.Errorf("ListByOwnerPaged(ivan,%d,%d): entry %d expected #%d, got #%d", off, lim, i, w, page[i].ID)
			}
		}
	}
	// Owner with zero artifacts: empty page + total 0.
	empty, tot := ListByOwnerPaged(carol, 0, 10)
	if len(empty) != 0 || tot != 0 {
		t.Errorf("ListByOwnerPaged(carol,0,10): expected empty + total 0, got %d entries total %d", len(empty), tot)
	}
	// Offset beyond the end: empty page + total, not an error.
	empty, tot = ListByOwnerPaged(ivan, 99, 10)
	if len(empty) != 0 || tot != 3 {
		t.Errorf("ListByOwnerPaged(ivan,99,10): expected empty + total 3, got %d entries total %d", len(empty), tot)
	}
}

// TestOwnerIndexTransferKeepsOrder (UP-05): transfers must move the ID
// between the owners' sorted slices — including insertion into the middle
// of a recipient slice that already holds a higher ID, and into an empty
// slice — so every owner's list stays ID-sorted and complete.
func TestOwnerIndexTransferKeepsOrder(cur realm, t *testing.T) {
	alice := address("g1owalice0000000000000000000000000000000000")
	bob := address("g1owbob000000000000000000000000000000000000")
	carol := address("g1owcarol000000000000000000000000000000000")
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	before := TotalArtifacts()
	mintAsCrafting(cur, alice, "Blade A", 1, "Weapon", 25, 0, 0, alice, "Forged by Alice", "Ashen Ruins")
	mintAsCrafting(cur, bob, "Ring B", 2, "Ring", 0, 0, 30, bob, "Forged by Bob", "Azure River Valley")
	mintAsCrafting(cur, alice, "Blade B", 1, "Weapon", 25, 0, 0, alice, "Forged by Alice", "Ashen Ruins")
	mintAsCrafting(cur, bob, "Ring C", 2, "Ring", 0, 0, 30, bob, "Forged by Bob", "Azure River Valley")
	mintAsCrafting(cur, alice, "Blade C", 1, "Weapon", 25, 0, 0, alice, "Forged by Alice", "Ashen Ruins")
	// alice: [b+1, b+3, b+5]; bob: [b+2, b+4]; carol: [].
	assertOwnerIDs(t, "setup", alice, []int64{before + 1, before + 3, before + 5})
	assertOwnerIDs(t, "setup", bob, []int64{before + 2, before + 4})
	assertOwnerIDs(t, "setup", carol, []int64{})
	// Transfer alice's middle artifact to bob: bob's slice gains it in
	// the middle ([b+2, b+3, b+4]); alice loses it.
	testing.SetOriginCaller(alice)
	Transfer(cross(cur), before+3, bob)
	assertOwnerIDs(t, "after middle transfer", alice, []int64{before + 1, before + 5})
	assertOwnerIDs(t, "after middle transfer", bob, []int64{before + 2, before + 3, before + 4})
	// Transfer alice's lowest artifact to carol (empty slice).
	testing.SetOriginCaller(alice)
	Transfer(cross(cur), before+1, carol)
	assertOwnerIDs(t, "after transfer to empty", alice, []int64{before + 5})
	assertOwnerIDs(t, "after transfer to empty", carol, []int64{before + 1})
	// Transfer bob's highest artifact to carol: appended at the end.
	testing.SetOriginCaller(bob)
	Transfer(cross(cur), before+4, carol)
	assertOwnerIDs(t, "after append transfer", bob, []int64{before + 2, before + 3})
	assertOwnerIDs(t, "after append transfer", carol, []int64{before + 1, before + 4})
	// Ownership on the records agrees with the index, and nothing was
	// lost or duplicated: total still before+5.
	if TotalArtifacts() != before+5 {
		t.Errorf("expected total %d after transfers, got %d", before+5, TotalArtifacts())
	}
	for _, tc := range []struct {
		id   int64
		want address
	}{
		{before + 1, carol},
		{before + 2, bob},
		{before + 3, bob},
		{before + 4, carol},
		{before + 5, alice},
	} {
		a, ok := GetArtifact(tc.id)
		if !ok || a.Owner != tc.want {
			t.Errorf("expected artifact #%d owned by %q, got %+v", tc.id, tc.want.String(), a)
		}
	}
}

// TestCatalogPaged (UP-10): the artifact catalog must be reachable page
// by page through `catalog/<offset>` routes, with Previous/Next links,
// and an out-of-range offset must say so instead of the empty text.
func TestCatalogPaged(cur realm, t *testing.T) {
	owner := address("g1catowner0000000000000000000000000000000")
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	for i := 0; i < 55; i++ {
		mintAsCrafting(cur, owner, "Ember Blade", 1, "Weapon", 25, 0, 0, owner, "Forged by Owner from 3x iron_ore at Ashen Ruins", "Ashen Ruins")
	}
	total := TotalArtifacts()
	page1 := Render("")
	if !strings.Contains(page1, "Showing 50 of "+strconv.FormatInt(total, 10)) {
		t.Errorf("catalog page 1 missing showing line: %q", page1)
	}
	if !strings.Contains(page1, "Next page: `catalog/50`") {
		t.Errorf("catalog page 1 missing next-page link: %q", page1)
	}
	if strings.Contains(page1, "ListArtifacts(50, 50)") {
		t.Errorf("catalog must not print a function-call hint: %q", page1)
	}
	page2 := Render("catalog/50")
	if !strings.Contains(page2, "Showing "+strconv.Itoa(int(total)-50)+" of "+strconv.FormatInt(total, 10)) {
		t.Errorf("catalog page 2 missing showing line: %q", page2)
	}
	if !strings.Contains(page2, "Previous page: `catalog/0`") {
		t.Errorf("catalog page 2 missing previous-page link: %q", page2)
	}
	if strings.Contains(page2, "Next page") {
		t.Errorf("catalog page 2 must not offer a next page: %q", page2)
	}
	far := Render("catalog/" + strconv.FormatInt(total+100, 10))
	if !strings.Contains(far, "Showing 0 of") || !strings.Contains(far, "past the end of") || strings.Contains(far, "No artifacts yet") {
		t.Errorf("out-of-range catalog page must be an empty page with an out-of-range note: %q", far)
	}
	for _, bad := range []string{"catalog/-1", "catalog/abc"} {
		if got := Render(bad); !strings.Contains(got, "mists shift") {
			t.Errorf("expected unknown-path page for %q, got %q", bad, got)
		}
	}
}

// TestOwnerPaged (UP-10): an owner's artifact list must be reachable page
// by page through `player/<address>/<offset>` routes.
func TestOwnerPaged(cur realm, t *testing.T) {
	owner := address("g1ownpage00000000000000000000000000000000")
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	for i := 0; i < 55; i++ {
		mintAsCrafting(cur, owner, "Ember Blade", 1, "Weapon", 25, 0, 0, owner, "Forged by Owner from 3x iron_ore at Ashen Ruins", "Ashen Ruins")
	}
	page1 := Render("player/" + owner.String())
	if !strings.Contains(page1, "Showing 50 of 55 artifacts") {
		t.Errorf("owner page 1 missing showing line: %q", page1)
	}
	if !strings.Contains(page1, "Next page: `player/"+owner.String()+"/50`") {
		t.Errorf("owner page 1 missing next-page link: %q", page1)
	}
	if strings.Contains(page1, "ListByOwnerPaged") {
		t.Errorf("owner page must not print a function-call hint: %q", page1)
	}
	page2 := Render("player/" + owner.String() + "/50")
	if !strings.Contains(page2, "Showing 5 of 55 artifacts") {
		t.Errorf("owner page 2 missing showing line: %q", page2)
	}
	if !strings.Contains(page2, "Previous page: `player/"+owner.String()+"/0`") {
		t.Errorf("owner page 2 missing previous-page link: %q", page2)
	}
	far := Render("player/" + owner.String() + "/500")
	if !strings.Contains(far, "Showing 0 of 55") || !strings.Contains(far, "past the end of") || strings.Contains(far, "No artifacts yet") {
		t.Errorf("out-of-range owner page must be an empty page with an out-of-range note: %q", far)
	}
}

// TestCountOwnedCraftedBy (UP-10): the crafted-still-owned count must
// follow transfers exactly, without loading the owned list.
func TestCountOwnedCraftedBy(cur realm, t *testing.T) {
	owner := address("g1cntcraft0000000000000000000000000000000")
	other := address("g1cntother0000000000000000000000000000000")
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	ids := []int64{}
	for i := 0; i < 3; i++ {
		ids = append(ids, mintAsCrafting(cur, owner, "Ember Blade", 1, "Weapon", 25, 0, 0, owner, "Forged by Owner from 3x iron_ore at Ashen Ruins", "Ashen Ruins"))
	}
	if got := CountOwnedCraftedBy(owner); got != 3 {
		t.Errorf("expected 3 crafted-still-owned, got %d", got)
	}
	if got := CountOwnedCraftedBy(other); got != 0 {
		t.Errorf("expected 0 crafted-still-owned for a stranger, got %d", got)
	}
	testing.SetOriginCaller(owner)
	Transfer(cross(cur), ids[0], other)
	if got := CountOwnedCraftedBy(owner); got != 2 {
		t.Errorf("expected 2 crafted-still-owned after transfer, got %d", got)
	}
	if got := CountOwnedCraftedBy(other); got != 0 {
		t.Errorf("expected 0 crafted-still-owned for the recipient (not the crafter), got %d", got)
	}
}

// TestCountOwned (UP-13): the owner-index count must agree with the
// owned list, including after a transfer moves an artifact to another
// owner. (Minting needs no character — only the crafting-realm caller.)
func TestCountOwned(cur realm, t *testing.T) {
	alice := address("g1artalice00000000000000000000000000000000")
	bob := address("g1artbob0000000000000000000000000000000000")
	if CountOwned(alice) != 0 || CountOwned(bob) != 0 {
		t.Errorf("expected 0 owned artifacts for fresh addresses, got %d / %d", CountOwned(alice), CountOwned(bob))
	}
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	id1 := mintAsCrafting(cur, alice, "Blade One", 1, "Weapon", 25, 0, 0, alice, "history", "Ashen Ruins")
	mintAsCrafting(cur, alice, "Blade Two", 1, "Weapon", 20, 0, 0, alice, "history", "Ashen Ruins")
	mintAsCrafting(cur, bob, "Ring One", 2, "Weapon", 0, 0, 30, bob, "history", "Azure River")
	if CountOwned(alice) != 2 || CountOwned(bob) != 1 {
		t.Errorf("expected owned 2 / 1, got %d / %d", CountOwned(alice), CountOwned(bob))
	}
	if len(ListByOwner(alice)) != CountOwned(alice) {
		t.Errorf("CountOwned %d disagrees with ListByOwner len %d", CountOwned(alice), len(ListByOwner(alice)))
	}
	testing.SetOriginCaller(alice)
	Transfer(cross(cur), id1, bob)
	if CountOwned(alice) != 1 || CountOwned(bob) != 2 {
		t.Errorf("expected owned 1 / 2 after transfer, got %d / %d", CountOwned(alice), CountOwned(bob))
	}
}
