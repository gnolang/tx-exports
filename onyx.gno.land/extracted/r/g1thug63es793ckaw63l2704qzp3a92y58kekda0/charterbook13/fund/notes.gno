package fund

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1thug63es793ckaw63l2704qzp3a92y58kekda0/charterbook13/fundmath"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Contract notes, and monthly and annual statements (design note v6; monthly
// statements v13): notes are written by the
// settlement code for every issue and cancellation of shares, so an investor
// can show the date, price, amounts, fees and the realised gain or loss at
// average cost. They contain nothing the chain does not already show to
// someone who knows the wallet or the sub-account.

const (
	noteSubscription = iota
	noteRedemption
	noteCompulsory
	noteDistribution
	noteRecovery
	noteInsolvency
	noteCrystallisation
)

var noteKinds = []string{"Subscription", "Redemption", "Compulsory redemption", "Wind-down distribution", "Recovery after the final distribution", "Cancellation without payment (insolvency)", "Performance fee crystallised"}

const noteCaveat = "> For information. Tax treatment depends on your country; confirm with your tax adviser. Test deployment: fictional fund, test tokens without value.\n\n"

var (
	notes      = avl.NewTree() // padded number -> *note
	notesByKey = avl.NewTree() // holder address + "/" + padded number -> true
	noteSeq    int64
)

type note struct {
	n, period, valuedAt, height int64
	kind                        int
	holder                      address
	navps                       int64
	shares                      int64 // issued (subscription) or cancelled
	holdingAfter                int64
	gross                       int64 // value of the shares at the NAV (before the performance fee)
	perfFee                     int64
	net                         int64 // paid (or set aside), or subscribed
	held                        bool  // set aside for a restricted holder
	cost                        int64 // cost added (subscription) or taken off (cancellation)
	avgCostAfter                int64 // per share
	gain                        int64 // net - cost taken off
}

// takeCost removes the average cost of q shares from h (all of it for the
// whole holding) and returns it. Call before the shares are removed.
func takeCost(h *holder, q int64) int64 {
	if q <= 0 || h.shares <= 0 {
		return 0
	}
	c := h.cost
	if q < h.shares {
		c = fundmath.MulDivDown(h.cost, q, h.shares)
	}
	h.cost -= c
	return c
}

func avgCost(h *holder) int64 {
	if h.shares <= 0 {
		return 0
	}
	return fundmath.MulDivDown(h.cost, u, h.shares)
}

func addNote(h *holder, kind int, shares, perf, net, cost int64, held bool) {
	noteSeq++
	nt := &note{n: noteSeq, period: cur0.n, valuedAt: cur0.valuedAt, height: heightNow(), kind: kind, holder: h.addr,
		navps: cur0.navps, shares: shares, holdingAfter: h.shares, perfFee: perf, net: net, held: held, cost: cost, avgCostAfter: avgCost(h)}
	switch kind {
	case noteSubscription:
		nt.gross = net
	case noteCrystallisation:
		nt.gross = perf
	default:
		nt.gross = net + perf
		nt.gain = net - cost
	}
	notes.Set(pad(noteSeq), nt)
	notesByKey.Set(h.addr.String()+"/"+pad(noteSeq), true)
}

// NoteCount returns the number of contract notes issued.
func NoteCount() int64 { return noteSeq }

// ---- pages ----

func renderNotePage(parts []string) string {
	if len(parts) == 2 && parts[0] == "note" {
		n, err := strconv.Atoi(parts[1])
		if err != nil || n < 1 || int64(n) > noteSeq {
			return "unknown note"
		}
		return renderNote(notes.Get(pad(int64(n))).(*note))
	}
	if parts[0] == "notes" && len(parts) >= 2 {
		a, rest := holderFromPath(parts[1:])
		if a == "" {
			return "invalid holder"
		}
		page := 1
		if len(rest) == 1 {
			p, err := strconv.Atoi(rest[0])
			if err != nil || p < 1 {
				return "invalid page"
			}
			page = p
		} else if len(rest) > 1 {
			return "404"
		}
		return renderNotesOf(a, page)
	}
	if parts[0] == "statement" && len(parts) >= 3 {
		a, rest := holderFromPath(parts[1:])
		if a == "" || len(rest) < 1 || len(rest) > 2 {
			return "invalid holder or year"
		}
		y, err := strconv.Atoi(rest[0])
		if err != nil || y < 2000 || y > 3000 {
			return "invalid year"
		}
		if len(rest) == 1 {
			return renderAnnualStatement(a, int64(y))
		}
		m, err := strconv.Atoi(rest[1])
		if err != nil || m < 1 || m > 12 || len(rest[1]) > 2 {
			return "invalid month"
		}
		return renderMonthlyStatement(a, int64(y), int64(m))
	}
	return "404"
}

// holderFromPath reads "g1..." or "sub/<64 hex>" (a nominee sub-account).
func holderFromPath(p []string) (address, []string) {
	if len(p) >= 2 && p[0] == "sub" {
		if len(p[1]) != 64 {
			return "", nil
		}
		for _, r := range p[1] {
			if !(r >= '0' && r <= '9' || r >= 'a' && r <= 'f') {
				return "", nil
			}
		}
		if nomineePath == "" {
			return "", nil
		}
		return subAccountAddr(p[1]), p[2:]
	}
	a := address(p[0])
	if !a.IsValid() {
		return "", nil
	}
	return a, p[1:]
}

func dateOf(t int64) string { return time.Unix(t, 0).UTC().Format("2006-01-02") }

func renderNote(nt *note) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Contract note %d\n\n", nt.n) + banner + nav() + noteCaveat)
	rows := [][2]string{
		{"Fund", FundName},
		{"Kind", noteKinds[nt.kind]},
		{"Holder", "`" + nt.holder.String() + "`"},
		{"Dealing period", ufmt.Sprintf("%d (valued %s UTC)", nt.period, dateOf(nt.valuedAt))},
		{"NAV per share", fmtAmt(nt.navps) + " tUSD"},
	}
	switch nt.kind {
	case noteSubscription:
		rows = append(rows, [2]string{"Amount subscribed", fmtAmt(nt.net) + " tUSD"}, [2]string{"Shares issued", fmtAmt(nt.shares)})
	case noteCrystallisation:
		rows = append(rows, [2]string{"Performance fee", fmtAmt(nt.perfFee) + " tUSD"}, [2]string{"Shares cancelled for the fee", fmtAmt(nt.shares)})
	default:
		paid := "Net amount paid"
		if nt.held {
			paid = "Net amount set aside (restricted holder)"
		}
		rows = append(rows,
			[2]string{"Shares cancelled", fmtAmt(nt.shares)},
			[2]string{"Gross value", fmtAmt(nt.gross) + " tUSD"},
			[2]string{"Performance fee", fmtAmt(nt.perfFee) + " tUSD"},
			[2]string{paid, fmtAmt(nt.net) + " tUSD"},
			[2]string{"Cost of the shares (average cost)", fmtAmt(nt.cost) + " tUSD"},
			[2]string{"Realised gain or loss", fmtAmt(nt.gain) + " tUSD"})
	}
	rows = append(rows, [2]string{"Holding after", fmtAmt(nt.holdingAfter) + " shares"}, [2]string{"Average cost per share after", fmtAmt(nt.avgCostAfter) + " tUSD"},
		[2]string{"Issued", ufmt.Sprintf("by the fund's code at block height %d", nt.height)})
	b.WriteString("| | |\n|---|---|\n")
	for _, r := range rows {
		b.WriteString("| " + r[0] + " | " + r[1] + " |\n")
	}
	b.WriteString("\n" + roundingNote + "\n")
	return b.String()
}

// roundingNote explains why shares or values can differ by a few
// micro-units from the NAV per share shown (Onyx trial, doc 836).
const roundingNote = "The NAV per share is shown rounded down to six decimals. Shares issued, values paid, and shares cancelled without a performance fee are worked out from the exact NAV and the shares in issue; with a performance fee, a redemption cancels shares at the NAV per share shown less the fee per share, and a crystallisation cancels shares worth the fee at the NAV per share shown, rounded up. Rounding favours the investors who stay, so figures can differ from a calculation with the rounded price by less than one micro-unit per share held, plus the value of one micro-share (a millionth of the NAV per share), plus one micro-unit."

func renderNotesOf(a address, page int) string {
	var b strings.Builder
	b.WriteString("# Contract notes\n\n" + banner + nav() + noteCaveat)
	b.WriteString("Holder `" + a.String() + "`. Newest first. Monthly statement: `" + home() + ":statement/" + a.String() + "/<year>/<month>`. Annual statement: `" + home() + ":statement/" + a.String() + "/<year>`.\n\n| Note | Period | Date | Kind | Shares | Net tUSD | Gain or loss |\n|---:|---:|---|---|---:|---:|---:|\n")
	prefix := a.String() + "/"
	var keys []string
	notesByKey.Iterate(prefix, prefix+"~", func(k string, _ any) bool {
		keys = append(keys, k)
		return false
	})
	pages := pageCount(len(keys), trailPageSize)
	if page > pages {
		return "invalid page"
	}
	for i := len(keys) - 1 - (page-1)*trailPageSize; i >= 0 && i > len(keys)-1-page*trailPageSize; i-- {
		nt := notes.Get(keys[i][len(prefix):]).(*note)
		b.WriteString(ufmt.Sprintf("| [%d](%s:note/%d) | %d | %s | %s | %s | %s | %s |\n", nt.n, home(), nt.n, nt.period, dateOf(nt.valuedAt), noteKinds[nt.kind], fmtAmt(nt.shares), fmtAmt(nt.net), fmtAmt(nt.gain)))
	}
	if page < pages {
		b.WriteString(ufmt.Sprintf("\n[Older](%s:notes/%s/%d)", home(), a.String(), page+1))
	}
	return b.String()
}

func renderAnnualStatement(a address, year int64) string {
	from := time.Date(int(year), time.January, 1, 0, 0, 0, 0, time.UTC).Unix()
	to := time.Date(int(year)+1, time.January, 1, 0, 0, 0, 0, time.UTC).Unix()
	return renderStatement(a, from, to, ufmt.Sprintf("Annual statement %d", year), "year")
}

// renderMonthlyStatement: the same statement for one calendar month (UTC),
// built from the same contract notes (v13).
func renderMonthlyStatement(a address, year, month int64) string {
	from := time.Date(int(year), time.Month(month), 1, 0, 0, 0, 0, time.UTC).Unix()
	to := time.Date(int(year), time.Month(month)+1, 1, 0, 0, 0, 0, time.UTC).Unix()
	mm := strconv.Itoa(int(month))
	if month < 10 {
		mm = "0" + mm
	}
	return renderStatement(a, from, to, ufmt.Sprintf("Monthly statement %d-", year)+mm, "month")
}

// renderStatement lists the holder's notes valued in [from, to), the totals,
// and the holding and its value at the end of the period (after the last
// settlement valued before it; "so far" for a period not yet over).
func renderStatement(a address, from, to int64, title, unit string) string {
	var b strings.Builder
	b.WriteString("# " + title + "\n\n" + banner + nav() + noteCaveat)
	b.WriteString("Fund: " + FundName + ". Holder `" + a.String() + "`. Average cost method.\n\n| Note | Date | Kind | Shares | Net tUSD | Performance fee | Gain or loss |\n|---:|---|---|---:|---:|---:|---:|\n")
	prefix := a.String() + "/"
	var subscribed, received, perf, gain, holding, avg int64
	found := false
	notesByKey.Iterate(prefix, prefix+"~", func(k string, _ any) bool {
		nt := notes.Get(k[len(prefix):]).(*note)
		if nt.valuedAt >= to {
			return true
		}
		holding, avg, found = nt.holdingAfter, nt.avgCostAfter, true
		if nt.valuedAt < from {
			return false
		}
		b.WriteString(ufmt.Sprintf("| %d | %s | %s | %s | %s | %s | %s |\n", nt.n, dateOf(nt.valuedAt), noteKinds[nt.kind], fmtAmt(nt.shares), fmtAmt(nt.net), fmtAmt(nt.perfFee), fmtAmt(nt.gain)))
		switch nt.kind {
		case noteSubscription:
			subscribed += nt.net
		case noteCrystallisation:
			perf += nt.perfFee
		default:
			received += nt.net
			perf += nt.perfFee
			gain += nt.gain
		}
		return false
	})
	if !found {
		return "no contract notes for this holder up to that " + unit
	}
	end := "at the " + unit + " end"
	if to > now() {
		end = "so far (the " + unit + " is not over)"
	}
	navps := navPsAfterLastSettlementBefore(to)
	b.WriteString(ufmt.Sprintf("\n- Subscribed in the %s: %s tUSD\n- Received in the %s (paid or set aside): %s tUSD\n- Performance fees charged in the %s: %s tUSD\n- Realised gain or loss in the %s: %s tUSD\n", unit, fmtAmt(subscribed), unit, fmtAmt(received), unit, fmtAmt(perf), unit, fmtAmt(gain)))
	b.WriteString(ufmt.Sprintf("- Holding %s: %s shares, average cost %s tUSD per share\n", end, fmtAmt(holding), fmtAmt(avg)))
	if navps > 0 && holding > 0 {
		b.WriteString(ufmt.Sprintf("- Value %s, after the last settlement before then (%s tUSD per share): %s tUSD\n", end, fmtAmt(navps), fmtAmt(fundmath.MulDivDown(holding, navps, u))))
	}
	return b.String()
}

// navPsAfterLastSettlementBefore is the value per share after the last settlement valued
// before t: the NAV after settlement over the shares in issue after it. In a
// wind-down this is what is left after the distribution, not the NAV per
// share struck before it (review 7, I3).
func navPsAfterLastSettlementBefore(t int64) int64 {
	var v int64
	history.ReverseIterate("", "", func(_ string, x any) bool {
		r := x.(*record)
		if r.valuedAt < t {
			if r.sharesAfter > 0 && r.navAfter > 0 {
				v = fundmath.MulDivDown(r.navAfter, u, r.sharesAfter)
			}
			return true
		}
		return false
	})
	return v
}
