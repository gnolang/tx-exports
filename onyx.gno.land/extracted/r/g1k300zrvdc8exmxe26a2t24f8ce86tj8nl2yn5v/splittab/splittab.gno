// Package splittab is SplitTab: group bill splitting that lives entirely
// in a Gno realm.
//
// One person pays the whole bill up front (dinner, a trip, a shared
// subscription). They open a "tab" here, list what each friend owes, seal
// the tab, and friends settle their share in ugnot through the realm.
// Every payment is forwarded to the organizer in the same transaction —
// the realm never custodies funds — and the public Render page always
// shows who has paid and who still owes, so nobody has to chase anyone
// in a group chat.
//
// Built for the Gnome Tavern Hackathon (Gno.land / DoraHacks).
// Unofficial entry; not affiliated with Gno.land or DoraHacks.
package splittab

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// Denom is the only coin SplitTab moves.
const Denom = "ugnot"

// Limits keep a single tab cheap to render and hard to spam.
const (
	MaxTitleLen = 80
	MaxNoteLen  = 280
	MaxNameLen  = 40
	MaxShares   = 50
)

// Share is one person's slice of a tab.
type Share struct {
	Who  address
	Name string
	Due  int64 // ugnot owed
	Paid int64 // ugnot settled so far
}

// Tab is one shared bill.
type Tab struct {
	ID        int
	Title     string
	Note      string
	Organizer address
	Total     int64 // full bill, ugnot; organizer absorbs Total - sum(Due)
	Shares    []Share
	Sealed    bool // shares frozen; payments open
	Cancelled bool
}

var (
	tabs   []*Tab
	nextID = 1
)

// --- helpers ---------------------------------------------------------------

func caller(cur realm) address {
	return cur.Previous().Address()
}

func mustNoCoins() {
	if len(unsafe.OriginSend()) != 0 {
		panic("splittab: do not attach coins to this call")
	}
}

func getTab(id int) *Tab {
	if id < 1 || id > len(tabs) {
		panic("splittab: no such tab")
	}
	return tabs[id-1]
}

func (t *Tab) shareIndex(who address) int {
	for i := range t.Shares {
		if t.Shares[i].Who == who {
			return i
		}
	}
	return -1
}

func (t *Tab) dueTotal() int64 {
	var sum int64
	for _, s := range t.Shares {
		sum += s.Due
	}
	return sum
}

func (t *Tab) paidTotal() int64 {
	var sum int64
	for _, s := range t.Shares {
		sum += s.Paid
	}
	return sum
}

func clean(s string, max int) string {
	s = strings.TrimSpace(s)
	if len(s) > max {
		panic("splittab: text too long")
	}
	// Keep Render markdown safe from table-breaking input.
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "\n", " ")
	return s
}

// --- crossing functions ----------------------------------------------------

// CreateTab opens a new tab. The caller is the organizer: the person who
// already paid the bill. totalUgnot is the full bill; whatever the shares
// do not cover is the organizer's own slice. Returns the tab ID.
func CreateTab(cur realm, title string, totalUgnot int64, note string) int {
	mustNoCoins()
	title = clean(title, MaxTitleLen)
	if title == "" {
		panic("splittab: title required")
	}
	if totalUgnot <= 0 {
		panic("splittab: total must be positive")
	}
	t := &Tab{
		ID:        nextID,
		Title:     title,
		Note:      clean(note, MaxNoteLen),
		Organizer: caller(cur),
		Total:     totalUgnot,
	}
	nextID++
	tabs = append(tabs, t)
	return t.ID
}

// AddShare adds one person's slice. Organizer only, before sealing.
// One share per address; the organizer cannot owe themselves.
func AddShare(cur realm, tabID int, who address, name string, dueUgnot int64) {
	mustNoCoins()
	t := getTab(tabID)
	if caller(cur) != t.Organizer {
		panic("splittab: only the organizer adds shares")
	}
	if t.Sealed || t.Cancelled {
		panic("splittab: tab is frozen")
	}
	if who == "" || who == t.Organizer {
		panic("splittab: invalid share address")
	}
	if dueUgnot <= 0 {
		panic("splittab: due must be positive")
	}
	if len(t.Shares) >= MaxShares {
		panic("splittab: too many shares")
	}
	if t.shareIndex(who) >= 0 {
		panic("splittab: address already has a share")
	}
	if t.dueTotal()+dueUgnot > t.Total {
		panic("splittab: shares exceed the bill total")
	}
	name = clean(name, MaxNameLen)
	if name == "" {
		name = "friend"
	}
	t.Shares = append(t.Shares, Share{Who: who, Name: name, Due: dueUgnot})
}

// SplitEvenly is a convenience for the common case: the organizer plus
// `friends` addresses split the bill equally. The indivisible remainder
// (a few ugnot) stays with the organizer, so shares never exceed the
// total. namesCSV must have one comma-separated name per friend.
// Organizer only, before sealing, and only on a tab with no shares yet.
func SplitEvenly(cur realm, tabID int, friendsCSV string, namesCSV string) {
	mustNoCoins()
	t := getTab(tabID)
	if caller(cur) != t.Organizer {
		panic("splittab: only the organizer splits the tab")
	}
	if t.Sealed || t.Cancelled {
		panic("splittab: tab is frozen")
	}
	if len(t.Shares) != 0 {
		panic("splittab: SplitEvenly needs an empty tab")
	}
	addrs := strings.Split(friendsCSV, ",")
	names := strings.Split(namesCSV, ",")
	if len(addrs) != len(names) || len(addrs) == 0 || len(addrs) > MaxShares {
		panic("splittab: friends and names must match")
	}
	each := t.Total / int64(len(addrs)+1)
	if each <= 0 {
		panic("splittab: bill too small to split")
	}
	for i, a := range addrs {
		who := address(strings.TrimSpace(a))
		if who == "" || who == t.Organizer || t.shareIndex(who) >= 0 {
			panic("splittab: invalid or duplicate friend address")
		}
		name := clean(names[i], MaxNameLen)
		if name == "" {
			name = "friend"
		}
		t.Shares = append(t.Shares, Share{Who: who, Name: name, Due: each})
	}
}

// SealTab freezes the share list and opens payments. Organizer only.
// A sealed tab can never be edited or cancelled, so what friends see is
// exactly what they are asked to pay.
func SealTab(cur realm, tabID int) {
	mustNoCoins()
	t := getTab(tabID)
	if caller(cur) != t.Organizer {
		panic("splittab: only the organizer seals the tab")
	}
	if t.Sealed || t.Cancelled {
		panic("splittab: tab already frozen")
	}
	if len(t.Shares) == 0 {
		panic("splittab: add at least one share first")
	}
	t.Sealed = true
}

// CancelTab cancels an unsealed tab. Organizer only. Once sealed, a tab
// is a public record and cannot be cancelled.
func CancelTab(cur realm, tabID int) {
	mustNoCoins()
	t := getTab(tabID)
	if caller(cur) != t.Organizer {
		panic("splittab: only the organizer cancels the tab")
	}
	if t.Sealed || t.Cancelled {
		panic("splittab: sealed tabs cannot be cancelled")
	}
	t.Cancelled = true
}

// Pay settles part or all of the caller's share. Attach ugnot with
// -send; the amount must not exceed what the caller still owes. The
// coins are forwarded to the organizer in the same transaction — the
// realm holds nothing. Returns the caller's remaining balance on the tab.
func Pay(cur realm, tabID int) int64 {
	// OriginSend reports the original transaction envelope, so only a
	// direct user call may pay; a realm in between could fake the amount.
	if !cur.Previous().IsUserCall() {
		panic("splittab: Pay must be a direct user call")
	}
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != Denom || coins[0].Amount <= 0 {
		panic("splittab: attach ugnot with -send <amount>ugnot")
	}
	amount := coins[0].Amount

	t := getTab(tabID)
	if !t.Sealed || t.Cancelled {
		panic("splittab: tab is not open for payment")
	}
	i := t.shareIndex(caller(cur))
	if i < 0 {
		panic("splittab: you have no share on this tab")
	}
	remaining := t.Shares[i].Due - t.Shares[i].Paid
	if amount > remaining {
		panic("splittab: amount exceeds what you owe")
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), t.Organizer,
		chain.Coins{chain.NewCoin(Denom, amount)})
	t.Shares[i].Paid += amount
	return remaining - amount
}

// --- views -----------------------------------------------------------------

// TabCount returns how many tabs exist.
func TabCount() int { return len(tabs) }

// Owed returns what `who` still owes on a tab (0 if they have no share).
func Owed(tabID int, who address) int64 {
	t := getTab(tabID)
	if i := t.shareIndex(who); i >= 0 {
		return t.Shares[i].Due - t.Shares[i].Paid
	}
	return 0
}

// IsSettled reports whether every share on a sealed tab is fully paid.
func IsSettled(tabID int) bool {
	t := getTab(tabID)
	if !t.Sealed || t.Cancelled || len(t.Shares) == 0 {
		return false
	}
	return t.paidTotal() == t.dueTotal()
}

// --- Render ----------------------------------------------------------------

func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strconv.FormatInt(frac+1000000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

func bar(paid, due int64) string {
	if due <= 0 {
		return ""
	}
	filled := int(paid * 10 / due)
	return strings.Repeat("█", filled) + strings.Repeat("░", 10-filled)
}

func status(t *Tab) string {
	switch {
	case t.Cancelled:
		return "cancelled"
	case !t.Sealed:
		return "draft — not sealed yet"
	case t.paidTotal() == t.dueTotal():
		return "settled ✓"
	default:
		return "collecting"
	}
}

// Render is the gnoweb page. Empty path lists tabs; a numeric path
// shows one tab in detail.
func Render(path string) string {
	if path != "" {
		id, err := strconv.Atoi(path)
		if err != nil || id < 1 || id > len(tabs) {
			return "# SplitTab\n\nNo such tab."
		}
		return renderTab(tabs[id-1])
	}
	var b strings.Builder
	b.WriteString("# SplitTab\n\n")
	b.WriteString("Group bills, settled on-chain. One person pays up front, " +
		"friends repay their share in GNOT through this realm, and this " +
		"page always shows who still owes — no chasing anyone in chat.\n\n")
	if len(tabs) == 0 {
		b.WriteString("No tabs yet. Open one with `CreateTab` from the Actions tab.\n")
		return b.String()
	}
	b.WriteString("| # | Tab | Bill | Collected | Status |\n|---|---|---|---|---|\n")
	for _, t := range tabs {
		b.WriteString("| " + strconv.Itoa(t.ID) + " | " + t.Title +
			" | " + gnot(t.Total) +
			" | " + gnot(t.paidTotal()) + " / " + gnot(t.dueTotal()) +
			" | " + status(t) + " |\n")
	}
	b.WriteString("\nOpen a tab by adding its number to this page's path.\n")
	return b.String()
}

func renderTab(t *Tab) string {
	var b strings.Builder
	b.WriteString("# " + t.Title + "\n\n")
	if t.Note != "" {
		b.WriteString(t.Note + "\n\n")
	}
	b.WriteString("- Bill total: **" + gnot(t.Total) + "**\n")
	b.WriteString("- Organizer (paid up front): `" + string(t.Organizer) + "`\n")
	b.WriteString("- Organizer's own slice: " + gnot(t.Total-t.dueTotal()) + "\n")
	b.WriteString("- Status: **" + status(t) + "**\n\n")
	b.WriteString(bar(t.paidTotal(), t.dueTotal()) + " " +
		gnot(t.paidTotal()) + " of " + gnot(t.dueTotal()) + " collected\n\n")
	b.WriteString("| Friend | Owes | Paid | Still owes |\n|---|---|---|---|\n")
	for _, s := range t.Shares {
		left := s.Due - s.Paid
		mark := ""
		if left == 0 {
			mark = " ✓"
		}
		b.WriteString("| " + s.Name + " (`" + string(s.Who) + "`) | " +
			gnot(s.Due) + " | " + gnot(s.Paid) + " | " + gnot(left) + mark + " |\n")
	}
	if t.Sealed && !t.Cancelled && t.paidTotal() < t.dueTotal() {
		b.WriteString("\nSettle your share from the Actions tab: call `Pay` " +
			"with this tab's ID and attach your amount in ugnot. " +
			"Partial payments are fine.\n")
	}
	return b.String()
}
