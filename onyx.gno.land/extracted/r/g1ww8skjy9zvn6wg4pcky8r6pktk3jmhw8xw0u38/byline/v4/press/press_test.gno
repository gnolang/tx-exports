package press

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/hub"
)

var (
	editorAddr  = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	writer1Addr = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	writer2Addr = chain.PackageAddress("gno.land/r/test/writer2_press")
	readerAddr  = chain.PackageAddress("gno.land/r/test/reader_press")
)

func pressRealmAddr() address {
	return chain.PackageAddress("gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/press")
}

func TestCrossRealmPublicationAndAtomicIssueSplit(cur realm, t *testing.T) {
	resetPress()
	pAddr := pressRealmAddr()

	testing.SetRealm(testing.NewUserRealm(editorAddr))
	if hub.ResolveAddress(editorAddr) == "" {
		hub.RegisterProfile(cross(cur), "press_ed", "Press Editor", "Curator", "")
	}
	testing.SetRealm(testing.NewUserRealm(writer1Addr))
	if hub.ResolveAddress(writer1Addr) == "" {
		hub.RegisterProfile(cross(cur), "writer_one", "Writer One", "Bio", "")
	}
	p1 := hub.PublishPost(cross(cur), "issue-a1", "Essay One", "Sum", "Body one", "essay", 0, 0, "", 0)

	testing.SetRealm(testing.NewUserRealm(writer2Addr))
	if hub.ResolveAddress(writer2Addr) == "" {
		hub.RegisterProfile(cross(cur), "writer_two", "Writer Two", "Bio", "")
	}
	p2 := hub.PublishPost(cross(cur), "issue-a2", "Essay Two", "Sum", "Body two", "essay", 0, 0, "", 0)

	testing.SetRealm(testing.NewUserRealm(editorAddr))
	CreatePublication(cross(cur), "gnoreview", "The Gno Review", "Curated quarterly essays.", 2000)
	csv := strconv.FormatUint(p1, 10) + "," + strconv.FormatUint(p2, 10)
	issueID := PublishIssue(cross(cur), "gnoreview", "Issue 01: Permanent Media", csv, 2000001)

	testing.IssueCoins(readerAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 3000000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, 3000000)))
	testing.SetRealm(testing.NewUserRealm(readerAddr))
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	edBefore := b.GetCoin(editorAddr, DefaultDenom)
	w1Before := b.GetCoin(writer1Addr, DefaultDenom)
	w2Before := b.GetCoin(writer2Addr, DefaultDenom)
	rBefore := b.GetCoin(readerAddr, DefaultDenom)
	b.SendCoins(readerAddr, pAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 3000000)))

	CollectIssue(cross(cur), issueID)

	edGain := b.GetCoin(editorAddr, DefaultDenom) - edBefore
	w1Gain := b.GetCoin(writer1Addr, DefaultDenom) - w1Before
	w2Gain := b.GetCoin(writer2Addr, DefaultDenom) - w2Before
	rSpent := rBefore - b.GetCoin(readerAddr, DefaultDenom)
	realmLeft := b.GetCoin(pAddr, DefaultDenom)

	if rSpent != 2000001 {
		t.Fatalf("excess refund failed: reader spent %d want 2000001", rSpent)
	}
	if realmLeft != 0 {
		t.Fatalf("zero-custody invariant violated: press realm holds %d", realmLeft)
	}
	if edGain+w1Gain+w2Gain != 2000001 {
		t.Fatalf("zero-dust conservation violated: %d + %d + %d != 2000001", edGain, w1Gain, w2Gain)
	}
	if edGain != 400000 {
		t.Fatalf("expected editor 20%% = 400000, got %d", edGain)
	}
	if !HasCollectedIssue(readerAddr, issueID) {
		t.Fatalf("HasCollectedIssue should be true")
	}
	if !strings.Contains(GetPublicationsJSON(), "The Gno Review") || !strings.Contains(GetIssuesJSON(), "Permanent Media") {
		t.Fatalf("JSON endpoints missing expected publication/issue")
	}
	if !strings.Contains(Render(""), "The Gno Review") {
		t.Fatalf("Render missing publication")
	}
}

func TestPressEscJSONHandlesSpecialChars(t *testing.T) {
	got := escJSON("Issue \"01\"\nBack\\slash\tTab")
	want := `Issue \"01\"\nBack\\slash\tTab`
	if got != want {
		t.Fatalf("got %q want %q", got, want)
	}
}

func TestHasCollectedIssueFalseByDefault(t *testing.T) {
	resetPress()
	if HasCollectedIssue(readerAddr, 42) {
		t.Fatalf("expected HasCollectedIssue=false for non-collector")
	}
}

func TestPressRenderEmptyState(t *testing.T) {
	resetPress()
	if !strings.Contains(Render(""), "No publications launched yet") {
		t.Fatalf("expected empty press state render")
	}
}
