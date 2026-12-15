// Package mandate_demo implements an On-Chain Autonomous Bounty Micro-Payout
// Registry that delegates agent spend authorization to gno.land/r/nym-terrakin009/mandate
// in 3 lines of cross-realm Go.
package mandate_demo

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/moul/md/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nym-terrakin009/policy"
	"gno.land/r/nym-terrakin009/mandate"
)

const (
	BountyOpen = "OPEN"
	BountyPaid = "PAID"
)

var (
	ErrNonUserFunding = errors.New("CreateBounty requires a direct EOA call")
	ErrInvalidReward  = errors.New("reward must be > 0 and match sent ugnot")
	ErrBountyNotFound = errors.New("bounty not found")
	ErrBountyPaid     = errors.New("bounty already paid")
)

type Bounty struct {
	ID            string
	Title         string
	Reward        int64
	VaultID       string
	Sponsor       address
	Status        string
	Contributor   address
	ReceiptID     string
	CreatedHeight int64
	PaidHeight    int64
}

var (
	bounties    *avl.Tree
	bountySeq   seqid.ID
	bountyOrder []string
)

func init() {
	bounties = avl.NewTree()
}

// CreateBounty creates and pre-funds an open micro-bounty linked to a Mandate vault.
func CreateBounty(cur realm, title string, reward int64, vaultID string) string {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic(ErrNonUserFunding)
	}
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if reward <= 0 || sent != reward {
		panic(ErrInvalidReward)
	}
	cleanTitle := strings.TrimSpace(title)
	if cleanTitle == "" {
		cleanTitle = "Autonomous Micro-Bounty"
	}

	seq := bountySeq.Next()
	id := "b" + strconv.FormatUint(uint64(seq), 10)
	b := &Bounty{
		ID:            id,
		Title:         cleanTitle,
		Reward:        reward,
		VaultID:       vaultID,
		Sponsor:       caller.Address(),
		Status:        BountyOpen,
		CreatedHeight: runtime.ChainHeight(),
	}
	bounties.Set(id, b)
	bountyOrder = append(bountyOrder, id)

	chain.Emit("BountyCreated", "bounty_id", id, "vault_id", vaultID, "reward", strconv.FormatInt(reward, 10))
	return id
}

// DisburseBounty lets an authorized AI agent pay out a bounty to a contributor,
// gated on-chain by Mandate's cross-realm policy engine.
func DisburseBounty(cur realm, bountyID string, contributor address) string {
	raw := bounties.Get(bountyID)
	if raw == nil {
		panic(ErrBountyNotFound)
	}
	b := raw.(*Bounty)
	if b.Status != BountyOpen {
		panic(ErrBountyPaid)
	}
	if !contributor.IsValid() {
		panic("invalid contributor address")
	}

	agent := cur.Previous().Address()

	// 3-line cross-realm Mandate enforcement:
	allowed, outcome, detail := mandate.AuthorizeAction(cross(cur), b.VaultID, agent, contributor, b.Reward, "bounty_payout", "bounty:"+b.ID)
	if !allowed {
		panic(ufmt.Sprintf("mandate blocked disbursement: %s (%s)", outcome, detail))
	}

	b.Status = BountyPaid
	b.Contributor = contributor
	b.ReceiptID = detail
	b.PaidHeight = runtime.ChainHeight()
	bounties.Set(b.ID, b)

	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bnk.SendCoins(cur.Address(), contributor, chain.NewCoins(chain.NewCoin("ugnot", b.Reward)))

	chain.Emit("BountyPaid", "bounty_id", b.ID, "contributor", contributor.String(), "receipt", detail)
	return detail
}

// Render serves a native gnoweb dashboard for the Bounty Registry demo.
func Render(_ string) string {
	bnk := banker.NewReadonlyBanker()
	pool := bnk.GetCoin(unsafe.CurrentRealm().Address(), "ugnot")

	var sb strings.Builder
	sb.WriteString(md.H1("Mandate Demo — Cross-Realm Bounty Registry"))
	sb.WriteString("This realm imports `gno.land/r/nym-terrakin009/mandate` and enforces agent payout policies in 3 lines of Go via `mandate.AuthorizeAction`.\n\n")
	sb.WriteString(ufmt.Sprintf("**Bounty Escrow Pool:** `%s` · **Total Bounties:** `%d`\n\n", policy.FormatUGNOT(pool), len(bountyOrder)))

	createURL := txlink.NewLink("CreateBounty").AddArgs("title", "Verify RPC Indexer", "reward", "300000", "vaultID", "v1").SetSend("300000ugnot").URL()
	sb.WriteString(md.Paragraph(md.Link("+ Fund Sample Bounty (0.3 GNOT)", createURL) + " · " + md.Link("Open Mandate Console", "/r/nym-terrakin009/mandate")))

	if len(bountyOrder) == 0 {
		sb.WriteString(md.Blockquote("No bounties funded yet."))
		return sb.String()
	}

	sb.WriteString("| ID | Title | Reward | Vault | Status | Contributor | Mandate Receipt |\n")
	sb.WriteString("|---|---|---|---|---|---|---|\n")
	for _, id := range bountyOrder {
		raw := bounties.Get(id)
		if raw == nil {
			continue
		}
		b := raw.(*Bounty)
		contrib := "—"
		receipt := "—"
		if b.Contributor.IsValid() {
			s := b.Contributor.String()
			contrib = "`" + s[:8] + "..." + s[len(s)-4:] + "`"
		}
		if b.ReceiptID != "" {
			receipt = "`" + b.ReceiptID + "`"
		}
		vaultLink := md.Link(b.VaultID, "/r/nym-terrakin009/mandate:vault/"+b.VaultID)
		sb.WriteString(ufmt.Sprintf(
			"| `%s` | %s | `%s` | %s | `%s` | %s | %s |\n",
			b.ID, strings.ReplaceAll(b.Title, "|", "/"), policy.FormatUGNOT(b.Reward),
			vaultLink, b.Status, contrib, receipt,
		))
	}
	return sb.String()
}
