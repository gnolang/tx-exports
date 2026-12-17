package loreweave

import (
	"strings"
	"testing"

	lw "gno.land/p/nym-loreweave001/loreweave"
)

var (
	testAlice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testBob   = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	testCarol = address("g125em6lhxaa6znwpysquyatppzqxqgakcxq9h9n")
)

func resetRealmState() {
	graph = lw.NewGraph()
}

func setCaller(addr address) {
	testing.SetOriginCaller(addr)
	testing.SetRealm(testing.NewUserRealm(addr))
}

func assertPanicsContains(t *testing.T, wantSubstr string, fn func()) {
	t.Helper()
	defer func() {
		r := recover()
		if r == nil {
			t.Fatalf("expected panic containing %q, but function did not panic", wantSubstr)
		}
		var msg string
		switch v := r.(type) {
		case string:
			msg = v
		case error:
			msg = v.Error()
		default:
			msg = "non-string panic"
		}
		if !strings.Contains(msg, wantSubstr) {
			t.Fatalf("expected panic containing %q, got %q", wantSubstr, msg)
		}
	}()
	fn()
}

func TestRealmMultiUserCrossingAndCanonLock(cur realm, t *testing.T) {
	resetRealmState()

	// Alice creates World and Entities.
	setCaller(testAlice)
	wID := CreateWorld(cur, "aetheria", "Aetheria", "Shattered floating isles.", 3, 66)
	if wID != "aetheria" {
		t.Fatalf("expected world ID aetheria, got %q", wID)
	}

	ariaID := CreateEntity(cur, "aetheria", lw.TypeCharacter, "Aria", "A sky ranger.", "ranger,hero")
	woodsID := CreateEntity(cur, "aetheria", lw.TypePlace, "Whispering Woods", "Ancient silver forest.", "forest")

	// Alice can edit while still a Draft.
	UpdateEntity(cur, ariaID, "Aria the Wanderer", "A legendary sky ranger.", "ranger,wanderer")
	ent, ok := GetEntity(ariaID)
	if !ok || ent.Name != "Aria the Wanderer" {
		t.Fatalf("expected updated entity name, got %+v", ent)
	}

	// Bob links Aria -> Whispering Woods.
	setCaller(testBob)
	relID := CreateRelation(cur, ariaID, woodsID, "lives_in", "Dwells among the silver pines.")
	if relID != "rel_000001" {
		t.Fatalf("expected rel_000001, got %q", relID)
	}

	// 3 distinct addresses vote: Alice (+1), Bob (-1), Carol (+1) -> 2/3 (66%) -> CANON!
	setCaller(testAlice)
	VoteEntity(cur, ariaID, 1)
	if IsCanon(ariaID) {
		t.Fatal("should not be Canon after 1 vote")
	}

	setCaller(testBob)
	VoteEntity(cur, ariaID, -1)
	if IsCanon(ariaID) {
		t.Fatal("should not be Canon after 2 votes")
	}

	setCaller(testCarol)
	VoteEntity(cur, ariaID, 1)
	if !IsCanon(ariaID) {
		t.Fatal("expected Aria to be promoted to Canon after 2/3 votes")
	}

	// Anti-Rug-Pull Canon Lock: Alice's edit must now panic.
	setCaller(testAlice)
	assertPanicsContains(t, "Canon is immutable", func() {
		UpdateEntity(cur, ariaID, "Vandalized", "Spam text", "spam")
	})

	// Verify relation voting also works across callers.
	setCaller(testAlice)
	VoteRelation(cur, relID, 1)
	setCaller(testBob)
	VoteRelation(cur, relID, 1)
	setCaller(testCarol)
	VoteRelation(cur, relID, 1)
	if !IsRelationCanon(relID) {
		t.Fatal("expected relation to be Canon after 3/3 upvotes")
	}
}

func TestRealmValueCopyAPISafety(cur realm, t *testing.T) {
	resetRealmState()

	setCaller(testAlice)
	CreateWorld(cur, "aetheria", "Aetheria", "Fantasy world.", 2, 66)
	ariaID := CreateEntity(cur, "aetheria", lw.TypeCharacter, "Aria", "Sky ranger.", "ranger,hero")
	woodsID := CreateEntity(cur, "aetheria", lw.TypePlace, "Whispering Woods", "Forest.", "forest")
	CreateRelation(cur, ariaID, woodsID, "lives_in", "Home")

	// Mutate returned copies from api.gno and verify internal state stays untouched.
	ent, ok := GetEntity(ariaID)
	if !ok {
		t.Fatal("expected GetEntity to find Aria")
	}
	ent.Name = "TAMPERED"
	ent.Tags[0] = "tampered"

	entAgain, ok := GetEntity(ariaID)
	if !ok || entAgain.Name != "Aria" || entAgain.Tags[0] != "ranger" {
		t.Fatalf("api.gno GetEntity leaked mutable state: %+v", entAgain)
	}

	if WorldCount() != 1 || EntityCount() != 2 || RelationCount() != 1 {
		t.Fatalf("unexpected counts: worlds=%d entities=%d relations=%d", WorldCount(), EntityCount(), RelationCount())
	}
	if len(GetOutgoingRelations(ariaID)) != 1 || len(GetIncomingRelations(woodsID)) != 1 || len(GetRelations(ariaID)) != 1 {
		t.Fatal("unexpected relation getter results")
	}
	if _, ok := GetWorld("aetheria"); !ok {
		t.Fatal("expected GetWorld to find aetheria")
	}
	if stats, ok := GetContributorStats(testAlice); !ok || stats.EntitiesCreated != 2 {
		t.Fatalf("unexpected contributor stats: %+v", stats)
	}
}

func TestRealmRenderAllRoutes(cur realm, t *testing.T) {
	resetRealmState()

	setCaller(testAlice)
	CreateWorld(cur, "aetheria", "Aetheria", "Floating isles.", 1, 66)
	ariaID := CreateEntity(cur, "aetheria", lw.TypeCharacter, "Aria", "A sky ranger.", "ranger,hero")
	woodsID := CreateEntity(cur, "aetheria", lw.TypePlace, "Whispering Woods", "Ancient forest.", "forest")
	eventID := CreateEntity(cur, "aetheria", lw.TypeEvent, "The Shattering", "The isles fractured.", "history")
	CreateRelation(cur, ariaID, woodsID, "lives_in", "Home among pines")
	CreateRelation(cur, ariaID, eventID, "participated_in", "Defended the bridge")

	setCaller(testBob)
	VoteEntity(cur, ariaID, 1) // Quorum=1 -> Canon!

	// Homepage
	home := Render("")
	if !strings.Contains(home, "Loreweave") || !strings.Contains(home, "Aetheria") || !strings.Contains(home, "Aria") {
		t.Fatalf("homepage missing expected content:\n%s", home)
	}

	// World dashboard
	worldPage := Render("world/aetheria")
	if !strings.Contains(worldPage, "World: Aetheria") || !strings.Contains(worldPage, "Whispering Woods") {
		t.Fatalf("world page missing expected content:\n%s", worldPage)
	}

	// Entity detail (badges, ASCII tree, tag chips, Canon lock notice, txlink)
	entPage := Render("entity/" + ariaID)
	if !strings.Contains(entPage, "[CANON • LOCKED]") ||
		!strings.Contains(entPage, "Canon Immutability Active") ||
		!strings.Contains(entPage, "[lives_in] --> Whispering Woods") ||
		!strings.Contains(entPage, "#ranger") ||
		!strings.Contains(entPage, "VoteEntity") {
		t.Fatalf("entity page missing expected content:\n%s", entPage)
	}

	// Type filter (global, world-scoped, invalid)
	if !strings.Contains(Render("type/character?world=aetheria"), "Aria") {
		t.Fatal("type filter page missing Aria")
	}
	if !strings.Contains(Render("type/spaceship"), "Unknown Entity Type") {
		t.Fatal("invalid type should render helpful message")
	}

	// Tag filter
	if !strings.Contains(Render("tag/ranger"), "Aria") {
		t.Fatal("tag filter page missing Aria")
	}

	// Timeline
	tl := Render("timeline?world=aetheria")
	if !strings.Contains(tl, "The Shattering") || !strings.Contains(tl, "Aria") {
		t.Fatalf("timeline page missing event or connected entity:\n%s", tl)
	}

	// Canon
	if !strings.Contains(Render("canon"), "Aria") {
		t.Fatal("canon page missing Aria")
	}

	// Leaderboard
	lb := Render("leaderboard")
	if !strings.Contains(lb, "Proof-of-Lore Leaderboard") || !strings.Contains(lb, testAlice.String()) {
		t.Fatalf("leaderboard missing Alice:\n%s", lb)
	}

	// Create guide
	cr := Render("create")
	if !strings.Contains(cr, "gnokey maketx call") || !strings.Contains(cr, "CreateEntity") {
		t.Fatalf("create page missing CLI template or txlink:\n%s", cr)
	}

	// JSON endpoints
	js := Render("json")
	if !strings.Contains(js, `"worlds":[`) || !strings.Contains(js, `"is_canon":true`) {
		t.Fatalf("json endpoint unexpected:\n%s", js)
	}
	wjs := Render("world/aetheria/json")
	if !strings.Contains(wjs, `"id":"aetheria"`) || !strings.Contains(wjs, `"lives_in"`) {
		t.Fatalf("world json endpoint unexpected:\n%s", wjs)
	}

	// AI / gnomcp context endpoint
	ctx := Render("context/" + ariaID)
	if !strings.Contains(ctx, "Loreweave AI Context Brief") || !strings.Contains(ctx, "Whispering Woods") {
		t.Fatalf("context endpoint unexpected:\n%s", ctx)
	}

	// Export Markdown
	if !strings.Contains(Render("export?world=aetheria"), "Canonical Lorebook Export") {
		t.Fatal("export endpoint missing header")
	}

	// Search
	if !strings.Contains(Render("search?q=shattering"), "The Shattering") {
		t.Fatal("search endpoint missing The Shattering")
	}
	if !strings.Contains(Render("search?q="), "Use direct URL queries") {
		t.Fatal("empty search should render guidance")
	}

	// Graceful 404s (zero panics)
	for _, badPath := range []string{"does/not/exist", "entity/missing", "world/missing", "context/"} {
		out := Render(badPath)
		if !strings.Contains(out, "Page Not Found") {
			t.Fatalf("expected 404 page for %q, got:\n%s", badPath, out)
		}
	}
}

func TestAuditRenderEdgeCasesAndXSS(cur realm, t *testing.T) {
	resetRealmState()

	setCaller(testAlice)
	CreateWorld(cur, "aetheria", "Aetheria", "Safe <script>alert(1)</script> world.", 1, 66)
	xssID := CreateEntity(cur, "aetheria", lw.TypeCharacter, "Mage <script>x</script> | [A]", "Body <img src=x onerror=alert(1)>", "mage")

	// Verify zero raw <script> or <img tags appear in rendered pages or AI context.
	for _, route := range []string{"world/aetheria", "entity/" + xssID, "context/" + xssID, "search?q=<script>"} {
		out := Render(route)
		if strings.Contains(out, "<script>") || strings.Contains(out, "<img ") {
			t.Fatalf("unescaped HTML tag leaked on route %q:\n%s", route, out)
		}
	}

	// Pagination edge cases (page=0, negative, page=999) must never panic.
	for _, route := range []string{"?page=0", "?page=-5", "?page=999", "canon?page=999", "world/aetheria?page=999", "search?q=a b (c)&page=0"} {
		out := Render(route)
		if out == "" {
			t.Fatalf("empty output on edge-case route %q", route)
		}
	}
}
