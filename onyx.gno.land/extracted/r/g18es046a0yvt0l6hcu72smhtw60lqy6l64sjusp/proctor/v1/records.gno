package proctor

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g18es046a0yvt0l6hcu72smhtw60lqy6l64sjusp/proctor/guard/v1"
)

// --- session labels -------------------------------------------------------------------

// LabelSession names one of the caller's session keys, with an app, a note, or both.
// A master can label any of its sessions. A session can label only itself. The realm cannot
// read the chain's session list, so a label is a claim by the master, stored under it.
func LabelSession(cur realm, sessionKey address, appSlug, note string) {
	master := cur.Previous().Address()
	s := guard.Current()
	if s.Active && s.Key != sessionKey {
		panic(ErrOtherSession)
	}
	if !sessionKey.IsValid() {
		panic(ErrBadAddress)
	}
	if appSlug == "" && note == "" {
		panic(ErrEmptyLabel)
	}
	if appSlug != "" && !apps.Has(appSlug) {
		panic(ErrNoApp)
	}
	if runeLen(note) > 64 {
		panic(ErrBadNote)
	}
	by := master
	if s.Active {
		by = s.Key
	}
	key := master.String() + "|" + sessionKey.String()
	if !labels.Has(key) {
		counters.Labels++
	}
	labels.Set(key, &Label{AppSlug: appSlug, Note: note, By: by, At: time.Now().Unix()})
	chain.Emit("SessionLabeled", "master", master.String(), "session", sessionKey.String(), "app", appSlug, "by", by.String())
}

// ClearLabel removes the caller's label for a session key.
func ClearLabel(cur realm, sessionKey address) {
	guard.MasterOnly()
	master := cur.Previous().Address()
	key := master.String() + "|" + sessionKey.String()
	if _, removed := labels.Remove(key); !removed {
		panic(ErrNoLabel)
	}
	counters.Labels--
	chain.Emit("LabelCleared", "master", master.String(), "session", sessionKey.String())
}

// GetLabel returns master's label for sessionKey, or an empty Label.
func GetLabel(master, sessionKey address) Label {
	if v := labels.Get(master.String() + "|" + sessionKey.String()); v != nil {
		return *(v.(*Label))
	}
	return Label{}
}

// LabelsOf lists every label master has set.
func LabelsOf(master address) []LabelView {
	out := []LabelView{}
	prefix := master.String() + "|"
	labels.Iterate(prefix, prefix+"~", func(key string, v any) bool {
		out = append(out, LabelView{SessionKey: address(strings.TrimPrefix(key, prefix)), Label: *(v.(*Label))})
		return false
	})
	return out
}

// --- reports and verdicts -------------------------------------------------------------

// Report flags a realm for curators to review. One report per address per realm per day.
// A report alone only marks the realm "reported"; curators decide "flagged".
func Report(cur realm, realmPath, reason string) {
	guard.MasterOnly()
	reporter := cur.Previous().Address()
	if !validRealmPath(realmPath) {
		panic(ErrBadRealmPath)
	}
	if n := runeLen(strings.TrimSpace(reason)); n < 3 || n > 280 {
		panic(ErrBadReason)
	}
	now := time.Now().Unix()
	logKey := reporter.String() + "|" + realmPath
	if v := reportLog.Get(logKey); v != nil && now < v.(int64)+DayInSeconds {
		panic(ErrReportedToday)
	}
	reportLog.Set(logKey, now)

	f := flagFor(realmPath)
	f.Count++
	f.Reasons = append(f.Reasons, ReportEntry{By: reporter, Reason: strings.TrimSpace(reason), At: now})
	if len(f.Reasons) > MaxReasons {
		f.Reasons = f.Reasons[len(f.Reasons)-MaxReasons:]
	}
	flags.Set(realmPath, f)
	counters.Reports++
	chain.Emit("RealmReported", "by", reporter.String(), "path", realmPath, "count", strconv.Itoa(f.Count))
}

// SetVerdict records a curator's decision: StatusFlagged or StatusCleared.
func SetVerdict(cur realm, realmPath, status, note string) {
	guard.MasterOnly()
	curator := cur.Previous().Address()
	if !curators.Has(curator.String()) {
		panic(ErrNotCurator)
	}
	if status != StatusFlagged && status != StatusCleared {
		panic(ErrBadStatus)
	}
	if !validRealmPath(realmPath) {
		panic(ErrBadRealmPath)
	}
	if runeLen(note) > 280 {
		panic(ErrBadReason)
	}
	f := flagFor(realmPath)
	if f.Status == StatusFlagged && status != StatusFlagged {
		counters.Flagged--
	}
	if f.Status != StatusFlagged && status == StatusFlagged {
		counters.Flagged++
	}
	f.Status = status
	f.VerdictBy = curator
	f.VerdictAt = time.Now().Unix()
	f.VerdictNote = note
	flags.Set(realmPath, f)
	chain.Emit("VerdictSet", "by", curator.String(), "path", realmPath, "status", status)
}

// flagFor returns a fresh copy of the realm's record, or a new "reported" one.
func flagFor(path string) *Flag {
	if v := flags.Get(path); v != nil {
		f := *(v.(*Flag))
		f.Reasons = append([]ReportEntry{}, f.Reasons...)
		return &f
	}
	return &Flag{Path: path, Status: StatusReported}
}

// FlagOf summarises one realm: its status ("" if never reported), report count and the
// latest reason.
func FlagOf(realmPath string) (status string, count int, lastReason string) {
	v := flags.Get(realmPath)
	if v == nil {
		return "", 0, ""
	}
	f := v.(*Flag)
	if len(f.Reasons) > 0 {
		lastReason = f.Reasons[len(f.Reasons)-1].Reason
	}
	return f.Status, f.Count, lastReason
}

// IsFlagged reports whether a curator flagged this realm or any parent path of it.
func IsFlagged(realmPath string) bool {
	p := realmPath
	for strings.HasPrefix(p, "gno.land/r/") && len(p) > len("gno.land/r/") {
		if v := flags.Get(p); v != nil && v.(*Flag).Status == StatusFlagged {
			return true
		}
		i := strings.LastIndex(p, "/")
		if i < 0 {
			break
		}
		p = p[:i]
	}
	return false
}

// ListFlags lists realms with this status ("" for all), by path. limit is capped at 50.
func ListFlags(status string, offset, limit int) []Flag {
	if limit > 50 {
		limit = 50
	}
	out := []Flag{}
	if offset < 0 || limit <= 0 {
		return out
	}
	skipped := 0
	flags.Iterate("", "", func(_ string, v any) bool {
		f := v.(*Flag)
		if status != "" && f.Status != status {
			return false
		}
		if skipped < offset {
			skipped++
			return false
		}
		c := *f
		c.Reasons = append([]ReportEntry{}, f.Reasons...)
		out = append(out, c)
		return len(out) >= limit
	})
	return out
}

// --- checkups -------------------------------------------------------------------------

// RecordCheckup saves the caller's own checkup score. It is self-reported and shown as such.
// At most one per hour.
func RecordCheckup(cur realm, score, sessions, highRisk, approvals int) {
	guard.MasterOnly()
	caller := cur.Previous().Address()
	if score < 0 || score > 100 || sessions < 0 || highRisk < 0 || approvals < 0 {
		panic(ErrBadScore)
	}
	now := time.Now().Unix()
	if v := checkups.Get(caller.String()); v != nil {
		if now < v.(*Checkup).At+3600 {
			panic(ErrCheckupTooSoon)
		}
	} else {
		counters.Checkups++
	}
	checkups.Set(caller.String(), &Checkup{Score: score, Sessions: sessions, HighRisk: highRisk, Approvals: approvals, At: now})
	chain.Emit("CheckupRecorded", "by", caller.String(), "score", strconv.Itoa(score))
}

// CheckupOf is addr's last recorded checkup, or an empty Checkup.
func CheckupOf(addr address) Checkup {
	if v := checkups.Get(addr.String()); v != nil {
		return *(v.(*Checkup))
	}
	return Checkup{}
}
