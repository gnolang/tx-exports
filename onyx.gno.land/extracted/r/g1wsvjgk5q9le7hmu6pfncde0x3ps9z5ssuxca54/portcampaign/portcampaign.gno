// portcampaign records who owns a campaign and the hash of its off-chain configuration.
// It does not store analytics impressions.
package portcampaign

import (
	"chain"
	"errors"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

type campaign struct {
	id         string
	owner      address
	commitment string
	created    int64
}

var campaigns avl.Tree

func Create(cur realm, id string, commitment string) {
	if campaigns.Has(id) {
		panic(errors.New("campaign exists"))
	}
	if len(commitment) < 8 {
		panic(errors.New("commitment is too short"))
	}
	caller := cur.Previous().Address()
	campaigns.Set(id, &campaign{id: id, owner: caller, commitment: commitment, created: time.Now().Unix()})
	chain.Emit("CampaignCreated", "id", id, "owner", caller.String())
}

func UpdateCommitment(cur realm, id string, commitment string) {
	value := campaigns.Get(id)
	if value == nil {
		panic(errors.New("campaign not found"))
	}
	item := value.(*campaign)
	if cur.Previous().Address() != item.owner {
		panic(errors.New("caller is not the owner"))
	}
	item.commitment = commitment
}

func Render(path string) string {
	if path == "" {
		return "# Campaign registry\n\nCommitments are hashes of off-chain widget and link configuration.\n"
	}
	value := campaigns.Get(path)
	if value == nil {
		return "Campaign not found.\n"
	}
	item := value.(*campaign)
	return ufmt.Sprintf("# %s\n\n- Owner: %s\n- Commitment: %s\n", item.id, item.owner, item.commitment)
}
