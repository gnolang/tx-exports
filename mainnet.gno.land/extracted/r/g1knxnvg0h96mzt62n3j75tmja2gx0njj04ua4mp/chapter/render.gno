package chapter

import (
	"strconv"
	"strings"
	"time"

	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"

	el "gno.land/p/g1knxnvg0h96mzt62n3j75tmja2gx0njj04ua4mp/electionlogic"
)

// basePath is the gnoweb path of this realm, for example
// "/r/g1.../chapter". Computed once at deploy time.
var basePath = strings.TrimPrefix(realmPkgPath, "gno.land")

// realmPkgPath is this realm's full package path. The vote link carries it,
// with the chain ID, so one hosted helper serves testnet and mainnet.
var realmPkgPath = unsafe.CurrentRealm().PkgPath()

// HelperURL is the hosted ballot helper. The election page links to it with
// the organisation, election and candidate list in the query string, so a
// voter picks a name instead of copying an address.
const HelperURL = "https://chapter-gnome.vercel.app/helper.html"

// Render routes:
//
//	""                         organisation list and how it works
//	"about"                    limits and trust model
//	"org/<slug>"               organisation page
//	"org/<slug>/e/<id>"        election card
//	"org/<slug>/e/<id>/roll"   full voter roll
//	"org/<slug>/e/<id>/ballots" opened ballots
//	"org/<slug>/office/<slug>" office holder and past terms
//
// Unknown paths return a short page, never a panic.
func Render(path string) string {
	if i := strings.Index(path, "?"); i >= 0 {
		path = path[:i]
	}
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome()
	}
	if path == "about" {
		return renderAbout()
	}
	parts := strings.Split(path, "/")
	if parts[0] != "org" || len(parts) < 2 {
		return renderNotFound()
	}
	slug := parts[1]
	switch {
	case len(parts) == 2:
		return renderOrg(slug)
	case len(parts) == 4 && parts[2] == "e":
		return renderElection(slug, parts[3])
	case len(parts) == 5 && parts[2] == "e" && parts[4] == "roll":
		return renderRoll(slug, parts[3])
	case len(parts) == 5 && parts[2] == "e" && parts[4] == "ballots":
		return renderBallots(slug, parts[3])
	case len(parts) == 4 && parts[2] == "office":
		return renderOffice(slug, parts[3])
	}
	return renderNotFound()
}

func link(label, subpath string) string {
	if subpath == "" {
		return "[" + label + "](" + basePath + ")"
	}
	return "[" + label + "](" + basePath + ":" + subpath + ")"
}

func orgPath(slug string) string { return "org/" + slug }

func electionPath(slug, id string) string { return "org/" + slug + "/e/" + id }

func fmtTime(t int64) string {
	return time.Unix(t, 0).UTC().Format("2006-01-02 15:04:05 UTC")
}

func code(s string) string {
	if s == "" {
		return "(none)"
	}
	return "`" + s + "`"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Chapter\n\n")
	b.WriteString("Elections for small organisations, with every rule enforced by this realm and every step public.\n\n")
	b.WriteString("## How it works\n\n")
	b.WriteString("1. An officer creates an election with a fixed timetable and a voter roll.\n")
	b.WriteString("2. When nomination opens, the roll is frozen and its hash is fixed. The officer adds candidates from the roll, each with a name. Candidates can attest that they checked the roll.\n")
	b.WriteString("3. During voting, each voter seals a vote: a hash of their choice and a secret salt.\n")
	b.WriteString("4. During reveal, each voter opens the vote by sending the choice and the salt. Only opened votes count.\n")
	b.WriteString("5. After the reveal deadline anyone can certify the result. An elected winner becomes the office holder, which other realms can read.\n\n")
	b.WriteString("Votes are public after they are opened. This is not a secret ballot. Read " + link("limits and trust model", "about") + ".\n\n")
	b.WriteString("## Organisations\n\n")
	if orgs.Size() == 0 {
		b.WriteString("No organisations yet.\n")
		return b.String()
	}
	b.WriteString("| Organisation | Slug | Elections |\n|---|---|---|\n")
	orgs.Iterate("", "", func(key string, v any) bool {
		o := v.(*org)
		b.WriteString("| " + link(sanitize.TableCell(o.name), orgPath(o.slug)) + " | " + code(o.slug) + " | " + strconv.Itoa(o.elections.Size()) + " |\n")
		return false
	})
	return b.String()
}

func renderAbout() string {
	var b strings.Builder
	b.WriteString("# Limits and trust model\n\n")
	b.WriteString(link("Home", "") + "\n\n")
	b.WriteString("## What this realm enforces\n\n")
	b.WriteString("- The timetable is fixed when the election is created. No function can change it.\n")
	b.WriteString("- The roll can change only before nomination starts. After that it is frozen and its hash is public.\n")
	b.WriteString("- Only voters on the roll can be candidates, seal and open votes, and each can open one vote.\n")
	b.WriteString("- A vote counts only if the opened choice and salt match the sealed hash.\n")
	b.WriteString("- Anyone can certify after the reveal deadline. The result is computed here, not announced by a person.\n")
	b.WriteString("- The officer adds the candidates, but cannot be on the roll, be a candidate, or vote in their own election.\n\n")
	b.WriteString("## What it cannot fix\n\n")
	b.WriteString("- Not a secret ballot. Votes are public after they are opened and tied to addresses. Vote buying and coercion remain possible.\n")
	b.WriteString("- The roll is only as honest as the officer. Chapter makes the officer's actions public. It cannot decide who should be on the roll.\n")
	b.WriteString("- Opened votes show a running tally, so voters can see partial results and may choose not to open their vote.\n")
	b.WriteString("- Block time is approximate. Windows are only as precise as block time.\n")
	b.WriteString("- Anyone with access to a voter's key can vote as that voter.\n")
	b.WriteString("- The office holder is the winner of the most recently certified election for that office. A void or tied result leaves the previous holder in place.\n")
	b.WriteString("- Chapter is new and has not had an independent security audit. Start with low-stakes elections.\n")
	return b.String()
}

func renderNotFound() string {
	return "# Page not found\n\nThis page does not exist. Go to " + link("the home page", "") + ".\n"
}

func renderOrg(slug string) string {
	o, ok := getOrg(slug)
	if !ok {
		return "# Organisation not found\n\nNo organisation uses that slug. Go to " + link("the home page", "") + ".\n"
	}
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(o.name) + "\n\n")
	b.WriteString(link("Home", "") + "\n\n")
	b.WriteString("- Slug: " + code(o.slug) + "\n")
	b.WriteString("- Officer: " + code(o.founder.String()) + "\n")
	b.WriteString("- Created: " + fmtTime(o.createdAt) + "\n\n")

	b.WriteString("## Offices\n\n")
	if o.offices.Size() == 0 {
		b.WriteString("No offices yet.\n\n")
	} else {
		b.WriteString("| Office | Current holder |\n|---|---|\n")
		o.offices.Iterate("", "", func(key string, v any) bool {
			off := v.(*office)
			holder := "none yet"
			if len(off.terms) > 0 {
				t := off.terms[len(off.terms)-1]
				holder = who(termName(slug, t), t.holder, true)
			}
			b.WriteString("| " + link(off.name, orgPath(slug)+"/office/"+off.name) + " | " + holder + " |\n")
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Elections\n\n")
	if o.elections.Size() == 0 {
		b.WriteString("No elections yet.\n")
		return b.String()
	}
	b.WriteString("| Election | Office | Phase | Voting opens |\n|---|---|---|---|\n")
	o.elections.ReverseIterate("", "", func(key string, v any) bool {
		e := v.(*election)
		b.WriteString("| " + link("Election "+e.id, electionPath(slug, e.id)) + " | " + e.office + " | " + phaseOf(e, now).String() + " | " + fmtTime(e.tt.VotingStart) + " |\n")
		return false
	})
	return b.String()
}

// phaseAdvice is one sentence telling a reader what can happen now.
func phaseAdvice(e *election, ph el.Phase) string {
	switch ph {
	case el.PhaseDraft:
		return "The officer is preparing the roll. Check that your address is on it before nomination opens."
	case el.PhaseNomination:
		return "The officer is adding candidates from the roll. The roll is frozen."
	case el.PhaseGap:
		return "Nomination is closed. Candidates can attest the roll hash. Voting opens soon."
	case el.PhaseVoting:
		if e.candidates.Size() == 0 {
			return "Voting is open, but the officer added no candidates, so there is nothing to vote for."
		}
		return "Seal your vote now with the vote link below. Keep your salt: you need it to open your vote later."
	case el.PhaseReveal:
		if e.candidates.Size() == 0 {
			return "No candidates were added, so there are no votes to open."
		}
		return "Open your vote now with the vote link below, the same candidate and your salt. A sealed vote that is not opened is not counted."
	case el.PhaseClosed:
		return "The reveal deadline has passed. Anyone can certify the result now."
	case el.PhaseCertified:
		return "The result is certified and final."
	case el.PhaseCancelled:
		return "This election was cancelled by the officer. Nothing more can happen."
	}
	return ""
}

func renderElection(slug, id string) string {
	o, ok := getOrg(slug)
	if !ok {
		return renderOrg(slug)
	}
	e, ok := getElection(slug, id)
	if !ok {
		return "# Election not found\n\n" + link("Back to "+sanitize.InlineText(o.name), orgPath(slug)) + "\n"
	}
	now := time.Now().Unix()
	ph := phaseOf(e, now)
	ep := electionPath(slug, id)

	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(o.name) + ": election " + e.id + " for " + e.office + "\n\n")
	b.WriteString(link("Home", "") + " / " + link(sanitize.InlineText(o.name), orgPath(slug)) + " / Election " + e.id + "\n\n")
	b.WriteString("**Phase: " + ph.String() + ".** " + phaseAdvice(e, ph) + "\n\n")
	if e.cancelled {
		b.WriteString("> Cancelled on " + fmtTime(e.cancelledAt) + ". Reason: " + sanitize.InlineText(e.cancelReason) + "\n\n")
	}

	b.WriteString("## Timetable\n\n")
	b.WriteString("Fixed at creation. It cannot be changed.\n\n")
	b.WriteString("| Step | Opens | Closes |\n|---|---|---|\n")
	b.WriteString("| Nomination | " + fmtTime(e.tt.NominationStart) + " | " + fmtTime(e.tt.NominationEnd) + " |\n")
	b.WriteString("| Seal your vote (commit) | " + fmtTime(e.tt.VotingStart) + " | " + fmtTime(e.tt.VotingEnd) + " |\n")
	b.WriteString("| Open your vote (reveal) | " + fmtTime(e.tt.VotingEnd) + " | " + fmtTime(e.tt.RevealEnd) + " |\n\n")
	b.WriteString("- Officer: " + code(e.officer.String()) + "\n")
	b.WriteString("- Quorum (opened votes needed): " + strconv.Itoa(e.quorum) + "\n\n")

	b.WriteString("## Voter roll\n\n")
	rh := currentRollHash(e, now)
	b.WriteString("- Voters on the roll: " + strconv.Itoa(e.roll.Size()) + " (" + link("see the roll", ep+"/roll") + ")\n")
	switch {
	case e.rollFrozen:
		b.WriteString("- Roll hash (frozen): " + code(rh) + "\n")
	case e.cancelled:
		b.WriteString("- Roll hash: not stored, the election was cancelled\n")
	case rh != "":
		b.WriteString("- Roll hash (fixed, stored on the next action): " + code(rh) + "\n")
	default:
		b.WriteString("- Roll hash: fixed when nomination opens\n")
	}
	attested := 0
	e.candidates.Iterate("", "", func(_ string, v any) bool {
		if v.(*candidate).attested {
			attested++
		}
		return false
	})
	b.WriteString("- " + strconv.Itoa(attested) + " of " + strconv.Itoa(e.candidates.Size()) + " candidates have attested the roll hash\n\n")

	b.WriteString("## Candidates\n\n")
	if e.candidates.Size() == 0 {
		b.WriteString("No candidates yet.\n\n")
	} else {
		showVotes := ph == el.PhaseReveal || ph == el.PhaseClosed || ph == el.PhaseCertified
		if showVotes {
			b.WriteString("| Candidate | Address | Attested roll | Opened votes |\n|---|---|---|---|\n")
		} else {
			b.WriteString("| Candidate | Address | Attested roll |\n|---|---|---|\n")
		}
		e.candidates.Iterate("", "", func(key string, v any) bool {
			c := v.(*candidate)
			att := "no"
			if c.attested {
				att = "yes"
			}
			row := "| " + sanitize.TableCell(c.name) + " | " + code(c.addr.String()) + " | " + att
			if showVotes {
				n := e.counts.Get(key).(int)
				row += " | " + strconv.Itoa(n)
			}
			b.WriteString(row + " |\n")
			return false
		})
		b.WriteString("\n")
		if ph == el.PhaseVoting || ph == el.PhaseReveal {
			b.WriteString("**[Vote in this election](" + helperLink(e) + ")**: the ballot helper opens with these candidates. Pick a name, connect your wallet, and seal or open your vote.\n\n")
		}
	}

	b.WriteString("## Ballots\n\n")
	b.WriteString("| Sealed | Opened | Not opened |\n|---|---|---|\n")
	sealed := e.sealed
	opened := e.opened
	b.WriteString("| " + strconv.Itoa(sealed) + " | " + strconv.Itoa(opened) + " | " + strconv.Itoa(sealed-opened) + " |\n\n")
	b.WriteString("Only opened votes are counted. Opened votes are public: " + link("see opened ballots", ep+"/ballots") + ".\n\n")

	b.WriteString("## Result\n\n")
	b.WriteString(renderResult(e, ph))

	b.WriteString("\n## How to verify\n\n")
	b.WriteString("- The roll hash is sha256 of `chapter/roll/v1`, a newline, and the sorted roll addresses joined by newlines, in lowercase hex.\n")
	b.WriteString("- A sealed vote is sha256 of `chapter/v1|" + slug + "|" + e.id + "|<voter>|<candidate>|<salt>` in lowercase hex.\n")
	b.WriteString("- Every action emits an event, and every transaction is public on the chain.\n")
	return b.String()
}

func renderResult(e *election, ph el.Phase) string {
	switch ph {
	case el.PhaseCancelled:
		return "No result. The election was cancelled.\n"
	case el.PhaseCertified:
	case el.PhaseClosed:
		return "Not certified yet. Anyone can call `Certify` now.\n"
	default:
		return "No result yet. Certification is possible after " + fmtTime(e.tt.RevealEnd) + ".\n"
	}
	r := e.result
	var b strings.Builder
	switch r.status {
	case el.StatusElected:
		b.WriteString("**Elected:** " + who(candidateName(e, r.winner), r.winner, false) + " with " + strconv.Itoa(r.topVotes) + " of " + strconv.Itoa(r.revealed) + " opened votes.\n\n")
	case el.StatusTied:
		names := make([]string, len(r.tied))
		for i, a := range r.tied {
			names[i] = who(candidateName(e, a), a, false)
		}
		b.WriteString("**Tied:** " + strings.Join(names, ", ") + " with " + strconv.Itoa(r.topVotes) + " votes each. Chapter does not break ties. The organisation must hold a new election.\n\n")
	default:
		b.WriteString("**Void:** " + r.reason + ". No one was elected.\n\n")
	}
	b.WriteString(ufmt.Sprintf("- Sealed: %d, opened: %d, quorum: %d\n", r.committed, r.revealed, e.quorum))
	b.WriteString("- Certified: " + fmtTime(r.certifiedAt) + "\n")
	b.WriteString("- Roll hash at certification: " + code(r.rollHash) + "\n")
	return b.String()
}

func renderRoll(slug, id string) string {
	e, ok := getElection(slug, id)
	if !ok {
		return renderNotFound()
	}
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString("# Voter roll: election " + e.id + "\n\n")
	b.WriteString(link("Back to the election", electionPath(slug, id)) + "\n\n")
	if now < e.tt.NominationStart && !e.cancelled {
		b.WriteString("The roll can still change until nomination opens on " + fmtTime(e.tt.NominationStart) + ".\n\n")
	} else {
		b.WriteString("Roll hash: " + code(currentRollHash(e, now)) + "\n\n")
	}
	b.WriteString(strconv.Itoa(e.roll.Size()) + " addresses, in the sorted order used for the hash:\n\n")
	i := 0
	e.roll.Iterate("", "", func(key string, _ any) bool {
		i++
		b.WriteString(strconv.Itoa(i) + ". " + code(key) + "\n")
		return false
	})
	return b.String()
}

func renderBallots(slug, id string) string {
	e, ok := getElection(slug, id)
	if !ok {
		return renderNotFound()
	}
	var b strings.Builder
	b.WriteString("# Opened ballots: election " + e.id + "\n\n")
	b.WriteString(link("Back to the election", electionPath(slug, id)) + "\n\n")
	b.WriteString("Each opened vote is public. Sealed votes that were never opened are listed without a choice.\n\n")
	if e.sealed == 0 {
		b.WriteString("No sealed votes.\n")
		return b.String()
	}
	b.WriteString("| Voter | Sealed hash | Opened for |\n|---|---|---|\n")
	e.roll.Iterate("", "", func(key string, v any) bool {
		bl := v.(*ballot)
		if bl.commitment == "" {
			return false
		}
		choice := "not opened"
		if bl.choice != "" {
			a := address(bl.choice)
			choice = who(candidateName(e, a), a, true)
		}
		b.WriteString("| " + code(key) + " | " + code(bl.commitment) + " | " + choice + " |\n")
		return false
	})
	return b.String()
}

func renderOffice(slug, officeSlug string) string {
	o, ok := getOrg(slug)
	if !ok {
		return renderOrg(slug)
	}
	v := o.offices.Get(officeSlug)
	if v == nil {
		return "# Office not found\n\n" + link("Back to "+sanitize.InlineText(o.name), orgPath(slug)) + "\n"
	}
	off := v.(*office)
	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(o.name) + ": " + off.name + "\n\n")
	b.WriteString(link("Home", "") + " / " + link(sanitize.InlineText(o.name), orgPath(slug)) + " / " + off.name + "\n\n")
	if len(off.terms) == 0 {
		b.WriteString("No one holds this office yet. A holder is written only by a certified, Elected result.\n")
		return b.String()
	}
	latest := off.terms[len(off.terms)-1]
	b.WriteString("**Current holder:** " + who(termName(slug, latest), latest.holder, false) + ", since " + fmtTime(latest.from) + " (" + link("election "+latest.electionID, electionPath(slug, latest.electionID)) + ")\n\n")
	b.WriteString("Other realms can read this with `OfficeHolder(\"" + slug + "\", \"" + off.name + "\")`.\n\n")
	b.WriteString("## All terms\n\n| From | Holder | Election |\n|---|---|---|\n")
	for i := len(off.terms) - 1; i >= 0; i-- {
		t := off.terms[i]
		b.WriteString("| " + fmtTime(t.from) + " | " + who(termName(slug, t), t.holder, true) + " | " + link(t.electionID, electionPath(slug, t.electionID)) + " |\n")
	}
	return b.String()
}

// candidateName returns the name the officer gave a candidate, or "" when the
// address is not a candidate of e.
func candidateName(e *election, a address) string {
	v := e.candidates.Get(a.String())
	if v == nil {
		return ""
	}
	return v.(*candidate).name
}

// termName returns the name the holder of a term had as a candidate in the
// election that elected them.
func termName(slug string, t term) string {
	e, ok := getElection(slug, t.electionID)
	if !ok {
		return ""
	}
	return candidateName(e, t.holder)
}

// who shows a candidate as "Name (`g1...`)", or the address alone when there
// is no name. inTable escapes the name for a table cell.
func who(name string, a address, inTable bool) string {
	if name == "" {
		return code(a.String())
	}
	if inTable {
		return sanitize.TableCell(name) + " (" + code(a.String()) + ")"
	}
	return sanitize.InlineText(name) + " (" + code(a.String()) + ")"
}

// helperLink builds the ballot helper URL for one election. Each candidate
// is one "c" value of the form "<address>:<name>". Addresses never contain
// a colon, so the helper splits at the first one.
func helperLink(e *election) string {
	q := "?net=" + queryEscape(runtime.ChainID()) + "&r=" + queryEscape(realmPkgPath) +
		"&org=" + queryEscape(e.orgSlug) + "&e=" + queryEscape(e.id)
	e.candidates.Iterate("", "", func(key string, v any) bool {
		q += "&c=" + queryEscape(key+":"+v.(*candidate).name)
		return false
	})
	return HelperURL + q
}

// queryEscape percent-encodes every byte outside the URL unreserved set.
// Spaces become %20, so the link is also safe inside Markdown.
func queryEscape(s string) string {
	const hex = "0123456789ABCDEF"
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == '-' || c == '_' || c == '.' || c == '~' {
			b.WriteByte(c)
			continue
		}
		b.WriteByte('%')
		b.WriteByte(hex[c>>4])
		b.WriteByte(hex[c&15])
	}
	return b.String()
}
