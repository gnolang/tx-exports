// Package coo is the Coo realm: gift links that pay GNOT or GRC20 tokens to any wallet, gas included.
//
// The domain model lives in pure packages:
// campaign rules in gno.land/p/nym-pigeon999/rc2/coo/campaign/v0,
// packed storage in gno.land/p/nym-pigeon999/rc2/coo/v0
// and link cryptography in gno.land/p/nym-pigeon999/rc2/coo/linkkey/v0.
//
// Permissions (the admin and the governance and keeper roles) live in the access realm,
// gno.land/r/nym-pigeon999/rc2/coo/access, which this realm only reads.
// This realm owns the state and adds what needs a realm:
// authentication, deposits and payouts, the keeper URL registry, events and the public API.
//
// Every exported function resolves its caller once, from cur, and passes that address down;
// helpers never read the realm context themselves.
// Failures panic as "coo: <code>: <detail>" (see the fault package).
package coo

import (
	"gno.land/p/nym-pigeon999/rc2/coo/campaign/v0"
	storage "gno.land/p/nym-pigeon999/rc2/coo/v0"
	"gno.land/p/nt/bptree/v0"
	"gno.land/r/nym-pigeon999/rc2/coo/treasury"
)

func init(cur realm) {
	realmPath = cur.PkgPath()
	self = cur.Address()

	initialize()
}

// initialize sets up empty realm state.
func initialize() {
	config = &settings{
		openCreation: true,
		cardLength:   campaign.DefaultCardLength,
		feeCollector: treasury.Address(),

		claimFee:            DefaultClaimFee,
		sharedClaimsPerHour: DefaultSharedClaimsPerHour,
	}
	creators = bptree.NewBPTree32()
	keepers = bptree.NewBPTree32()
	store = storage.New()
}
