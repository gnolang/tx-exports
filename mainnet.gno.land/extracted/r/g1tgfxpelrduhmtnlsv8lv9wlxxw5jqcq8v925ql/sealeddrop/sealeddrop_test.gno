package sealeddrop

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/g1tgfxpelrduhmtnlsv8lv9wlxxw5jqcq8v925ql/dropkit"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	pkgAddr    = chain.PackageAddress("gno.land/r/g1tgfxpelrduhmtnlsv8lv9wlxxw5jqcq8v925ql/sealeddrop")
	journalist = testutils.TestAddress("journalist")
	editor2    = testutils.TestAddress("editor2")
	source     = testutils.TestAddress("source-throwaway")
	payout     = testutils.TestAddress("source-payout")
	thief      = testutils.TestAddress("thief")
	pubA       = "9w2ePn3jH8m0Yq0pQ1X3Yb7n2kJr3vH3k0Ksv5mQ0E4="
	pubB       = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
	secret     = "4f2a9c1e0b7d6a5f4e3d2c1b0a998877665544332211ffeeddccbbaa00112233"
	cipherHash = dropkit.HashHex("ciphertext-bytes")
	link       = "ipfs://bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi"
)

func reset() {
	desks = avl.Tree{}
	deskOfOwner = avl.Tree{}
	drops = avl.Tree{}
	bounties = avl.Tree{}
	byPrint = avl.Tree{}
	dropCount, bountyCount = 0, 0
	escrowed, paidOut = 0, 0
}

func TestRegisterDesk(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(journalist))
	RegisterDesk(cross(cur), "lagos-desk", pubA, "Investigations desk, Lagos")
	uassert.Equal(t, pubA, GetDeskKey("lagos-desk"))

	testing.SetRealm(testing.NewUserRealm(editor2))
	uassert.AbortsWithMessage(t, cur, "handle already taken", func() { RegisterDesk(cross(cur), "lagos-desk", pubB, "") })
	uassert.AbortsWithMessage(t, cur, "invalid handle: use 3-24 chars a-z 0-9 - _, starting with a letter", func() { RegisterDesk(cross(cur), "No", pubB, "") })
	uassert.AbortsWithMessage(t, cur, "invalid pubkey: expected base64 of a 32-byte X25519 key", func() { RegisterDesk(cross(cur), "abuja", "nope", "") })
	uassert.AbortsWithMessage(t, cur, "bio too long", func() { RegisterDesk(cross(cur), "abuja", pubB, strings.Repeat("x", 300)) })
	testing.SetRealm(testing.NewUserRealm(editor2))
	RegisterDesk(cross(cur), "abuja", pubB, "")

	testing.SetRealm(testing.NewUserRealm(journalist))
	uassert.AbortsWithMessage(t, cur, "this address already owns a desk", func() { RegisterDesk(cross(cur), "second", pubB, "") })

	RotateDeskKey(cross(cur), pubB)
	uassert.Equal(t, pubB, GetDeskKey("lagos-desk"))
	UpdateDeskBio(cross(cur), "new bio")
	testing.SetRealm(testing.NewUserRealm(thief))
	uassert.AbortsWithMessage(t, cur, "you do not own a desk; call RegisterDesk first", func() { RotateDeskKey(cross(cur), pubA) })
}

func TestSubmitAndReview(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(journalist))
	RegisterDesk(cross(cur), "lagos-desk", pubA, "Investigations desk, Lagos")

	testing.SetRealm(testing.NewUserRealm(source))
	commit := dropkit.Commitment(secret, payout)
	uassert.AbortsWithMessage(t, cur, "unknown desk", func() { SubmitDrop(cross(cur), "nope", "t", cipherHash, link, commit, 0) })
	uassert.AbortsWithMessage(t, cur, "contentHash must be 64 lowercase hex chars (sha256 of the encrypted file)", func() { SubmitDrop(cross(cur), "lagos-desk", "t", "abc", link, commit, 0) })
	uassert.AbortsWithMessage(t, cur, "link must be ipfs://, ar:// or https:// with no spaces", func() { SubmitDrop(cross(cur), "lagos-desk", "t", cipherHash, "http://x", commit, 0) })
	uassert.AbortsWithMessage(t, cur, "commitment must be 64 lowercase hex chars", func() { SubmitDrop(cross(cur), "lagos-desk", "t", cipherHash, link, "zz", 0) })
	uassert.AbortsWithMessage(t, cur, "title required, max 120 chars", func() { SubmitDrop(cross(cur), "lagos-desk", "  ", cipherHash, link, commit, 0) })
	uassert.AbortsWithMessage(t, cur, "unknown bounty", func() { SubmitDrop(cross(cur), "lagos-desk", "t", cipherHash, link, commit, 9) })

	id := SubmitDrop(cross(cur), "lagos-desk", "Port invoices 2025", cipherHash, link, commit, 0)
	uassert.Equal(t, 1, id)
	uassert.Equal(t, StatusPending, DropStatus(id))

	dr := mustGetDrop(id)
	uassert.Equal(t, source, dr.Submitter)
	uassert.Equal(t, dr.Receipt.Fingerprint(), dr.Fingerprint)
	uassert.Equal(t, id, FindByFingerprint(dr.Fingerprint))
	uassert.Equal(t, 0, FindByFingerprint("missing"))

	// Only the desk owner can review.
	testing.SetRealm(testing.NewUserRealm(thief))
	uassert.AbortsWithMessage(t, cur, "only the desk owner can review its drops", func() { VerifyDrop(cross(cur), id, "lol") })
	testing.SetRealm(testing.NewUserRealm(journalist))
	uassert.AbortsWithMessage(t, cur, "unknown drop", func() { VerifyDrop(cross(cur), 99, "") })
	testing.SetRealm(testing.NewUserRealm(journalist))
	VerifyDrop(cross(cur), id, "Matches customs records")
	uassert.Equal(t, StatusVerified, DropStatus(id))
	uassert.AbortsWithMessage(t, cur, "drop already reviewed", func() { RejectDrop(cross(cur), id, "changed mind") })

	testing.SetRealm(testing.NewUserRealm(source))
	id2 := SubmitDrop(cross(cur), "lagos-desk", "Fake memo", dropkit.HashHex("other"), link, commit, 0)
	testing.SetRealm(testing.NewUserRealm(journalist))
	RejectDrop(cross(cur), id2, "Letterhead forged")
	uassert.Equal(t, StatusRejected, DropStatus(id2))

	d := mustGetDesk("lagos-desk")
	uassert.Equal(t, 2, d.Drops)
	uassert.Equal(t, 1, d.Verified)
	uassert.Equal(t, 1, d.Rejected)
}

func TestProveSource(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(journalist))
	RegisterDesk(cross(cur), "lagos-desk", pubA, "Investigations desk, Lagos")
	testing.SetRealm(testing.NewUserRealm(source))
	id := SubmitDrop(cross(cur), "lagos-desk", "Doc", cipherHash, link, dropkit.Commitment(secret, payout), 0)

	// The submitting address is not the payout address, so it cannot prove.
	uassert.AbortsWithMessage(t, cur, "secret does not open this drop's commitment for your address", func() { ProveSource(cross(cur), id, secret) })
	// Someone who learned the secret cannot use it from their own address.
	testing.SetRealm(testing.NewUserRealm(thief))
	uassert.AbortsWithMessage(t, cur, "secret does not open this drop's commitment for your address", func() { ProveSource(cross(cur), id, secret) })
	testing.SetRealm(testing.NewUserRealm(payout))
	ProveSource(cross(cur), id, secret)
	dr := mustGetDrop(id)
	uassert.True(t, dr.Proven)
	uassert.Equal(t, payout, dr.ProvenBy)
	uassert.AbortsWithMessage(t, cur, "already proven", func() { ProveSource(cross(cur), id, secret) })
}

func TestBountyAwardAndClaim(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(journalist))
	RegisterDesk(cross(cur), "lagos-desk", pubA, "Investigations desk, Lagos")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 5000000}})

	testing.SetRealm(testing.NewUserRealm(journalist))
	uassert.AbortsWithMessage(t, cur, "attach the reward in ugnot with -send", func() { PostBounty(cross(cur), "Fuel subsidy", "brief", 7) })
	testing.SetRealm(testing.NewUserRealm(journalist))
	testing.SetOriginSend(chain.Coins{{"ugnot", 2500000}})
	uassert.AbortsWithMessage(t, cur, "days must be between 1 and 90", func() { PostBounty(cross(cur), "Fuel subsidy", "brief", 0) })
	testing.SetRealm(testing.NewUserRealm(journalist))
	bid := PostBounty(cross(cur), "Fuel subsidy payments", "Who got paid in 2025?", 7)
	testing.SetOriginSend(nil)
	uassert.Equal(t, 1, bid)
	uassert.Equal(t, int64(2500000), escrowed)

	testing.SetRealm(testing.NewUserRealm(thief))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
	uassert.AbortsWithMessage(t, cur, "you do not own a desk; call RegisterDesk first", func() { PostBounty(cross(cur), "x", "", 7) })
	testing.SetRealm(testing.NewUserRealm(thief))
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(source))
	commit := dropkit.Commitment(secret, payout)
	other := SubmitDrop(cross(cur), "lagos-desk", "Not for the bounty", cipherHash, link, commit, 0)
	win := SubmitDrop(cross(cur), "lagos-desk", "Subsidy ledger", cipherHash, link, commit, bid)

	testing.SetRealm(testing.NewUserRealm(journalist))
	uassert.AbortsWithMessage(t, cur, "drop was not filed against this bounty", func() { AwardBounty(cross(cur), bid, other) })
	uassert.AbortsWithMessage(t, cur, "verify the drop before awarding it", func() { AwardBounty(cross(cur), bid, win) })
	testing.SetRealm(testing.NewUserRealm(journalist))
	VerifyDrop(cross(cur), win, "Ledger authentic")
	testing.SetRealm(testing.NewUserRealm(thief))
	uassert.AbortsWithMessage(t, cur, dropkit.ErrNotFunder.Error(), func() { AwardBounty(cross(cur), bid, win) })
	testing.SetRealm(testing.NewUserRealm(journalist))
	uassert.AbortsWithMessage(t, cur, "bounty is not awaiting a claim", func() { ClaimReward(cross(cur), bid, secret) })
	testing.SetRealm(testing.NewUserRealm(journalist))
	AwardBounty(cross(cur), bid, win)
	uassert.AbortsWithMessage(t, cur, dropkit.ErrNotOpen.Error(), func() { AwardBounty(cross(cur), bid, win) })

	// Late drops are refused once the bounty is no longer open.
	testing.SetRealm(testing.NewUserRealm(source))
	uassert.AbortsWithMessage(t, cur, "bounty is closed", func() { SubmitDrop(cross(cur), "lagos-desk", "late", cipherHash, link, commit, bid) })

	// A thief who copied the secret cannot claim to their own address.
	testing.SetRealm(testing.NewUserRealm(thief))
	uassert.AbortsWithMessage(t, cur, "secret does not open the winning commitment for your address", func() { ClaimReward(cross(cur), bid, secret) })

	bk := banker.NewReadonlyBanker()
	before := bk.GetCoins(payout).AmountOf("ugnot")
	testing.SetRealm(testing.NewUserRealm(payout))
	ClaimReward(cross(cur), bid, secret)
	after := bk.GetCoins(payout).AmountOf("ugnot")
	uassert.Equal(t, int64(2500000), after-before)
	uassert.Equal(t, int64(0), escrowed)
	uassert.Equal(t, int64(2500000), paidOut)
	uassert.True(t, mustGetDrop(win).Proven)
	uassert.AbortsWithMessage(t, cur, "bounty is not awaiting a claim", func() { ClaimReward(cross(cur), bid, secret) })
}

func TestBountyRefund(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(journalist))
	RegisterDesk(cross(cur), "lagos-desk", pubA, "Investigations desk, Lagos")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 5000000}})
	testing.SetRealm(testing.NewUserRealm(journalist))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000000}})
	bid := PostBounty(cross(cur), "Short bounty", "", 1)
	testing.SetOriginSend(nil)

	uassert.AbortsWithMessage(t, cur, dropkit.ErrNotExpired.Error(), func() { RefundBounty(cross(cur), bid) })
	// Pretend the deadline and the award window are over.
	b := mustGetBounty(bid)
	b.Escrow.Deadline = time.Now().Add(-dropkit.AwardGrace - time.Hour)
	testing.SetRealm(testing.NewUserRealm(thief))
	uassert.AbortsWithMessage(t, cur, dropkit.ErrNotFunder.Error(), func() { RefundBounty(cross(cur), bid) })

	bk := banker.NewReadonlyBanker()
	before := bk.GetCoins(journalist).AmountOf("ugnot")
	testing.SetRealm(testing.NewUserRealm(journalist))
	RefundBounty(cross(cur), bid)
	uassert.Equal(t, int64(1000000), bk.GetCoins(journalist).AmountOf("ugnot")-before)
	uassert.Equal(t, "refunded", b.Escrow.State.String())
	uassert.AbortsWithMessage(t, cur, dropkit.ErrNotOpen.Error(), func() { RefundBounty(cross(cur), bid) })
}

func TestBountyOtherDesk(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(journalist))
	RegisterDesk(cross(cur), "lagos-desk", pubA, "Investigations desk, Lagos")
	testing.SetRealm(testing.NewUserRealm(editor2))
	RegisterDesk(cross(cur), "abuja", pubB, "")
	testing.SetRealm(testing.NewUserRealm(journalist))
	testing.SetOriginSend(chain.Coins{{"ugnot", 10}})
	bid := PostBounty(cross(cur), "Lagos only", "", 3)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(source))
	uassert.AbortsWithMessage(t, cur, "bounty belongs to another desk", func() {
		SubmitDrop(cross(cur), "abuja", "x", cipherHash, link, dropkit.Commitment(secret, payout), bid)
	})
}

func TestRender(cur realm, t *testing.T) {
	reset()
	home := Render("")
	uassert.True(t, strings.Contains(home, "# Sealed Drop"), "check 1")
	uassert.True(t, strings.Contains(home, "No desks yet."), "check 2")

	testing.SetRealm(testing.NewUserRealm(journalist))
	RegisterDesk(cross(cur), "lagos-desk", pubA, "Investigations desk, Lagos")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 5000000}})
	testing.SetRealm(testing.NewUserRealm(journalist))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1500000}})
	bid := PostBounty(cross(cur), "Fuel subsidy", "Who got paid?", 7)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(source))
	id := SubmitDrop(cross(cur), "lagos-desk", "Ledger | <script>", cipherHash, link, dropkit.Commitment(secret, payout), bid)
	testing.SetRealm(testing.NewUserRealm(journalist))
	VerifyDrop(cross(cur), id, "authentic")

	home = Render("")
	uassert.True(t, strings.Contains(home, "**1** desks"), "check 3")
	uassert.True(t, strings.Contains(home, "**1.5 GNOT** escrowed"), "check 4")
	uassert.True(t, strings.Contains(home, "lagos-desk"), "check 5")
	uassert.True(t, strings.Contains(home, "Fuel subsidy"), "check 6")
	uassert.False(t, strings.Contains(home, "<script>"), "titles are sanitised")

	desk := Render("desk/lagos-desk")
	uassert.True(t, strings.Contains(desk, pubA), "check 7")
	uassert.True(t, strings.Contains(desk, "1 verified"), "check 8")

	drop := Render("drop/1")
	uassert.True(t, strings.Contains(drop, "SEALED DROP RECEIPT"), "check 9")
	uassert.True(t, strings.Contains(drop, cipherHash), "check 10")
	uassert.True(t, strings.Contains(drop, "**[verified]**"), "check 11")
	fp := mustGetDrop(id).Fingerprint
	uassert.Equal(t, drop, Render("receipt/"+fp))

	bounty := Render("bounty/1")
	uassert.True(t, strings.Contains(bounty, "1.5 GNOT"), "check 12")
	uassert.True(t, strings.Contains(bounty, "Drops filed (1)"), "check 13")

	uassert.True(t, strings.Contains(Render("how"), "What is and is not private"), "check 14")
	uassert.True(t, strings.Contains(Render("receipt/abc"), "Receipt not found"), "check 15")
	uassert.True(t, strings.Contains(Render("drop/x"), "Bad drop id"), "check 16")
	uassert.True(t, strings.Contains(Render("drop/9"), "Unknown drop"), "check 17")
	uassert.True(t, strings.Contains(Render("desk/none"), "Unknown desk"), "check 18")
	uassert.True(t, strings.Contains(Render("bounty/9"), "Unknown bounty"), "check 19")
	uassert.True(t, strings.Contains(Render("nope/1/2"), "404"), "check 20")
}

func TestGnot(t *testing.T) {
	uassert.Equal(t, "0 GNOT", gnot(0))
	uassert.Equal(t, "1 GNOT", gnot(1000000))
	uassert.Equal(t, "1.5 GNOT", gnot(1500000))
	uassert.Equal(t, "0.000001 GNOT", gnot(1))
}
