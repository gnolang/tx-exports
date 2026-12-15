package croft

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/nym-croft001/feed/v0"
	"gno.land/r/nym-croft001/guestbook/v0"
	"gno.land/r/nym-croft001/poll/v0"
	"gno.land/r/nym-croft001/rsvp/v0"
	"gno.land/r/nym-croft001/tipjar/v0"
)

func TestQAFixesOwnerGuardsGoalCapDonateAndButtons(cur realm, t *testing.T) {
	owner := testutils.TestAddress("qa-owner")
	visitor := testutils.TestAddress("qa-visitor")

	// 1. Campaign auto-syncs goal cap on-chain: 100 GNOT on 50 GNOT goal must panic!
	testing.SetRealm(testing.NewUserRealm(owner))
	campHandle := QuickCreatePage(cross(cur), "campaign", "qa-camp", "QA Campaign", "woman-5", "")
	campOut := Render(campHandle)
	// Fund Privately must stack below Custom Amount (separated by blank line) and have uniform padded labels.
	if !strings.Contains(campOut, "⚡ Custom Amount") || !strings.Contains(campOut, "🕵️ Fund Privately") {
		t.Fatalf("expected stacked Custom Amount and Fund Privately buttons:\n%s", campOut)
	}
	if strings.Contains(campOut, `variant="outline" /> <gno-button`) {
		t.Fatalf("Fund Privately should stack below Custom Amount, not sit on the same line:\n%s", campOut)
	}

	testing.IssueCoins(visitor, chain.Coins{{Denom: "ugnot", Amount: 200_000_000}})
	testing.SetRealm(testing.NewUserRealm(visitor))
	testing.SetOriginCaller(visitor)
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100_000_000}})
	assertPanics(t, "overfund 100 GNOT on 50 GNOT campaign", func() {
		tipjar.TipPage(cross(cur), owner, campHandle, "too much")
	})
	assertPanics(t, "private overfund 100 GNOT on 50 GNOT campaign", func() {
		tipjar.TipPrivate(cross(cur), owner, campHandle, "too much privately")
	})

	// 2. Project page renders "### Donate" instead of "### Tip Jar",
	//    and Poll CreateForOwner prefills durationBlocks=0 and rejects visitors.
	testing.SetRealm(testing.NewUserRealm(owner))
	projHandle := QuickCreatePage(cross(cur), "project:technical", "qa-proj", "QA Project", "man-1", "")
	projOut := Render(projHandle)
	if !strings.Contains(projOut, "### Donate") {
		t.Fatalf("expected Project page tipjar heading to be '### Donate':\n%s", projOut)
	}
	if !strings.Contains(projOut, "func=CreateForOwner") || !strings.Contains(projOut, "durationBlocks=0") {
		t.Fatalf("expected poll CreateForOwner with durationBlocks=0 prefilled:\n%s", projOut)
	}
	if !strings.Contains(projOut, "func=PostForOwner") {
		t.Fatalf("expected timeline PostForOwner button:\n%s", projOut)
	}

	// Visitor cannot post to owner's timeline or create a poll on owner's project.
	testing.SetRealm(testing.NewUserRealm(visitor))
	assertPanics(t, "visitor PostForOwner", func() {
		feed.PostForOwner(cross(cur), owner, projHandle, "intruder post")
	})
	assertPanics(t, "visitor CreateForOwner", func() {
		poll.CreateForOwner(cross(cur), owner, projHandle, "Hijack?", "Yes ; No", 0)
	})

	// 3. Event page RSVP ConfigureForOwner prefills capacity=50 and rejects visitors.
	testing.SetRealm(testing.NewUserRealm(owner))
	evHandle := QuickCreatePage(cross(cur), "event", "qa-ev", "QA Event", "woman-3", "")
	evOut := Render(evHandle)
	if !strings.Contains(evOut, "0 / 50 seats") || !strings.Contains(evOut, "func=Join") {
		t.Fatalf("expected RSVP ConfigureForOwner with capacity=50 prefilled:\n%s", evOut)
	}
	testing.SetRealm(testing.NewUserRealm(visitor))
	assertPanics(t, "visitor ConfigureForOwner", func() {
		rsvp.ConfigureForOwner(cross(cur), owner, evHandle, "Hijack Event", 50)
	})
}

func TestQARound2ProfilesInCommentsTypeIconsAndTimestamps(cur realm, t *testing.T) {
	owner := testutils.TestAddress("qa2-owner")
	commenter := testutils.TestAddress("qa2-commenter")

	// 1. SetProfile must enforce non-empty display name.
	testing.SetRealm(testing.NewUserRealm(commenter))
	assertPanics(t, "empty displayName in SetProfile", func() {
		SetProfile(cross(cur), "   ", "mike")
	})

	// 2. Commenter sets ONLY display name + avatar ("mike") with ZERO portfolio/pages.
	SetProfile(cross(cur), "Young", "mike")
	if PageOf(commenter.String()) != "" {
		t.Fatalf("commenter should not need a page to have a profile")
	}

	// 3. Owner creates a Community page (no custom avatar -> enlarged community icon + Member updates)
	//    and a Portfolio page with guestbook.
	testing.SetRealm(testing.NewUserRealm(owner))
	commH := QuickCreatePage(cross(cur), "community", "guild2", "Guild Two", "", "")
	feed.SetCommunityMode(cross(cur), commH, true, false)
	feed.PostPage(cross(cur), commH, "Hello builders!")

	portH := QuickCreatePage(cross(cur), "portfolio", "port2", "Owner Portfolio", "jenny", "")

	// Commenter replies on community post & signs portfolio guestbook.
	testing.SetRealm(testing.NewUserRealm(commenter))
	feed.Reply(cross(cur), owner, commH, 1, "Love this!")
	guestbook.SignPage(cross(cur), owner, portH, "Great work!")

	commOut := Render(commH)
	for _, want := range []string{
		"# 🏛️ Guild Two",
		"### Member updates",
		"**@Young**",
		"assets/avatars/sm/man-1.png",
	} {
		if !strings.Contains(commOut, want) {
			t.Fatalf("expected %q in community render:\n%s", want, commOut)
		}
	}

	portOut := Render(portH)
	for _, want := range []string{
		"**Young**",
		"assets/avatars/sm/man-1.png",
		"UTC",
	} {
		if !strings.Contains(portOut, want) {
			t.Fatalf("expected %q in portfolio guestbook render:\n%s", want, portOut)
		}
	}
	if strings.Contains(portOut, "(block ") {
		t.Fatalf("guestbook must render UTC time, not block number:\n%s", portOut)
	}
}

func TestQARound3InlineIconsDonateWidgetBlankPageAndEditSlot(cur realm, t *testing.T) {
	owner := testutils.TestAddress("qa3-owner")
	donor := testutils.TestAddress("qa3-donor")

	// 1. QuickCreatePage must reject blank slug or blank title (0 gas wasted).
	testing.SetRealm(testing.NewUserRealm(owner))
	assertPanics(t, "blank slug in QuickCreatePage", func() {
		QuickCreatePage(cross(cur), "community", "", "My Title", "", "")
	})
	assertPanics(t, "blank title in QuickCreatePage", func() {
		QuickCreatePage(cross(cur), "portfolio", "myslug", "", "", "")
	})

	// 2. CreateBlankPage creates an empty page with 0 prefilled slots, and EditSlotFor edits slots in place.
	blankH := CreateBlankPage(cross(cur), "project", "custom-proj", "My Custom Project", "", "")
	AddSlotFor(cross(cur), blankH, "bio", "Initial bio")
	EditSlotFor(cross(cur), blankH, 0, "Edited to my taste!")
	AddSlotFor(cross(cur), blankH, "donate", "amounts=1,5")

	// Donor sets profile (no portfolio!) and donates 1 GNOT.
	testing.IssueCoins(chain.PackageAddress("gno.land/r/nym-croft001/tipjar/v0"), chain.Coins{{Denom: "ugnot", Amount: 1_000_000}})
	testing.SetRealm(testing.NewUserRealm(donor))
	SetProfile(cross(cur), "Young", "mike")
	testing.SetOriginCaller(donor)
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1_000_000}})
	tipjar.TipPage(cross(cur), owner, blankH, "Keep shipping!")

	out := Render(blankH)
	for _, want := range []string{
		"Edited to my taste!",
		"### Donate",
		`label="1 GNOT"`,
		`label="5 GNOT"`,
		`label="🕵️ Donate privately"`,
		"**Top donors:**",
		"**Recent donations:**",
		"**Young** donated **1 GNOT**",
		"assets/avatars/sm/man-1.png",
		"# 🚀 My Custom Project",
	} {
		if !strings.Contains(out, want) {
			t.Fatalf("expected %q in custom project render:\n%s", want, out)
		}
	}

	// Directory heading must not have compass emoji.
	if strings.Contains(Render("dir"), "🧭") {
		t.Fatalf("directory should not contain compass emoji")
	}

	// :edit page must expose EditSlotFor button.
	if !strings.Contains(Render("edit:"+blankH), studioURL+"?edit="+blankH) {
		t.Fatalf("expected EditSlotFor button on :edit page")
	}
}

func TestQARound4CommunityAutoEnableBlankPageTypesTipsAndPageTargeting(cur realm, t *testing.T) {
	owner := testutils.TestAddress("qa4-owner")
	testing.SetRealm(testing.NewUserRealm(owner))

	// 1. Creating a Community page from template MUST auto-enable community feed so PostAsMember works immediately.
	commH := QuickCreatePage(cross(cur), "community", "open-comm", "Open Comm", "", "")
	feed.PostAsMember(cross(cur), owner, commH, "First member update works right away!")
	if !strings.Contains(Render(commH), "First member update works right away!") {
		t.Fatalf("expected community PostAsMember update to render immediately")
	}

	// 2. CreateBlankPage must reject blank pageType (never silently default to community).
	assertPanics(t, "blank pageType in CreateBlankPage", func() {
		CreateBlankPage(cross(cur), "", "my-blank", "My Blank", "", "")
	})

	// 3. Blank portfolio renders helpful [!TIP] + direct Edit button, and :edit:<handle> prefills handle on AddSlotFor.
	blankPort := CreateBlankPage(cross(cur), "portfolio", "my-port", "My Portfolio", "mike", "")
	blankOut := Render(blankPort)
	if !strings.Contains(blankOut, "[!TIP]") || !strings.Contains(blankOut, studioURL+"?edit="+blankPort) {
		t.Fatalf("expected [!TIP] and direct edit button on blank page:\n%s", blankOut)
	}
	editOut := Render("edit:" + blankPort)
	if !strings.Contains(editOut, studioURL+"?edit="+blankPort) || !strings.Contains(editOut, "[!TIP]") {
		t.Fatalf("expected prefilled AddSlotFor buttons and [!TIP] on :edit page:\n%s", editOut)
	}

	// 4. Empty Poll and RSVP render [!TIP] guides.
	if !strings.Contains(Render(commH), "[!TIP]") {
		t.Fatalf("expected [!TIP] guide on unconfigured poll")
	}
}

func TestPublishCroftfileCreateUpdateAndPermissions(cur realm, t *testing.T) {
	owner := testutils.TestAddress("pub-owner")
	stranger := testutils.TestAddress("pub-stranger")
	testing.SetRealm(testing.NewUserRealm(owner))

	src1 := `title: Studio Launch Guild
type: community
tags: gno, studio
theme: moss
widget: hero | Studio Launch :: Built visually in Croft Studio :: Docs=https://docs.gno.land :: Live
widget: feed
widget: donate | amounts=1,5
`
	h := PublishCroftfile(cross(cur), "studio-guild", src1)
	if h != "studio-guild" {
		t.Fatalf("expected flat handle studio-guild, got %q", h)
	}
	feed.PostAsMember(cross(cur), owner, h, "Published from Croft Studio!")
	out := Render(h)
	if !strings.Contains(out, "Studio Launch Guild") || !strings.Contains(out, "Published from Croft Studio!") || !strings.Contains(out, "### Donate") {
		t.Fatalf("unexpected PublishCroftfile render:\n%s", out)
	}

	src2 := strings.Replace(src1, "Studio Launch Guild", "Studio Launch Guild v2", 1)
	h2 := PublishCroftfile(cross(cur), "studio-guild", src2)
	if h2 != h || !strings.Contains(Render(h), "Studio Launch Guild v2") {
		t.Fatalf("expected in-place update on same slug")
	}

	testing.SetRealm(testing.NewUserRealm(stranger))
	assertPanics(t, "stranger PublishCroftfile overwrite", func() {
		PublishCroftfile(cross(cur), h, src2)
	})
}
