// Package latch — Gate A: honest pay-to-unlock receipt (model B).
// NOT a secret vault. Body stays off-chain; chain stores hash, teaser, price,
// and Paid receipts. Source tab shows all state. Payment pays the author.
package latch

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
)

type Item struct {
	Slug        string
	PriceUgnot  int64
	Teaser      string
	ContentHash string // sha256 hex of off-chain body (informational)
	ContentURL  string // where the body lives (may be public)
	Author      address
	PayerCount  int
	TotalPaid   int64
}

var (
	bySlug map[string]*Item
	order  []string          // slug order for listing
	paid   map[string]bool   // slug|addr -> true
	payers map[string]string // slug -> newline list of addrs (simple)
)

func init() {
	bySlug = map[string]*Item{}
	paid = map[string]bool{}
	payers = map[string]string{}
}

// Post publishes a gated item. Caller becomes author.
func Post(cur realm, slug string, priceUgnot int64, teaser string, contentHash string, contentURL string) string {
	runtime.AssertOriginCall()
	if slug == "" || len(slug) > 64 {
		return "error: bad slug"
	}
	if priceUgnot <= 0 {
		return "error: price must be > 0"
	}
	if len(teaser) > 500 || len(contentHash) > 128 || len(contentURL) > 300 {
		return "error: field too long"
	}
	if _, exists := bySlug[slug]; exists {
		return "error: slug taken"
	}
	author := cur.Previous().Address()
	it := &Item{
		Slug:        slug,
		PriceUgnot:  priceUgnot,
		Teaser:      teaser,
		ContentHash: contentHash,
		ContentURL:  contentURL,
		Author:      author,
	}
	bySlug[slug] = it
	order = append(order, slug)
	return "posted:" + slug
}

// Unlock pays the author at least the item price via -send ugnot.
// Records an on-chain Paid receipt for the caller. Does not hide Source data.
func Unlock(cur realm, slug string) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	it, ok := bySlug[slug]
	if !ok {
		return "error: unknown slug"
	}
	caller := cur.Previous().Address()
	key := slug + "|" + caller.String()
	if paid[key] {
		return "error: already paid"
	}
	sent := unsafe.OriginSend()
	amount := sent.AmountOf("ugnot")
	if int64(amount) < it.PriceUgnot {
		return "error: need " + strconv.FormatInt(it.PriceUgnot, 10) + "ugnot, got " + strconv.FormatInt(int64(amount), 10)
	}
	// Coins from -send landed on this realm; forward price to author; leftover stays (or refund full excess).
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	pkg := cur.Address()
	pay := chain.Coins{{"ugnot", it.PriceUgnot}}
	bk.SendCoins(pkg, it.Author, pay)
	// refund excess to caller
	excess := int64(amount) - it.PriceUgnot
	if excess > 0 {
		bk.SendCoins(pkg, caller, chain.Coins{{"ugnot", excess}})
	}
	paid[key] = true
	it.PayerCount++
	it.TotalPaid += it.PriceUgnot
	payers[slug] = payers[slug] + caller.String() + "\n"
	return "paid:" + slug
}

func Paid(slug string, addr string) bool {
	return paid[slug+"|"+addr]
}

func Count() int {
	return len(order)
}

func Render(path string) string {
	out := "# Latch\n\n"
	out += "**Honest model (Gate A):** this is **not** a secret vault. "
	out += "On-chain state is public via Source. You buy a **Paid receipt** and the author is paid in GNOT. "
	out += "Off-chain body is referenced by hash/URL; verify the hash yourself.\n\n"

	if path == "" {
		out += "## Items (" + strconv.Itoa(len(order)) + ")\n\n"
		if len(order) == 0 {
			out += "_None yet._\n"
			return out
		}
		for _, s := range order {
			it := bySlug[s]
			out += "- [`" + s + "`](" + s + ") — " + strconv.FormatInt(it.PriceUgnot, 10) + " ugnot — paid by " + strconv.Itoa(it.PayerCount) + "\n"
		}
		out += "\nOpen `/<slug>` on this realm path for detail.\n"
		return out
	}

	it, ok := bySlug[path]
	if !ok {
		return out + "Unknown item `" + path + "`.\n"
	}
	out += "## `" + it.Slug + "`\n\n"
	out += it.Teaser + "\n\n"
	out += "- **price:** " + strconv.FormatInt(it.PriceUgnot, 10) + " ugnot\n"
	out += "- **author:** `" + it.Author.String() + "`\n"
	out += "- **content hash:** `" + it.ContentHash + "`\n"
	out += "- **content URL:** " + it.ContentURL + "\n"
	out += "- **paid receipts:** " + strconv.Itoa(it.PayerCount) + "\n"
	out += "- **total paid to author:** " + strconv.FormatInt(it.TotalPaid, 10) + " ugnot\n\n"
	out += "### How to pay\n\n"
	out += "Call `Unlock` with `-send <price>ugnot` (Actions tab / gnokey). "
	out += "After payment your address appears below.\n\n"
	out += "### Payers\n\n"
	p := payers[path]
	if p == "" {
		out += "_Nobody yet._\n"
	} else {
		out += "```\n" + p + "```\n"
	}
	return out
}
