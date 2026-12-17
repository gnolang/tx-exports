package cairnlight

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// State of the proof protocol. Unexported, like the rest: callers get copies.
var (
	attSeq seqid.ID

	attestations = avl.NewTree() // id key -> *Attestation
	attByCard    = avl.NewTree() // "<card id key>/<att id key>" -> true
	attSeen      = avl.NewTree() // "<card>/<version>/<verifier>" -> true, one attestation each

	claimable  = avl.NewTree() // address -> int64 ugnot the address may withdraw
	reputation = avl.NewTree() // address -> int
	votes      = avl.NewTree() // "<card>/<voter>" -> bool (true is up)
	rates      = avl.NewTree() // "<address>/<kind>" -> *rateState

	// held is every ugnot the realm has taken in as stake and not yet sent back:
	// pending stakes, bounty money and claimable balances. The realm's bank balance must
	// never be lower.
	held int64

	// provenCount is how many cards have ever reached a proven verdict.
	provenCount int

	targetVersion = "v1.8.0" // the Gno release attestations count for
	admin         address    // may change targetVersion; set when the realm is deployed
)

func init(cur realm) {
	admin = cur.Previous().Address()
}

type rateState struct {
	windowStart int64
	count       int
}
