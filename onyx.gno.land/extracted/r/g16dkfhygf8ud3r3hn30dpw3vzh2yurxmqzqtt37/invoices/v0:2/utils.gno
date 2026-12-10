package invoices

import (
	"chain/runtime"
	"sort"
	"strconv"
	"strings"
	"time"

	fee "gno.land/p/g16dkfhygf8ud3r3hn30dpw3vzh2yurxmqzqtt37/fee/v0"
	"gno.land/r/nt/grc20reg/v0"
	storage "gno.land/r/g16dkfhygf8ud3r3hn30dpw3vzh2yurxmqzqtt37/invoices"
)


// ---- rules ----

// isToken: the invoice's asset is a GRC20 token from the registry, not a
// native coin.
func isToken(denom string) bool { return grc20reg.Get(denom) != nil }

// assertRail checks the payment came in through the right entry point.
func assertRail(inv storage.Invoice, viaToken bool) {
	switch token := isToken(inv.Denom); {
	case token && !viaToken:
		panic("v0: invoice is payable in token " + inv.Denom + "; approve it and use PayToken")
	case !token && viaToken:
		panic("v0: invoice is payable in native " + inv.Denom + "; use Pay with -send")
	}
}

// checkPay decides whether a payment is accepted and how it is divided. It
// changes nothing, so every rule can be tested on its own.
func checkPay(inv storage.Invoice, payer address, denom string, sent int64) fee.Breakdown {
	if inv.Status != storage.StatusOpen {
		panic("v0: invoice is " + inv.Status.String())
	}
	if expired(inv) {
		panic("v0: invoice expired")
	}
	if len(inv.Payers) > 0 && !contains(inv.Payers, payer) {
		panic("v0: you are not allowed to pay this invoice")
	}
	if denom != inv.Denom {
		panic("v0: invoice is payable in " + inv.Denom)
	}
	b := rates(inv).Split(sent)
	remaining := inv.Amount - inv.Paid
	if b.Credit > remaining {
		panic("v0: overpayment; " + i64(remaining) + " left, send " + i64(rates(inv).Gross(remaining)))
	}
	if b.Credit < inv.MinPay && b.Credit != remaining {
		panic("v0: below the minimum payment of " + i64(inv.MinPay))
	}
	return b
}

func deadlineKind(kind int, deadline int64) storage.DeadlineKind {
	switch storage.DeadlineKind(kind) {
	case storage.DeadlineNone:
		if kind == 0 && deadline == 0 {
			return storage.DeadlineNone
		}
	case storage.DeadlineHeight:
		if deadline > runtime.ChainHeight() {
			return storage.DeadlineHeight
		}
		panic("v0: deadline height must be in the future")
	case storage.DeadlineTime:
		if deadline > time.Now().Unix() {
			return storage.DeadlineTime
		}
		panic("v0: deadline time must be in the future")
	}
	panic("v0: deadline kind must be 0 (none, deadline 0), 1 (height) or 2 (unix time)")
}

func expired(inv storage.Invoice) bool {
	switch inv.DeadlineKind {
	case storage.DeadlineHeight:
		return runtime.ChainHeight() > inv.Deadline
	case storage.DeadlineTime:
		return time.Now().Unix() > inv.Deadline
	}
	return false
}

// notCleanable returns why an invoice may not be deleted yet, or "" if it may.
func notCleanable(inv storage.Invoice) string {
	switch inv.Status {
	case storage.StatusConfirmed, storage.StatusCancelled, storage.StatusSettled:
		if runtime.ChainHeight() < inv.ClosedAt+storage.GetConfig().CleanupWindow {
			return "cleanup window still running"
		}
		return ""
	case storage.StatusPaid:
		return "confirm the payment first"
	case storage.StatusOpen:
		switch {
		case !expired(inv):
			return "invoice is still open"
		case inv.Paid > 0:
			return "part-paid; settle it first"
		}
		return "" // expired and nobody paid: nothing to keep
	}
	return "unknown status " + inv.Status.String()
}

func rates(inv storage.Invoice) fee.Rates {
	share := fee.ShareBEN
	switch inv.FeeMode {
	case storage.FeeSHA:
		share = fee.ShareSHA
	case storage.FeeOUR:
		share = fee.ShareOUR
	}
	return fee.Rates{ProtocolBps: inv.ProtocolBps, OperatorBps: inv.OperatorBps, PayerShareBps: share}
}

func mustOwn(caller address, id uint64) storage.Invoice {
	inv := storage.MustGet(id)
	if inv.Merchant != caller {
		panic("v0: only the merchant can do this")
	}
	return inv
}

// ---- small helpers ----

func detailAttrs(d map[string]string) []string {
	out := []string{}
	for _, k := range sortedKeys(d) { // sorted, so events are deterministic
		out = append(out, "detail."+k, d[k])
	}
	return out
}

func sortedKeys(d map[string]string) []string {
	keys := make([]string, 0, len(d))
	for k := range d {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}

func contains(list []address, a address) bool {
	for _, x := range list {
		if x == a {
			return true
		}
	}
	return false
}

func deadlineText(inv storage.Invoice) string {
	switch inv.DeadlineKind {
	case storage.DeadlineHeight:
		return "block " + i64(inv.Deadline)
	case storage.DeadlineTime:
		return time.Unix(inv.Deadline, 0).UTC().Format(time.RFC3339)
	}
	return "none"
}

func feeModeText(m storage.FeeMode) string {
	switch m {
	case storage.FeeSHA:
		return "SHA (shared)"
	case storage.FeeOUR:
		return "OUR (payer pays fees)"
	}
	return "BEN (merchant pays fees)"
}

// mdText makes merchant-written text safe to put inside a markdown line:
// line breaks become spaces, so it cannot start new lines (a fake "Status:"
// or "send coins to ..."), and every markdown and HTML character is
// backslash-escaped, so it cannot add links, images, emphasis or tags.
func mdText(s string) string {
	var sb strings.Builder
	for _, r := range s {
		switch {
		case r == '\n' || r == '\r' || r == '\u2028' || r == '\u2029':
			sb.WriteByte(' ')
		case r < ' ' || r == 0x7f:
			// other control characters: dropped
		case strings.ContainsRune("\\`*_{}[]()<>#+-.!|~&\"'=:", r):
			sb.WriteByte('\\')
			sb.WriteRune(r)
		default:
			sb.WriteRune(r)
		}
	}
	return sb.String()
}

func itoa(n uint64) string { return strconv.FormatUint(n, 10) }
func i64(n int64) string   { return strconv.FormatInt(n, 10) }
