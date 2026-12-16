// Package almanac_v1 is the Almanac journal-first registry (Variant B).
//
// One top-level AVL tree from gno.land/p/nt/avl/v0 holds every record:
//
//	M/<series>                    series metadata and counters (by value)
//	J/<id19>                      one immutable Reading
//	O/<series>/<time19>           original reading ID; insert once
//	C/<series>/<time19>/<id19>    correction reading ID
//	S/<series>/<ordinal19>        reading ID in per-series write order
//
// Values are stored as `any` and type-asserted internally; tree pointers
// are never returned. Reading rows and index pointers are never mutated
// or deleted.
//
// Funding model: Deposit mirrors initial funding, Paid mirrors all
// allocated inflows (including Deposit, Credits and settlement fees) and
// Claimed mirrors keeper payments. The authoritative spendable amount is
// the banker balance net of other series' reserves. Aggregate counters
// (totalPaid, totalClaimed) avoid scanning all series.
package almanacdb2

import (
	"chain"
	"chain/banker"

	"gno.land/p/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanactypes"
	"gno.land/p/nt/avl/v0"
)

// almanacPkgPath is this realm's registered module path. It must match
// gnomod.toml's `module` and the -pkgpath used at addpkg time. The Onyx
// deployment renames gno.land/p/dev/... and gno.land/r/dev/... into the
// deployer's g1 namespace; update this constant together with them.
const almanacPkgPath = "gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanacdb2"

// journal is the single top-level tree. Package-level so the VM persists
// it across transactions; there are no nested persistent trees.
var journal = avl.NewTree()

// globalNextID allocates the global nonzero reading IDs. It starts at 1
// so every Reading.ID is nonzero by construction.
var globalNextID int64 = 1

// Aggregate counters over all series, maintained without scanning:
// sum(Paid) - sum(Claimed) == totalPaid - totalClaimed.
var totalPaid int64
var totalClaimed int64

// realmAddress is this realm's own address, derived from its registered
// package path. Non-crossing getters need it for banker reads and cannot
// use cur (they have none) nor unsafe.CurrentRealm (which would report
// the caller's realm under borrow rule #2).
var realmAddress = chain.PackageAddress(almanacPkgPath)

// ----------------------------------------
// internal helpers

// getSeries loads the M record. It returns ok=false when the series does
// not exist or the stored value is corrupt.
func getSeries(id string) (almanactypes_v1.Series, bool) {
	v := journal.Get(almanactypes_v1.KeySeries(id))
	if v == nil {
		return almanactypes_v1.Series{}, false
	}
	s, ok := v.(almanactypes_v1.Series)
	return s, ok
}

// saveSeries stores the M record by value.
func saveSeries(s almanactypes_v1.Series) {
	journal.Set(almanactypes_v1.KeySeries(s.Spec.ID), s)
}

// getReading loads the J record.
func getReading(id int64) (almanactypes_v1.Reading, bool) {
	v := journal.Get(almanactypes_v1.KeyReading(id))
	if v == nil {
		return almanactypes_v1.Reading{}, false
	}
	r, ok := v.(almanactypes_v1.Reading)
	return r, ok
}

// saveReading stores the J record by value. Reading rows are immutable
// once written: no caller updates an existing J record.
func saveReading(r almanactypes_v1.Reading) {
	journal.Set(almanactypes_v1.KeyReading(r.ID), r)
}

// bankBalance reads the actual ugnot balance of addr from the bank.
func bankBalance(addr address, denom string) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, denom)
}

// totalReserves is the aggregate allocated-but-unpaid amount across all
// series.
func totalReserves() int64 {
	return totalPaid - totalClaimed
}

// spendableFor is the authoritative spendable amount for one series: the
// realm's banker balance net of other series' reserves (that is, the
// series' own reserves plus the unallocated surplus). Unsolicited sends
// grow the unallocated surplus and are therefore spendable here only
// through this path; they are not reimburseable until credited.
func spendableFor(s almanactypes_v1.Series) int64 {
	bal := bankBalance(realmAddress, almanactypes_v1.DenomUgnot)
	otherReserves := totalReserves() - (s.Paid - s.Claimed)
	return bal - otherReserves
}

// canReimburse reports whether the series' own allocated reserves can pay
// the fixed keeper stipend. Deliberately NOT spendableFor: that amount
// includes the realm's unallocated surplus, which the handoff balance
// invariant locks until a Credit (or settlement fee) allocates it to a
// series — keeping surplus out of this gate is what makes reimbursement
// draw only against amounts allocated to this series.
func canReimburse(s almanactypes_v1.Series) bool {
	return s.Paid-s.Claimed >= almanactypes_v1.ReimbursementStipend
}
