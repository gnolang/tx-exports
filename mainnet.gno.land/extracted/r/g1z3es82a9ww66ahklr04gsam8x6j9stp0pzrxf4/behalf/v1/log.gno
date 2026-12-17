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

// encode packs e into one space-separated string. No field contains a space:
// kinds and reasons are codes, payees are addresses or realm paths, paymentIDs
// are tokens.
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
	rec := g.Recent
	cut := 0
	for n := 0; cut < len(rec) && n < recentSize-1; n++ {
		cut += 2 + entryLen(rec, cut)
	}
	e := LogEntry{At: time.Now().Unix(), Kind: kind, Reason: reason, Payee: payee, Amount: amount, PaymentID: paymentID}.encode()
	g.Recent = string([]byte{byte(len(e) >> 8), byte(len(e))}) + e + rec[:cut]
	g.RecentN++
}

func entryLen(rec string, i int) int { return int(rec[i])<<8 | int(rec[i+1]) }

// lastLog returns up to n newest entries of grant gid, newest first.
func lastLog(gid uint64, n int) []LogEntry {
	var out []LogEntry
	g := getGrant(gid)
	if g == nil {
		return out
	}
	for i := 0; i < len(g.Recent) && len(out) < n; {
		l := entryLen(g.Recent, i)
		out = append(out, decodeLog(g.Recent[i+2:i+2+l]))
		i += 2 + l
	}
	return out
}
