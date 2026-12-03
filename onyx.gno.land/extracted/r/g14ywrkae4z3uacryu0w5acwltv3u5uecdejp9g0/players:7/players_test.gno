package players

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
)

func TestCreateCharacter(cur realm, t *testing.T) {
	alice := address("g1alice00000000000000000000000000000000000")
	before := TotalPlayers()
	testing.SetOriginCaller(alice)
	testing.SetHeight(1000)
	CreateCharacter(cross(cur), "Alice")

	p := GetPlayer(alice)
	if p.Name != "Alice" {
		t.Errorf("expected name Alice, got %q", p.Name)
	}
	if p.Stage != 0 {
		t.Errorf("expected stage Mortal (0), got %d", p.Stage)
	}
	if p.XP != 0 || p.HP != 100 || p.MaxHP != 100 || p.Spirit != 50 || p.MaxSpirit != 50 {
		t.Errorf("unexpected starting stats: %+v", p)
	}
	if p.Reputation != 0 || p.SectID != 0 {
		t.Errorf("expected reputation 0 and no sect, got %+v", p)
	}
	if p.CreatedHeight != 1000 {
		t.Errorf("expected created height 1000, got %d", p.CreatedHeight)
	}
	if GetMaterial(alice, "spirit_herb") != 2 {
		t.Errorf("expected 2 starter spirit herbs, got %d", GetMaterial(alice, "spirit_herb"))
	}
	if GetMaterial(alice, "iron_ore") != 1 {
		t.Errorf("expected 1 starter iron ore, got %d", GetMaterial(alice, "iron_ore"))
	}
	if TotalPlayers() != before+1 {
		t.Errorf("expected total players to grow by 1, got %d (was %d)", TotalPlayers(), before)
	}
	if !HasPlayer(alice) {
		t.Errorf("expected HasPlayer(alice) to be true")
	}
}

func TestDuplicateCharacterRejected(cur realm, t *testing.T) {
	bob := address("g1bob0000000000000000000000000000000000000")
	testing.SetOriginCaller(bob)
	CreateCharacter(cross(cur), "Bob")
	before := TotalPlayers()
	aborted := revive(func() {
		CreateCharacter(cross(cur), "BobAgain")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "already exists") {
		t.Errorf("expected duplicate rejection, got %#v", aborted)
	}
	if TotalPlayers() != before {
		t.Errorf("expected still %d players after rejected duplicate, got %d", before, TotalPlayers())
	}
}

func TestDuplicateDisplayNameRejected(cur realm, t *testing.T) {
	// RT-01: display names must be unique across addresses,
	// case-insensitively, so the leaderboard cannot show two
	// indistinguishable entries.
	a := address("g1rtone00000000000000000000000000000000000")
	testing.SetOriginCaller(a)
	CreateCharacter(cross(cur), "RtAlice")
	before := TotalPlayers()
	// Same name, different address.
	b := address("g1rttwo00000000000000000000000000000000000")
	testing.SetOriginCaller(b)
	aborted := revive(func() {
		CreateCharacter(cross(cur), "RtAlice")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "name already taken") {
		t.Errorf("expected name-taken rejection, got %#v", aborted)
	}
	// Case variant of the same name.
	c := address("g1rtthree000000000000000000000000000000000")
	testing.SetOriginCaller(c)
	aborted = revive(func() {
		CreateCharacter(cross(cur), "rtalice")
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "name already taken") {
		t.Errorf("expected case-variant name-taken rejection, got %#v", aborted)
	}
	// A distinct name still succeeds.
	d := address("g1rtfour0000000000000000000000000000000000")
	testing.SetOriginCaller(d)
	CreateCharacter(cross(cur), "RtBob")
	if !HasPlayer(d) || GetPlayer(d).Name != "RtBob" {
		t.Errorf("expected distinct name RtBob to succeed")
	}
	if TotalPlayers() != before+1 {
		t.Errorf("expected exactly 1 new player after rejected duplicates, got total %d (was %d)", TotalPlayers(), before)
	}
	if HasPlayer(b) || HasPlayer(c) {
		t.Errorf("expected no character for rejected duplicate names")
	}
}

func TestInvalidNamesRejected(cur realm, t *testing.T) {
	carol := address("g1carol00000000000000000000000000000000000")
	testing.SetOriginCaller(carol)
	bad := []string{"", "a", "ThisNameIsFarTooLongForTheRealm", "bad!name", " lead", "trail ", "two  spaces"}
	for _, name := range bad {
		aborted := revive(func() {
			CreateCharacter(cross(cur), name)
		})
		msg, ok := aborted.(string)
		if !ok || !strings.Contains(msg, "invalid name") {
			t.Errorf("name %q: expected invalid-name rejection, got %#v", name, aborted)
		}
	}
	if HasPlayer(carol) {
		t.Errorf("expected no character after all-invalid attempts")
	}
}

func TestUnauthorizedInterrealmMutator(cur realm, t *testing.T) {
	dave := address("g1dave000000000000000000000000000000000000")
	testing.SetOriginCaller(dave)
	CreateCharacter(cross(cur), "Dave")
	// A user calling GrantXP directly must abort: only cultivation/quests may.
	aborted := revive(func() {
		GrantXP(cross(cur), dave, 100)
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "unauthorized caller") {
		t.Errorf("expected unauthorized-caller abort for GrantXP, got %#v", aborted)
	}
	if GetPlayer(dave).XP != 0 {
		t.Errorf("expected XP unchanged at 0 after rejected GrantXP")
	}
	// Same for AddMaterial as a user.
	aborted = revive(func() {
		AddMaterial(cross(cur), dave, "spirit_herb", 5)
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "unauthorized caller") {
		t.Errorf("expected unauthorized-caller abort for AddMaterial, got %#v", aborted)
	}
	if GetMaterial(dave, "spirit_herb") != 2 {
		t.Errorf("expected starter herbs unchanged at 2, got %d", GetMaterial(dave, "spirit_herb"))
	}
}

func TestRender(cur realm, t *testing.T) {
	home := Render("")
	if !strings.Contains(home, "Players") {
		t.Errorf("home render missing title: %q", home)
	}
	erin := address("g1erin000000000000000000000000000000000000")
	testing.SetOriginCaller(erin)
	CreateCharacter(cross(cur), "Erin")
	prof := Render("player/" + erin.String())
	if !strings.Contains(prof, "Erin") || !strings.Contains(prof, "Mortal") {
		t.Errorf("profile render missing name/stage: %q", prof)
	}
	if !strings.Contains(prof, "Spirit Herb x2") {
		t.Errorf("profile render missing starter materials: %q", prof)
	}
	unknown := Render("player/g1ghost0000000000000000000000000000000000")
	if !strings.Contains(unknown, "Unknown cultivator") {
		t.Errorf("expected unknown-cultivator page, got %q", unknown)
	}
	lb := Render("leaderboard")
	if !strings.Contains(lb, "Erin") {
		t.Errorf("leaderboard missing Erin: %q", lb)
	}
	if !strings.Contains(lb, "Showing") || !strings.Contains(lb, " of ") {
		t.Errorf("leaderboard missing paged showing line: %q", lb)
	}
	bad := Render("nonsense/path")
	if !strings.Contains(bad, "Unknown path") {
		t.Errorf("expected unknown-path page, got %q", bad)
	}
}

// grantXPAsCultivation grants XP as if called by the cultivation realm.
func grantXPAsCultivation(cur realm, to address, amt int64) {
	GrantXP(cross(cur), to, amt)
}

// listPlayersPaged and topPlayersPaged are crossing wrappers around the
// plain paged reads, so revive can catch their panics (a panic in a
// non-crossing function called directly is not caught).
func listPlayersPaged(cur realm, offset, limit int64) ([]types.Player, int64) {
	return ListPlayers(offset, limit)
}

func topPlayersPaged(cur realm, offset, limit int64) ([]types.Player, int64) {
	return TopPlayers(offset, limit)
}

func TestListPlayersPagination(cur realm, t *testing.T) {
	addrs := []address{
		address("g1pgalice000000000000000000000000000000000"),
		address("g1pgbob00000000000000000000000000000000000"),
		address("g1pgcarol000000000000000000000000000000000"),
		address("g1pgdave0000000000000000000000000000000000"),
		address("g1pgerin0000000000000000000000000000000000"),
	}
	names := []string{"PgAlice", "PgBob", "PgCarol", "PgDave", "PgErin"}
	before := TotalPlayers()
	for i, addr := range addrs {
		testing.SetOriginCaller(addr)
		testing.SetHeight(3000 + int64(i))
		CreateCharacter(cross(cur), names[i])
	}
	total := before + 5

	// First/second page in creation order (delta-based: my 5 occupy
	// positions before..before+4 in the global creation-ordered list).
	page1, tot := ListPlayers(before, 2)
	if tot != total || len(page1) != 2 || page1[0].Addr != addrs[0] || page1[1].Addr != addrs[1] {
		t.Errorf("expected first page [PgAlice PgBob] total %d, got %+v total %d", total, page1, tot)
	}
	if page1[0].CreatedHeight != 3000 || page1[1].CreatedHeight != 3001 {
		t.Errorf("expected creation heights 3000/3001, got %d/%d", page1[0].CreatedHeight, page1[1].CreatedHeight)
	}
	page2, _ := ListPlayers(before+2, 2)
	if len(page2) != 2 || page2[0].Addr != addrs[2] || page2[1].Addr != addrs[3] {
		t.Errorf("expected second page [PgCarol PgDave], got %+v", page2)
	}
	page3, _ := ListPlayers(before+4, 10)
	if len(page3) != 1 || page3[0].Addr != addrs[4] {
		t.Errorf("expected last page [PgErin], got %+v", page3)
	}

	// Limit cap: requesting 100 returns at most 50, with the true total.
	capped, totC := ListPlayers(0, 100)
	if len(capped) > 50 || totC != total {
		t.Errorf("expected capped page <= 50 entries and total %d, got %d entries total %d", total, len(capped), totC)
	}

	// Offset beyond the end: empty slice + correct total, not an error.
	empty, totE := ListPlayers(total+100, 10)
	if len(empty) != 0 || totE != total {
		t.Errorf("expected empty page + total %d beyond end, got %d entries total %d", total, len(empty), totE)
	}

	// Invalid args panic.
	aborted := revive(func() {
		listPlayersPaged(cross(cur), -1, 10)
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "offset must be >= 0") {
		t.Errorf("expected negative-offset panic, got %#v", aborted)
	}
	aborted = revive(func() {
		listPlayersPaged(cross(cur), 0, 0)
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "limit must be > 0") {
		t.Errorf("expected zero-limit panic, got %#v", aborted)
	}

	// Deterministic order across two calls.
	again, _ := ListPlayers(before, 2)
	if again[0].Addr != page1[0].Addr || again[1].Addr != page1[1].Addr {
		t.Errorf("expected deterministic order, %v vs %v", page1, again)
	}
}

func TestTopPlayersPagination(cur realm, t *testing.T) {
	addrs := []address{
		address("g1pgfrank000000000000000000000000000000000"),
		address("g1pggrace000000000000000000000000000000000"),
		address("g1pghenry000000000000000000000000000000000"),
		address("g1pgivan0000000000000000000000000000000000"),
		address("g1pgjudy0000000000000000000000000000000000"),
	}
	names := []string{"PgFrank", "PgGrace", "PgHenry", "PgIvan", "PgJudy"}
	before := TotalPlayers()
	for i, addr := range addrs {
		testing.SetOriginCaller(addr)
		testing.SetHeight(4000 + int64(i))
		CreateCharacter(cross(cur), names[i])
	}
	// Grant XP as the cultivation realm: Henry 50, Judy 40, Frank 30,
	// Ivan 20, Grace 10. Every other player in this package has 0 XP.
	testing.SetRealm(testing.NewCodeRealm(types.RealmCultivation))
	grantXPAsCultivation(cur, addrs[0], 30)
	grantXPAsCultivation(cur, addrs[1], 10)
	grantXPAsCultivation(cur, addrs[2], 50)
	grantXPAsCultivation(cur, addrs[3], 20)
	grantXPAsCultivation(cur, addrs[4], 40)
	total := before + 5

	// XP desc: Henry, Judy, Frank, Ivan, Grace.
	want := []address{addrs[2], addrs[4], addrs[0], addrs[3], addrs[1]}
	top, tot := TopPlayers(0, 5)
	if tot != total || len(top) != 5 {
		t.Fatalf("expected top 5 total %d, got %d entries total %d", total, len(top), tot)
	}
	for i, w := range want {
		if top[i].Addr != w {
			t.Errorf("expected rank %d to be %q, got %q (full order %+v)", i+1, w.String(), top[i].Addr.String(), top)
		}
	}

	// Second page of the leaderboard.
	page2, _ := TopPlayers(2, 2)
	if len(page2) != 2 || page2[0].Addr != addrs[0] || page2[1].Addr != addrs[3] {
		t.Errorf("expected second page [PgFrank PgIvan], got %+v", page2)
	}

	// Limit cap: requesting 100 returns at most 50, with the true total.
	capped, totC := TopPlayers(0, 100)
	if len(capped) > 50 || totC != total {
		t.Errorf("expected capped page <= 50 entries and total %d, got %d entries total %d", total, len(capped), totC)
	}

	// Offset beyond the end: empty slice + correct total, not an error.
	empty, totE := TopPlayers(total+100, 5)
	if len(empty) != 0 || totE != total {
		t.Errorf("expected empty page + total %d beyond end, got %d entries total %d", total, len(empty), totE)
	}

	// Invalid args panic.
	aborted := revive(func() {
		topPlayersPaged(cross(cur), -1, 10)
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "offset must be >= 0") {
		t.Errorf("expected negative-offset panic, got %#v", aborted)
	}
	aborted = revive(func() {
		topPlayersPaged(cross(cur), 0, 0)
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "limit must be > 0") {
		t.Errorf("expected zero-limit panic, got %#v", aborted)
	}

	// Deterministic order across two calls.
	again, _ := TopPlayers(0, 5)
	for i := range top {
		if again[i].Addr != top[i].Addr {
			t.Errorf("expected deterministic order, %v vs %v", top, again)
			break
		}
	}

	// Tiebreak: the XP-0 tail (everyone below my 5) is ordered by
	// CreatedHeight ascending.
	tail, _ := TopPlayers(5, 50)
	for i, p := range tail {
		if p.XP != 0 {
			t.Errorf("expected tail entry %d to have 0 XP, got %+v", i, p)
		}
		if i > 0 && p.CreatedHeight < tail[i-1].CreatedHeight {
			t.Errorf("expected tail ordered by CreatedHeight asc, got %d after %d", p.CreatedHeight, tail[i-1].CreatedHeight)
		}
	}
}

// rankBefore mirrors the leaderboard order (XP desc, CreatedHeight asc,
// address asc) for the differential check below; it is test-only code.
func rankBefore(a, b types.Player) bool {
	if a.XP != b.XP {
		return a.XP > b.XP
	}
	if a.CreatedHeight != b.CreatedHeight {
		return a.CreatedHeight < b.CreatedHeight
	}
	return a.Addr.String() < b.Addr.String()
}

// TestTopPlayersPartialSelection (SOL-01): the partial selection sort
// must return exactly the pages a full sort would — including ties
// straddling a page boundary. The expected order is computed in-test
// by sorting every player (insertion sort on the same rank rule).
func TestTopPlayersPartialSelection(cur realm, t *testing.T) {
	addrs := []address{
		address("g1sptiea0000000000000000000000000000000000"),
		address("g1sptieb0000000000000000000000000000000000"),
		address("g1sptiec0000000000000000000000000000000000"),
		address("g1sptied0000000000000000000000000000000000"),
		address("g1sptiee0000000000000000000000000000000000"),
		address("g1sptief0000000000000000000000000000000000"),
	}
	names := []string{"SpTieA", "SpTieB", "SpTieC", "SpTieD", "SpTieE", "SpTieF"}
	// A, B, C tie at 50 XP (CreatedHeight asc breaks the tie); D, E tie
	// at 30 XP; F has 10 XP. The A/B/C tie straddles the (0,2) boundary.
	xps := []int64{50, 50, 50, 30, 30, 10}
	for i, addr := range addrs {
		testing.SetOriginCaller(addr)
		testing.SetHeight(5000 + int64(i))
		CreateCharacter(cross(cur), names[i])
	}
	testing.SetRealm(testing.NewCodeRealm(types.RealmCultivation))
	for i, addr := range addrs {
		grantXPAsCultivation(cur, addr, xps[i])
	}
	// Expected full order, sorted in-test. Collect every player first
	// (the package state holds players from earlier tests too, and
	// ListPlayers caps a page at 50).
	var all []types.Player
	var total int64
	for off := int64(0); ; off += 50 {
		page, tot := ListPlayers(off, 50)
		total = tot
		all = append(all, page...)
		if int64(len(all)) >= tot {
			break
		}
	}
	if int64(len(all)) != total {
		t.Fatalf("setup: expected %d players, collected %d", total, len(all))
	}
	for i := 1; i < len(all); i++ {
		for j := i; j > 0 && rankBefore(all[j], all[j-1]); j-- {
			all[j], all[j-1] = all[j-1], all[j]
		}
	}
	// Pin the exact interleaving with the earlier tests' XP holders:
	// PgHenry (50 XP, height 4002) first, then the A/B/C tie (50 XP,
	// heights 5000-5002), PgJudy (40), PgFrank (30, height 4000),
	// then the D/E tie (30, heights 5003-5004), PgIvan (20), PgGrace
	// (10, height 4001), SpTieF (10). The A/B/C tie straddles the
	// (0,2)/(1,2) page boundary.
	pgHenry := address("g1pghenry000000000000000000000000000000000")
	pgJudy := address("g1pgjudy0000000000000000000000000000000000")
	pgFrank := address("g1pgfrank000000000000000000000000000000000")
	pgIvan := address("g1pgivan0000000000000000000000000000000000")
	pgGrace := address("g1pggrace000000000000000000000000000000000")
	wantTop := []address{pgHenry, addrs[0], addrs[1], addrs[2], pgJudy, pgFrank, addrs[3], addrs[4], pgIvan, pgGrace, addrs[5]}
	for i, w := range wantTop {
		if all[i].Addr != w {
			t.Fatalf("setup: expected rank %d to be %q, got %q (full order %+v)", i+1, w.String(), all[i].Addr.String(), all)
		}
	}
	// Every page must match the corresponding window of the full order.
	for _, tc := range [][2]int64{{0, 1}, {0, 2}, {1, 2}, {2, 2}, {3, 3}, {0, 5}, {0, 50}, {5, 50}} {
		page, tot := TopPlayers(tc[0], tc[1])
		if tot != int64(len(all)) {
			t.Errorf("TopPlayers(%d,%d): expected total %d, got %d", tc[0], tc[1], len(all), tot)
		}
		end := tc[0] + tc[1]
		if end > int64(len(all)) {
			end = int64(len(all))
		}
		wantPage := all[tc[0]:end]
		if len(page) != len(wantPage) {
			t.Errorf("TopPlayers(%d,%d): expected %d entries, got %d", tc[0], tc[1], len(wantPage), len(page))
			continue
		}
		for i := range wantPage {
			if page[i].Addr != wantPage[i].Addr {
				t.Errorf("TopPlayers(%d,%d): entry %d expected %q, got %q", tc[0], tc[1], i, wantPage[i].Addr.String(), page[i].Addr.String())
			}
		}
	}
}

// TestRenderSanitizesUserNames (SOL-04): a display name `__Alice__`
// must render literally in the profile heading and the leaderboard,
// not as bold "Alice". The character is granted XP so it lands on the
// leaderboard's first page.
func TestRenderSanitizesUserNames(cur realm, t *testing.T) {
	uscore := address("g1usuname000000000000000000000000000000000")
	testing.SetOriginCaller(uscore)
	testing.SetHeight(6000)
	CreateCharacter(cross(cur), "__Alice__")
	testing.SetRealm(testing.NewCodeRealm(types.RealmCultivation))
	grantXPAsCultivation(cur, uscore, 1000)
	prof := Render("player/" + uscore.String())
	if strings.Contains(prof, "__Alice__") {
		t.Errorf("profile heading left the raw name in place: %q", prof)
	}
	if !strings.Contains(prof, "''Alice''") {
		t.Errorf("profile heading missing sanitized name: %q", prof)
	}
	lb := Render("leaderboard")
	if strings.Contains(lb, "__Alice__") {
		t.Errorf("leaderboard left the raw name in place: %q", lb)
	}
	if !strings.Contains(lb, "''Alice''") {
		t.Errorf("leaderboard missing sanitized name: %q", lb)
	}
}

// TestListPlayersWindowFirst (UP-01): ListPlayers must return exactly
// the requested window of creation order, verified against the raw
// order slice (same package) for a matrix of offsets/limits, including
// edges: limit past the end, offset at the end, offset beyond the end.
func TestListPlayersWindowFirst(cur realm, t *testing.T) {
	addrs := []address{
		address("g1wfone00000000000000000000000000000000000"),
		address("g1wftwo00000000000000000000000000000000000"),
		address("g1wfthree000000000000000000000000000000000"),
		address("g1wffour0000000000000000000000000000000000"),
		address("g1wffive0000000000000000000000000000000000"),
		address("g1wfsix00000000000000000000000000000000000"),
	}
	names := []string{"WfOne", "WfTwo", "WfThree", "WfFour", "WfFive", "WfSix"}
	before := TotalPlayers()
	for i, addr := range addrs {
		testing.SetOriginCaller(addr)
		testing.SetHeight(7000 + int64(i))
		CreateCharacter(cross(cur), names[i])
	}
	total := before + 6
	for _, tc := range [][2]int64{{0, 2}, {1, 2}, {2, 3}, {4, 2}, {5, 1}, {5, 10}, {6, 10}, {0, 50}} {
		off := before + tc[0]
		lim := tc[1]
		page, tot := ListPlayers(off, lim)
		if tot != total {
			t.Errorf("ListPlayers(%d,%d): expected total %d, got %d", off, lim, total, tot)
		}
		end := off + lim
		if end > total {
			end = total
		}
		var want []address
		if off < total {
			want = order[off:end]
		}
		if len(page) != len(want) {
			t.Errorf("ListPlayers(%d,%d): expected %d entries, got %d", off, lim, len(want), len(page))
			continue
		}
		for i, w := range want {
			if page[i].Addr != w {
				t.Errorf("ListPlayers(%d,%d): entry %d expected %q, got %q", off, lim, i, w.String(), page[i].Addr.String())
			}
		}
	}
	// Offset exactly at the end: empty page + total, not an error.
	empty, tot := ListPlayers(total, 10)
	if len(empty) != 0 || tot != total {
		t.Errorf("ListPlayers(total,10): expected empty + total %d, got %d entries total %d", total, len(empty), tot)
	}
}

// TestNameIndexRetainsEarlyNames (UP-02): the folded-name index must
// reject duplicates of names registered long before, not just recent
// ones — the index is the only uniqueness check now that the full
// scan is gone.
func TestNameIndexRetainsEarlyNames(cur realm, t *testing.T) {
	first := address("g1nifirst00000000000000000000000000000000")
	testing.SetOriginCaller(first)
	CreateCharacter(cross(cur), "NiFirst")
	// Fill the index with 11 more distinct names.
	for i := 0; i < 11; i++ {
		addr := address("g1nifill" + strconv.Itoa(i) + "00000000000000000000000000000000")
		testing.SetOriginCaller(addr)
		CreateCharacter(cross(cur), "NiFill"+strconv.Itoa(i))
	}
	before := TotalPlayers()
	// Duplicate of the FIRST name (12 registrations ago) still rejected.
	dup := address("g1nidup00000000000000000000000000000000000")
	testing.SetOriginCaller(dup)
	aborted := revive(func() {
		CreateCharacter(cross(cur), "NiFirst")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "name already taken") {
		t.Errorf("expected early-name duplicate rejection, got %#v", aborted)
	}
	// Case variant of an early filler name also rejected.
	testing.SetOriginCaller(dup)
	aborted = revive(func() {
		CreateCharacter(cross(cur), "nifill3")
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "name already taken") {
		t.Errorf("expected case-variant duplicate rejection, got %#v", aborted)
	}
	// A distinct name still succeeds.
	fresh := address("g1nifresh00000000000000000000000000000000")
	testing.SetOriginCaller(fresh)
	CreateCharacter(cross(cur), "NiFresh")
	if TotalPlayers() != before+1 {
		t.Errorf("expected exactly 1 new player, total %d (was %d)", TotalPlayers(), before)
	}
	if HasPlayer(dup) {
		t.Errorf("expected no character for rejected duplicate names")
	}
}

// TestLeaderboardPaged (UP-10): the players leaderboard must be reachable
// page by page through Render routes, with Previous/Next links, and an
// out-of-range offset must say so instead of the empty-collection text.
func TestLeaderboardPaged(cur realm, t *testing.T) {
	addrs := []address{
		address("g1lba0000000000000000000000000000000000000"),
		address("g1lbb0000000000000000000000000000000000000"),
		address("g1lbc0000000000000000000000000000000000000"),
		address("g1lbd0000000000000000000000000000000000000"),
		address("g1lbe0000000000000000000000000000000000000"),
		address("g1lbf0000000000000000000000000000000000000"),
		address("g1lbg0000000000000000000000000000000000000"),
		address("g1lbh0000000000000000000000000000000000000"),
		address("g1lbi0000000000000000000000000000000000000"),
		address("g1lbj0000000000000000000000000000000000000"),
		address("g1lbk0000000000000000000000000000000000000"),
		address("g1lbl0000000000000000000000000000000000000"),
	}
	names := []string{"LbA", "LbB", "LbC", "LbD", "LbE", "LbF", "LbG", "LbH", "LbI", "LbJ", "LbK", "LbL"}
	for i, addr := range addrs {
		testing.SetOriginCaller(addr)
		CreateCharacter(cross(cur), names[i])
	}
	// Distinct XP, descending in creation order: LbA 1200 ... LbL 100 —
	// safely above every other test character's XP in this package.
	testing.SetRealm(testing.NewCodeRealm(types.RealmCultivation))
	for i, addr := range addrs {
		grantXPAsCultivation(cur, addr, int64(1200-100*i))
	}
	total := TotalPlayers()
	// Page 1 lists exactly TopPlayers(0, 10) in order, with a Next link
	// and no Previous link.
	page1 := Render("leaderboard")
	top1, _ := TopPlayers(0, 10)
	if len(top1) != 10 {
		t.Fatalf("setup: expected 10 players on page 1, got %d", len(top1))
	}
	for i, p := range top1 {
		if !strings.Contains(page1, strconv.Itoa(i+1)+". **"+rules.SanitizeRender(p.Name)+"**") {
			t.Errorf("page 1 missing rank %d %q: %q", i+1, p.Name, page1)
		}
	}
	if !strings.Contains(page1, "Showing 10 of "+strconv.FormatInt(total, 10)) {
		t.Errorf("page 1 missing showing line: %q", page1)
	}
	if !strings.Contains(page1, "Next page: `leaderboard/10`") {
		t.Errorf("page 1 missing next-page link: %q", page1)
	}
	if strings.Contains(page1, "Previous page") {
		t.Errorf("page 1 must not offer a previous page: %q", page1)
	}
	if strings.Contains(page1, "TopPlayers(10, 10)") {
		t.Errorf("page 1 must not print a function-call hint: %q", page1)
	}
	// Page 2 lists TopPlayers(10, 10) in order, with a Previous link.
	// (A pre-existing test character, `__Alice__` at 1000 XP, ties with
	// LbC and shifts my twelve down one slot — so page 2 starts with
	// LbJ, not LbK. The differential check below is what pins the page.)
	page2 := Render("leaderboard/10")
	top2, _ := TopPlayers(10, 10)
	for i, p := range top2 {
		if !strings.Contains(page2, strconv.Itoa(10+i+1)+". **"+rules.SanitizeRender(p.Name)+"**") {
			t.Errorf("page 2 missing rank %d %q: %q", 10+i+1, p.Name, page2)
		}
	}
	if !strings.Contains(page2, "Previous page: `leaderboard/0`") {
		t.Errorf("page 2 missing previous-page link: %q", page2)
	}
	// Out-of-range offset: empty page + total + out-of-range note, never
	// the empty-collection text.
	far := Render("leaderboard/" + strconv.FormatInt(total+100, 10))
	if !strings.Contains(far, "Showing 0 of") || !strings.Contains(far, "past the end of") || strings.Contains(far, "No cultivators yet") {
		t.Errorf("out-of-range page must be an empty page with an out-of-range note: %q", far)
	}
	// Invalid offsets are unknown paths.
	for _, bad := range []string{"leaderboard/-1", "leaderboard/abc"} {
		if got := Render(bad); !strings.Contains(got, "mists shift") {
			t.Errorf("expected unknown-path page for %q, got %q", bad, got)
		}
	}
}

// TestLookupPlayer (UP-22): the non-panicking lookup returns the record
// for a character and reports not-found for a stranger, so callers that
// need existence AND the record make one call instead of HasPlayer +
// GetPlayer.
func TestLookupPlayer(cur realm, t *testing.T) {
	heidi := address("g1pgheidi000000000000000000000000000000000")
	testing.SetOriginCaller(heidi)
	CreateCharacter(cross(cur), "Heidi")
	p, ok := LookupPlayer(heidi)
	if !ok || p.Name != "Heidi" || p.Addr != heidi {
		t.Errorf("expected LookupPlayer to return Heidi's record, got %+v, %v", p, ok)
	}
	ghost := address("g1pgghost000000000000000000000000000000000")
	if _, ok := LookupPlayer(ghost); ok {
		t.Errorf("expected LookupPlayer(ghost) to report not found")
	}
}
