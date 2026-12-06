package bureau404

import (
	"chain"
)

// pool.gno is the Witness Pool: single-use, revocable witness offers left by
// citizens who hold a file for a permit, claimed by any other citizen who
// appeals with the witness "POOL".
//
// Invariants (DESIGN_V2 section 4.3):
//  1. Every pool write is signed by a user (signer); relays are refused.
//  2. A witness must hold a file (rejected or approved) for the permit.
//  3. A claim scans at most PoolScanLimit entries from the head of the
//     permit's range and skips the claimant's own offers.
//  4. An offer is removed in the transaction that approves the appeal.
//  5. Answers are judged before the pool is touched; a wrong appeal never
//     consumes an offer, and an empty pool is an ERROR that records nothing.
//  6. RevokePoolWitness removes all of the caller's open offers at once.
//  7. At most MaxPoolCount open offers per witness and permit, MaxPoolSize
//     per permit, MaxPoolCount per call.

// poolKey is the pool key of offer seq for permit idx.
func poolKey(idx int, seq int) string {
	return itoa(idx) + "/" + pad(seq)
}

// poolRange is the key range [start, end) of permit idx: every key starts
// with "<idx>/", and "/" sorts just before "0".
func poolRange(idx int) (string, string) {
	return itoa(idx) + "/", itoa(idx) + "0"
}

// findPoolOffer returns the key and witness of the oldest open offer for
// permit idx whose witness is not who, or "" if none is found within
// PoolScanLimit entries. Read-only.
func findPoolOffer(idx int, who address) (string, address) {
	start, end := poolRange(idx)
	var key string
	var witness address
	scanned := 0
	pool.Iterate(start, end, func(k string, v any) bool {
		scanned++
		if a := v.(address); a != who {
			key, witness = k, a
			return true
		}
		return scanned >= PoolScanLimit
	})
	return key, witness
}

// removePoolOffer deletes one open offer, owned by the file wApp.
func removePoolOffer(idx int, key string, wApp *application) {
	if _, removed := pool.Remove(key); removed {
		poolCount[idx]--
	}
	kept := make([]string, 0, len(wApp.PoolOffers))
	for _, k := range wApp.PoolOffers {
		if k != key {
			kept = append(kept, k)
		}
	}
	wApp.PoolOffers = kept
}

// OfferPoolWitness leaves count single-use witness offers (1 to 5) in the
// permit's Witness Pool, signed by the caller, who must hold a file for the
// permit. Any other citizen may claim one by appealing with the witness
// "POOL". Offers stay open until claimed or withdrawn.
func OfferPoolWitness(cur realm, permitID string, count int) string {
	caller, ok := signer(cur)
	if !ok {
		return "ERROR:USER_SIGNATURE_REQUIRED"
	}
	p, idx, ok := lookupPermit(permitID)
	if !ok {
		return "ERROR:UNKNOWN_PERMIT"
	}
	if !isOpen(p, blockTime()) {
		return "ERROR:NOT_YET_OPEN opens_at=" + i64toa(p.OpensAt)
	}
	app := getApplication(idx, caller)
	if app == nil {
		return "ERROR:WITNESS_NOT_REJECTED"
	}
	if count < 1 || count > MaxPoolCount {
		return "ERROR:BAD_COUNT"
	}
	if len(app.PoolOffers)+count > MaxPoolCount {
		return "ERROR:POOL_OFFER_LIMIT"
	}
	if poolCount[idx]+count > MaxPoolSize {
		return "ERROR:POOL_FULL"
	}
	for i := 0; i < count; i++ {
		poolSeq++
		key := poolKey(idx, poolSeq)
		pool.Set(key, caller)
		app.PoolOffers = append(app.PoolOffers, key)
		poolCount[idx]++
	}
	chain.Emit("BureauPoolOffered",
		"permit", p.ID, "witness", caller.String(), "count", itoa(count), "pool", itoa(poolCount[idx]))
	return "OFFERED permit=" + p.ID + " count=" + itoa(count) + " active=" + itoa(len(app.PoolOffers)) +
		" pool=" + itoa(poolCount[idx])
}

// RevokePoolWitness withdraws all of the caller's open offers for a permit,
// immediately. Claimed offers are already gone.
func RevokePoolWitness(cur realm, permitID string) string {
	caller, ok := signer(cur)
	if !ok {
		return "ERROR:USER_SIGNATURE_REQUIRED"
	}
	p, idx, ok := lookupPermit(permitID)
	if !ok {
		return "ERROR:UNKNOWN_PERMIT"
	}
	if !isOpen(p, blockTime()) {
		return "ERROR:NOT_YET_OPEN opens_at=" + i64toa(p.OpensAt)
	}
	app := getApplication(idx, caller)
	if app == nil || len(app.PoolOffers) == 0 {
		return "REVOKED:NONE"
	}
	n := 0
	for _, k := range app.PoolOffers {
		if _, removed := pool.Remove(k); removed {
			poolCount[idx]--
			n++
		}
	}
	app.PoolOffers = nil
	chain.Emit("BureauPoolRevoked",
		"permit", p.ID, "witness", caller.String(), "count", itoa(n))
	return "REVOKED count=" + itoa(n)
}
