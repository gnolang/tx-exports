package hub

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

var (
	alice    = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	bob      = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	charlie  = chain.PackageAddress("gno.land/r/test/charlie")
	coauthor = chain.PackageAddress("gno.land/r/test/coauthor")
	dave     = chain.PackageAddress("gno.land/r/test/dave")
)

func hubRealmAddr() address {
	return chain.PackageAddress("gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/hub")
}

func TestRegisterAndUpdateProfile(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterProfile(
		cross(cur),
		"alice_dev",
		"Alice Builder",
		"Writing about consumer dApps.",
		"GitHub|https://github.com/alice\nGno Hub|gno.land/r/byline/hub",
	)

	if ResolveHandle("alice_dev") != alice {
		t.Fatal("ResolveHandle failed")
	}
	if ResolveAddress(alice) != "alice_dev" {
		t.Fatal("ResolveAddress failed")
	}

	UpdateProfile(cross(cur), "Alice V2", "Updated bio.", "Website|https://alice.dev")

	jsonOut := GetCreatorJSON("alice_dev")
	if !strings.Contains(jsonOut, `"displayName":"Alice V2"`) {
		t.Fatalf("expected updated displayName in JSON: %s", jsonOut)
	}
	if !strings.Contains(jsonOut, `"url":"https://alice.dev"`) {
		t.Fatalf("expected updated link in JSON: %s", jsonOut)
	}
}

func TestRejectUnsafeLinkURL(t *testing.T) {
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected panic for javascript: URL")
		}
	}()
	parseLinks("Bad|javascript:alert(1)")
}

func TestRejectInvalidHandle(t *testing.T) {
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected panic for invalid handle")
		}
	}()
	validateHandle("-bad-handle-")
}

func TestRejectReservedHandle(t *testing.T) {
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected panic for reserved handle")
		}
	}()
	validateHandle("studio")
}

func TestRejectInvalidSlug(t *testing.T) {
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected panic for invalid slug")
		}
	}()
	validateSlug("bad slug with spaces!")
}

func TestPublishAndFreeCollect(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterProfile(cross(cur), "alice", "Alice", "Creator", "")

	postID := PublishPost(
		cross(cur),
		"hello-byline",
		"Hello Byline",
		"First collectible essay.",
		"## Why Permanent Publishing\n\nEverything lives on-chain.",
		"publishing, design",
		0, 2, "", 0,
	)
	if postID != 1 || GetPostCount() != 1 {
		t.Fatalf("expected postID 1, got %d", postID)
	}

	testing.SetRealm(testing.NewUserRealm(bob))
	tok1 := CollectPost(cross(cur), postID, "")
	if tok1 != 1 || GetEditionCount() != 1 {
		t.Fatalf("expected token 1, got %d", tok1)
	}
	if !HasCollected(bob, postID) {
		t.Fatal("HasCollected should be true for collector")
	}
	if HasCollected(charlie, postID) {
		t.Fatal("HasCollected should be false for non-collector")
	}

	svg := GetEditionSVG(tok1)
	if !strings.Contains(svg, "NO. 001 / 002") || !strings.Contains(svg, "FREE") {
		t.Fatalf("unexpected SVG output: %s", svg)
	}

	uri := TokenURI(tok1)
	if !strings.HasPrefix(uri, "data:image/svg+xml;base64,") {
		t.Fatalf("expected base64 SVG TokenURI, got %s", uri)
	}
}

func TestGRC721TransferAndApprovals(cur realm, t *testing.T) {
	resetState()

	if Name() != "Byline Editions" || Symbol() != "BYLINE" {
		t.Fatalf("unexpected GRC721 metadata: %s / %s", Name(), Symbol())
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterProfile(cross(cur), "alice", "Alice", "Writer", "")
	postID := PublishPost(cross(cur), "transfer-test", "Transferable Edition", "Summary", "Body", "nft", 0, 5, "", 0)

	testing.SetRealm(testing.NewUserRealm(bob))
	tokID := CollectPost(cross(cur), postID, "")
	if OwnerOf(tokID) != bob || BalanceOf(bob) != 1 {
		t.Fatal("initial GRC721 ownership mismatch")
	}

	// Bob approves Charlie to transfer tokID to Dave
	Approve(cross(cur), charlie, tokID)
	if GetApproved(tokID) != charlie {
		t.Fatal("GetApproved mismatch")
	}

	testing.SetRealm(testing.NewUserRealm(charlie))
	TransferFrom(cross(cur), bob, dave, tokID)

	if OwnerOf(tokID) != dave {
		t.Fatalf("expected owner Dave, got %s", OwnerOf(tokID))
	}
	if BalanceOf(bob) != 0 || BalanceOf(dave) != 1 {
		t.Fatalf("balances after transfer: bob=%d dave=%d", BalanceOf(bob), BalanceOf(dave))
	}
	if GetApproved(tokID) != "" {
		t.Fatal("approval should clear after transfer")
	}
	// Gate ownership follows GRC721 transfer
	if HasCollected(bob, postID) {
		t.Fatal("bob should no longer pass HasCollected after transfer")
	}
	if !HasCollected(dave, postID) {
		t.Fatal("dave should pass HasCollected after receiving edition")
	}
}

func TestGRC721OperatorApprovalForAll(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterProfile(cross(cur), "alice", "Alice", "Writer", "")
	postID := PublishPost(cross(cur), "op-test", "Operator Test", "Summary", "Body", "nft", 0, 5, "", 0)

	testing.SetRealm(testing.NewUserRealm(bob))
	tokID := CollectPost(cross(cur), postID, "")
	SetApprovalForAll(cross(cur), charlie, true)
	if !IsApprovedForAll(bob, charlie) {
		t.Fatal("expected IsApprovedForAll true")
	}

	testing.SetRealm(testing.NewUserRealm(charlie))
	TransferFrom(cross(cur), bob, dave, tokID)
	if OwnerOf(tokID) != dave {
		t.Fatal("operator transfer failed")
	}
}

func TestSHA256ProvenanceAndRevisions(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterProfile(cross(cur), "alice", "Alice", "Writer", "")
	postID := PublishPost(cross(cur), "rev-essay", "Version 1 Title", "Summary 1", "Body v1", "notes", 0, 10, "", 0)

	// Bob collects v1
	testing.SetRealm(testing.NewUserRealm(bob))
	tokV1 := CollectPost(cross(cur), postID, "")

	// Alice publishes v2 revision
	testing.SetRealm(testing.NewUserRealm(alice))
	ver := UpdatePost(cross(cur), postID, "Version 2 Title", "Summary 2", "Body v2 updated", "notes,v2")
	if ver != 2 {
		t.Fatalf("expected version 2, got %d", ver)
	}

	// Verify v1 edition provenance still matches revision 1 hash even after v2 update
	proof := VerifyEditionJSON(tokV1)
	if !strings.Contains(proof, `"valid":true`) || !strings.Contains(proof, `"mintedVersion":1`) || !strings.Contains(proof, `"currentVersion":2`) {
		t.Fatalf("unexpected provenance proof: %s", proof)
	}
}

func TestPaidCollectSplitsRefundAndZeroCustodyInvariant(cur realm, t *testing.T) {
	resetState()
	hubAddr := hubRealmAddr()

	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterProfile(cross(cur), "alice", "Alice", "Writer", "")

	// Price = 1,000,000 ugnot (1 GNOT), Co-author gets 20% (2000 bps) of remaining after 5% referrer
	postID := PublishPost(
		cross(cur),
		"deep-dive",
		"Composable Realms Deep Dive",
		"Revenue splitting.",
		"Full essay content.",
		"economics",
		1000000, 10, coauthor.String(), 2000,
	)

	// Fund Bob with 1.5 GNOT and send 1.5 GNOT (expect 0.5 GNOT refund)
	testing.IssueCoins(bob, chain.NewCoins(chain.NewCoin("ugnot", 1500000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1500000)))
	testing.SetRealm(testing.NewUserRealm(bob))

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(bob, hubAddr, chain.NewCoins(chain.NewCoin("ugnot", 1500000)))

	tokID := CollectPost(cross(cur), postID, charlie.String())
	if tokID != 1 {
		t.Fatalf("expected tokenID 1, got %d", tokID)
	}

	refGot := b.GetCoin(charlie, "ugnot")
	coGot := b.GetCoin(coauthor, "ugnot")
	authorGot := b.GetCoin(alice, "ugnot")
	refundGot := b.GetCoin(bob, "ugnot")
	realmLeft := b.GetCoin(hubAddr, "ugnot")

	if refGot != 50000 || coGot != 190000 || authorGot != 760000 || refundGot != 500000 {
		t.Fatalf("split mismatch: ref=%d co=%d author=%d refund=%d", refGot, coGot, authorGot, refundGot)
	}
	if refGot+coGot+authorGot != 1000000 {
		t.Fatal("exact split conservation invariant broken")
	}
	if realmLeft != 0 {
		t.Fatalf("zero-custody invariant violated: realm holds %d ugnot", realmLeft)
	}
}

func TestSelfReferralIgnored(cur realm, t *testing.T) {
	resetState()
	hubAddr := hubRealmAddr()

	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterProfile(cross(cur), "alice", "Alice", "Writer", "")
	postID := PublishPost(cross(cur), "self-ref", "Self Ref", "Sum", "Body", "test", 1000000, 10, "", 0)

	testing.IssueCoins(bob, chain.NewCoins(chain.NewCoin("ugnot", 1000000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1000000)))
	testing.SetRealm(testing.NewUserRealm(bob))

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	beforeAlice := b.GetCoin(alice, "ugnot")
	b.SendCoins(bob, hubAddr, chain.NewCoins(chain.NewCoin("ugnot", 1000000)))

	// Bob passes his own address as referrer -> must be ignored, 100% goes to Alice
	CollectPost(cross(cur), postID, bob.String())
	if b.GetCoin(alice, "ugnot")-beforeAlice != 1000000 {
		t.Fatal("self-referral should be ignored so author receives 100%")
	}
}

func TestTipCreatorIsSupporterAndRender(cur realm, t *testing.T) {
	resetState()
	hubAddr := hubRealmAddr()

	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterProfile(cross(cur), "alice", "Alice", "Building Byline.", "X|https://x.com/aethereal_co")
	postID := PublishPost(cross(cur), "render-test", "Render Essay", "Sum", "Body text", "tag", 0, 5, "", 0)

	testing.IssueCoins(bob, chain.NewCoins(chain.NewCoin("ugnot", 2000000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 2000000)))
	testing.SetRealm(testing.NewUserRealm(bob))

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	beforeAlice := b.GetCoin(alice, "ugnot")
	b.SendCoins(bob, hubAddr, chain.NewCoins(chain.NewCoin("ugnot", 2000000)))

	tipID := TipCreator(cross(cur), "alice", "Great essays!")
	if tipID != 1 {
		t.Fatalf("expected tipID 1, got %d", tipID)
	}
	if b.GetCoin(alice, "ugnot")-beforeAlice != 2000000 {
		t.Fatal("alice did not receive full 2 GNOT tip")
	}
	if !IsSupporter(bob, "alice") || IsSupporter(charlie, "alice") {
		t.Fatal("IsSupporter mismatch")
	}
	if b.GetCoin(hubAddr, "ugnot") != 0 {
		t.Fatal("zero-custody invariant violated on TipCreator")
	}

	tokID := CollectPost(cross(cur), postID, "")

	if !strings.Contains(Render(""), "@alice") {
		t.Fatal("Render home missing @alice")
	}
	if !strings.Contains(Render("u/alice"), "Great essays!") {
		t.Fatal("Render creator missing tip message")
	}
	if !strings.Contains(Render("p/1"), "Render Essay") {
		t.Fatal("Render post missing title")
	}
	if !strings.Contains(Render("c/1"), "Collectible Edition #1") || tokID != 1 {
		t.Fatal("Render edition missing header")
	}
	if !strings.Contains(Render("unknown/route"), "Route not found") {
		t.Fatal("Render unknown route fallback failed")
	}
}

func TestPaginationAndStatsJSON(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterProfile(cross(cur), "alice", "Alice", "Bio", "")
	PublishPost(cross(cur), "p1", "Post 1", "S1", "B1", "t1", 0, 0, "", 0)
	PublishPost(cross(cur), "p2", "Post 2", "S2", "B2", "t2", 0, 0, "", 0)

	list := ListPostsJSON(0, 1)
	if !strings.Contains(list, `"title":"Post 2"`) || strings.Contains(list, `"title":"Post 1"`) {
		t.Fatalf("pagination limit=1 failed: %s", list)
	}
	stats := GetStatsJSON()
	if !strings.Contains(stats, `"creators":1`) || !strings.Contains(stats, `"posts":2`) {
		t.Fatalf("unexpected stats JSON: %s", stats)
	}
	creatorsList := ListCreatorsJSON(0, 10)
	if !strings.Contains(creatorsList, `"handle":"alice"`) {
		t.Fatalf("unexpected ListCreatorsJSON: %s", creatorsList)
	}
}


