package bounties

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/hub"
)

var (
	sponsorAddr = chain.PackageAddress("gno.land/r/test/bounty_sponsor")
	rootAuthor  = address("g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38")
	writerAddr  = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
)

func bountyRealmAddr() address {
	return chain.PackageAddress("gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/bounties")
}

func TestBountyEscrowSubmitAward2HopAndAntiRugpullCancel(cur realm, t *testing.T) {
	resetBounties()
	bAddr := bountyRealmAddr()

	// Publish root post (#1) + citing post (#2, 10% cite) in hub
	testing.SetRealm(testing.NewUserRealm(rootAuthor))
	if hub.ResolveAddress(rootAuthor) == "" {
		hub.RegisterProfile(cross(cur), "clara_bnt", "Clara", "Root", "")
	}
	hub.PublishPost(cross(cur), "root-post-bnt", "Root Post", "Base", "Base body", "", 0, 0, "", 0)

	testing.SetRealm(testing.NewUserRealm(writerAddr))
	if hub.ResolveAddress(writerAddr) == "" {
		hub.RegisterProfile(cross(cur), "marcus_bnt", "Marcus", "Researcher", "")
	}
	p2 := hub.PublishPostWithCitations(cross(cur), "deep-dive-bnt", "Deep Dive", "Analysis", "Cites [[cite:1]]", "", 0, 0, "", 0, "1", 1000)

	// 1. Create & Cancel empty bounty (allowed when 0 submissions)
	testing.IssueCoins(sponsorAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 5_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, 1_000_000)))
	testing.SetRealm(testing.NewUserRealm(sponsorAddr))
	bSend := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bSend.SendCoins(sponsorAddr, bAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 1_000_000)))
	b0 := CreateBounty(cross(cur), "Temp Bounty", "Testing cancel refund", "gno")

	b := banker.NewReadonlyBanker()
	beforeCancel := b.GetCoin(sponsorAddr, DefaultDenom)
	CancelBounty(cross(cur), b0)
	if b.GetCoin(sponsorAddr, DefaultDenom)-beforeCancel != 1_000_000 {
		t.Fatalf("cancel did not refund 1,000,000 ugnot")
	}

	// 2. Create real bounty (2,000,000 ugnot), submit p2, verify anti-rugpull blocks cancel, then award
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, 2_000_000)))
	bSend.SendCoins(sponsorAddr, bAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 2_000_000)))
	b1 := CreateBounty(cross(cur), "GnoVM Gas Study", "Analyze AVL gas scaling", "gnovm,avl")

	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(writerAddr))
	SubmitArticle(cross(cur), b1, p2)

	testing.SetRealm(testing.NewUserRealm(sponsorAddr))
	if r := revive(func() { CancelBounty(cross(cur), b1) }); r == nil {
		t.Fatalf("expected CancelBounty to panic once an article is submitted")
	}

	writerBefore := b.GetCoin(writerAddr, DefaultDenom)
	rootBefore := b.GetCoin(rootAuthor, DefaultDenom)
	AwardBounty(cross(cur), b1, p2)

	if b.GetCoin(writerAddr, DefaultDenom)-writerBefore != 1_800_000 {
		t.Fatalf("expected writer +1,800,000, got %d", b.GetCoin(writerAddr, DefaultDenom)-writerBefore)
	}
	if b.GetCoin(rootAuthor, DefaultDenom)-rootBefore != 200_000 {
		t.Fatalf("expected cited rootAuthor +200,000, got %d", b.GetCoin(rootAuthor, DefaultDenom)-rootBefore)
	}
	if !strings.Contains(GetBountiesJSON(), `"status":"awarded"`) || !strings.Contains(Render(""), "Research Bounties") {
		t.Fatalf("bounties JSON/render mismatch")
	}
}
