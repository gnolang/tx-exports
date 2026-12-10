// Package hocku_fixture is the separately funded Simulation-mode strategy
// adapter. It cannot create yield: the demo operator reclassifies native
// ugnot that was already deposited into the fixture. Hocku is the only
// custodian that can open or redeem a position, and positions always pay
// native ugnot back to Hocku.
package hocku_fixture

import (
	"chain"
	"chain/banker"
	"strconv"
)

const (
	// These deployment values are substituted before a release build.
	selfPath   = "gno.land/r/g1ephear6dy5qel6pvse67fv25tnvxfv390su0zj/hocku_fixture"
	revision   = "575a2e370f1ea6709913ff2f82f972abeb2ce5aa"
	strategyID = "onyx-fixture-v1"
	asset      = "ugnot"
	custodian  = "gno.land/r/g1ephear6dy5qel6pvse67fv25tnvxfv390su0zj/hocku_sim"
	operator   = "g1ephear6dy5qel6pvse67fv25tnvxfv390su0zj"
)

const maxAmount = 1<<63 - 1

type position struct {
	owner address
	net   int64
}

var positions = make(map[string]position)
var serial int64
var reserved int64

// Identity binds the adapter to the deployment manifest.
func Identity() (string, string, string, string) {
	return strategyID, selfPath, revision, asset
}

func Address() address {
	return chain.PackageAddress(selfPath)
}

func Owner(reference string) address {
	return positions[reference].owner
}

func Net(reference string) (int64, string, bool) {
	entry, exists := positions[reference]
	return entry.net, asset, exists
}

func Operator() string {
	return operator
}

// Balance is the fixture's whole native balance, including allocated
// positions and unallocated demo funds.
func Balance() int64 {
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(selfPath), asset)
}

// Unallocated is the part of Balance that has not been assigned to a
// position. It is the only source for a simulated accrual.
func Unallocated() int64 {
	return Balance() - reserved
}

// State is used by the signed local checks: serial,reserved.
func State() string {
	return strconv.FormatInt(serial, 10) + "," + strconv.FormatInt(reserved, 10)
}

func requireCustodian(cur realm) {
	caller := cur.Previous()
	if caller.PkgPath() != custodian || caller.Address() != chain.PackageAddress(custodian) {
		panic("unauthorized_adapter_caller")
	}
}

func requireOperator(cur realm) {
	caller := cur.Previous()
	if !caller.IsUserCall() || caller.Address().String() != operator {
		panic("fixture_operator_only")
	}
}

func addAmount(a, b int64) int64 {
	if a < 0 || b < 0 || b > maxAmount-a {
		panic("fixture_amount_overflow")
	}
	return a + b
}

// Deposit opens a position for custodian Hocku. Hocku transfers the deposit
// before this call, so the fixture's balance must cover the new allocation.
func Deposit(cur realm, owner address, maximum, minimum int64) (string, int64, string) {
	requireCustodian(cur)
	if maximum <= 0 || minimum <= 0 || minimum > maximum || !owner.IsValid() || owner == address("") {
		panic("invalid_strategy_limits")
	}
	if Balance() < addAmount(reserved, maximum) {
		panic("fixture_deposit_unfunded")
	}
	serial++
	reference := "sim-" + strconv.FormatInt(serial, 10)
	positions[reference] = position{owner: owner, net: maximum}
	reserved = addAmount(reserved, maximum)
	chain.Emit("FixtureDeposited", "reference", reference, "owner", owner.String(),
		"amount", strconv.FormatInt(maximum, 10), "source", "native_deposit")
	return reference, maximum, asset
}

// Accrue is the demo operator's only write. It moves ugnot from the fixture's
// unallocated balance into an existing position; it does not mint funds.
func Accrue(cur realm, reference string, amount int64) {
	requireOperator(cur)
	if amount <= 0 {
		panic("invalid_accrual")
	}
	entry, exists := positions[reference]
	if !exists {
		panic("unknown_fixture_position")
	}
	if Balance() < addAmount(reserved, amount) {
		panic("fixture_balance_insufficient")
	}
	entry.net = addAmount(entry.net, amount)
	positions[reference] = entry
	reserved = addAmount(reserved, amount)
	chain.Emit("FixtureAccrued", "reference", reference, "amount", strconv.FormatInt(amount, 10),
		"source", "prefunded_fixture")
}

// MarkLoss lowers a position and returns the written-down value to the
// fixture's unallocated balance. The demo receipt can name that destination.
func MarkLoss(cur realm, reference string, amount int64) {
	requireOperator(cur)
	if amount <= 0 {
		panic("invalid_loss")
	}
	entry, exists := positions[reference]
	if !exists || amount > entry.net {
		panic("invalid_loss")
	}
	entry.net -= amount
	positions[reference] = entry
	reserved -= amount
	chain.Emit("FixtureLoss", "reference", reference, "amount", strconv.FormatInt(amount, 10),
		"destination", "fixture_unallocated")
}

// Redeem pays native ugnot from the fixture to Hocku. Partial redemption
// stays open; full redemption closes the position.
func Redeem(cur realm, owner address, reference string, maximum, minimum int64, full bool) (string, int64, string) {
	requireCustodian(cur)
	entry, exists := positions[reference]
	if !exists || entry.owner != owner {
		panic("wrong_fixture_position_owner")
	}
	amount := entry.net
	if !full {
		if maximum <= 0 || minimum < 0 || minimum > maximum {
			panic("invalid_strategy_limits")
		}
		if maximum < amount {
			amount = maximum
		}
	}
	if amount < minimum {
		panic("fixture_payout_below_minimum")
	}
	if full {
		delete(positions, reference)
	} else {
		entry.net -= amount
		positions[reference] = entry
	}
	reserved -= amount
	if amount > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), chain.PackageAddress(custodian),
			chain.Coins{{Denom: asset, Amount: amount}})
	}
	chain.Emit("FixtureRedeemed", "reference", reference, "owner", owner.String(),
		"amount", strconv.FormatInt(amount, 10), "full", strconv.FormatBool(full))
	return reference, amount, asset
}
