// Package index stores verifiable snapshots of the Fair Realm Index on-chain:
// the hash of each full report plus top-line grades, and realm authors' replies.
//
// The full report is produced off-chain by services/analyzer. Anyone can
// recompute it from on-chain source and compare the hash.
package index

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-deleo123/reclaim/owned"
)

// SelfPath is this realm's package path (rewritten by scripts/set-namespace.sh).
const SelfPath = "gno.land/r/nym-deleo123/reclaim/index"

const (
	MaxGradesPerSnapshot = 500
	MaxReplyLen          = 1000
	MaxRepliesPerRealm   = 50
	MaxHistory           = 20
	MaxPathLen           = 256
)

type Grade struct {
	Realm string
	Grade string // A-F or "?"
	Score int    // 0-100
}

type Snapshot struct {
	RunID      string
	Height     int64 // chain height the analysis was computed at
	ReportHash string
	ReportURL  string
	Methodology string
	Grades     []Grade
	Publisher  address
	PublishedAt int64
}

type AuthorReply struct {
	Author address
	Text   string
	Height int64
}

var (
	admins     = avl.NewTree() // address -> true
	publishers = avl.NewTree() // address -> true
	authors    = avl.NewTree() // realm path -> address
	snapshots  []*Snapshot
	byRealm    = avl.NewTree() // realm path -> []Grade history (newest last)
	replies    = avl.NewTree() // realm path -> []AuthorReply
)

// Bootstrap makes the first caller an admin and publisher. Call it right after deployment.
func Bootstrap(cur realm) {
	if admins.Size() > 0 {
		panic("index: already bootstrapped")
	}
	a := cur.Previous().Address()
	admins.Set(a.String(), true)
	publishers.Set(a.String(), true)
}

// AddPublisher allows an address to publish snapshots (admin only).
func AddPublisher(cur realm, a address) {
	mustAdmin(cur)
	publishers.Set(a.String(), true)
}

// RemovePublisher revokes a publisher (admin only).
func RemovePublisher(cur realm, a address) {
	mustAdmin(cur)
	publishers.Remove(a.String())
}

// SetAuthor records who may reply on behalf of a realm, after off-chain
// verification (publisher only). A realm can always reply for itself.
func SetAuthor(cur realm, realmPath string, author address) {
	mustPublisher(cur)
	if len(realmPath) == 0 || len(realmPath) > MaxPathLen {
		panic("index: bad realm path")
	}
	authors.Set(realmPath, author)
}

// Publish stores a snapshot. grades is "path=A:92;path2=C:61;..."
func Publish(cur realm, runID string, height int64, reportHash, reportURL, methodology, grades string) {
	pub := mustPublisher(cur)
	if runID == "" || reportHash == "" {
		panic("index: runID and reportHash are required")
	}
	s := &Snapshot{
		RunID:       runID,
		Height:      height,
		ReportHash:  reportHash,
		ReportURL:   clip(reportURL, 300),
		Methodology: clip(methodology, 300),
		Publisher:   pub,
		PublishedAt: runtime.ChainHeight(),
	}
	parts := strings.Split(grades, ";")
	if len(parts) > MaxGradesPerSnapshot {
		panic("index: too many grades in one snapshot")
	}
	for _, p := range parts {
		p = strings.TrimSpace(p)
		if p == "" {
			continue
		}
		eq := strings.LastIndex(p, "=")
		if eq < 0 {
			panic("index: bad grade entry " + p)
		}
		gs := strings.SplitN(p[eq+1:], ":", 2)
		g := Grade{Realm: p[:eq], Grade: gs[0]}
		if len(gs) == 2 {
			g.Score, _ = strconv.Atoi(gs[1])
		}
		if !validGrade(g.Grade) {
			panic("index: bad grade " + g.Grade)
		}
		s.Grades = append(s.Grades, g)
		var hist []Grade
		if v := byRealm.Get(g.Realm); v != nil {
			hist = v.([]Grade)
		}
		hist = append(hist, g)
		if len(hist) > MaxHistory {
			hist = hist[len(hist)-MaxHistory:]
		}
		byRealm.Set(g.Realm, hist)
	}
	snapshots = append(snapshots, s)
	chain.Emit("ReclaimIndexSnapshot",
		"run_id", runID,
		"height", strconv.FormatInt(height, 10),
		"report_hash", reportHash,
		"grades", strconv.Itoa(len(s.Grades)),
	)
}

// Reply posts a right-of-reply note on a realm's index page. Allowed for the
// realm itself (called from its own code) or for its verified author.
func Reply(cur realm, realmPath string, text string) {
	if len(realmPath) == 0 || len(realmPath) > MaxPathLen {
		panic("index: bad realm path")
	}
	prev := cur.Previous()
	ok := false
	if !prev.IsUser() && prev.PkgPath() == realmPath {
		ok = true
	} else if v := authors.Get(realmPath); v != nil && v.(address) == prev.Address() {
		ok = true
	}
	if !ok {
		panic("index: only the realm or its verified author can reply")
	}
	text = strings.TrimSpace(text)
	if text == "" || len(text) > MaxReplyLen {
		panic("index: reply must be 1-1000 bytes")
	}
	var rs []AuthorReply
	if v := replies.Get(realmPath); v != nil {
		rs = v.([]AuthorReply)
	}
	if len(rs) >= MaxRepliesPerRealm {
		rs = rs[1:]
	}
	rs = append(rs, AuthorReply{Author: prev.Address(), Text: text, Height: runtime.ChainHeight()})
	replies.Set(realmPath, rs)
	chain.Emit("ReclaimIndexReply", "realm", realmPath, "author", prev.Address().String())
}

// RemoveMyReplies deletes the caller's own replies on a realm page. The caller
// signs, so the caller gets the deposit for those bytes back.
func RemoveMyReplies(cur realm, realmPath string) int {
	if len(realmPath) > MaxPathLen {
		panic("index: bad realm path")
	}
	caller := cur.Previous().Address()
	v := replies.Get(realmPath)
	ok := v != nil
	if !ok {
		return 0
	}
	var keep []AuthorReply
	removed := 0
	for _, r := range v.([]AuthorReply) {
		if r.Author == caller {
			removed++
			continue
		}
		keep = append(keep, r)
	}
	if len(keep) == 0 {
		replies.Remove(realmPath)
	} else {
		replies.Set(realmPath, keep)
	}
	return removed
}

// ---------------------------------------------------------------- reads

// Latest returns the latest snapshot's run id, height, report hash and grade count.
func Latest() (runID string, height int64, reportHash string, grades int) {
	if len(snapshots) == 0 {
		return "", 0, "", 0
	}
	s := snapshots[len(snapshots)-1]
	return s.RunID, s.Height, s.ReportHash, len(s.Grades)
}

// GradeOf returns the latest grade for a realm ("?" if never graded).
func GradeOf(realmPath string) (string, int) {
	v := byRealm.Get(realmPath)
	ok := v != nil
	if !ok {
		return "?", 0
	}
	h := v.([]Grade)
	g := h[len(h)-1]
	return g.Grade, g.Score
}

// SnapshotCount returns the number of snapshots.
func SnapshotCount() int { return len(snapshots) }

// ---------------------------------------------------------------- render

func Render(path string) string {
	switch {
	case strings.HasPrefix(path, "realm/"):
		return renderRealm(strings.TrimPrefix(path, "realm/"))
	case path == "snapshots":
		return renderSnapshots()
	}
	return renderLatest()
}

func renderLatest() string {
	var b strings.Builder
	b.WriteString("# Fair Realm Index\n\n")
	b.WriteString("How fairly does each realm treat the storage deposits its users pay? ")
	b.WriteString("Grades combine declared Deposit Terms, static analysis of on-chain source, and observed refunds. ")
	b.WriteString("Findings are risks, not accusations; realm authors can reply.\n\n")
	if len(snapshots) == 0 {
		b.WriteString("_No snapshot published yet._\n")
		return b.String()
	}
	s := snapshots[len(snapshots)-1]
	b.WriteString("**Snapshot " + owned.Escape(s.RunID) + "** · computed at block " + strconv.FormatInt(s.Height, 10) +
		" · report hash `" + s.ReportHash + "`")
	if s.ReportURL != "" {
		b.WriteString(" · [full report](" + s.ReportURL + ")")
	}
	b.WriteString("\n\n| Realm | Grade | Score |\n|---|---|---|\n")
	for i, g := range s.Grades {
		if i >= 100 {
			b.WriteString("\n_…and " + strconv.Itoa(len(s.Grades)-100) + " more in the full report._\n")
			break
		}
		b.WriteString("| [" + owned.Escape(g.Realm) + "](/" + webPath(SelfPath) + ":realm/" + g.Realm + ") | " + g.Grade + " | " + strconv.Itoa(g.Score) + " |\n")
	}
	b.WriteString("\n[Snapshot history](/" + webPath(SelfPath) + ":snapshots)\n")
	return b.String()
}

func renderRealm(p string) string {
	var b strings.Builder
	b.WriteString("# " + owned.Escape(p) + "\n\n")
	g, score := GradeOf(p)
	b.WriteString("**Grade: " + g + "** (" + strconv.Itoa(score) + "/100)\n\n")
	if v := byRealm.Get(p); v != nil {
		b.WriteString("History: ")
		for i, h := range v.([]Grade) {
			if i > 0 {
				b.WriteString(" → ")
			}
			b.WriteString(h.Grade)
		}
		b.WriteString("\n\n")
	}
	b.WriteString("## Author replies\n\n")
	if v := replies.Get(p); v != nil {
		for _, r := range v.([]AuthorReply) {
			b.WriteString("> " + owned.Escape(r.Text) + "\n>\n> — " + owned.ShortAddr(r.Author) + " at block " + strconv.FormatInt(r.Height, 10) + "\n\n")
		}
	} else {
		b.WriteString("_No replies._\n")
	}
	return b.String()
}

func renderSnapshots() string {
	var b strings.Builder
	b.WriteString("# Snapshot history\n\n| Run | Block | Realms | Report hash |\n|---|---|---|---|\n")
	n := 0
	for i := len(snapshots) - 1; i >= 0 && n < 50; i-- {
		s := snapshots[i]
		b.WriteString("| " + owned.Escape(s.RunID) + " | " + strconv.FormatInt(s.Height, 10) + " | " + strconv.Itoa(len(s.Grades)) + " | `" + s.ReportHash + "` |\n")
		n++
	}
	return b.String()
}

// ---------------------------------------------------------------- helpers

func mustAdmin(cur realm) address {
	a := cur.Previous().Address()
	if !admins.Has(a.String()) {
		panic("index: admin only")
	}
	return a
}

func mustPublisher(cur realm) address {
	a := cur.Previous().Address()
	if !publishers.Has(a.String()) {
		panic("index: publisher only")
	}
	return a
}

func validGrade(g string) bool {
	switch g {
	case "A", "B", "C", "D", "E", "F", "?":
		return true
	}
	return false
}

func webPath(pkgPath string) string {
	if i := strings.Index(pkgPath, "/"); i >= 0 {
		return pkgPath[i+1:]
	}
	return pkgPath
}

func clip(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n]
}
