package behalf

import (
	"strconv"
	"strings"
	"time"
)

// recentSize is the number of newest log entries kept per grant; the full
// history is the realm's events.
const recentSize = 8

type LogEntry struct {
	At        int64
	Kind      string // authorized | captured | voided | reclaimed | denied | approval_requested | approved | rejected | cancelled
	Reason    string
	Payee     string
	Amount    int64
	PaymentID string
}

// encode packs e into one space-separated string. Grant.Recent stores entries
// this way because an array of strings is a single object, while each struct
// element would be its own. No field contains a space: kinds and reasons are
// codes, payees are addresses or realm paths, paymentIDs are tokens.
func (e LogEntry) encode() string {
	return strconv.FormatInt(e.At, 10) + " " + e.Kind + " " + e.Reason + " " + e.Payee + " " +
		strconv.FormatInt(e.Amount, 10) + " " + e.PaymentID
}

func decodeLog(s string) LogEntry {
	f := strings.SplitN(s, " ", 6)
	if len(f) != 6 {
		return LogEntry{}
	}
	at, _ := strconv.ParseInt(f[0], 10, 64)
	amt, _ := strconv.ParseInt(f[4], 10, 64)
	return LogEntry{At: at, Kind: f[1], Reason: f[2], Payee: f[3], Amount: amt, PaymentID: f[5]}
}

func appendLog(gid uint64, kind, reason, payee string, amount int64, paymentID string) {
	g := mustGrant(gid)
	g.Recent[g.RecentN%recentSize] = LogEntry{
		At: time.Now().Unix(), Kind: kind, Reason: reason, Payee: payee, Amount: amount, PaymentID: paymentID,
	}.encode()
	g.RecentN++
}

// lastLog returns up to n newest entries of grant gid, newest first.
func lastLog(gid uint64, n int) []LogEntry {
	var out []LogEntry
	g := getGrant(gid)
	if g == nil {
		return out
	}
	for i := uint64(0); i < g.RecentN && i < recentSize && len(out) < n; i++ {
		out = append(out, decodeLog(g.Recent[(g.RecentN-1-i)%recentSize]))
	}
	return out
}
