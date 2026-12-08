// Package splittab implements a split-bill escrow realm for the
// Gnome Tavern Hackathon (Gno.land).
//
// A host creates a tab with a title, a list of participants and a total
// in ugnot. The total is split equally; the rounding remainder is added
// to the host's share. Each participant pays their share into the realm.
// The host claims the escrow once everyone has paid, or after the
// deadline (partial claim). The host can cancel the tab before claiming,
// refunding everyone who already paid.
//
// Example usage (via gnokey maketx call):
//
//	// Host creates a tab of 100ugnot for Alice, Bob and themself, 7 day deadline.
//	// The host is a participant too: share is 33ugnot each, host pays 34ugnot
//	// (share + 1ugnot rounding remainder). Participants are one
//	// comma-separated string, because maketx call cannot pass slices.
//	splittab.CreateTab("Dinner at the Tavern", "g1...host,g1...alice,g1...bob", 100, 7)
//
//	// Alice pays her 33ugnot share, Bob pays his 33ugnot, host pays 34ugnot.
//	splittab.Pay(1) // -send 33ugnot
//
//	// Host claims the 100ugnot once everyone paid (or after deadline).
//	splittab.Claim(1)
//
//	// Host cancels before claiming: every payer is refunded in full.
//	splittab.Cancel(1)
package splittab

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const ugnot = "ugnot"

var (
	tabs    avl.Tree // id -> *Tab
	counter int
)

// Tab is one split-bill tab.
type Tab struct {
	id           int
	title        string
	host         address
	participants []address
	total        int64
	share        int64
	remainder    int64
	paid         []address
	deadline     time.Time
	status       string // open, claimed, cancelled
	collected    int64
}

// CreateTab creates a new tab. The caller becomes the host and must be
// listed among the participants: everyone splitting the bill pays,
// the host pays share + rounding remainder. Participants are passed as
// one comma-separated string of bech32 addresses, because maketx call
// cannot pass slice arguments. Returns the new tab ID.
func CreateTab(cur realm, title string, participantsStr string, total int64, deadlineDays int) int {
	caller := cur.Previous().Address()
	require(title != "", "title required")
	require(len(title) <= 120, "title too long")
	participants, err := parseAddresses(participantsStr)
	require(err == nil, "invalid participant address")
	require(len(participants) >= 1, "at least one participant required")
	require(len(participants) <= 20, "at most 20 participants")
	require(total > 0, "total must be positive")
	require(total >= int64(len(participants)), "total smaller than participant count")
	require(deadlineDays >= 1 && deadlineDays <= 30, "deadline must be 1-30 days")
	require(containsAddress(participants, caller), "host must be a participant")
	for i, p := range participants {
		require(p != address(""), "empty participant address")
		for j := i + 1; j < len(participants); j++ {
			require(p != participants[j], "duplicate participant")
		}
	}

	n := int64(len(participants))
	share := total / n
	remainder := total - share*n
	tab := &Tab{
		id:           counter + 1,
		title:        title,
		host:         caller,
		participants: participants,
		total:        total,
		share:        share,
		remainder:    remainder,
		paid:         nil,
		deadline:     time.Now().Add(time.Duration(deadlineDays) * 24 * time.Hour),
		status:       "open",
		collected:    0,
	}
	counter++
	tabs.Set(strconv.Itoa(tab.id), tab)
	return tab.id
}

// Pay pays the caller's share into the tab escrow. The exact share must
// be sent with the call (host pays share + remainder).
func Pay(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	tab := mustGet(id)
	caller := cur.Previous().Address()
	require(tab.status == "open", "tab is not open")
	require(isParticipant(tab, caller), "caller is not a participant")
	require(!hasPaid(tab, caller), "already paid")
	due := dueAmount(tab, caller)
	sent := unsafe.OriginSend()
	require(len(sent) == 1, "send exactly one coin type")
	require(sent[0].Denom == ugnot, "only ugnot accepted")
	require(sent[0].Amount == due, "must send exactly your share")
	tab.paid = append(tab.paid, caller)
	tab.collected += due
	tabs.Set(strconv.Itoa(tab.id), tab)
}

// Claim sends the collected escrow to the host. Requires every
// participant to have paid, or the deadline to have passed (partial
// claim: the host receives only what was collected).
func Claim(cur realm, id int) {
	tab := mustGet(id)
	caller := cur.Previous().Address()
	require(tab.status == "open", "tab is not open")
	require(caller == tab.host, "only the host can claim")
	require(allPaid(tab) || time.Now().After(tab.deadline), "not all paid and deadline not reached")
	require(tab.collected > 0, "nothing collected to claim")
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	require(banker_.GetCoin(realmAddr, ugnot) >= tab.collected, "escrow balance short")
	banker_.SendCoins(realmAddr, tab.host, chain.Coins{chain.NewCoin(ugnot, tab.collected)})
	tab.status = "claimed"
	tabs.Set(strconv.Itoa(tab.id), tab)
}

// Cancel cancels an open tab and refunds every participant who already
// paid, in full. Only the host can cancel, and only before claiming.
func Cancel(cur realm, id int) {
	tab := mustGet(id)
	caller := cur.Previous().Address()
	require(tab.status == "open", "tab is not open")
	require(caller == tab.host, "only the host can cancel")
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	for _, p := range tab.paid {
		amount := dueAmount(tab, p)
		require(banker_.GetCoin(realmAddr, ugnot) >= amount, "escrow balance short")
		banker_.SendCoins(realmAddr, p, chain.Coins{chain.NewCoin(ugnot, amount)})
	}
	tab.status = "cancelled"
	tabs.Set(strconv.Itoa(tab.id), tab)
}

// TabSummary returns a one-line summary of a tab.
func TabSummary(id int) string {
	tab := mustGet(id)
	return tab.String()
}

// Render returns a list of tabs for the homepage, and tab details when
// specifying a tab ID.
func Render(path string) string {
	if path == "" { // home
		output := "# SplitTab\n\nSplit bills on-chain. Create a tab, everyone pays their share, the host claims the pot.\n\n"
		size := tabs.Size()
		if size == 0 {
			return output + "No tabs yet.\n"
		}
		max := 10
		tabs.ReverseIterateByOffset(size-max, max, func(key string, value any) bool {
			tab := value.(*Tab)
			output += ufmt.Sprintf("- #%s: %s — %dugnot total, %d/%d paid, %s\n",
				key, sanitize.InlineText(tab.title), tab.total, len(tab.paid), len(tab.participants), tab.status)
			return false
		})
		return output
	}
	tab := tabs.Get(path)
	if tab == nil {
		return "404"
	}
	return tab.(*Tab).String()
}

// String renders one tab as markdown. Titles are sanitized: Render input
// and stored titles are attacker-controlled.
func (t Tab) String() string {
	paidList := "-"
	if len(t.paid) > 0 {
		paidList = ""
		for _, p := range t.paid {
			paidList += ufmt.Sprintf("  - %s (paid)\n", p.String())
		}
	}
	return ufmt.Sprintf(`# Tab #%d: %s
- status: %s
- host: %s
- total: %dugnot
- share: %dugnot each (host pays %dugnot incl. remainder)
- participants: %d
- paid: %d
- collected: %dugnot
- deadline: %s
%s`, t.id, sanitize.InlineText(t.title), t.status, t.host.String(),
		t.total, t.share, t.share+t.remainder, len(t.participants),
		len(t.paid), t.collected, t.deadline.Format(time.RFC3339), paidList)
}

// dueAmount returns what a participant owes: the equal share, plus the
// rounding remainder for the host.
func dueAmount(t *Tab, who address) int64 {
	if who == t.host {
		return t.share + t.remainder
	}
	return t.share
}

func isParticipant(t *Tab, who address) bool {
	return containsAddress(t.participants, who)
}

func hasPaid(t *Tab, who address) bool {
	return containsAddress(t.paid, who)
}

func allPaid(t *Tab) bool {
	return len(t.paid) == len(t.participants)
}

func containsAddress(list []address, who address) bool {
	for _, a := range list {
		if a == who {
			return true
		}
	}
	return false
}

// parseAddresses parses a comma-separated list of bech32 addresses.
func parseAddresses(s string) ([]address, error) {
	var ret []address
	for _, str := range strings.Split(s, ",") {
		addr := address(strings.TrimSpace(str))
		if !addr.IsValid() {
			return nil, errors.New("invalid address")
		}
		ret = append(ret, addr)
	}
	return ret, nil
}

func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}

func mustGet(id int) *Tab {
	key := strconv.Itoa(id)
	tab := tabs.Get(key)
	if tab == nil {
		panic("unknown tab ID")
	}
	return tab.(*Tab)
}
