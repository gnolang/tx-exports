package hub

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

var (
	aliceAddr = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	bobAddr   = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	carolAddr = chain.PackageAddress("gno.land/r/test/carol_v3")
	daveAddr  = chain.PackageAddress("gno.land/r/test/dave_v3")
	erinAddr  = chain.PackageAddress("gno.land/r/test/erin_v3")
)

func v3HubAddr() address {
	return chain.PackageAddress("gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/hub")
}

func TestRegisterAndUpdateProfile(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	RegisterProfile(cross(cur), "clara", "Clara Vance", "Independent researcher.", "Site|https://byline.press;Gno|gno.land/r/demo/test")

	if ResolveHandle("clara") != aliceAddr {
		t.Fatalf("ResolveHandle failed")
	}
	if ResolveAddress(aliceAddr) != "clara" {
		t.Fatalf("ResolveAddress failed")
	}

	UpdateProfile(cross(cur), "Clara V.", "Updated bio", "X|https://x.com/clara")
	js := GetProfileJSON("clara")
	if !strings.Contains(js, "Clara V.") || !strings.Contains(js, "https://x.com/clara") {
		t.Fatalf("profile update not reflected: %s", js)
	}
}

func TestValidationRejectsUnsafeLinks(t *testing.T) {
	defer func() {
		if r := recover(); r == nil {
			t.Fatalf("expected panic on javascript: URL")
		}
	}()
	parseLinks("Bad|javascript:alert(1)")
}

func TestPublishAutoDetectsCitationsAndPaysRoyaltiesZeroDust(cur realm, t *testing.T) {
	resetState()
	hubAddr := v3HubAddr()

	// Alice publishes original essay #1
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	RegisterProfile(cross(cur), "clara", "Clara Vance", "Bio", "")
	p1 := PublishPost(cross(cur), "permanent-essays", "Permanent Essays", "Summary 1", "Original essay body.", "writing", 1000000, 50, "", 0)

	// Bob publishes essay #2
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	RegisterProfile(cross(cur), "marcus", "Marcus Chen", "Bio", "")
	p2 := PublishPost(cross(cur), "storage-notes", "Storage Notes", "Summary 2", "Second source body.", "design", 1000000, 50, "", 0)

	// Carol publishes essay #3 citing #1 (inline [[cite:1]]) and #2 (byline://post/2), with Erin as 20% co-author
	testing.SetRealm(testing.NewUserRealm(carolAddr))
	RegisterProfile(cross(cur), "elena", "Elena Rostova", "Bio", "")
	p3 := PublishPost(
		cross(cur),
		"composable-knowledge",
		"Composable Knowledge",
		"Builds on two sources.",
		"Drawing directly on [[cite:1]] and byline://post/2, we show how citation royalties work.",
		"protocol,writing",
		1000003, // Awkward prime price to verify 0-dust conservation
		10,
		erinAddr.String(),
		2000,
	)

	post3, _ := getPost(p3)
	if len(post3.CitedPostIDs) != 2 || post3.CitedPostIDs[0] != p1 || post3.CitedPostIDs[1] != p2 {
		t.Fatalf("expected citations [1, 2], got %v", post3.CitedPostIDs)
	}
	post1, _ := getPost(p1)
	if len(post1.CitedByPostIDs) != 1 || post1.CitedByPostIDs[0] != p3 {
		t.Fatalf("backlink CitedByPostIDs not recorded on post #1")
	}

	// Dave collects post #3, attaching 2,000,000 ugnot (excess refunded)
	testing.IssueCoins(daveAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 2000000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, 2000000)))
	testing.SetRealm(testing.NewUserRealm(daveAddr))
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	aliceBefore := b.GetCoin(aliceAddr, DefaultDenom)
	bobBefore := b.GetCoin(bobAddr, DefaultDenom)
	carolBefore := b.GetCoin(carolAddr, DefaultDenom)
	erinBefore := b.GetCoin(erinAddr, DefaultDenom)
	daveBefore := b.GetCoin(daveAddr, DefaultDenom)
	b.SendCoins(daveAddr, hubAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 2000000)))

	tokenID := CollectPost(cross(cur), p3, "")
	if tokenID != 1 {
		t.Fatalf("expected tokenID=1, got %d", tokenID)
	}

	aliceGain := b.GetCoin(aliceAddr, DefaultDenom) - aliceBefore
	bobGain := b.GetCoin(bobAddr, DefaultDenom) - bobBefore
	carolGain := b.GetCoin(carolAddr, DefaultDenom) - carolBefore
	erinGain := b.GetCoin(erinAddr, DefaultDenom) - erinBefore
	daveSpent := daveBefore - b.GetCoin(daveAddr, DefaultDenom)
	realmLeft := b.GetCoin(hubAddr, DefaultDenom)

	if daveSpent != 1000003 {
		t.Fatalf("excess refund failed: dave spent %d want 1000003", daveSpent)
	}
	if realmLeft != 0 {
		t.Fatalf("zero-custody invariant violated: realm holds %d", realmLeft)
	}
	totalPaid := aliceGain + bobGain + carolGain + erinGain
	if totalPaid != 1000003 {
		t.Fatalf("zero-dust conservation violated: totalPaid=%d want 1000003", totalPaid)
	}
	if aliceGain != 50000 || bobGain != 50000 {
		t.Fatalf("unexpected citation royalties: alice=%d bob=%d", aliceGain, bobGain)
	}
	post1After, _ := getPost(p1)
	claraProf, _ := getProfile("clara")
	if post1After.CitationEarnedUgnot != 50000 || claraProf.TotalCitationsUgnot != 50000 {
		t.Fatalf("citation earnings accounting mismatch")
	}

	graphSVG := GetCitationGraphSVG(p3)
	if !strings.Contains(graphSVG, "@clara") || !strings.Contains(graphSVG, "@marcus") {
		t.Fatalf("citation graph SVG missing cited handles")
	}
}

func TestPublishWithExplicitCitationsAndReferrer(cur realm, t *testing.T) {
	resetState()
	hubAddr := v3HubAddr()

	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	RegisterProfile(cross(cur), "clara", "Clara", "Bio", "")
	PublishPost(cross(cur), "source-one", "Source One", "Sum", "Body", "tech", 0, 0, "", 0)

	testing.SetRealm(testing.NewUserRealm(bobAddr))
	RegisterProfile(cross(cur), "marcus", "Marcus", "Bio", "")
	p2 := PublishPostWithCitations(cross(cur), "derived", "Derived", "Sum", "Body", "tech", 1000000, 0, "", 0, "1", 1500)

	testing.IssueCoins(daveAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 1000000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, 1000000)))
	testing.SetRealm(testing.NewUserRealm(daveAddr))
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	aliceBefore := b.GetCoin(aliceAddr, DefaultDenom)
	bobBefore := b.GetCoin(bobAddr, DefaultDenom)
	erinBefore := b.GetCoin(erinAddr, DefaultDenom)
	b.SendCoins(daveAddr, hubAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 1000000)))

	CollectPost(cross(cur), p2, erinAddr.String())

	if b.GetCoin(aliceAddr, DefaultDenom)-aliceBefore != 150000 {
		t.Fatalf("expected alice citation 150000, got %d", b.GetCoin(aliceAddr, DefaultDenom)-aliceBefore)
	}
	if b.GetCoin(erinAddr, DefaultDenom)-erinBefore != 50000 {
		t.Fatalf("expected erin referrer 50000, got %d", b.GetCoin(erinAddr, DefaultDenom)-erinBefore)
	}
	if b.GetCoin(bobAddr, DefaultDenom)-bobBefore != 800000 {
		t.Fatalf("expected bob author 800000, got %d", b.GetCoin(bobAddr, DefaultDenom)-bobBefore)
	}
}

func TestGRC721TransferApproveAndOperator(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	RegisterProfile(cross(cur), "clara", "Clara", "Bio", "")
	p1 := PublishPost(cross(cur), "free-essay", "Free Essay", "Sum", "Body", "essay", 0, 5, "", 0)

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	tid := CollectPost(cross(cur), p1, "")

	if Name() != "Byline Editions" || Symbol() != "BYLINE" {
		t.Fatalf("unexpected GRC721 metadata")
	}
	if OwnerOf(tid) != bobAddr || BalanceOf(bobAddr) != 1 || !HasCollected(bobAddr, p1) {
		t.Fatalf("unexpected initial ownership")
	}
	if !strings.HasPrefix(TokenURI(tid), "data:application/json;base64,") {
		t.Fatalf("invalid TokenURI")
	}

	Approve(cross(cur), carolAddr, tid)
	if GetApproved(tid) != carolAddr {
		t.Fatalf("GetApproved mismatch")
	}
	testing.SetRealm(testing.NewUserRealm(carolAddr))
	TransferFrom(cross(cur), bobAddr, daveAddr, tid)

	if OwnerOf(tid) != daveAddr || BalanceOf(bobAddr) != 0 || BalanceOf(daveAddr) != 1 {
		t.Fatalf("ownership after TransferFrom mismatch")
	}
	if HasCollected(bobAddr, p1) || !HasCollected(daveAddr, p1) {
		t.Fatalf("HasCollected did not track transfer")
	}

	testing.SetRealm(testing.NewUserRealm(daveAddr))
	SetApprovalForAll(cross(cur), erinAddr, true)
	if !IsApprovedForAll(daveAddr, erinAddr) {
		t.Fatalf("IsApprovedForAll mismatch")
	}
	testing.SetRealm(testing.NewUserRealm(erinAddr))
	TransferFrom(cross(cur), daveAddr, aliceAddr, tid)
	if OwnerOf(tid) != aliceAddr {
		t.Fatalf("operator transfer failed")
	}
}

func TestRevisionHashChainAndVerifyEdition(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	RegisterProfile(cross(cur), "clara", "Clara", "Bio", "")
	p1 := PublishPost(cross(cur), "versioned", "Title V1", "Sum", "Body V1", "tech", 0, 0, "", 0)

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	tid := CollectPost(cross(cur), p1, "")

	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	v2 := UpdatePost(cross(cur), p1, "Title V2", "Sum", "Body V2 revised")
	if v2 != 2 {
		t.Fatalf("expected version 2, got %d", v2)
	}

	ver := VerifyEditionJSON(tid)
	if !strings.Contains(ver, `"valid":true`) || !strings.Contains(ver, `"mintedVersion":1`) || !strings.Contains(ver, `"latestVersion":2`) {
		t.Fatalf("VerifyEditionJSON unexpected: %s", ver)
	}
}

func TestEditionGatedNotes(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	RegisterProfile(cross(cur), "clara", "Clara", "Bio", "")
	p1 := PublishPost(cross(cur), "notes-test", "Notes Test", "Sum", "Body", "essay", 0, 0, "", 0)

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	CollectPost(cross(cur), p1, "")
	noteID := PostNote(cross(cur), p1, "Sharp framing on on-chain provenance.")
	if noteID != 1 {
		t.Fatalf("expected noteID=1, got %d", noteID)
	}
	if !strings.Contains(GetPostNotesJSON(p1), "Sharp framing") {
		t.Fatalf("note missing from JSON")
	}
}

func TestTipCreatorAndSupporterWall(cur realm, t *testing.T) {
	resetState()
	hubAddr := v3HubAddr()

	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	RegisterProfile(cross(cur), "clara", "Clara", "Bio", "")

	testing.IssueCoins(bobAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 500000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, 500000)))
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	aliceBefore := b.GetCoin(aliceAddr, DefaultDenom)
	b.SendCoins(bobAddr, hubAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 500000)))

	TipCreator(cross(cur), "clara", "Great essays!")

	if b.GetCoin(aliceAddr, DefaultDenom)-aliceBefore != 500000 {
		t.Fatalf("tip did not arrive directly in creator wallet")
	}
	if !IsSupporter(bobAddr, "clara") {
		t.Fatalf("IsSupporter should be true after tipping")
	}
	if !strings.Contains(GetCreatorTipsJSON("clara"), "Great essays!") {
		t.Fatalf("tip message missing")
	}
}

func TestRenderAllRoutesAndStatsJSON(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	RegisterProfile(cross(cur), "clara", "Clara Vance", "Bio", "Site|https://byline.press")
	p1 := PublishPost(cross(cur), "hello", "Hello Byline", "Sum", "Body text", "intro", 0, 0, "", 0)

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	tid := CollectPost(cross(cur), p1, "")

	if !strings.Contains(Render(""), "Byline v4") {
		t.Fatalf("home render broken")
	}
	if !strings.Contains(Render("@clara"), "Clara Vance") {
		t.Fatalf("creator render broken")
	}
	if !strings.Contains(Render("post/1"), "Hello Byline") {
		t.Fatalf("post render broken")
	}
	if !strings.Contains(Render("edition/1"), "Byline Edition #1") {
		t.Fatalf("edition render broken")
	}
	if !strings.Contains(GetStatsJSON(), `"editions":1`) || tid != 1 {
		t.Fatalf("stats JSON mismatch: %s", GetStatsJSON())
	}
}

func TestFreeCollectRefundsAccidentalPayment(cur realm, t *testing.T) {
	resetState()
	hubAddr := v3HubAddr()

	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	RegisterProfile(cross(cur), "clara", "Clara", "Bio", "")
	p1 := PublishPost(cross(cur), "free-refund", "Free Refund", "Sum", "Body", "free", 0, 0, "", 0)

	testing.IssueCoins(bobAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 500000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, 500000)))
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bobBefore := b.GetCoin(bobAddr, DefaultDenom)
	b.SendCoins(bobAddr, hubAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 500000)))

	CollectPost(cross(cur), p1, "")
	if b.GetCoin(bobAddr, DefaultDenom) != bobBefore {
		t.Fatalf("accidental payment on free edition was not refunded")
	}
	if b.GetCoin(hubAddr, DefaultDenom) != 0 {
		t.Fatalf("zero-custody violated on free collect")
	}
}

func TestParseTagsCapsAtFourAndDeduplicates(t *testing.T) {
	tags := parseTags("Gno, gno, Writing, Protocol, Design, ExtraTag")
	if len(tags) != 4 {
		t.Fatalf("expected 4 deduplicated tags, got %v", tags)
	}
}

func TestVerifyEditionMissingTokenReturnsValidFalse(t *testing.T) {
	resetState()
	res := VerifyEditionJSON(9999)
	if !strings.Contains(res, `"valid":false`) {
		t.Fatalf("expected valid:false for unknown token, got %s", res)
	}
}

func TestCrossRealmPostHelpers(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	RegisterProfile(cross(cur), "clara", "Clara", "Bio", "")
	p1 := PublishPost(cross(cur), "helper-check", "Helper Check", "Sum", "Body", "tech", 0, 0, "", 0)

	if !PostExists(p1) || PostExists(999) {
		t.Fatalf("PostExists mismatch")
	}
	if GetPostAuthor(p1) != aliceAddr || GetPostTitle(p1) != "Helper Check" || GetPostAuthorHandle(p1) != "clara" {
		t.Fatalf("cross-realm post helper mismatch")
	}
}

func TestSelfCitationExcludedFromRoyaltyPool(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	RegisterProfile(cross(cur), "clara", "Clara", "Bio", "")
	PublishPost(cross(cur), "first-work", "First Work", "Sum", "Body", "essay", 0, 0, "", 0)
	p2 := PublishPost(cross(cur), "self-cite", "Self Cite", "Sum", "Citing my own [[cite:1]] essay.", "essay", 1000000, 0, "", 0)

	p2Post, _ := getPost(p2)
	if len(p2Post.CitedPostIDs) != 0 || p2Post.CitationBps != 0 {
		t.Fatalf("self-citation should not allocate citation royalties: %+v", p2Post)
	}
}

func TestEditionSVGWellFormed(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	RegisterProfile(cross(cur), "clara", "Clara", "Bio", "")
	p1 := PublishPost(cross(cur), "svg-check", "SVG Check", "Sum", "Body", "art", 0, 10, "", 0)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	tid := CollectPost(cross(cur), p1, "")

	svg := GetEditionSVG(tid)
	if !strings.HasPrefix(svg, "<svg ") || !strings.Contains(svg, "NO. 001 / 010") {
		t.Fatalf("unexpected edition SVG output")
	}
}

func TestTwoHopTransitiveCitationRoyaltyDAG(cur realm, t *testing.T) {
	resetState()
	hubAddr := v3HubAddr()
	elenaAddr := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	collectorAddr := address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")

	// 1. @clara (aliceAddr) publishes Post #1
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	RegisterProfile(cross(cur), "clara", "Clara", "Origin", "")
	p1 := PublishPost(cross(cur), "root-thesis", "Root Thesis", "Sum", "Original research.", "essay", 0, 0, "", 0)

	// 2. @marcus (bobAddr) publishes Post #2 citing Post #1
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	RegisterProfile(cross(cur), "marcus", "Marcus", "Mid", "")
	p2 := PublishPost(cross(cur), "followup", "Followup", "Sum", "Building on [[cite:1]].", "essay", 0, 0, "", 0)
	if p2 != 2 || p1 != 1 {
		t.Fatalf("unexpected post IDs")
	}

	// 3. @elena (elenaAddr) publishes Post #3 citing Post #2 at prime price 2,000,003 ugnot (16% = 1600 bps)
	testing.SetRealm(testing.NewUserRealm(elenaAddr))
	RegisterProfile(cross(cur), "elena", "Elena", "Leaf", "")
	p3 := PublishPostWithCitations(cross(cur), "synthesis", "Synthesis", "Sum", "Extending [[cite:2]].", "essay", 2_000_003, 50, "", 0, "2", 1600)

	// 4. Collector buys Post #3 -> must atomically pay Elena (84%), Marcus Hop-1 (12%), AND Clara Hop-2 (4%) with 0 dust
	testing.IssueCoins(collectorAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 2_000_003)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, 2_000_003)))
	testing.SetRealm(testing.NewUserRealm(collectorAddr))
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(collectorAddr, hubAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 2_000_003)))

	elenaBefore := b.GetCoin(elenaAddr, DefaultDenom)
	marcusBefore := b.GetCoin(bobAddr, DefaultDenom)
	claraBefore := b.GetCoin(aliceAddr, DefaultDenom)

	CollectPost(cross(cur), p3, "")

	elenaGain := b.GetCoin(elenaAddr, DefaultDenom) - elenaBefore
	marcusGain := b.GetCoin(bobAddr, DefaultDenom) - marcusBefore
	claraGain := b.GetCoin(aliceAddr, DefaultDenom) - claraBefore

	if elenaGain+marcusGain+claraGain != 2_000_003 {
		t.Fatalf("2-hop conservation violated: %d + %d + %d != 2000003", elenaGain, marcusGain, claraGain)
	}
	if marcusGain <= 0 || claraGain <= 0 {
		t.Fatalf("2-hop transitive payout failed: marcus=%d clara=%d", marcusGain, claraGain)
	}
	if b.GetCoin(hubAddr, DefaultDenom) != 0 {
		t.Fatalf("hub retained non-zero custody")
	}
}

func TestAVLBurnEditionReclaimsStorageAndRevokesHasCollected(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	RegisterProfile(cross(cur), "clara", "Clara", "Bio", "")
	p1 := PublishPost(cross(cur), "burnable", "Burnable", "Sum", "Body", "art", 0, 10, "", 0)

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	tid := CollectPost(cross(cur), p1, "")

	if BalanceOf(bobAddr) != 1 || !HasCollected(bobAddr, p1) {
		t.Fatalf("expected BalanceOf=1 and HasCollected=true")
	}
	BurnEdition(cross(cur), tid)
	if BalanceOf(bobAddr) != 0 || HasCollected(bobAddr, p1) {
		t.Fatalf("expected BalanceOf=0 and HasCollected=false after BurnEdition")
	}
	if editionsTree.Size() != 0 {
		t.Fatalf("expected editionsTree empty after BurnEdition, got %d", editionsTree.Size())
	}
}

func TestStrictGRC721StringIDsAndJSONMetadataURI(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	RegisterProfile(cross(cur), "clara", "Clara", "Bio", "")
	p1 := PublishPost(cross(cur), "grc721", "Strict GRC721", "Sum", "Body", "art", 0, 10, "", 0)

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	tid := CollectPost(cross(cur), p1, "")
	if tid != 1 {
		t.Fatalf("expected tid 1")
	}
	if TokenOwnerOf("1") != bobAddr {
		t.Fatalf("TokenOwnerOf string mismatch")
	}
	if !strings.HasPrefix(TokenURIOf("1"), "data:application/json;base64,") {
		t.Fatalf("TokenURIOf must return standard base64 JSON metadata URI")
	}
	ApproveToken(cross(cur), carolAddr, "1")
	if TokenApproved("1") != carolAddr {
		t.Fatalf("TokenApproved string mismatch")
	}
	testing.SetRealm(testing.NewUserRealm(carolAddr))
	SafeTransferFrom(cross(cur), bobAddr, carolAddr, "1")
	if TokenOwnerOf("1") != carolAddr {
		t.Fatalf("SafeTransferFrom failed")
	}
}
