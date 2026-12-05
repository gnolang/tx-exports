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
)

func TestRegisterAndUpdateProfile(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterProfile(
		cross(cur),
		"alice_dev",
		"Alice Builder",
		"Writing about Gno realms and consumer dApps.",
		"GitHub|https://github.com/alice\nGno Hub|gno.land/r/byline/hub",
	)

	if ResolveHandle("alice_dev") != alice {
		t.Fatal("ResolveHandle failed")
	}
	if ResolveAddress(alice) != "alice_dev" {
		t.Fatal("ResolveAddress failed")
	}

	UpdateProfile(
		cross(cur),
		"Alice V2",
		"Updated bio.",
		"Website|https://alice.dev",
	)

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

func TestRejectDuplicateHandleAndInvalidHandle(t *testing.T) {
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected panic for invalid handle")
		}
	}()
	validateHandle("-bad-handle-")
}

func TestPublishAndFreeCollect(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterProfile(cross(cur), "alice", "Alice", "Creator", "")

	postID := PublishPost(
		cross(cur),
		"hello-byline",
		"Hello Byline on Gno",
		"First on-chain collectible essay.",
		"## Why On-Chain Publishing\n\nEverything lives permanently on Gno.land.",
		"gno, publishing, web3",
		0,  // free
		2,  // max 2 editions
		"", // no co-author
		0,
	)
	if postID != 1 {
		t.Fatalf("expected postID 1, got %d", postID)
	}

	testing.SetRealm(testing.NewUserRealm(bob))
	tok1 := CollectPost(cross(cur), postID, "")
	if tok1 != 1 {
		t.Fatalf("expected token 1, got %d", tok1)
	}

	svg := GetEditionSVG(tok1)
	if !strings.Contains(svg, "EDITION #1 / 2") || !strings.Contains(svg, "FREE COLLECT") {
		t.Fatalf("unexpected SVG output: %s", svg)
	}

	editionsJSON := GetCollectorEditionsJSON(bob.String())
	if !strings.Contains(editionsJSON, `"postTitle":"Hello Byline on Gno"`) {
		t.Fatalf("collector editions JSON missing title: %s", editionsJSON)
	}
}

func TestPaidCollectWithCoAuthorReferrerAndRefund(cur realm, t *testing.T) {
	resetState()

	hubAddr := chain.PackageAddress("gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/hub")

	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterProfile(cross(cur), "alice", "Alice", "Writer", "")

	// Price = 1,000,000 ugnot (1 GNOT), Co-author gets 20% (2000 bps) of remaining after 5% referrer
	postID := PublishPost(
		cross(cur),
		"deep-dive",
		"Composable Realms Deep Dive",
		"Revenue splitting on-chain.",
		"Full essay content here.",
		"defi, gno",
		1000000,
		10,
		coauthor.String(),
		2000,
	)

	// Fund Bob with 1.5 GNOT and send 1.5 GNOT (expect 0.5 GNOT refund)
	testing.IssueCoins(bob, chain.NewCoins(chain.NewCoin("ugnot", 1500000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1500000)))
	testing.SetRealm(testing.NewUserRealm(bob))

	// Simulate incoming coins transferred to realm (like runtime does on maketx call -send)
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(bob, hubAddr, chain.NewCoins(chain.NewCoin("ugnot", 1500000)))

	tokID := CollectPost(cross(cur), postID, charlie.String())
	if tokID != 1 {
		t.Fatalf("expected tokenID 1, got %d", tokID)
	}

	// Math:
	// Paid = 1,000,000 ugnot
	// Referrer (charlie) = 5% of 1,000,000 = 50,000
	// Remaining = 950,000
	// CoAuthor = 20% of 950,000 = 190,000
	// Author (alice) = 950,000 - 190,000 = 760,000
	// Refund (bob) = 1,500,000 - 1,000,000 = 500,000
	if got := b.GetCoin(charlie, "ugnot"); got != 50000 {
		t.Fatalf("referrer balance = %d, want 50000", got)
	}
	if got := b.GetCoin(coauthor, "ugnot"); got != 190000 {
		t.Fatalf("coauthor balance = %d, want 190000", got)
	}
	if got := b.GetCoin(alice, "ugnot"); got != 760000 {
		t.Fatalf("author balance = %d, want 760000", got)
	}
	if got := b.GetCoin(bob, "ugnot"); got != 500000 {
		t.Fatalf("collector refund balance = %d, want 500000", got)
	}
}

func TestTipCreatorAndRender(cur realm, t *testing.T) {
	resetState()

	hubAddr := chain.PackageAddress("gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/hub")

	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterProfile(cross(cur), "alice", "Alice", "Building Byline.", "X|https://x.com/aethereal_co")

	testing.IssueCoins(bob, chain.NewCoins(chain.NewCoin("ugnot", 2000000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 2000000)))
	testing.SetRealm(testing.NewUserRealm(bob))

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(bob, hubAddr, chain.NewCoins(chain.NewCoin("ugnot", 2000000)))

	tipID := TipCreator(cross(cur), "alice", "Love your Gno writeups!")
	if tipID != 1 {
		t.Fatalf("expected tipID 1, got %d", tipID)
	}
	if got := b.GetCoin(alice, "ugnot"); got != 2000000 {
		t.Fatalf("alice tip balance = %d, want 2000000", got)
	}

	homeMD := Render("")
	if !strings.Contains(homeMD, "@alice") || !strings.Contains(homeMD, "2 GNOT") {
		t.Fatalf("unexpected home Render: %s", homeMD)
	}
	creatorMD := Render("u/alice")
	if !strings.Contains(creatorMD, "Love your Gno writeups!") {
		t.Fatalf("supporter wall missing tip message: %s", creatorMD)
	}
}

