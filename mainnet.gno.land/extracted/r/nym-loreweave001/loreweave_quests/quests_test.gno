package loreweave_quests

import (
	"strings"
	"testing"

	lw "gno.land/p/nym-loreweave001/loreweave"
	loreweave "gno.land/r/nym-loreweave001/loreweave"
)

var (
	qAlice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	qBob   = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
)

func setQuestCaller(addr address) {
	testing.SetOriginCaller(addr)
	testing.SetRealm(testing.NewUserRealm(addr))
}

func assertQuestPanics(t *testing.T, wantSubstr string, fn func()) {
	t.Helper()
	defer func() {
		r := recover()
		if r == nil {
			t.Fatalf("expected panic containing %q, but did not panic", wantSubstr)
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

func TestCrossRealmCanonGatedQuests(cur realm, t *testing.T) {
	// 1. Seed a World + Draft Character + Draft Place on r/nym-loreweave001/loreweave (quorum = 1).
	setQuestCaller(qAlice)
	loreweave.CreateWorld(cross(cur), "aetheria", "Aetheria", "Floating isles.", 1, 66)
	heroID := loreweave.CreateEntity(cross(cur), "aetheria", lw.TypeCharacter, "Aria", "Sky ranger.", "ranger")
	placeID := loreweave.CreateEntity(cross(cur), "aetheria", lw.TypePlace, "Whispering Woods", "Ancient forest.", "forest")

	// 2. Non-Canon hero must be REJECTED by CreateQuest.
	assertQuestPanics(t, "hero entity must be Canon", func() {
		CreateQuest(cur, "Scout the Woods", "Patrol the perimeter.", heroID, placeID)
	})

	// 3. Vote hero into Canon on r/nym-loreweave001/loreweave; place is still Draft -> REJECTED!
	setQuestCaller(qBob)
	loreweave.VoteEntity(cross(cur), heroID, 1)
	if !loreweave.IsCanon(heroID) {
		t.Fatal("expected hero to be Canon")
	}

	assertQuestPanics(t, "place entity must be Canon", func() {
		CreateQuest(cur, "Scout the Woods", "Patrol the perimeter.", heroID, placeID)
	})

	// 4. Vote place into Canon -> CreateQuest now SUCCEEDS!
	setQuestCaller(qBob)
	loreweave.VoteEntity(cross(cur), placeID, 1)
	if !loreweave.IsCanon(placeID) {
		t.Fatal("expected place to be Canon")
	}

	setQuestCaller(qAlice)
	qID := CreateQuest(cur, "Defend the Whispering Woods", "Clear the shadow mist from the silver pines.", heroID, placeID)
	if qID != "qst_000001" {
		t.Fatalf("expected qst_000001, got %q", qID)
	}
	if QuestCount() != 1 {
		t.Fatalf("expected QuestCount=1, got %d", QuestCount())
	}

	// Verify Render("") shows active quest with clickable links to Loreweave Canon hero & place.
	board := Render("")
	if !strings.Contains(board, "Defend the Whispering Woods") ||
		!strings.Contains(board, loreweaveBase+":entity/"+heroID) ||
		!strings.Contains(board, loreweaveBase+":entity/"+placeID) {
		t.Fatalf("quest board missing expected links:\n%s", board)
	}

	// 5. Complete the quest and verify state + detail page.
	setQuestCaller(qBob)
	CompleteQuest(cur, qID, "Aria dispelled the shadow mist at dawn.")

	q, ok := GetQuest(qID)
	if !ok || !q.Completed || q.CompletedBy != qBob {
		t.Fatalf("expected completed quest by Bob, got %+v", q)
	}

	detail := Render("quest/" + qID)
	if !strings.Contains(detail, "[COMPLETED]") || !strings.Contains(detail, "Aria dispelled the shadow mist") {
		t.Fatalf("quest detail page unexpected:\n%s", detail)
	}

	// 6. Query parameters on quest detail route must not cause 404.
	detailWithQuery := Render("quest/" + qID + "?ref=gnoweb")
	if !strings.Contains(detailWithQuery, "Defend the Whispering Woods") {
		t.Fatalf("quest detail with query param failed:\n%s", detailWithQuery)
	}

	// 7. HTML/script tags in quest description & outcome must be neutralized.
	setQuestCaller(qAlice)
	xssQ := CreateQuest(cur, "Guard <script>x</script>", "Brief <script>alert(1)</script>", heroID, placeID)
	CompleteQuest(cur, xssQ, "Done <img src=x>")
	xssDetail := Render("quest/" + xssQ)
	if strings.Contains(xssDetail, "<script>") || strings.Contains(xssDetail, "<img ") {
		t.Fatalf("unescaped HTML tag leaked in quest detail:\n%s", xssDetail)
	}
}
