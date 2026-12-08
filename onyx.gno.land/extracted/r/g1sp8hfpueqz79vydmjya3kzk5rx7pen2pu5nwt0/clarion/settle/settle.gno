// Package settle (r/clarion/settle) resolves price questions for
// prediction markets and anything else that pays out on "was X above Y at
// block N". A market calls Resolve once its close block has passed and
// gets a YES/NO answer backed by Clarion's staked oracle, plus a proof
// page anyone can open.
//
// Integrating takes one import and one call:
//
//	import "gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/settle"
//
//	yes, price, id := settle.Resolve(cross(cur), "GNOT/USD", 150_000_000, closeHeight)
//
// The first resolution of a question is final. Asking again returns the
// same stored answer, so a market cannot shop around for a better price
// by resolving twice.
package settle

import (
	"chain/runtime"
	"strconv"

	oracle "gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/oracle/v3"
	"gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/registry"
	"gno.land/p/nt/avl/v0"
)

type Resolution struct {
	ID          uint64
	Consumer    string // realm (or user) that asked
	Symbol      string
	Threshold   int64 // YES means price >= Threshold
	CloseHeight int64
	Price       int64 // oracle price used
	PricedAt    int64 // height that price was published
	Yes         bool
	ResolvedAt  int64
}

var (
	byKey  avl.Tree // consumer|symbol|threshold|close -> *Resolution
	byID   avl.Tree // padded id -> *Resolution
	nextID uint64
)

// Resolve answers "was symbol >= threshold at closeHeight?" for the calling
// realm. It panics, rather than guessing, if the close block has not passed
// yet or the oracle had no fresh quorum price at that block.
func Resolve(cur realm, symbol string, threshold int64, closeHeight int64) (yes bool, price int64, id uint64) {
	if !cur.IsCurrent() {
		panic("clarion/settle: spoofed realm")
	}
	if threshold <= 0 {
		panic("clarion/settle: threshold must be positive")
	}
	if closeHeight >= runtime.ChainHeight() {
		panic("clarion/settle: market has not closed yet")
	}
	prev := cur.Previous()
	consumer := prev.PkgPath()
	if consumer == "" {
		consumer = prev.Address().String()
	}
	k := consumer + "|" + symbol + "|" + strconv.FormatInt(threshold, 10) + "|" + strconv.FormatInt(closeHeight, 10)
	if v := byKey.Get(k); v != nil {
		r := v.(*Resolution)
		return r.Yes, r.Price, r.ID
	}

	p, at, ok := oracle.GetPriceAt(symbol, closeHeight)
	if !ok {
		panic("clarion/settle: no fresh quorum price for " + symbol + " at block " + strconv.FormatInt(closeHeight, 10))
	}
	r := &Resolution{
		ID: nextID, Consumer: consumer, Symbol: symbol, Threshold: threshold, CloseHeight: closeHeight,
		Price: p, PricedAt: at, Yes: p >= threshold, ResolvedAt: runtime.ChainHeight(),
	}
	nextID++
	byKey.Set(k, r)
	byID.Set(pad(r.ID), r)
	registry.Record(cross(cur), consumer, "oracle")
	return r.Yes, r.Price, r.ID
}

// Get returns a stored resolution by id.
func Get(id uint64) (Resolution, bool) {
	v := byID.Get(pad(id))
	if v == nil {
		return Resolution{}, false
	}
	return *v.(*Resolution), true
}

// GetRecord returns a resolution as one plain string, for clients reading
// through vm/qeval: consumer|symbol|threshold|closeHeight|price|pricedAt|yes|resolvedAt
func GetRecord(id uint64) (record string, ok bool) {
	r, ok := Get(id)
	if !ok {
		return "", false
	}
	yes := "false"
	if r.Yes {
		yes = "true"
	}
	return r.Consumer + "|" + r.Symbol + "|" + i64(r.Threshold) + "|" + i64(r.CloseHeight) + "|" +
		i64(r.Price) + "|" + i64(r.PricedAt) + "|" + yes + "|" + i64(r.ResolvedAt), true
}

// Verify re-checks a stored resolution against the oracle's history. True
// means the answer still matches what the oracle published at that block.
func Verify(id uint64) bool {
	r, ok := Get(id)
	if !ok {
		return false
	}
	p, at, ok := oracle.GetPriceAt(r.Symbol, r.CloseHeight)
	return ok && p == r.Price && at == r.PricedAt && (p >= r.Threshold) == r.Yes
}

func Render(path string) string {
	if path != "" {
		id, err := strconv.ParseUint(path, 10, 64)
		if err != nil {
			return "# Not found"
		}
		r, ok := Get(id)
		if !ok {
			return "# Resolution " + path + " not found"
		}
		ans := "NO"
		if r.Yes {
			ans = "YES"
		}
		out := "# Resolution #" + path + ": " + ans + "\n\n"
		out += "**Question:** was `" + r.Symbol + "` at or above " + fixed(r.Threshold) + " at block " + i64(r.CloseHeight) + "?  \n"
		out += "**Asked by:** `" + r.Consumer + "`  \n"
		out += "**Oracle price used:** " + fixed(r.Price) + " (published at block " + i64(r.PricedAt) + ")  \n"
		out += "**Resolved at block** " + i64(r.ResolvedAt) + "\n\n"
		if Verify(id) {
			out += "✓ re-checked against the oracle's history in the VM on this view\n"
		} else {
			out += "✗ does not match the oracle's history\n"
		}
		return out
	}
	out := "# Clarion Settle\n\nYES/NO resolution for prediction markets, backed by Clarion's staked oracle. First answer is final.\n\n"
	if nextID == 0 {
		return out + "_No resolutions yet._\n"
	}
	out += "| # | consumer | question | answer |\n|---|---|---|---|\n"
	shown := 0
	byID.ReverseIterate("", "", func(_ string, v interface{}) bool {
		r := v.(*Resolution)
		ans := "NO"
		if r.Yes {
			ans = "YES"
		}
		out += "| [" + strconv.FormatUint(r.ID, 10) + "](:" + strconv.FormatUint(r.ID, 10) + ") | `" + r.Consumer + "` | " +
			r.Symbol + " ≥ " + fixed(r.Threshold) + " at " + i64(r.CloseHeight) + " | " + ans + " |\n"
		shown++
		return shown >= 25
	})
	return out
}

func pad(n uint64) string {
	s := strconv.FormatUint(n, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

func i64(v int64) string { return strconv.FormatInt(v, 10) }

func fixed(v int64) string {
	whole := v / 100_000_000
	frac := v % 100_000_000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		fs := strconv.FormatInt(frac+100_000_000, 10)[1:]
		for len(fs) > 0 && fs[len(fs)-1] == '0' {
			fs = fs[:len(fs)-1]
		}
		s += "." + fs
	}
	return s
}

func heightNow() int64 { return runtime.ChainHeight() }
