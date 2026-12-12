package charterdao

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	redline "gno.land/r/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/v0"
)

const (
	realmURL   = "/r/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/charterdao/v1"
	redlineURL = "/r/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/v0"

	// the same flags as the redline realm's gnokey examples
	gnokeyTail = " -gas-fee 100000ugnot -gas-wanted 100000000 -broadcast -chainid $CHAINID -remote $REMOTE YOURKEY"
	gnokeyEnv  = "# gnodev: CHAINID=dev REMOTE=127.0.0.1:26657 · onyx: CHAINID=onyx-1 REMOTE=https://rpc.onyx.testnets.gno.land:443\n"

	// homeRows bounds the proposals table on the home page (~0.8M gas a
	// row); older proposals stay reachable at p/{id}.
	homeRows = 50
)

// Render routes:
//
//	""        charter, members with signature status, proposals, propose forms
//	"p/{id}"  proposal: details, tally, countdown, vote / execute forms
//
// Anything else renders a "not found" page; Render never panics on a path.
func Render(path string) string {
	if i := strings.Index(path, "?"); i >= 0 {
		path = path[:i]
	}
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome()
	}
	if strings.HasPrefix(path, "p/") {
		if id, err := strconv.Atoi(path[2:]); err == nil && id >= 1 && id <= len(proposals) {
			return renderProposal(proposals[id-1])
		}
		return crumbs("not found") + "# Not found\n\nNo proposal " + sanitize.InlineCode(path[2:]) +
			". [All proposals](" + realmURL + ")\n"
	}
	return crumbs("not found") + "# Not found\n\nUnknown page " + sanitize.InlineCode(path) +
		". [Charter DAO home](" + realmURL + ")\n"
}

// ---------------------------------------------------------------------------
// home

func renderHome() string {
	var sb strings.Builder
	head := redline.Head(charterRepo, MainBranch)
	sb.WriteString("# Charter DAO v1\n\n")
	sb.WriteString("A DAO that owns its charter. This realm created the redline repo " + rlink(sanitize.InlineCode(charterRepo), "") +
		" in its `init`, so the repo owner is the realm itself, not a person. There is no admin: the charter's main " +
		"branch changes only when a passed amendment is executed, and then the DAO merges it.\n\n")

	sb.WriteString("## Charter\n\n")
	if head == "" {
		sb.WriteString("_The charter repo has no commits._\n\n")
	} else {
		sb.WriteString("Current version **" + versionOf(head) + "** · head " + commitLink(head) + " · " +
			rlink("read", "/-/blob/main/"+CharterPath) + " · " + rlink("blame", "/-/blame/main/"+CharterPath) + " · " +
			rlink("history", "/-/log") + " · " + rlink("merge requests", "/-/mrs") + "\n\n")
	}
	sb.WriteString("Merge policy `" + RepoPolicy + "`: only the DAO merges, and only " + i64(VotingPeriod) +
		" blocks after the merge request last changed.\n\n")
	sb.WriteString("**Sign the current version** on the redline realm: " + rlink("Sign form on the repo page", "") +
		" (repo `" + charterRepo + "`, ref `main`). Signing is your own transaction there; the DAO cannot sign " +
		"for you. Only members who signed the current version can vote on amendments.\n\n")

	sb.WriteString("## Members (" + itoa(len(members)) + ")\n\n")
	sb.WriteString("| member | signed current head | signature |\n|---|---|---|\n")
	for _, m := range members {
		sig := redline.SignedCommit(charterRepo, m)
		mark, detail := "❌", "never signed"
		switch {
		case sig == "":
		case sig == head:
			mark, detail = "✅", versionOf(sig)+" "+commitLink(sig)
		default:
			detail = versionOf(sig) + " " + commitLink(sig)
			if head != "" {
				detail += " · " + rlink("redline since", "/-/diff/"+short(sig)+".."+short(head)+"/"+CharterPath)
			}
		}
		sb.WriteString("| `" + m.String() + "` | " + mark + " | " + detail + " |\n")
	}

	sb.WriteString("\n## Proposals\n\n")
	if len(proposals) == 0 {
		sb.WriteString("_No proposals yet._\n")
	} else {
		now := runtime.ChainHeight()
		sb.WriteString("| # | kind | title | proposer | status | votes | voting |\n|---:|---|---|---|---|---|---|\n")
		oldest := len(proposals) - homeRows
		if oldest < 0 {
			oldest = 0
		}
		for i := len(proposals) - 1; i >= oldest; i-- {
			p := proposals[i]
			id := itoa(p.ID)
			votes := itoa(len(p.Ballots)) + " of " + itoa(len(p.Eligible)) + " voted"
			if p.Status == StatusOpen {
				t := tally(p)
				votes = itoa(t.Yes) + " yes · " + itoa(t.No) + " no counted · " + votes
			}
			sb.WriteString("| " + plink("#"+id, p.ID) + " | " + kindCell(p) + " | " + plink(sanitize.TableCell(p.Title), p.ID) +
				" | `" + shortAddr(p.Proposer.String()) + "` | " + statusLabel(p.Status) + " | " + votes + " | " +
				windowCell(p, now) + " |\n")
		}
		if oldest > 0 {
			sb.WriteString("\n_Newest " + itoa(homeRows) + " of " + itoa(len(proposals)) + " proposals; older ones at " +
				"`p/1` … `p/" + itoa(oldest) + "`, e.g. " + plink("#1", 1) + "._\n")
		}
	}

	sb.WriteString("\n## Propose\n\n")
	sb.WriteString("Members only. Voting lasts " + i64(VotingPeriod) + " blocks; after that anyone executes.\n\n")
	sb.WriteString("**Amend the charter.** 1) On the redline realm, create a branch from `main` " +
		"(" + rlink("Branch form on the repo page", "") + "). 2) Commit the amended `" + CharterPath + "` to it " +
		"(patch form on the " + rlink("file page", "/-/blob/main/"+CharterPath) + ", or `redline push`). " +
		"3) Propose the branch here; the DAO opens the merge request itself. The branch must merge cleanly into " +
		"main, and it must not move afterwards, or the amendment fails at execution.\n\n")
	sb.WriteString(form("ProposeAmend", "src~your branch, e.g. yourname/article-5", "title~short title of the amendment"))
	sb.WriteString("\n**Add a member:**\n\n")
	sb.WriteString(form("ProposeAddMember", "member~g1... address of the new member", "title~why"))
	sb.WriteString("\n**Remove a member** (the last member cannot be removed):\n\n")
	sb.WriteString(form("ProposeRemoveMember", "member~g1... address of the member", "title~why"))
	sb.WriteString("\nThe same with gnokey:\n\n")
	sb.WriteString(codeBlock(gnokeyEnv +
		gnokey("ProposeAmend", "yourname/article-5", "Add article 5") + "\n" +
		gnokey("ProposeAddMember", "g1...", "Add a member") + "\n" +
		gnokey("ProposeRemoveMember", "g1...", "Remove a member") + "\n"))

	sb.WriteString("\n## Rules\n\n")
	sb.WriteString("- Voting period: **" + i64(VotingPeriod) + "** blocks from the proposal's block; one vote per member, " +
		"changeable until voting ends; only members at proposal time vote.\n")
	sb.WriteString("- Quorum: counted votes ≥ **" + itoa(QuorumPercent) + "%** of the members who could vote. " +
		"Majority: yes > **" + itoa(MajorityPercent) + "%** of counted votes.\n")
	sb.WriteString("- A vote counts only if its member is still a member at execution and, on an amendment, " +
		"still has a signature on the current head of main.\n")
	sb.WriteString("- An amendment is merged exactly as voted: if its branch or main moved, it fails and must be proposed again.\n")
	sb.WriteString("- The last member cannot be removed. There is no admin and no direct write to main.\n")
	return sb.String()
}

// ---------------------------------------------------------------------------
// proposal page

func renderProposal(p *Proposal) string {
	id := itoa(p.ID)
	now := runtime.ChainHeight()
	head := redline.Head(charterRepo, MainBranch)
	open := p.Status == StatusOpen
	votingOpen := open && now <= p.End

	var sb strings.Builder
	sb.WriteString(crumbs("proposal #" + id))
	sb.WriteString("# Proposal #" + id + ": " + sanitize.InlineText(p.Title) + "\n\n")
	sb.WriteString("**" + kindName(p.Kind) + "** · " + statusLabel(p.Status) + " · proposed by `" + p.Proposer.String() +
		"` at block " + i64(p.Created) + "\n\n")

	switch p.Kind {
	case KindAmend:
		mr := itoa(p.MR)
		sb.WriteString("- merge request " + rlink("!"+mr, "/-/mr/"+mr) + ": branch " + sanitize.InlineCode(p.Src) + " → `main`\n")
		sb.WriteString("- proposed change: " + rlink("redline main → "+sanitize.InlineText(p.Src), "/-/diff/"+short(p.MainHead)+".."+short(p.SrcHead)+"/"+CharterPath) + "\n")
		sb.WriteString("- source head when proposed " + commitLink(p.SrcHead))
		if open {
			if cur := redline.Head(charterRepo, p.Src); cur == p.SrcHead {
				sb.WriteString(" · ✅ unchanged")
			} else {
				sb.WriteString(" · ⚠️ moved to " + commitLink(cur) + ": execution will fail")
			}
		}
		sb.WriteString("\n- main when proposed " + versionOf(p.MainHead) + " " + commitLink(p.MainHead))
		if open {
			if head == p.MainHead {
				sb.WriteString(" · ✅ unchanged")
			} else {
				sb.WriteString(" · ⚠️ main moved to " + versionOf(head) + " " + commitLink(head) + ": execution will fail")
			}
		}
		sb.WriteString("\n")
		if p.Merged != "" {
			sb.WriteString("- merged as " + versionOf(p.Merged) + " " + commitLink(p.Merged) + "\n")
		}
	case KindAddMember, KindRemoveMember:
		sb.WriteString("- member `" + p.Target.String() + "` (currently " + memberWord(isIn(members, p.Target)) + ")\n")
	}

	sb.WriteString("\n## Voting\n\n")
	switch {
	case votingOpen:
		left := p.End - now
		sb.WriteString("⏳ Voting is open until block **" + i64(p.End) + "** (now " + i64(now) + ": **" +
			i64(left) + "** more blocks). Execution from block " + i64(p.End+1) + ".\n\n")
	case open:
		sb.WriteString("⌛ Voting ended at block " + i64(p.End) + ". Anyone can execute it now.\n\n")
	default:
		sb.WriteString("Closed at block " + i64(p.Executed) + ": " + statusLabel(p.Status) + " — " +
			sanitize.InlineText(p.Reason) + "\n\n")
	}
	if open {
		t := tally(p)
		counted := t.Yes + t.No
		need := (len(p.Eligible)*QuorumPercent + 99) / 100
		if need < 1 {
			need = 1
		}
		verdict := "❌ would not pass"
		if t.Passed {
			verdict = "✅ would pass"
		}
		sb.WriteString("| tally now | |\n|---|---|\n")
		sb.WriteString("| yes (counted) | " + itoa(t.Yes) + " |\n| no (counted) | " + itoa(t.No) + " |\n")
		sb.WriteString("| ballots cast | " + itoa(len(p.Ballots)) + " of " + itoa(len(p.Eligible)) + " members |\n")
		sb.WriteString("| quorum | " + itoa(counted) + " of " + itoa(need) + " counted votes needed |\n")
		sb.WriteString("| majority | yes > " + itoa(MajorityPercent) + "% of counted |\n")
		sb.WriteString("| if executed now | " + verdict + " (" + sanitize.TableCell(t.Why) + ") |\n\n")
	}

	sb.WriteString("| member | vote | at block |")
	if open {
		sb.WriteString(" counts now |\n|---|---|---:|---|\n")
	} else {
		sb.WriteString("\n|---|---|---:|\n")
	}
	for _, m := range p.Eligible {
		vote, at := "—", ""
		for _, b := range p.Ballots {
			if b.Voter == m {
				vote, at = yesNo(b.Yes), i64(b.Height)
			}
		}
		sb.WriteString("| `" + m.String() + "` | " + vote + " | " + at + " |")
		if open {
			sb.WriteString(" " + countsCell(p, m, vote != "—") + " |")
		}
		sb.WriteString("\n")
	}

	if !open {
		return sb.String()
	}
	sb.WriteString("\n## Act\n\n")
	if votingOpen {
		if p.Kind == KindAmend {
			sb.WriteString("Only members who signed the current charter (" + versionOf(head) + ") can vote on an amendment: " +
				rlink("sign it on the repo page", "") + " first. ")
		}
		sb.WriteString("Voting again with the other choice changes your vote.\n\n")
		sb.WriteString("**Vote yes:**\n\n" + form("Vote", "id="+id, "yes=true"))
		sb.WriteString("\n**Vote no:**\n\n" + form("Vote", "id="+id, "yes=false"))
		sb.WriteString("\n**Execute** (anyone) from block " + i64(p.End+1) + ".\n\nThe same with gnokey:\n\n")
		sb.WriteString(codeBlock(gnokeyEnv + gnokey("Vote", id, "true") + "\n" + gnokey("Execute", id) + "\n"))
		return sb.String()
	}
	sb.WriteString("**Execute** (anyone): applies the proposal if it passed, otherwise closes it with its final status.\n\n")
	sb.WriteString(form("Execute", "id="+id))
	sb.WriteString("\nThe same with gnokey:\n\n")
	sb.WriteString(codeBlock(gnokeyEnv + gnokey("Execute", id) + "\n"))
	return sb.String()
}

// countsCell says whether m's ballot on p would count if executed now.
func countsCell(p *Proposal, m address, voted bool) string {
	switch {
	case !isIn(members, m):
		return "❌ no longer a member"
	case p.Kind == KindAmend && !redline.HasSignedHead(charterRepo, MainBranch, m):
		return "❌ has not signed the current head"
	case !voted:
		return "can vote"
	}
	return "✅"
}

// ---------------------------------------------------------------------------
// helpers

func kindName(kind string) string {
	switch kind {
	case KindAmend:
		return "amendment"
	case KindAddMember:
		return "add member"
	case KindRemoveMember:
		return "remove member"
	}
	return kind
}

func kindCell(p *Proposal) string {
	switch p.Kind {
	case KindAmend:
		return "amend " + rlink("!"+itoa(p.MR), "/-/mr/"+itoa(p.MR))
	case KindAddMember:
		return "add `" + shortAddr(p.Target.String()) + "`"
	case KindRemoveMember:
		return "remove `" + shortAddr(p.Target.String()) + "`"
	}
	return p.Kind
}

func statusLabel(s string) string {
	switch s {
	case StatusOpen:
		return "⏳ open"
	case StatusExecuted:
		return "✅ executed"
	case StatusRejected:
		return "❌ rejected"
	case StatusFailed:
		return "⚠️ failed"
	}
	return s
}

// windowCell is the voting column of the proposals table: a countdown
// while open, then "ready to execute", then the closing block.
func windowCell(p *Proposal, now int64) string {
	switch {
	case p.Status != StatusOpen:
		return "closed at block " + i64(p.Executed)
	case now <= p.End:
		return i64(p.End-now) + " blocks left (ends " + i64(p.End) + ")"
	}
	return "ended " + i64(p.End) + ", " + plink("execute", p.ID)
}

func memberWord(is bool) string {
	if is {
		return "a member"
	}
	return "not a member"
}

// versionOf labels a commit with its version on main ("v3"), or says it
// is not on main.
func versionOf(id string) string {
	if id == "" {
		return "(none)"
	}
	if v := redline.Version(charterRepo, MainBranch, id); v > 0 {
		return "v" + itoa(v)
	}
	return "unmerged commit"
}

func crumbs(tail string) string {
	return "[Charter DAO v1](" + realmURL + ") / " + tail + "\n\n"
}

// rlink links a page of the charter repo on the redline realm.
func rlink(text, page string) string {
	return "[" + text + "](" + redlineURL + ":" + charterRepo + page + ")"
}

// plink links proposal id on this realm.
func plink(text string, id int) string {
	return "[" + text + "](" + realmURL + ":p/" + itoa(id) + ")"
}

func commitLink(id string) string {
	if id == "" {
		return "(none)"
	}
	return rlink("`"+short(id)+"`", "/-/commit/"+id)
}

func shortAddr(a string) string {
	if len(a) < 12 {
		return a
	}
	return a[:6] + "…" + a[len(a)-4:]
}

// form renders a <gno-form> calling fn on this realm, in the same way as
// the redline realm: fields are "name=value" (readonly) or
// "name~placeholder" (editable, empty).
func form(fn string, fields ...string) string {
	var sb strings.Builder
	sb.WriteString("<gno-form exec=\"" + fn + "\">\n")
	for _, f := range fields {
		if i := strings.IndexAny(f, "=~"); i > 0 {
			name, val := f[:i], sanitize.HTMLEscape(f[i+1:])
			if f[i] == '=' {
				sb.WriteString("<gno-input name=\"" + name + "\" value=\"" + val + "\" readonly=\"true\" />\n")
			} else {
				sb.WriteString("<gno-input name=\"" + name + "\" placeholder=\"" + val + "\" />\n")
			}
		}
	}
	sb.WriteString("</gno-form>\n")
	return sb.String()
}

// gnokey returns a gnokey command calling fn on this realm (callers pass
// ids, booleans and placeholders only).
func gnokey(fn string, args ...string) string {
	s := "gnokey maketx call -pkgpath " + PkgPath + " -func " + fn
	for _, a := range args {
		s += " -args \"" + a + "\""
	}
	return s + gnokeyTail
}

func codeBlock(content string) string {
	return "```\n" + content + "```\n"
}

func itoa(n int) string { return strconv.Itoa(n) }

func i64(n int64) string { return strconv.FormatInt(n, 10) }
