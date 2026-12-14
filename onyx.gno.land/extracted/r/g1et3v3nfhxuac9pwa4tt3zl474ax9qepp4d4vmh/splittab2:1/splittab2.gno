// Package splittab is SplitTab: group bill-splitting escrow for Gno.land.
//
// An organizer opens a split for a fixed total divided into equal shares.
// Each participant pays exactly one share (ugnot sent with the call); the
// realm escrows every share. When all shares are in, the organizer withdraws
// the full total in one transaction. If the deadline passes incomplete, or
// the organizer cancels, every payer refunds their own share in full.
// Nobody can take another person's share: payouts only ever go to the
// organizer (full total, only when complete) or back to each payer.
//
// Built for the Gnome Tavern Hackathon (DoraHacks / Gno.land), Onyx testnet.
package splittab2

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	denom        = "ugnot"
	minShare     = 1000 // ugnot
	maxShares    = 50
	maxTitleLen  = 80
	maxHours     = 720 // 30 days
	statusOpen   = "open"
	statusFull   = "full"
	statusPaid   = "paid"
	statusCancel = "cancelled"
)

type split struct {
	id        uint64
	title     string
	organizer address
	total     int64
	share     int64
	shares    int
	paidCount int
	collected int64
	deadline  int64 // unix seconds
	status    string
	payers    []address
	refunded  []address
}

var (
	splits []*split
	nextID uint64 = 1
)

// CreateSplit opens a new split. total must divide evenly into shares.
// No coins may be attached; shares are paid via PayShare.
func CreateSplit(cur realm, title string, total int64, shares int, hours int) uint64 {
	if len(unsafe.OriginSend()) != 0 {
		panic("splittab: CreateSplit takes no coins")
	}
	title = strings.TrimSpace(title)
	if title == "" || len(title) > maxTitleLen {
		panic("splittab: title must be 1-80 chars")
	}
	if shares < 2 || shares > maxShares {
		panic("splittab: shares must be 2-50")
	}
	if hours < 1 || hours > maxHours {
		panic("splittab: hours must be 1-720")
	}
	if total <= 0 || total%int64(shares) != 0 {
		panic("splittab: total must divide evenly into shares")
	}
	share := total / int64(shares)
	if share < minShare {
		panic("splittab: share below minimum 1000 ugnot")
	}
	s := &split{
		id:        nextID,
		title:     title,
		organizer: cur.Previous().Address(),
		total:     total,
		share:     share,
		shares:    shares,
		deadline:  time.Now().Unix() + int64(hours)*3600,
		status:    statusOpen,
	}
	nextID++
	splits = append(splits, s)
	return s.id
}

// PayShare pays exactly one share into split id. Direct user calls only, so
// the attached coins really landed in this realm. One share per address.
func PayShare(cur realm, id uint64) {
	if !cur.Previous().IsUserCall() {
		panic("splittab: PayShare requires a direct user call")
	}
	s := mustSplit(id)
	if s.status != statusOpen {
		panic("splittab: split is not open")
	}
	if time.Now().Unix() >= s.deadline {
		panic("splittab: split deadline passed")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(denom) != s.share {
		panic("splittab: pay exactly one share")
	}
	caller := cur.Previous().Address()
	for _, p := range s.payers {
		if p == caller {
			panic("splittab: address already paid a share")
		}
	}
	s.payers = append(s.payers, caller)
	s.paidCount++
	s.collected += s.share
	if s.paidCount == s.shares {
		s.status = statusFull
	}
}

// Withdraw pays the full total to the organizer once every share is in.
func Withdraw(cur realm, id uint64) {
	if len(unsafe.OriginSend()) != 0 {
		panic("splittab: Withdraw takes no coins")
	}
	s := mustSplit(id)
	if cur.Previous().Address() != s.organizer {
		panic("splittab: only the organizer can withdraw")
	}
	if s.status != statusFull {
		panic("splittab: split is not fully paid")
	}
	s.status = statusPaid
	send(cur, s.organizer, s.total)
}

// CancelSplit lets the organizer cancel an incomplete split. Payers then
// refund themselves via Refund. A full split cannot be cancelled.
func CancelSplit(cur realm, id uint64) {
	if len(unsafe.OriginSend()) != 0 {
		panic("splittab: CancelSplit takes no coins")
	}
	s := mustSplit(id)
	if cur.Previous().Address() != s.organizer {
		panic("splittab: only the organizer can cancel")
	}
	if s.status != statusOpen {
		panic("splittab: only an open split can be cancelled")
	}
	s.status = statusCancel
}

// Refund returns one share to the caller after cancellation, or after the
// deadline passes with the split incomplete. Full/paid splits never refund.
func Refund(cur realm, id uint64) {
	if len(unsafe.OriginSend()) != 0 {
		panic("splittab: Refund takes no coins")
	}
	s := mustSplit(id)
	expired := s.status == statusOpen && time.Now().Unix() >= s.deadline
	if s.status != statusCancel && !expired {
		panic("splittab: split is not refundable yet")
	}
	caller := cur.Previous().Address()
	paid := false
	for _, p := range s.payers {
		if p == caller {
			paid = true
		}
	}
	if !paid {
		panic("splittab: caller never paid a share")
	}
	for _, r := range s.refunded {
		if r == caller {
			panic("splittab: share already refunded")
		}
	}
	s.refunded = append(s.refunded, caller)
	s.collected -= s.share
	send(cur, caller, s.share)
}

// HeldTotal returns ugnot currently escrowed across all splits.
func HeldTotal() int64 {
	var held int64
	for _, s := range splits {
		if s.status == statusOpen || s.status == statusFull || s.status == statusCancel {
			held += s.collected
		}
	}
	return held
}

// SplitCount returns how many splits exist.
func SplitCount() int { return len(splits) }

func mustSplit(id uint64) *split {
	for _, s := range splits {
		if s.id == id {
			return s
		}
	}
	panic("splittab: split not found")
}

func send(cur realm, to address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

func clean(s string) string {
	r := strings.NewReplacer("#", "", "*", "", "`", "", "[", "", "]", "", "(", "", ")", "", "<", "", ">", "", "|", "", "\n", " ")
	return r.Replace(s)
}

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

// Render draws the public board (path "") or one split (path "<id>").
func Render(path string) string {
	if path != "" {
		id, err := strconv.ParseUint(path, 10, 64)
		if err != nil {
			return "# SplitTab\n\nUnknown split."
		}
		for _, s := range splits {
			if s.id == id {
				return renderSplit(s)
			}
		}
		return "# SplitTab\n\nSplit not found."
	}
	out := "# SplitTab — split the tavern bill on-chain\n\n"
	out += "Open a split, friends each pay one equal share into escrow, "
	out += "the organizer withdraws when full. Incomplete or cancelled splits refund every payer.\n\n"
	out += "**Escrowed now:** " + gnot(HeldTotal()) + " · **Splits:** " + strconv.Itoa(len(splits)) + "\n\n"
	if len(splits) == 0 {
		out += "No splits yet. Call `CreateSplit(title, totalUgnot, shares, hours)` to open the first one.\n"
		return out
	}
	out += "| # | Title | Share | Paid | Total | Status |\n|---|---|---|---|---|---|\n"
	for _, s := range splits {
		out += "| " + strconv.FormatUint(s.id, 10) + " | " + clean(s.title) +
			" | " + gnot(s.share) +
			" | " + strconv.Itoa(s.paidCount) + "/" + strconv.Itoa(s.shares) +
			" | " + gnot(s.total) + " | " + s.status + " |\n"
	}
	out += "\nOpen a split page by its id, e.g. `Render(\"1\")`.\n"
	return out
}

func renderSplit(s *split) string {
	out := "# Split #" + strconv.FormatUint(s.id, 10) + " — " + clean(s.title) + "\n\n"
	out += "- **Status:** " + s.status + "\n"
	out += "- **Organizer:** `" + s.organizer.String() + "`\n"
	out += "- **Total:** " + gnot(s.total) + " (" + strconv.FormatInt(s.total, 10) + " ugnot)\n"
	out += "- **Share:** " + gnot(s.share) + " × " + strconv.Itoa(s.shares) + "\n"
	out += "- **Paid:** " + strconv.Itoa(s.paidCount) + "/" + strconv.Itoa(s.shares) +
		" (" + gnot(s.collected) + " escrowed)\n"
	out += "- **Deadline (unix):** " + strconv.FormatInt(s.deadline, 10) + "\n\n"
	if len(s.payers) > 0 {
		out += "**Payers:**\n\n"
		for _, p := range s.payers {
			out += "- `" + p.String() + "`\n"
		}
		out += "\n"
	}
	out += "Pay one share: `PayShare(" + strconv.FormatUint(s.id, 10) + ")` with `-send " +
		strconv.FormatInt(s.share, 10) + "ugnot`.\n"
	return out
}
