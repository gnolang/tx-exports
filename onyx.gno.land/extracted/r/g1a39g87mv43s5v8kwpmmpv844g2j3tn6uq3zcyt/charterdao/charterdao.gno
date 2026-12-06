// Package charterdao is a minimal consumer of Redline: members may vote
// only if they signed the exact current head of the DAO charter (branch
// "main" of a redline repo). When the charter changes, every signature
// goes stale until the member reviews the redline and signs again.
//
// Redline repo ids are "<creator>/<name>". The charter repo defaults to
// "<deployer>/charter" (the deployer is the origin caller at package init)
// and the deployer can point it elsewhere with SetCharter.
package charterdao

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	redline "gno.land/r/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/v0"
)

const (
	CharterBranch = "main"
	CharterPath   = "CHARTER.md"
)

var (
	admin       = unsafe.OriginCaller()
	charterRepo = admin.String() + "/charter"
)

// CharterRepo returns the redline repo id of the charter.
func CharterRepo() string { return charterRepo }

// SetCharter points the DAO at another redline repo id (deployer only).
// A deployment always has an origin caller; only the `gno test` harness
// runs init without one, and then the first SetCharter caller becomes admin.
func SetCharter(cur realm, repoID string) {
	caller := cur.Previous().Address()
	if admin == "" {
		admin = caller
	}
	if caller != admin {
		panic("charterdao: only the deployer " + admin.String() + " can set the charter repo")
	}
	charterRepo = repoID
}

type Proposal struct {
	ID      int
	Title   string
	Author  address
	Charter string // charter head id when proposed
	Yes, No int
	voted   map[address]bool
	votes   []string // "<voter> <yes|no> <charter head id>", in order
}

var proposals []*Proposal

// Propose opens a proposal; the proposer must have signed the charter head.
func Propose(cur realm, title string) int {
	who := cur.Previous().Address()
	mustHaveSigned(who)
	if len(title) == 0 || len(title) > 120 {
		panic("charterdao: title must be 1..120 bytes")
	}
	p := &Proposal{ID: len(proposals) + 1, Title: title, Author: who,
		Charter: redline.Head(charterRepo, CharterBranch), voted: map[address]bool{}}
	proposals = append(proposals, p)
	return p.ID
}

// Vote records a yes/no vote. It is rejected unless the voter signed the
// current charter head (redline.HasSignedHead): after an amendment is
// committed or merged, every earlier signature stops counting.
func Vote(cur realm, id int, yes bool) {
	who := cur.Previous().Address()
	mustHaveSigned(who)
	if id < 1 || id > len(proposals) {
		panic("charterdao: unknown proposal " + strconv.Itoa(id))
	}
	p := proposals[id-1]
	if p.voted[who] {
		panic("charterdao: already voted")
	}
	p.voted[who] = true
	verdict := "no"
	if yes {
		p.Yes++
		verdict = "yes"
	} else {
		p.No++
	}
	p.votes = append(p.votes, who.String()+" "+verdict+" "+redline.Head(charterRepo, CharterBranch))
}

func mustHaveSigned(who address) {
	if redline.HasSignedHead(charterRepo, CharterBranch, who) {
		return
	}
	head := redline.Head(charterRepo, CharterBranch)
	signed := redline.SignedCommit(charterRepo, who)
	if signed == "" {
		panic("charterdao: " + who.String() + " has not signed the charter (head " + short(head) + ")")
	}
	panic("charterdao: " + who.String() + " signed " + version(signed) + " (" + short(signed) + ") but the charter head is now " +
		version(head) + " (" + short(head) + "); review the redline and sign again")
}

// version labels a charter commit "vN" by its position on main's
// first-parent history (redline.Version), or "an unmerged version".
func version(id string) string {
	if id == "" {
		return "no version"
	}
	if v := redline.Version(charterRepo, CharterBranch, id); v > 0 {
		return "v" + strconv.Itoa(v)
	}
	return "an unmerged version"
}

func short(id string) string {
	if len(id) > 8 {
		return id[:8]
	}
	return id
}

func shortAddr(a string) string {
	if len(a) < 12 {
		return a
	}
	return a[:6] + "…" + a[len(a)-4:]
}

const redlineURL = "/r/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/v0"

func rlink(text, page string) string {
	return "[" + text + "](" + redlineURL + ":" + charterRepo + page + ")"
}

// Render shows the charter head, who signed which version (and so who can
// vote), the proposals with every vote and the charter version it was cast
// under, and embeds the redline of the latest amendment rendered by the
// redline realm (an on-chain cross-realm Render call).
func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# Charter DAO\n\n")
	sb.WriteString("Members vote only with a signature on the exact current charter head (`redline.HasSignedHead`). " +
		"When an amendment is committed or merged, every earlier signature stops counting until the member reads the " +
		"redline and signs the new head.\n\n")
	head := redline.Head(charterRepo, CharterBranch)
	if head == "" {
		sb.WriteString("_The charter repo " + sanitize.InlineCode(charterRepo) + " has no commits yet._\n")
		return sb.String()
	}
	hv := version(head)
	sb.WriteString("## Charter\n\n")
	sb.WriteString("Repo " + rlink(charterRepo, "") + " · head **" + hv + "** " + rlink(short(head), "/-/commit/"+head) +
		" · " + rlink("read", "/-/blob/main/"+CharterPath) + " · " + rlink("blame", "/-/blame/main/"+CharterPath) +
		" · " + rlink("history", "/-/log") + " · " + rlink("sign it (form on the repo page)", "") + "\n\n")

	sb.WriteString("## Signatures\n\n")
	sigs := strings.Split(strings.TrimSuffix(redline.Signatures(charterRepo), "\n"), "\n")
	if len(sigs) == 0 || sigs[0] == "" {
		sb.WriteString("_Nobody has signed yet._\n\n")
	} else {
		sb.WriteString("| member | signed | can vote | |\n|---|---|---|---|\n")
		for _, line := range sigs {
			f := strings.Split(line, "	")
			who, id := f[0], f[1]
			can, act := "✅ yes", ""
			if id != head {
				can = "❌ no, must re-sign " + hv
				act = rlink("redline "+version(id)+" → "+hv, "/-/diff/"+short(id)+"..main/"+CharterPath)
			}
			sb.WriteString("| `" + shortAddr(who) + "` | " + version(id) + " (" + rlink(short(id), "/-/commit/"+id) + ") | " +
				can + " | " + act + " |\n")
		}
		sb.WriteString("\n")
	}

	sb.WriteString("## Proposals\n\n")
	if len(proposals) == 0 {
		sb.WriteString("_None yet._\n\n")
	}
	for _, p := range proposals {
		sb.WriteString("- #" + strconv.Itoa(p.ID) + " " + sanitize.InlineText(p.Title) + ": " +
			strconv.Itoa(p.Yes) + " yes / " + strconv.Itoa(p.No) + " no (charter " + short(p.Charter) + ", proposed under " +
			version(p.Charter) + ")\n")
		for _, v := range p.votes {
			f := strings.Split(v, " ")
			sb.WriteString("  - `" + shortAddr(f[0]) + "` voted " + f[1] + " under " + version(f[2]) + "\n")
		}
	}

	sb.WriteString("\n## How to take part\n\n")
	sb.WriteString("1. Read the charter and, if it changed since you signed, the redline linked above.\n")
	sb.WriteString("2. Sign the head: `Sign(\"" + charterRepo + "\", \"main\")` on the redline realm (form on the " +
		rlink("repo page", "") + ").\n")
	sb.WriteString("3. Vote here: `Vote(id, true|false)` or `Propose(title)` ([forms]($help)).\n\n")

	if log := redline.Log(charterRepo, CharterBranch, 2); strings.Count(log, "\n") == 2 {
		prev := strings.Split(strings.Split(log, "\n")[1], " ")[1]
		sb.WriteString("---\n\n## Latest amendment: " + version(prev) + " → " + hv + "\n\n")
		sb.WriteString("Rendered by the redline realm (cross-realm `Render`):\n\n")
		sb.WriteString(redline.Render(charterRepo + "/-/diff/" + short(prev) + ".." + short(head) + "/" + CharterPath))
	}
	return sb.String()
}
