package core

import (
	"chain"
	"chain/runtime"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/codeproof/v1"
	"gno.land/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/registry/v1"
)

type Batch struct {
	ID           string
	Category     string
	Product      string
	Maker        address
	Provider     address
	Expiry       int // YYYYMMDD
	Root         string
	Count        int
	Recalled     bool
	RecallReason string
	Height       int64
}

type Sale struct {
	Outlet address
	Height int64
	H      string
}

type OutletStat struct {
	Sold   int
	Clones int
}

var (
	batches     avl.Tree // batchID -> Batch
	sales       avl.Tree // batchID|index -> Sale
	cloneLog    avl.Tree // batchID|index|pad(n) -> Sale-like (outlet,height)
	cloneCount  avl.Tree // batchID|index -> int
	outletStats avl.Tree // outlet -> OutletStat
	corrections avl.Tree // batchID|pad(n) -> string line
	corrSeq     int
	cloneSeq    int
)

func packKey(batchID string, index int) string { return batchID + "|" + strconv.Itoa(index) }

// Today returns the block date as YYYYMMDD.
func Today() int {
	t := time.Now().UTC()
	return t.Year()*10000 + int(t.Month())*100 + t.Day()
}

func validDate(d int) bool {
	y, m, dd := d/10000, (d/100)%100, d%100
	return y >= 2000 && y <= 2200 && m >= 1 && m <= 12 && dd >= 1 && dd <= 31
}

func getBatch(id string) (Batch, bool) {
	v := batches.Get(id)
	if v == nil {
		return Batch{}, false
	}
	return v.(Batch), true
}

// RegisterBatch records a batch's Merkle root. Makers only. The provider must be an active provider.
func RegisterBatch(cur realm, batchID, category, product string, providerAddr address, expiry int, rootHex string, count int) {
	by := caller(cur)
	if !registry.IsIssuer(by, registry.KindMaker) {
		fail("NOT_ALLOWED")
	}
	if !validID(batchID) {
		fail("BAD_BATCH_ID")
	}
	if !validName(category) || !validName(product) {
		fail("BAD_NAME")
	}
	if !registry.IsIssuer(providerAddr, registry.KindProvider) {
		fail("BAD_PROVIDER")
	}
	if !validDate(expiry) {
		fail("BAD_DATE")
	}
	if !codeproof.IsHashHex(rootHex) {
		fail("BAD_ROOT")
	}
	if count < 1 || count > codeproof.MaxLeaves {
		fail("BAD_COUNT")
	}
	if batches.Has(batchID) {
		fail("EXISTS")
	}
	batches.Set(batchID, Batch{
		ID: batchID, Category: category, Product: product, Maker: by, Provider: providerAddr,
		Expiry: expiry, Root: rootHex, Count: count, Height: runtime.ChainHeight(),
	})
	chain.Emit("BatchRegistered", "batch", batchID, "maker", string(by), "category", category, "count", strconv.Itoa(count))
}

// Sell records the sale of a pack by an active outlet. The first sale sets the
// spent bit and creates a purchase receipt (returns "SOLD"). A duplicate is
// recorded as clone evidence and returns "CLONE" (deliberately not a panic).
func Sell(cur realm, batchID string, index int, hHex, proofHex string) string {
	by := caller(cur)
	if !registry.IsOutlet(by) {
		fail("NOT_ALLOWED")
	}
	b, ok := getBatch(batchID)
	if !ok {
		fail("UNKNOWN_BATCH")
	}
	if index < 0 || index >= b.Count {
		fail("BAD_INDEX")
	}
	if !codeproof.Verify(b.Root, batchID, index, hHex, proofHex) {
		fail("BAD_PROOF")
	}
	if b.Recalled {
		fail("RECALLED")
	}
	if b.Expiry < Today() {
		fail("EXPIRED")
	}
	key := packKey(batchID, index)
	if sales.Has(key) {
		cloneSeq++
		cloneLog.Set(key+"|"+pad(cloneSeq), Sale{Outlet: by, Height: runtime.ChainHeight(), H: hHex})
		n := 0
		if v := cloneCount.Get(key); v != nil {
			n = v.(int)
		}
		cloneCount.Set(key, n+1)
		st := getStat(by)
		st.Clones++
		outletStats.Set(string(by), st)
		first := sales.Get(key).(Sale)
		if first.Outlet != by {
			fs := getStat(first.Outlet) // evidence also counts against the first seller
			fs.Clones++
			outletStats.Set(string(first.Outlet), fs)
		}
		chain.Emit("CloneSuspected", "batch", batchID, "index", strconv.Itoa(index), "outlet", string(by))
		return "CLONE"
	}
	sales.Set(key, Sale{Outlet: by, Height: runtime.ChainHeight(), H: hHex})
	st := getStat(by)
	st.Sold++
	outletStats.Set(string(by), st)
	addReceipt(Receipt{
		Kind: KindPurchase, Settlement: SettleAttested, Issuer: by,
		PurposeHash: sha("legit/goods|" + b.Category),
		Ref:         sha(batchID + "|" + strconv.Itoa(index)),
		Zone:        registry.ZoneOf(by),
	})
	chain.Emit("PackSold", "batch", batchID, "index", strconv.Itoa(index), "outlet", string(by))
	return "SOLD"
}

func getStat(a address) OutletStat {
	v := outletStats.Get(string(a))
	if v == nil {
		return OutletStat{}
	}
	return v.(OutletStat)
}

func canRecall(by address, b Batch) bool {
	if registry.IsIssuer(by, registry.KindRegulator) {
		return true
	}
	return by == b.Maker && registry.IsIssuer(by, registry.KindMaker)
}

// Recall marks a batch recalled. Batch maker or any active regulator.
func Recall(cur realm, batchID, reasonCode string) {
	b, ok := getBatch(batchID)
	if !ok {
		fail("UNKNOWN_BATCH")
	}
	if !canRecall(caller(cur), b) {
		fail("NOT_ALLOWED")
	}
	if !validCode(reasonCode) {
		fail("BAD_REASON")
	}
	b.Recalled, b.RecallReason = true, reasonCode
	batches.Set(batchID, b)
	chain.Emit("BatchRecalled", "batch", batchID, "reason", reasonCode, "by", string(caller(cur)))
}

func Unrecall(cur realm, batchID string) {
	b, ok := getBatch(batchID)
	if !ok {
		fail("UNKNOWN_BATCH")
	}
	if !canRecall(caller(cur), b) {
		fail("NOT_ALLOWED")
	}
	b.Recalled, b.RecallReason = false, ""
	batches.Set(batchID, b)
	chain.Emit("BatchUnrecalled", "batch", batchID, "by", string(caller(cur)))
}

// CorrectBatch lets the maker fix expiry or provider. Every correction is logged.
func CorrectBatch(cur realm, batchID, field, value string) {
	b, ok := getBatch(batchID)
	if !ok {
		fail("UNKNOWN_BATCH")
	}
	by := caller(cur)
	if by != b.Maker || !registry.IsIssuer(by, registry.KindMaker) {
		fail("NOT_ALLOWED")
	}
	var old string
	switch field {
	case "expiry":
		d, err := strconv.Atoi(value)
		if err != nil || !validDate(d) {
			fail("BAD_DATE")
		}
		old = strconv.Itoa(b.Expiry)
		b.Expiry = d
	case "provider":
		p := address(value)
		if !p.IsValid() || !registry.IsIssuer(p, registry.KindProvider) {
			fail("BAD_PROVIDER")
		}
		old = string(b.Provider)
		b.Provider = p
	default:
		fail("BAD_FIELD")
	}
	batches.Set(batchID, b)
	corrSeq++
	corrections.Set(batchID+"|"+pad(corrSeq), ufmt.Sprintf("height=%d|field=%s|old=%s|new=%s", runtime.ChainHeight(), field, old, value))
	chain.Emit("BatchCorrected", "batch", batchID, "field", field, "old", old, "new", value)
}

// ---------- goods reads ----------

func cloneN(batchID string, index int) int {
	if v := cloneCount.Get(packKey(batchID, index)); v != nil {
		return v.(int)
	}
	return 0
}

// CheckHash returns the verification status (CLAUDE.md 6.3, exact strings, in priority order).
// providerOnLabel is the provider name printed on the label; empty skips that check.
func CheckHash(batchID string, index int, hHex, proofHex, providerOnLabel string) string {
	b, ok := getBatch(batchID)
	if !ok {
		return "UNKNOWN_BATCH"
	}
	if index < 0 || index >= b.Count || !codeproof.Verify(b.Root, batchID, index, hHex, proofHex) {
		return "BAD_CODE"
	}
	if providerOnLabel != "" && providerOnLabel != registry.NameOf(b.Provider) {
		return "WRONG_PROVIDER"
	}
	if b.Recalled {
		return "RECALLED|" + b.RecallReason
	}
	if b.Expiry < Today() {
		return "EXPIRED"
	}
	if n := cloneN(batchID, index); n > 0 {
		return "SUSPECTED_CLONE|" + strconv.Itoa(n)
	}
	if v := sales.Get(packKey(batchID, index)); v != nil {
		s := v.(Sale)
		return "VERIFIED_SALE|" + registry.NameOf(s.Outlet) + "|" + strconv.Itoa(int(s.Height))
	}
	return "VERIFIED_CODE_UNSOLD"
}

// SoldCodeHash returns the code hash of a sold pack, or "".
func SoldCodeHash(batchID string, index int) string {
	if v := sales.Get(packKey(batchID, index)); v != nil {
		return v.(Sale).H
	}
	return ""
}

// SoldBy returns the outlet that sold a pack, or "".
func SoldBy(batchID string, index int) address {
	if v := sales.Get(packKey(batchID, index)); v != nil {
		return v.(Sale).Outlet
	}
	return ""
}

// CloneLog lists conflicting-sale evidence as "outlet|height" lines (max 20).
func CloneLog(batchID string, index int) string {
	key := packKey(batchID, index)
	out := ""
	n := 0
	cloneLog.Iterate(key+"|", key+"}", func(k string, v any) bool {
		s := v.(Sale)
		out += string(s.Outlet) + "|" + strconv.Itoa(int(s.Height)) + "\n"
		n++
		return n >= pageSize
	})
	return out
}

// OutletStats returns "sold=N|clones=N".
func OutletStats(addr address) string {
	s := getStat(addr)
	return ufmt.Sprintf("sold=%d|clones=%d", s.Sold, s.Clones)
}

// BatchInfo returns a batch copy.
func BatchInfo(batchID string) (Batch, bool) { return getBatch(batchID) }

// Corrections lists the correction log of a batch (max 20 lines).
func Corrections(batchID string) string {
	out := ""
	n := 0
	corrections.Iterate(batchID+"|", batchID+"}", func(k string, v any) bool {
		out += v.(string) + "\n"
		n++
		return n >= pageSize
	})
	return out
}
