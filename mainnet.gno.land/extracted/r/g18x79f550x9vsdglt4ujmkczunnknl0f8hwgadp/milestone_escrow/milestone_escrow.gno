package milestone_escrow

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

type Bounty struct {
	ID         int64
	Title      string
	Client     address
	Worker     address
	AmountUgnot int64
	ProofURI   string
	Released   bool
	CreatedAt  int64
}

var (
	bounties avl.Tree // string(id) -> *Bounty
	nextID   seqid.ID
)

// CreateBounty locks ugnot sent via Adena wallet into this Realm's escrow custody.
func CreateBounty(cur realm, title string, worker address) int64 {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent <= 0 {
		panic("escrow: attach ugnot coins to lock bounty")
	}

	id := int64(nextID.Next())
	b := &Bounty{
		ID:          id,
		Title:       title,
		Client:      caller,
		Worker:      worker,
		AmountUgnot: int64(sent),
		CreatedAt:   time.Now().Unix(),
	}
	bounties.Set(ufmt.Sprintf("%d", id), b)
	return id
}

func SubmitProof(cur realm, id int64, proofURI string) {
	b := mustBounty(id)
	if cur.Previous().Address() != b.Worker {
		panic("escrow: only assigned worker can submit proof")
	}
	b.ProofURI = proofURI
}

// ReleasePayout transfers locked GNOT from the Realm directly to the worker.
func ReleasePayout(cur realm, id int64) {
	runtime.AssertOriginCall()
	b := mustBounty(id)
	if cur.Previous().Address() != b.Client {
		panic("escrow: only client can release payout")
	}
	if b.Released {
		panic("escrow: already released")
	}

	b.Released = true
	stdBanker := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	stdBanker.SendCoins(cur.Address(), b.Worker, chain.Coins{{"ugnot", b.AmountUgnot}})
}

func Render(path string) string {
	return ufmt.Sprintf("# Gno Milestone Escrow Vault\nTotal Escrows: %d\n", bounties.Size())
}

func mustBounty(id int64) *Bounty {
	v := bounties.Get(ufmt.Sprintf("%d", id))
	if v == nil {
		panic("escrow: bounty not found")
	}
	return v.(*Bounty)
}
