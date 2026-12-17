package loreweave

import (
	"strings"
	"testing"
)

var (
	addrAlice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	addrBob   = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	addrCarol = address("g125em6lhxaa6znwpysquyatppzqxqgakcxq9h9n")
	addrDave  = address("g1w4ek2u33ta047h6lta047h6lta047h6l9huzy3")
)

func TestWorldCreationAndDefaults(t *testing.T) {
	g := NewGraph()

	// Default quorum (3) and approvalPct (66) when 0 is passed.
	w, err := g.CreateWorld(addrAlice, "  Gnome Tavern! ", "The Gnome Tavern", "Community lore world.", 0, 0)
	if err != nil {
		t.Fatalf("CreateWorld failed: %v", err)
	}
	if w.ID != "gnome-tavern" {
		t.Fatalf("expected normalized world ID 'gnome-tavern', got %q", w.ID)
	}
	if w.CanonQuorum != DefaultQuorum || w.CanonApprovalPct != DefaultApprovalPct {
		t.Fatalf("expected defaults (%d, %d), got (%d, %d)", DefaultQuorum, DefaultApprovalPct, w.CanonQuorum, w.CanonApprovalPct)
	}

	// Duplicate ID must fail.
	if _, err := g.CreateWorld(addrBob, "gnome-tavern", "Dup", "Dup", 3, 66); err == nil {
		t.Fatal("expected duplicate world ID to fail")
	}

	// Invalid approval percentage must fail.
	if _, err := g.CreateWorld(addrBob, "bad-world", "Bad", "Desc", 2, 40); err == nil {
		t.Fatal("expected approvalPct < 50 to fail")
	}
	if _, err := g.CreateWorld(addrBob, "bad-world-2", "Bad2", "Desc", 2, 101); err == nil {
		t.Fatal("expected approvalPct > 100 to fail")
	}

	if g.WorldCount() != 1 {
		t.Fatalf("expected WorldCount=1, got %d", g.WorldCount())
	}
}

func TestEntityCRUDValidationAndTagReindexing(t *testing.T) {
	g := NewGraph()
	_, _ = g.CreateWorld(addrAlice, "aetheria", "Aetheria", "Floating isles.", 3, 66)

	// Invalid entity type must fail.
	if _, err := g.CreateEntity(addrAlice, "aetheria", "spaceship", "X", "Desc", ""); err == nil {
		t.Fatal("expected invalid entity type to fail")
	}
	// Too-long name must fail.
	if _, err := g.CreateEntity(addrAlice, "aetheria", TypeCharacter, strings.Repeat("a", MaxNameLen+1), "Desc", ""); err == nil {
		t.Fatal("expected oversized name to fail")
	}
	// Too many tags must fail.
	if _, err := g.CreateEntity(addrAlice, "aetheria", TypeCharacter, "Aria", "Desc", "t1,t2,t3,t4,t5,t6,t7,t8,t9"); err == nil {
		t.Fatal("expected > MaxTagsPerEntity to fail")
	}

	// Tag normalization & deduplication.
	ent, err := g.CreateEntity(addrAlice, "aetheria", TypeCharacter, "Aria", "A skilled ranger.", " Ranger , HERO , ranger , Sky Isle ")
	if err != nil {
		t.Fatalf("CreateEntity failed: %v", err)
	}
	if ent.ID != "ent_000001" {
		t.Fatalf("expected ent_000001, got %s", ent.ID)
	}
	if len(ent.Tags) != 3 || ent.Tags[0] != "ranger" || ent.Tags[1] != "hero" || ent.Tags[2] != "sky-isle" {
		t.Fatalf("unexpected normalized tags: %+v", ent.Tags)
	}

	// Value-copy safety: mutating returned Tags slice must NOT mutate internal Graph state.
	ent.Tags[0] = "tampered"
	fetched, ok := g.GetEntity(ent.ID)
	if !ok || fetched.Tags[0] != "ranger" {
		t.Fatalf("internal entity tags were mutated via returned copy: %+v", fetched.Tags)
	}

	// Non-creator cannot edit.
	if _, err := g.UpdateEntity(addrBob, ent.ID, "Aria", "Hacked", "hacked"); err == nil {
		t.Fatal("expected non-creator UpdateEntity to fail")
	}

	// Creator edits tags: old tag "hero" must be removed from byTag index, new tag "scout" added.
	updated, err := g.UpdateEntity(addrAlice, ent.ID, "Aria the Wanderer", "A legendary ranger.", "ranger, scout")
	if err != nil {
		t.Fatalf("UpdateEntity failed: %v", err)
	}
	if updated.Name != "Aria the Wanderer" {
		t.Fatalf("expected updated name, got %q", updated.Name)
	}
	if _, totalHero := g.ListByTag("hero", 1, 10); totalHero != 0 {
		t.Fatalf("expected stale tag 'hero' removed from index, got total=%d", totalHero)
	}
	if scoutList, totalScout := g.ListByTag("scout", 1, 10); totalScout != 1 || scoutList[0].ID != ent.ID {
		t.Fatalf("expected new tag 'scout' indexed, got total=%d", totalScout)
	}
}

func TestRelationsAdjacencyAndCrossWorldRejection(t *testing.T) {
	g := NewGraph()
	_, _ = g.CreateWorld(addrAlice, "aetheria", "Aetheria", "Fantasy.", 2, 66)
	_, _ = g.CreateWorld(addrAlice, "tavern", "Gnome Tavern", "Ecosystem.", 2, 66)

	aria, _ := g.CreateEntity(addrAlice, "aetheria", TypeCharacter, "Aria", "Ranger.", "ranger")
	woods, _ := g.CreateEntity(addrAlice, "aetheria", TypePlace, "Whispering Woods", "Ancient forest.", "forest")
	bartender, _ := g.CreateEntity(addrBob, "tavern", TypeCharacter, "Barkeep", "Tavern keeper.", "tavern")

	// Self-referencing relation must fail.
	if _, err := g.CreateRelation(addrAlice, aria.ID, aria.ID, "knows", "Self"); err == nil {
		t.Fatal("expected self-referencing relation to fail")
	}

	// Cross-world relation must fail.
	if _, err := g.CreateRelation(addrAlice, aria.ID, bartender.ID, "met", "Cross-world"); err == nil {
		t.Fatal("expected cross-world relation to fail")
	}

	// Valid relation.
	rel, err := g.CreateRelation(addrBob, aria.ID, woods.ID, "Lives In", "Aria dwells among the silver pines.")
	if err != nil {
		t.Fatalf("CreateRelation failed: %v", err)
	}
	if rel.ID != "rel_000001" || rel.RelationType != "lives-in" {
		t.Fatalf("unexpected relation: %+v", rel)
	}

	outAria := g.GetOutgoingRelations(aria.ID)
	inWoods := g.GetIncomingRelations(woods.ID)
	if len(outAria) != 1 || outAria[0].ID != rel.ID {
		t.Fatalf("expected 1 outgoing relation for Aria, got %+v", outAria)
	}
	if len(inWoods) != 1 || inWoods[0].ID != rel.ID {
		t.Fatalf("expected 1 incoming relation for Woods, got %+v", inWoods)
	}
	if len(g.GetRelations(aria.ID)) != 1 || len(g.GetRelations(woods.ID)) != 1 {
		t.Fatal("expected GetRelations to return 1 for both endpoints")
	}

	// Vote relation into Canon (world quorum = 2, approval = 66%).
	_, _ = g.VoteRelation(addrAlice, rel.ID, 1)
	rel, err = g.VoteRelation(addrCarol, rel.ID, 1)
	if err != nil || !rel.IsCanon || !g.IsRelationCanon(rel.ID) {
		t.Fatalf("expected relation promoted to Canon, got %+v, err=%v", rel, err)
	}
}

func TestVoteFlipCanonPromotionAndAntiFarming(t *testing.T) {
	g := NewGraph()

	_, err := g.CreateWorld(addrAlice, "aetheria", "Aetheria", "Floating isles.", 3, 66)
	if err != nil {
		t.Fatalf("CreateWorld failed: %v", err)
	}

	ent, err := g.CreateEntity(addrAlice, "aetheria", TypeCharacter, "Aria", "A skilled ranger.", "ranger, hero")
	if err != nil {
		t.Fatalf("CreateEntity failed: %v", err)
	}

	// Alice upvotes (+1), tries duplicate (+1 -> error), flips (-1), retracts (0), re-upvotes (+1).
	ent, err = g.VoteEntity(addrAlice, ent.ID, 1)
	if err != nil || ent.Upvotes != 1 || ent.Downvotes != 0 || ent.Score != 1 {
		t.Fatalf("unexpected vote state after +1: %+v, err=%v", ent, err)
	}
	if _, err := g.VoteEntity(addrAlice, ent.ID, 1); err == nil {
		t.Fatal("expected duplicate unchanged vote to return error")
	}
	ent, err = g.VoteEntity(addrAlice, ent.ID, -1)
	if err != nil || ent.Upvotes != 0 || ent.Downvotes != 1 || ent.Score != -1 {
		t.Fatalf("unexpected vote state after flip -1: %+v, err=%v", ent, err)
	}
	ent, err = g.VoteEntity(addrAlice, ent.ID, 0)
	if err != nil || ent.Upvotes != 0 || ent.Downvotes != 0 || ent.Score != 0 {
		t.Fatalf("unexpected vote state after retract 0: %+v, err=%v", ent, err)
	}
	ent, err = g.VoteEntity(addrAlice, ent.ID, 1)
	if err != nil || ent.Upvotes != 1 || ent.Downvotes != 0 || ent.Score != 1 {
		t.Fatalf("unexpected vote state after re-upvote +1: %+v, err=%v", ent, err)
	}
	if g.GetVote(ent.ID, addrAlice) != 1 {
		t.Fatalf("expected GetVote=1, got %d", g.GetVote(ent.ID, addrAlice))
	}

	// Anti-farming: Alice should only have VotesCast == 1 despite flipping multiple times.
	aliceStats, ok := g.GetContributorStats(addrAlice)
	if !ok {
		t.Fatal("expected contributor stats for Alice")
	}
	if aliceStats.VotesCast != 1 {
		t.Fatalf("expected VotesCast=1 (anti-farming), got %d", aliceStats.VotesCast)
	}
	if aliceStats.LoreScore != ScoreEntityCreated+ScoreVoteCast {
		t.Fatalf("expected LoreScore=%d, got %d", ScoreEntityCreated+ScoreVoteCast, aliceStats.LoreScore)
	}

	// Bob downvotes (-1), Carol upvotes (+1) -> total=3 (meets quorum), upvotes=2 -> 66% -> CANON!
	ent, err = g.VoteEntity(addrBob, ent.ID, -1)
	if err != nil || ent.IsCanon {
		t.Fatalf("should not be Canon at 2 votes: %+v, err=%v", ent, err)
	}
	ent, err = g.VoteEntity(addrCarol, ent.ID, 1)
	if err != nil {
		t.Fatalf("Carol vote failed: %v", err)
	}
	if !ent.IsCanon || !g.IsCanon(ent.ID) {
		t.Fatalf("expected entity to be promoted to Canon at 2/3 (66%%), got %+v", ent)
	}

	// Anti-Rug-Pull Canon Lock: creator can no longer edit a Canon entity.
	if _, err := g.UpdateEntity(addrAlice, ent.ID, "Spam", "Rug pulled", "spam"); err == nil {
		t.Fatal("expected UpdateEntity to fail on Canon entity")
	}

	// Verify Alice received +15 Canon bonus and tops the leaderboard.
	lb := g.GetLeaderboard(10)
	if len(lb) != 3 {
		t.Fatalf("expected 3 contributors in leaderboard, got %d", len(lb))
	}
	if lb[0].Address != addrAlice {
		t.Fatalf("expected Alice at #1 on leaderboard, got %s", lb[0].Address)
	}
	expectedAlice := ScoreEntityCreated + ScoreVoteCast + ScoreCanonPromoted
	if lb[0].LoreScore != expectedAlice || lb[0].CanonCount != 1 {
		t.Fatalf("expected Alice LoreScore=%d CanonCount=1, got %+v", expectedAlice, lb[0])
	}
}

func TestPaginationQueriesAndSearch(t *testing.T) {
	g := NewGraph()
	_, _ = g.CreateWorld(addrAlice, "aetheria", "Aetheria", "Fantasy.", 1, 66)
	_, _ = g.CreateWorld(addrBob, "tavern", "Gnome Tavern", "Ecosystem.", 1, 66)

	e1, _ := g.CreateEntity(addrAlice, "aetheria", TypeCharacter, "Aria", "Sky ranger.", "ranger")
	e2, _ := g.CreateEntity(addrAlice, "aetheria", TypeEvent, "The Shattering", "Isles broke apart.", "history")
	e3, _ := g.CreateEntity(addrBob, "tavern", TypeEvent, "Tavern Opening", "First pint poured.", "launch")
	_, _ = g.CreateEntity(addrBob, "tavern", TypeItem, "Golden Mug", "Legendary mug.", "relic")

	// Promote e1 and e3 to Canon.
	_, _ = g.VoteEntity(addrCarol, e1.ID, 1)
	_, _ = g.VoteEntity(addrCarol, e3.ID, 1)

	// ListLatestEntities returns newest first.
	latest, total := g.ListLatestEntities(1, 2)
	if total != 4 || len(latest) != 2 || latest[0].ID != "ent_000004" || latest[1].ID != "ent_000003" {
		t.Fatalf("unexpected ListLatestEntities page 1: total=%d, got %+v", total, latest)
	}
	// Out-of-range page returns nil with accurate total.
	if empty, totalOOB := g.ListLatestEntities(99, 2); len(empty) != 0 || totalOOB != 4 {
		t.Fatalf("expected empty slice and total=4 for out-of-bounds page, got len=%d total=%d", len(empty), totalOOB)
	}

	// ListTimeline (all worlds vs scoped).
	eventsAll, evTotal := g.ListTimeline("", 1, 10)
	if evTotal != 2 || eventsAll[0].ID != e2.ID || eventsAll[1].ID != e3.ID {
		t.Fatalf("unexpected global timeline: %+v", eventsAll)
	}
	eventsAetheria, aethEvTotal := g.ListTimeline("aetheria", 1, 10)
	if aethEvTotal != 1 || eventsAetheria[0].ID != e2.ID {
		t.Fatalf("unexpected aetheria timeline: %+v", eventsAetheria)
	}

	// ListCanon.
	canonList, canonTotal := g.ListCanon("", 1, 10)
	if canonTotal != 2 || len(canonList) != 2 {
		t.Fatalf("expected 2 canon entities, got total=%d", canonTotal)
	}

	// Case-insensitive search across name, description, and tag.
	if res, n := g.SearchEntities("GOLDEN", 1, 10); n != 1 || res[0].Name != "Golden Mug" {
		t.Fatalf("expected search by name 'GOLDEN' to match Golden Mug, got n=%d", n)
	}
	if res, n := g.SearchEntities("poured", 1, 10); n != 1 || res[0].ID != e3.ID {
		t.Fatalf("expected search by desc 'poured' to match e3, got n=%d", n)
	}
	if res, n := g.SearchEntities("relic", 1, 10); n != 1 || res[0].Name != "Golden Mug" {
		t.Fatalf("expected search by tag 'relic' to match Golden Mug, got n=%d", n)
	}
}

func TestJSONEscapingAndExport(t *testing.T) {
	escaped := EscapeJSON("Line1\n\"Quoted\"\\Path\tTab\x01")
	expected := `Line1\n\"Quoted\"\\Path\tTab\u0001`
	if escaped != expected {
		t.Fatalf("EscapeJSON mismatch:\n got: %s\nwant: %s", escaped, expected)
	}

	g := NewGraph()
	_, _ = g.CreateWorld(addrAlice, "aetheria", "Aetheria", "Line1\n\"Isle\"", 1, 66)
	e1, _ := g.CreateEntity(addrAlice, "aetheria", TypeCharacter, "Aria \"Sky\"", "Desc\\1", "ranger")
	e2, _ := g.CreateEntity(addrAlice, "aetheria", TypePlace, "Woods", "Deep forest.", "forest")
	_, _ = g.CreateRelation(addrAlice, e1.ID, e2.ID, "lives_in", "Home")

	js := g.ExportWorldJSON("aetheria")
	if !strings.Contains(js, `"worlds":[`) || !strings.Contains(js, `"entities":[`) || !strings.Contains(js, `"relations":[`) {
		t.Fatalf("unexpected JSON structure: %s", js)
	}
	if !strings.Contains(js, `Aria \"Sky\"`) || !strings.Contains(js, `Desc\\1`) {
		t.Fatalf("expected escaped quotes and backslashes in JSON: %s", js)
	}

	// Unknown world returns clean empty JSON skeleton.
	if emptyJS := g.ExportWorldJSON("missing"); emptyJS != `{"worlds":[],"entities":[],"relations":[]}` {
		t.Fatalf("unexpected empty world JSON: %s", emptyJS)
	}
}

func TestRenderASCIIGraphAIContextAndExportMD(t *testing.T) {
	g := NewGraph()
	_, _ = g.CreateWorld(addrAlice, "aetheria", "Aetheria", "Floating isles.", 1, 66)
	e1, _ := g.CreateEntity(addrAlice, "aetheria", TypeCharacter, "Aria", "Ranger of the sky.", "ranger")
	e2, _ := g.CreateEntity(addrAlice, "aetheria", TypePlace, "Whispering Woods", "Ancient pines.", "forest")
	_, _ = g.CreateRelation(addrAlice, e1.ID, e2.ID, "lives_in", "Lives among the trees.")
	_, _ = g.VoteEntity(addrBob, e1.ID, 1)

	ascii := g.RenderASCIIGraph(e1.ID)
	if !strings.Contains(ascii, "[ Aria (character) [CANON] ]") || !strings.Contains(ascii, "[lives_in] --> Whispering Woods") {
		t.Fatalf("unexpected ASCII graph output:\n%s", ascii)
	}

	ctx := g.FormatAIContext(e1.ID)
	if !strings.Contains(ctx, "Loreweave AI Context Brief") ||
		!strings.Contains(ctx, "`CANON` (Immutable)") ||
		!strings.Contains(ctx, "Whispering Woods") {
		t.Fatalf("unexpected AI context output:\n%s", ctx)
	}

	mdExport := g.ExportMarkdownCanon("aetheria")
	if !strings.Contains(mdExport, "Canonical Lorebook Export") || !strings.Contains(mdExport, "Aria") {
		t.Fatalf("unexpected Markdown export:\n%s", mdExport)
	}

	if esc := EscapeMD("A | [B]\nC"); esc != `A \| \[B\] C` {
		t.Fatalf("unexpected EscapeMD output: %q", esc)
	}
}

func TestSecurityAuditEdgeCases(t *testing.T) {
	// 1. ParseTagsCSV must reject oversized comma-flood strings (gas DoS guard).
	if _, err := ParseTagsCSV(strings.Repeat(",", MaxTagsCSVLen+1)); err == nil {
		t.Fatal("expected oversized comma-flood CSV to be rejected")
	}

	// 2. EscapeMD & EscapeMDBlock must neutralize <script>, >, and backticks.
	md := EscapeMD("<script>alert(`x`)</script> | [link]\nnext")
	if strings.Contains(md, "<script>") || strings.Contains(md, "`") || strings.Contains(md, "\n") {
		t.Fatalf("EscapeMD failed to neutralize dangerous chars: %q", md)
	}
	block := EscapeMDBlock("Line 1\n<script>alert(1)</script>\nLine 2")
	if strings.Contains(block, "<script>") || !strings.Contains(block, "\n") {
		t.Fatalf("EscapeMDBlock failed: %q", block)
	}

	// 3. RenderASCIIGraph must prevent ``` code-fence breakout.
	g := NewGraph()
	_, _ = g.CreateWorld(addrAlice, "aetheria", "Aetheria", "Desc", 1, 66)
	e, err := g.CreateEntity(addrAlice, "aetheria", TypeCharacter, "Aria ```break", "Desc", "hero")
	if err != nil {
		t.Fatalf("CreateEntity failed: %v", err)
	}
	ascii := g.RenderASCIIGraph(e.ID)
	if strings.Count(ascii, "```") != 2 {
		t.Fatalf("expected exactly 2 code fences in ASCII graph, got:\n%s", ascii)
	}

	// 4. FormatPagination must clamp out-of-bounds page=999 Previous link to totalPages.
	pag := FormatPagination("/r/nym-loreweave001/loreweave:canon", 999, 10, 25)
	if !strings.Contains(pag, "page=3") || strings.Contains(pag, "page=998") {
		t.Fatalf("expected Previous link clamped to page=3 for totalPages=3, got:\n%s", pag)
	}
	pagZero := FormatPagination("/r/nym-loreweave001/loreweave:canon", 0, 10, 25)
	if !strings.Contains(pagZero, "Page **1** of **3**") {
		t.Fatalf("expected page=0 normalized to Page 1 of 3, got:\n%s", pagZero)
	}
}
