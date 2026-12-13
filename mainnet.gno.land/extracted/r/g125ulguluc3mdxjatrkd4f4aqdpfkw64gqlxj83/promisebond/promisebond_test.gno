package promisebond

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	pkgAddr      = chain.PackageAddress("gno.land/r/g125ulguluc3mdxjatrkd4f4aqdpfkw64gqlxj83/promisebond")
	maker        = testutils.TestAddress("maker")
	verifier     = testutils.TestAddress("verifier")
	counterparty = testutils.TestAddress("counterparty")
	outsider     = testutils.TestAddress("outsider")
)

const bond int64 = 1_000_000

func balance(who address) int64 {
	return banker.NewReadonlyBanker().GetCoin(who, "ugnot")
}

func TestFulfilReturnsBondAndBuildsRecord(cur realm, t *testing.T) {
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100_000_000}})
	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(chain.Coins{{"ugnot", bond}})
	id := CreatePact(cross(cur), verifier, counterparty, "Ship the demo", "Publish proof before deadline", time.Now().Unix()+3600)
	uassert.Equal(t, "open", GetPactStatus(id))

	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(nil)
	SubmitProof(cross(cur), id, "sha256:demo-proof", "https://example.invalid/proof")
	uassert.Equal(t, "proof_submitted", GetPactStatus(id))

	before := balance(maker)
	testing.SetRealm(testing.NewUserRealm(verifier))
	testing.SetOriginSend(nil)
	Fulfil(cross(cur), id)
	uassert.Equal(t, "fulfilled", GetPactStatus(id))
	uassert.Equal(t, before+bond, balance(maker))
	kept, broken, _, _, _, returned, _ := GetProfile(maker)
	uassert.True(t, kept >= 1 && broken >= 0 && returned >= bond, "profile should record kept promise")
	uassert.True(t, strings.Contains(PactJSON(id), "\"status\":\"fulfilled\""), "JSON should show fulfilled")
}

func TestBreachPaysCounterparty(cur realm, t *testing.T) {
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100_000_000}})
	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(chain.Coins{{"ugnot", bond}})
	id := CreatePact(cross(cur), verifier, counterparty, "Deliver report", "Send report before deadline", time.Now().Unix()+3600)

	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(nil)
	SubmitProof(cross(cur), id, "sha256:wrong-proof", "https://example.invalid/wrong")

	before := balance(counterparty)
	testing.SetRealm(testing.NewUserRealm(verifier))
	testing.SetOriginSend(nil)
	Breach(cross(cur), id)
	uassert.Equal(t, "breached", GetPactStatus(id))
	uassert.Equal(t, before+bond, balance(counterparty))
}

func TestTimeoutWithoutProofPaysCounterparty(cur realm, t *testing.T) {
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100_000_000}})
	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(chain.Coins{{"ugnot", bond}})
	id := CreatePact(cross(cur), verifier, counterparty, "Finish task", "Proof before deadline", time.Now().Unix()+120)

	testing.SkipHeights(200_000)
	before := balance(counterparty)
	testing.SetRealm(testing.NewUserRealm(outsider))
	testing.SetOriginSend(nil)
	ClaimTimeout(cross(cur), id)
	uassert.Equal(t, "timed_out", GetPactStatus(id))
	uassert.Equal(t, before+bond, balance(counterparty))
}

func TestVerifierSilenceAfterProofRefundsMaker(cur realm, t *testing.T) {
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100_000_000}})
	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(chain.Coins{{"ugnot", bond}})
	id := CreatePact(cross(cur), verifier, counterparty, "Publish update", "Proof before deadline", time.Now().Unix()+120)

	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(nil)
	SubmitProof(cross(cur), id, "sha256:timely-proof", "https://example.invalid/timely")

	testing.SkipHeights(2_000_000)
	before := balance(maker)
	testing.SetRealm(testing.NewUserRealm(outsider))
	testing.SetOriginSend(nil)
	ClaimTimeout(cross(cur), id)
	uassert.Equal(t, "timed_out", GetPactStatus(id))
	uassert.Equal(t, before+bond, balance(maker))
}

func TestUnauthorizedVerifierCannotFulfil(cur realm, t *testing.T) {
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100_000_000}})
	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(chain.Coins{{"ugnot", bond}})
	id := CreatePact(cross(cur), verifier, counterparty, "Do the work", "Proof before deadline", time.Now().Unix()+3600)
	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(nil)
	SubmitProof(cross(cur), id, "sha256:proof", "https://example.invalid/proof")

	testing.SetRealm(testing.NewUserRealm(outsider))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only the verifier can fulfil", func() { Fulfil(cross(cur), id) })
}

func TestDoubleClaimAborts(cur realm, t *testing.T) {
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100_000_000}})
	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(chain.Coins{{"ugnot", bond}})
	id := CreatePact(cross(cur), verifier, counterparty, "Keep promise", "Proof before deadline", time.Now().Unix()+3600)
	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(nil)
	SubmitProof(cross(cur), id, "sha256:proof", "https://example.invalid/proof")
	testing.SetRealm(testing.NewUserRealm(verifier))
	testing.SetOriginSend(nil)
	Fulfil(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "proof has not been submitted", func() { Fulfil(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, "pact is already closed", func() { ClaimTimeout(cross(cur), id) })
}

func TestExpiredProofAborts(cur realm, t *testing.T) {
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100_000_000}})
	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(chain.Coins{{"ugnot", bond}})
	id := CreatePact(cross(cur), verifier, counterparty, "Fast task", "Proof before deadline", time.Now().Unix()+120)
	testing.SkipHeights(200_000)
	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "proof deadline has passed", func() {
		SubmitProof(cross(cur), id, "sha256:late", "https://example.invalid/late")
	})
}

func TestMutualCancelRefundsMaker(cur realm, t *testing.T) {
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100_000_000}})
	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(chain.Coins{{"ugnot", bond}})
	id := CreatePact(cross(cur), verifier, counterparty, "Cancel fairly", "Mutual cancellation allowed", time.Now().Unix()+3600)

	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(nil)
	ApproveCancel(cross(cur), id)
	uassert.Equal(t, "open", GetPactStatus(id))

	before := balance(maker)
	testing.SetRealm(testing.NewUserRealm(verifier))
	testing.SetOriginSend(nil)
	ApproveCancel(cross(cur), id)
	uassert.Equal(t, "cancelled", GetPactStatus(id))
	uassert.Equal(t, before+bond, balance(maker))
}

func TestCreateValidationAndPaymentGuards(cur realm, t *testing.T) {
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100_000_000}})

	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(chain.Coins{{"ugnot", bond}})
	uassert.AbortsWithMessage(t, cur, "verifier must differ from maker", func() {
		CreatePact(cross(cur), maker, counterparty, "Self verified", "Should abort", time.Now().Unix()+3600)
	})

	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "send exactly one ugnot bond", func() {
		CreatePact(cross(cur), verifier, counterparty, "Zero bond", "Should abort", time.Now().Unix()+3600)
	})

	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(chain.Coins{{"uatom", bond}})
	uassert.AbortsWithMessage(t, cur, "send exactly one ugnot bond", func() {
		CreatePact(cross(cur), verifier, counterparty, "Wrong denom", "Should abort", time.Now().Unix()+3600)
	})

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/intermediary"))
	testing.SetOriginSend(chain.Coins{{"ugnot", bond}})
	uassert.AbortsWithMessage(t, cur, "only direct user calls accepted", func() {
		CreatePact(cross(cur), verifier, counterparty, "Phantom payment", "Should abort", time.Now().Unix()+3600)
	})
}

func TestRenderEscapesUserText(cur realm, t *testing.T) {
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100_000_000}})
	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(chain.Coins{{"ugnot", bond}})
	id := CreatePact(cross(cur), verifier, counterparty, "Bad [link](x)", "Terms | <script>", time.Now().Unix()+3600)
	page := Render("pact/" + strconv.Itoa(id))
	uassert.True(t, strings.Contains(page, "Bad \\[link\\]"), "title should be escaped")
	uassert.True(t, !strings.Contains(page, "<script>"), "terms should not inject HTML")
}

func TestLateBreachAndCancelAbort(cur realm, t *testing.T) {
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100_000_000}})
	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(chain.Coins{{"ugnot", bond}})
	id := CreatePact(cross(cur), verifier, counterparty, "Timely proof", "Proof before deadline", time.Now().Unix()+120)
	testing.SetRealm(testing.NewUserRealm(maker))
	testing.SetOriginSend(nil)
	SubmitProof(cross(cur), id, "sha256:timely", "https://example.invalid/timely")

	testing.SkipHeights(2_000_000)
	testing.SetRealm(testing.NewUserRealm(verifier))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "verifier grace period has passed", func() { Breach(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, "cancellation deadline has passed", func() { ApproveCancel(cross(cur), id) })
}
