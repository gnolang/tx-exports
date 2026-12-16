// Package tabkeeper2 is a split-the-bill escrow for a tavern table.
//
// The host opens a tab for a fixed total split into equal shares.
// Each guest pays exactly one share in ugnot; the coins sit in the
// realm until the tab is full, then the whole total is paid out to
// the host in the same transaction. The host can cancel an unfilled
// tab, which refunds every payer. No partial payments, no double
// payments, no payout before the tab is full.
package tabkeeper2

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

type Tab struct {
	ID      int
	Host    address
	Title   string
	Total   int64 // ugnot
	Share   int64 // ugnot per guest
	Shares  int
	Paid    int
	Payers  []address
	Settled bool
	Closed  bool // cancelled by host, payers refunded
}

var tabs []*Tab

// OpenTab creates a tab. total must divide evenly into shares so
// every guest pays the same amount; the host does not pay a share.
func OpenTab(cur realm, title string, total int64, shares int) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call accepted")
	}
	title = strings.TrimSpace(title)
	if title == "" || len(title) > 80 {
		panic("title must be 1-80 chars")
	}
	if total <= 0 {
		panic("total must be positive")
	}
	if shares < 2 || shares > 50 {
		panic("shares must be 2-50")
	}
	if total%int64(shares) != 0 {
		panic("total must divide evenly into shares")
	}
	tab := &Tab{
		ID: len(tabs), Host: cur.Previous().Address(), Title: title,
		Total: total, Share: total / int64(shares), Shares: shares,
	}
	tabs = append(tabs, tab)
	return tab.ID
}

// PayShare pays exactly one share of tab id. When the last share
// lands, the full total is sent to the host atomically.
func PayShare(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call accepted")
	}
	tab := getTab(id)
	if tab.Settled || tab.Closed {
		panic("tab is closed")
	}
	caller := cur.Previous().Address()
	for _, p := range tab.Payers {
		if p == caller {
			panic("already paid a share")
		}
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != tab.Share {
		panic("send exactly one share in ugnot")
	}
	tab.Payers = append(tab.Payers, caller)
	tab.Paid++
	if tab.Paid == tab.Shares {
		tab.Settled = true
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), tab.Host, chain.Coins{{"ugnot", tab.Total}})
	}
}

// CancelTab lets the host close an unfilled tab and refunds payers.
func CancelTab(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call accepted")
	}
	tab := getTab(id)
	if cur.Previous().Address() != tab.Host {
		panic("only the host can cancel")
	}
	if tab.Settled || tab.Closed {
		panic("tab is closed")
	}
	tab.Closed = true
	if tab.Paid > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		for _, p := range tab.Payers {
			b.SendCoins(cur.Address(), p, chain.Coins{{"ugnot", tab.Share}})
		}
	}
}

func getTab(id int) *Tab {
	if id < 0 || id >= len(tabs) {
		panic("no such tab")
	}
	return tabs[id]
}

// TabCount returns how many tabs exist.
func TabCount() int { return len(tabs) }

// Render lists tabs as markdown for gnoweb.
func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# TabKeeper — split the tavern bill, on-chain\n\n")
	sb.WriteString("Host opens a tab, guests each pay one equal share in ugnot, ")
	sb.WriteString("the realm holds the coins and pays the host only when the tab is full. ")
	sb.WriteString("Cancel before it fills and every payer is refunded.\n\n")
	if len(tabs) == 0 {
		sb.WriteString("No tabs yet. Open one with OpenTab(title, totalUgnot, shares).\n")
		return sb.String()
	}
	for _, t := range tabs {
		status := "open"
		if t.Settled {
			status = "settled — host paid"
		} else if t.Closed {
			status = "cancelled — payers refunded"
		}
		sb.WriteString("## Tab " + strconv.Itoa(t.ID) + ": " + t.Title + "\n\n")
		sb.WriteString("- Host: " + string(t.Host) + "\n")
		sb.WriteString("- Total: " + strconv.FormatInt(t.Total, 10) + " ugnot, " +
			strconv.Itoa(t.Shares) + " shares of " + strconv.FormatInt(t.Share, 10) + " ugnot\n")
		sb.WriteString("- Paid: " + strconv.Itoa(t.Paid) + "/" + strconv.Itoa(t.Shares) + " — " + status + "\n\n")
	}
	return sb.String()
}
