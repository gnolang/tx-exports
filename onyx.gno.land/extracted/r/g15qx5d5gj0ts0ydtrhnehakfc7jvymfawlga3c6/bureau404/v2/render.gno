package bureau404

import (
	"chain/runtime"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// render.gno builds the read-only Markdown views served by gnoweb
// (DESIGN_V2 section 6).
//
// Render never writes state. Every page reads a bounded number of records:
// lookups are by key and every list is capped (6 permits, MaxNoticesKept
// notices per file, 20 witness slots given and 20 received per permit, 20
// pool offers per permit, 20 Hall rows, 10 First Ten rows per permit, 20
// archive rows). Nothing a player typed is ever stored, and route segments
// are only echoed after being reduced to a safe character set by safeEcho.
//
// Lawbook pages render only the schedules published there: A, B and L for
// grass and R for busy (scheduleRowsShown). Every other schedule, the
// definitions and the errata are pointed to in the Official Gazette, the
// realm's source files. Transaction links never prefill a form or a
// declaration.

const disclaimer = "> **Notice.** Bureau 404 is a fictional, satirical bureaucracy running on a test network. " +
	"It is not a real government, identity authority, or official gno.land product. " +
	"All permits are for entertainment and confer no legal rights."

// readingAhead is printed for a department that has not opened yet.
const readingAhead = "The law is already published; reading ahead is permitted and is the only advantage the Bureau offers."

const (
	homeHallRows   = 5
	homeNoticeRows = 5
	poolShown      = 20
	cardWidth      = 52
)

// Render serves the Bureau's pages. See the routes in renderRoute.
func Render(path string) string {
	if len(path) > MaxRouteLen {
		var b strings.Builder
		b.WriteString("# 404: Page Not Found\n\n")
		b.WriteString("The Bureau declined to read this route: route too long (the limit is " + itoa(MaxRouteLen) + " bytes).\n")
		footer(&b)
		return b.String()
	}
	if i := strings.IndexByte(path, '?'); i >= 0 {
		path = path[:i]
	}
	path = strings.Trim(path, "/")
	return renderRoute(path)
}

func renderRoute(path string) string {
	if path == "" {
		return renderHome()
	}
	parts := strings.Split(path, "/")
	head := parts[0]
	arg := ""
	if len(parts) == 2 {
		arg = parts[1]
	} else if len(parts) > 2 {
		return renderNotFound(path)
	}
	switch head {
	case "start":
		if arg == "" {
			return renderStart()
		}
	case "departments":
		if arg == "" {
			return renderDepartments()
		}
	case "permit":
		return renderPermit(arg)
	case "laws":
		if arg == "" {
			return renderLaws()
		}
		return renderPermitLaws(arg)
	case "gazette":
		if arg == "" {
			return renderGazette()
		}
	case "citizen":
		return renderCitizen(arg)
	case "notice":
		return renderNotice(arg)
	case "verify":
		return renderVerify(arg)
	case "share":
		return renderShare(arg)
	case "pool":
		if arg == "" {
			return renderPool()
		}
	case "records":
		if arg == "" {
			return renderRecords()
		}
	case "archive":
		return renderArchive(arg)
	case "help":
		if arg == "" {
			return renderHelp()
		}
	}
	return renderNotFound(path)
}

// ---------------------------------------------------------------------------
// Link helpers

// webPath is this realm's path as gnoweb serves it, e.g. "/r/ns/bureau404/v2".
func webPath() string {
	if i := strings.IndexByte(selfPath, '/'); i >= 0 {
		return selfPath[i:]
	}
	return "/" + selfPath
}

// webHost is the public gnoweb origin of a known chain, used for the
// absolute verify URL of a share link. Elsewhere it is "" and the URL is
// relative.
func webHost() string {
	if runtime.ChainID() == "onyx-1" {
		return "https://onyx.testnets.gno.land"
	}
	return ""
}

// clubWebPath is the web path of Grass Club v2, deployed next to the Bureau
// in the same namespace. The club imports the Bureau, so the Bureau links
// to it by path instead of importing it.
func clubWebPath() string {
	return strings.Replace(webPath(), "/bureau404/v2", "/grassclub/v2", 1)
}

// link returns a Markdown link to one of this realm's routes.
func link(label, route string) string {
	if route == "" {
		return "[" + label + "](" + webPath() + ")"
	}
	return "[" + label + "](" + webPath() + ":" + route + ")"
}

// sourceLink links to one of this realm's source files in gnoweb.
func sourceLink(label, file string) string {
	return "[" + label + "](" + webPath() + "$source&file=" + file + ")"
}

// txLink returns a gnoweb transaction link (the Actions form for fn, with
// the given arguments prefilled). kv alternates parameter names and values;
// values are only permit IDs, canonical addresses, small integers or POOL,
// never a form or a declaration.
func txLink(label, fn string, kv ...string) string {
	u := webPath() + "$help&func=" + fn
	for i := 0; i+1 < len(kv); i += 2 {
		u += "&" + kv[i] + "=" + kv[i+1]
	}
	return "[" + label + "](" + u + ")"
}

func applyLink(label string, p permitDef) string {
	return txLink(label, "Apply", "permitID", p.ID)
}

// poolAppealLink opens Appeal with the permit and the witness POOL filled
// in; the citizen types their own form and declaration.
func poolAppealLink(label string, p permitDef) string {
	return txLink(label, "Appeal", "permitID", p.ID, "witness", PoolWitness)
}

func offerLink(label string, p permitDef) string {
	return txLink(label, "OfferPoolWitness", "permitID", p.ID, "count", itoa(MaxPoolCount))
}

func citizenLink(a address) string {
	if a == "" {
		return "-"
	}
	return link(shortAddr(a), "citizen/"+a.String())
}

func noticeLink(id int) string {
	return link("#"+padNotice(id), "notice/"+itoa(id))
}

func verifyLink(credID string) string {
	return link(credID, "verify/"+credID)
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func padNotice(id int) string {
	s := itoa(id)
	for len(s) < 6 {
		s = "0" + s
	}
	return s
}

// safeEcho reduces untrusted route text to [A-Za-z0-9._-] and 64 bytes, so
// it can be shown inside inline code without any Markdown effect.
func safeEcho(s string) string {
	var b strings.Builder
	for i := 0; i < len(s) && b.Len() < 64; i++ {
		c := s[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-' {
			b.WriteByte(c)
		}
	}
	if b.Len() == 0 {
		return "(empty)"
	}
	return b.String()
}

func footer(b *strings.Builder) {
	b.WriteString("\n---\n\n")
	b.WriteString(link("Home", "") + " · " + link("Start", "start") + " · " + link("Departments", "departments") + " · " +
		link("Lawbook", "laws") + " · " + link("Gazette", "gazette") + " · " + link("Pool", "pool") + " · " +
		link("Records", "records") + " · " + link("Archive", "archive") + " · " + link("Verify", "verify") + " · " +
		link("Help", "help") + "\n\n")
	b.WriteString("*Bureau 404 · Policy " + PolicyVersion + " · For entertainment only. No legal validity.*\n")
}

// ---------------------------------------------------------------------------
// Small formatting helpers

// utcTime formats unix seconds as a UTC date and time.
func utcTime(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04 UTC")
}

// waitText formats a duration in seconds as days, hours and minutes.
func waitText(secs int64) string {
	if secs <= 0 {
		return "now"
	}
	d, h, m := secs/86400, (secs%86400)/3600, (secs%3600)/60
	out := ""
	if d > 0 {
		out += i64toa(d) + " d "
	}
	if d > 0 || h > 0 {
		out += i64toa(h) + " h "
	}
	return out + i64toa(m) + " min"
}

// openingLine is printed on every page of a department that has not opened.
func openingLine(p permitDef) string {
	return "**Opens at " + utcTime(p.OpensAt) + "** (in " + waitText(p.OpensAt-blockTime()) + "). " + readingAhead
}

func statusCell(p permitDef) string {
	if isOpen(p, blockTime()) {
		return "open"
	}
	return "opens " + utcTime(p.OpensAt)
}

// lawTitle is a law's heading: its text up to the first full stop.
func lawTitle(text string) string {
	if i := strings.IndexByte(text, '.'); i > 0 {
		return text[:i]
	}
	return text
}

// lawRange is "G-01 to G-06".
func lawRange(p permitDef) string {
	return lawCode(p, 1) + " to " + lawCode(p, len(p.Laws))
}

// scheduleRef names a schedule a department's law refers to.
type scheduleRef struct {
	Name  string // "A"
	Title string // what it lists
	Shown bool   // rendered in the lawbook
}

// permitSchedules lists the schedules each department's law refers to.
func permitSchedules(id string) []scheduleRef {
	switch id {
	case "grass":
		return []scheduleRef{{"A", "Forms, ordinary season", true}, {"B", "Forms, Winter Filing Season", true}, {"L", "Locations", true}}
	case "opinion":
		return []scheduleRef{{"C", "Forms of Choice", false}, {"T", "Truths", false}}
	case "busy":
		return []scheduleRef{{"D", "Forms", false}, {"R", "the Duty Roster", true}}
	case "forms":
		return []scheduleRef{{"W", "Words", false}}
	case "procrastinate":
		return []scheduleRef{{"P", "Forms", false}}
	case "exit":
		return []scheduleRef{{"X", "Moods", false}}
	}
	return nil
}

// scheduleRowsShown returns the rows of a schedule the lawbook renders: A,
// B, L and R only. Gazette-only schedules have no rows here, so no page can
// print them.
func scheduleRowsShown(name string) ([scheduleRows]string, bool) {
	switch name {
	case "A":
		return scheduleA, true
	case "B":
		return scheduleB, true
	case "L":
		return scheduleL, true
	case "R":
		return scheduleR, true
	}
	return [scheduleRows]string{}, false
}

// firstTenRow is a copy of what the First Ten shows of one credential.
type firstTenRow struct {
	Seq     int
	Cred    string
	Holder  address
	Clean   bool
	ViaPool bool
	Height  int64
}

// firstTen returns up to FirstTenSize holders of a permit in issuance
// order, by credential lookup (DESIGN_V2 3.2: no new storage).
func firstTen(idx int) []firstTenRow {
	p := permitByIndex(idx)
	var rows []firstTenRow
	for seq := 1; seq <= FirstTenSize && seq <= permitIssued[idx]; seq++ {
		app, _ := lookupCredential(credentialID(p, seq))
		if app == nil {
			continue
		}
		rows = append(rows, firstTenRow{seq, app.CredentialID, app.Applicant, app.CleanAppeal, app.CredViaPool, app.CredHeight})
	}
	return rows
}

func yesNo(v bool) string {
	if v {
		return "yes"
	}
	return "no"
}

// witnessText describes the witness of an approval.
func witnessText(w address, viaPool bool) string {
	if viaPool {
		return w.String() + " (a stranger from the Witness Pool)"
	}
	return w.String()
}

// ---------------------------------------------------------------------------
// Pages

func renderHome() string {
	var b strings.Builder
	grass := permitByIndex(permitGrass)
	b.WriteString("# BUREAU 404\n\n")
	b.WriteString("### Ministry of Administrative Denial\n\n")
	b.WriteString("**Permission denied. Find the loophole.**\n\n")
	b.WriteString(disclaimer + "\n\n")
	b.WriteString("*Now serving notice #" + padNotice(outcomeCount) + ".*\n\n")

	b.WriteString("## Start here (60 seconds, one wallet)\n\n")
	b.WriteString("1. " + applyLink("Apply: Permit to Touch Grass", grass) + ". You will be rejected. The result prints your Case Reference.\n")
	b.WriteString("2. Read " + link("the laws of grass", "laws/grass") + ". Your Case Reference says which rows of the schedules are yours.\n")
	b.WriteString("3. " + poolAppealLink("Appeal via the Witness Pool", grass) + ": type your form and declaration. A stranger from the pool is your witness.\n\n")
	b.WriteString("The full route, with what each step returns: " + link("start here", "start") + ".\n\n")

	b.WriteString("## Departments\n\n")
	b.WriteString("| Department | Permit | Applicants | Rejections | Issued | Pool | Status |\n")
	b.WriteString("|---|---|---:|---:|---:|---:|---|\n")
	for i := range permitIDs {
		p := permitByIndex(i)
		status := statusCell(p)
		if isOpen(p, blockTime()) {
			status += " · " + applyLink("Apply", p)
		}
		b.WriteString("| " + p.Department + " | " + link(p.Title, "permit/"+p.ID) + " | " + itoa(permitApplicants[i]) + " | " +
			itoa(permitRejections[i]) + " | " + itoa(permitIssued[i]) + " | " + itoa(poolCount[i]) + " | " + status + " |\n")
	}
	b.WriteString("\n")

	b.WriteString("## Loophole of the Week\n\n")
	next := -1
	for i := range permitIDs {
		p := permitByIndex(i)
		if !isOpen(p, blockTime()) && (next < 0 || p.OpensAt < permitByIndex(next).OpensAt) {
			next = i
		}
	}
	if next < 0 {
		b.WriteString("Every department is open. New departments only open on dates fixed in this source (§9).\n\n")
	} else {
		p := permitByIndex(next)
		b.WriteString("Next: the **" + p.Department + "** issues the " + link(p.Title, "laws/"+p.ID) + ". " + openingLine(p) + "\n\n")
	}

	b.WriteString("## Hall of Records\n\n")
	writeHall(&b, homeHallRows)
	b.WriteString(link("Full Hall of Records and the First Ten", "records") + "\n\n")

	b.WriteString("## Latest notices\n\n")
	if outcomeCount == 0 {
		b.WriteString("No notices yet. The Bureau is idle, which it resents.\n\n")
	} else {
		b.WriteString("| Notice | Permit | Citizen | Result | Reason |\n|---|---|---|---|---|\n")
		for id := outcomeCount; id > 0 && id > outcomeCount-homeNoticeRows; id-- {
			o, ok := getOutcome(id)
			if !ok {
				continue
			}
			b.WriteString("| " + noticeLink(o.ID) + " | " + permitIDs[o.PermitIdx] + " | " + citizenLink(o.Applicant) + " | " +
				o.Status() + " | " + o.Reason + " |\n")
		}
		b.WriteString("\n" + link("Archive of every notice", "archive") + "\n\n")
	}

	b.WriteString("## Public records\n\n")
	b.WriteString("- " + link("Lawbook", "laws") + " and " + link("Official Gazette", "gazette") + ": the law, and where the rest of it is.\n")
	b.WriteString("- " + link("Witness Pool", "pool") + ": offer yourself as a witness to strangers.\n")
	b.WriteString("- " + link("Verify a certificate", "verify") + ": check a credential ID against the register.\n")
	b.WriteString("- " + link("Citizen files", "citizen") + ": look up any address.\n")
	b.WriteString("- " + link("Help", "help") + ": wallets, faucet, commands and troubleshooting.\n")
	footer(&b)
	return b.String()
}

func renderStart() string {
	var b strings.Builder
	grass := permitByIndex(permitGrass)
	b.WriteString("# Start here\n\n")
	b.WriteString(disclaimer + "\n\n")
	b.WriteString("One wallet, about a minute, no friends required. You need a wallet on chain `" + runtime.ChainID() +
		"` with a little test GNOT from the faucet (see " + link("Help", "help") + ").\n\n")
	b.WriteString("| Step | Do this | You get |\n|---|---|---|\n")
	b.WriteString("| 1 | " + applyLink("Apply: Permit to Touch Grass", grass) + " and sign | `REJECTED:PRIOR_REJECTION_REQUIRED notice=<n> case=G-xxxx-xxxx appeals_left=8` |\n")
	b.WriteString("| 2 | Open the notice it names, `" + webPath() + ":notice/<n>` | It cites G-01 and prints your Case Reference |\n")
	b.WriteString("| 3 | Read " + link("the laws of grass", "laws/grass") + " | G-02 (Schedule A), G-06 (Winter, Schedule B) and §4: which one wins? |\n")
	b.WriteString("| 4 | " + poolAppealLink("Appeal via the Witness Pool", grass) + ": type your form and declaration, sign | `APPROVED:B404-" + PolicyVersion + "-GRASS-<k> notice=<m>` |\n")
	b.WriteString("| 5 | [Enter the Grass Club](" + clubWebPath() + "$help&func=EnterClub) and sign | `WELCOME` |\n")
	b.WriteString("| 6 | Open `" + webPath() + ":share/B404-" + PolicyVersion + "-GRASS-<k>` | Your certificate, and a link to post it |\n\n")
	b.WriteString("Digits are counted from one, as humans count (Definition D-3, in the " + link("Gazette", "gazette") + "). " +
		"Your answers are computed from your own Case Reference: a neighbour's answers are void (§1).\n\n")
	b.WriteString("Something went wrong? Every rejection is a numbered notice that says which law you broke. Read it, then try again: you have " +
		itoa(MaxAppeals) + " appeals. Errors (`ERROR:*`) cost no appeal.\n")
	footer(&b)
	return b.String()
}

func renderDepartments() string {
	var b strings.Builder
	b.WriteString("# Departments\n\n")
	b.WriteString(disclaimer + "\n\n")
	for i := range permitIDs {
		p := permitByIndex(i)
		b.WriteString("## " + p.Department + "\n\n")
		b.WriteString("*" + p.Motto + "*\n\n")
		b.WriteString("Issues the **" + p.Title + "** (`" + p.ID + "`) under laws " + lawRange(p) + ". Teaches: " + p.Trick + ".\n\n")
		if isOpen(p, blockTime()) {
			b.WriteString("Status: open · " + applyLink("Apply", p) + " · " + link("Read the law", "laws/"+p.ID) + " · " + link("Permit desk", "permit/"+p.ID) + "\n\n")
		} else {
			b.WriteString(openingLine(p) + " " + link("Read the law", "laws/"+p.ID) + "\n\n")
		}
	}
	footer(&b)
	return b.String()
}

func renderPermitNotFound(id string) string {
	var b strings.Builder
	b.WriteString("# Permit not found\n\n")
	b.WriteString("The Bureau does not issue a permit called `" + safeEcho(id) + "`. It barely issues the ones it has.\n\n")
	b.WriteString("Known permits: ")
	for i := range permitIDs {
		q := permitByIndex(i)
		if i > 0 {
			b.WriteString(", ")
		}
		b.WriteString(link(q.Title, "permit/"+q.ID))
	}
	b.WriteString(".\n")
	footer(&b)
	return b.String()
}

func renderPermit(id string) string {
	p, idx, ok := lookupPermit(id)
	if !ok {
		return renderPermitNotFound(id)
	}
	var b strings.Builder
	open := isOpen(p, blockTime())
	b.WriteString("# " + p.Title + "\n\n")
	b.WriteString("**" + p.Department + "** · *" + p.Motto + "*\n\n")
	b.WriteString(disclaimer + "\n\n")
	if !open {
		b.WriteString(openingLine(p) + "\n\n")
	}
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Permit ID | `" + p.ID + "` |\n")
	b.WriteString("| Policy | " + PolicyVersion + " |\n")
	b.WriteString("| Laws | " + link(lawRange(p), "laws/"+p.ID) + " |\n")
	b.WriteString("| Status | " + statusCell(p) + " |\n")
	b.WriteString("| Appeals | " + itoa(MaxAppeals) + " per file; an exhausted file may be reopened after " + itoa(CoolingOffBlocks) + " blocks (§8) |\n")
	b.WriteString("| Applicants / rejections / issued | " + itoa(permitApplicants[idx]) + " / " + itoa(permitRejections[idx]) + " / " + itoa(permitIssued[idx]) + " |\n")
	b.WriteString("| Witness Pool | " + itoa(poolCount[idx]) + " open offers |\n")
	if idx == permitBusy || idx == permitProcrastinate {
		h := runtime.ChainHeight()
		b.WriteString("| Block height | " + i64toa(h) + " |\n")
		b.WriteString("| Shift | " + itoa(shiftAt(h)) + " (the hundreds digit of the height) |\n")
		b.WriteString("| Next shift | in " + i64toa(nextShiftStart(h)-h) + " blocks, at block " + i64toa(nextShiftStart(h)) + " |\n")
	}
	b.WriteString("\n## The law in brief\n\n")
	for n := 1; n <= len(p.Laws); n++ {
		b.WriteString("- **" + lawCode(p, n) + "** " + lawTitle(p.Laws[n-1]) + "\n")
	}
	b.WriteString("\n" + link("Read the full text and its schedules", "laws/"+p.ID) + ".\n\n")

	if open {
		b.WriteString("## Actions\n\n")
		b.WriteString("1. " + applyLink("Apply", p) + ". You are rejected under " + lawCode(p, 1) + " and given your Case Reference.\n")
		b.WriteString("2. " + poolAppealLink("Appeal via the Witness Pool", p) + ", or " + txLink("appeal naming a witness", "Appeal", "permitID", p.ID) +
			" who has signed " + txLink("AuthorizeWitness", "AuthorizeWitness", "permitID", p.ID) + " for you. You type the form and the declaration.\n")
		b.WriteString("3. Check an appeal for free first: `PreviewAppeal(\"<your address>\", \"" + p.ID + "\", \"<form>\", \"<declaration>\", \"POOL\")` " +
			"in the Actions tab's evaluator. It checks everything except your answers.\n")
		b.WriteString("4. Out of appeals? " + txLink("Reopen your file", "ReopenFile", "permitID", p.ID) + " after the cooling-off period.\n")
		b.WriteString("5. Pay it forward: " + offerLink("offer "+itoa(MaxPoolCount)+" witnesses to the pool", p) + " (" +
			txLink("withdraw them", "RevokePoolWitness", "permitID", p.ID) + " at any time).\n\n")
	}

	b.WriteString("## First Ten\n\n")
	rows := firstTen(idx)
	if len(rows) == 0 {
		b.WriteString("No credential issued yet.\n")
	} else {
		b.WriteString("| # | Credential | Holder | Clean appeal | Block |\n|---:|---|---|---|---:|\n")
		for _, r := range rows {
			b.WriteString("| " + itoa(r.Seq) + " | " + verifyLink(r.Cred) + " | " + citizenLink(r.Holder) + " | " + yesNo(r.Clean) + " | " + i64toa(r.Height) + " |\n")
		}
	}
	b.WriteString("\nTrack your own file at " + link("citizen/<your address>", "citizen") + ".\n")
	footer(&b)
	return b.String()
}

func renderLaws() string {
	var b strings.Builder
	b.WriteString("# The Lawbook\n\n")
	b.WriteString("**Policy " + PolicyVersion + "**, fixed at deployment.\n\n")
	b.WriteString(disclaimer + "\n\n")
	b.WriteString("## General Provisions\n\n")
	for _, gp := range generalProvisions {
		b.WriteString(gp + "\n\n")
	}
	b.WriteString("Answers are case-sensitive ASCII.\n\n")
	b.WriteString("## Departments\n\n")
	b.WriteString("| Department | Permit | Laws | Status |\n|---|---|---|---|\n")
	for i := range permitIDs {
		p := permitByIndex(i)
		b.WriteString("| " + p.Department + " | " + p.Title + " | " + link(lawRange(p), "laws/"+p.ID) + " | " + statusCell(p) + " |\n")
	}
	b.WriteString("\n## The Official Gazette\n\n")
	b.WriteString("Definitions (§5), errata (§6) and most schedules are published in the Official Gazette, which is this realm's source code: " +
		sourceLink("definitions.gno", "definitions.gno") + ", " + sourceLink("errata.gno", "errata.gno") + ", " +
		sourceLink("schedules.gno", "schedules.gno") + ". See " + link("the Gazette", "gazette") + ".\n")
	footer(&b)
	return b.String()
}

func renderPermitLaws(id string) string {
	p, _, ok := lookupPermit(id)
	if !ok {
		return renderPermitNotFound(id)
	}
	var b strings.Builder
	b.WriteString("# Laws of the " + p.Department + "\n\n")
	b.WriteString("**" + p.Title + "** · *" + p.Motto + "*\n\n")
	if !isOpen(p, blockTime()) {
		b.WriteString(openingLine(p) + "\n\n")
	}
	for n := 1; n <= len(p.Laws); n++ {
		b.WriteString("**" + lawCode(p, n) + ".** " + p.Laws[n-1] + "\n\n")
	}
	if p.LawNote != "" {
		b.WriteString(p.LawNote + "\n\n")
	}
	b.WriteString("## Schedules\n\n")
	for _, sr := range permitSchedules(p.ID) {
		rows, shown := scheduleRowsShown(sr.Name)
		if !sr.Shown || !shown {
			b.WriteString("**Schedule " + sr.Name + "** (" + sr.Title + ") is published in the Official Gazette: " +
				sourceLink("schedules.gno", "schedules.gno") + ".\n\n")
			continue
		}
		b.WriteString("**Schedule " + sr.Name + "** (" + sr.Title + ")\n\n")
		b.WriteString("| Row | Entry |\n|---:|---|\n")
		for i, e := range rows {
			b.WriteString("| " + itoa(i) + " | `" + e + "` |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("Rows are labelled 0 to 9; a digit of your Case Reference is a row label. " +
		"Words defined in the Definitions carry their defined meaning (§5), and errata prevail over the text they correct (§6). " +
		"Both are published in the Official Gazette: " + sourceLink("definitions.gno", "definitions.gno") + ", " +
		sourceLink("errata.gno", "errata.gno") + ".\n\n")
	b.WriteString(link("General Provisions", "laws") + " · " + link("Permit desk", "permit/"+p.ID) + "\n")
	footer(&b)
	return b.String()
}

func renderGazette() string {
	var b strings.Builder
	b.WriteString("# The Official Gazette\n\n")
	b.WriteString(disclaimer + "\n\n")
	b.WriteString("The Bureau publishes its law as the source code of this realm. The evaluator reads the same constants the Gazette prints, " +
		"so the law cannot say one thing while the Bureau does another.\n\n")
	b.WriteString("| File | Contains | Rendered in the lawbook? |\n|---|---|---|\n")
	b.WriteString("| " + sourceLink("rules.gno", "rules.gno") + " | General Provisions, the laws of every department, reason codes, the evaluator | Laws yes; evaluator no |\n")
	b.WriteString("| " + sourceLink("schedules.gno", "schedules.gno") + " | Schedules A, B, L, C, T, D, R, W, P and X (word tables) | A, B, L and R only |\n")
	b.WriteString("| " + sourceLink("definitions.gno", "definitions.gno") + " | Definitions D-1 to D-6 | No |\n")
	b.WriteString("| " + sourceLink("errata.gno", "errata.gno") + " | Errata O-1 and P-1 | No |\n")
	b.WriteString("| " + sourceLink("notices.gno", "notices.gno") + " | The texts of escalating notices | On notice pages |\n\n")
	b.WriteString("Reading the source is not cheating. It is the procedure.\n")
	footer(&b)
	return b.String()
}

// fileNextStep is the next step of a citizen's file for a permit, with a
// prefilled link where there is one.
func fileNextStep(p permitDef, app *application) string {
	if app == nil {
		if !isOpen(p, blockTime()) {
			return "opens " + utcTime(p.OpensAt)
		}
		return applyLink("Apply", p)
	}
	if app.Status == StatusApproved {
		return link("Share", "share/"+app.CredentialID) + " · " + offerLink("Offer witnesses", p)
	}
	if app.Appeals < MaxAppeals {
		return poolAppealLink("Appeal via the pool", p)
	}
	h := runtime.ChainHeight()
	if at := app.LastAppealHeight + CoolingOffBlocks; h < at {
		return "reopen at block " + i64toa(at)
	}
	return txLink("Reopen the file", "ReopenFile", "permitID", p.ID)
}

func renderCitizen(arg string) string {
	var b strings.Builder
	if arg == "" {
		b.WriteString("# Citizen files\n\n")
		b.WriteString("Append an address to the route to open a file, for example `" + webPath() + ":citizen/g1...`.\n\n")
		b.WriteString("The Bureau does not know who is reading this page. Files are public, keyed by wallet address, and contain no personal information.\n")
		footer(&b)
		return b.String()
	}
	if !isCanonicalAddress(arg) {
		b.WriteString("# Malformed address\n\n")
		b.WriteString("`" + safeEcho(arg) + "` is not a valid lowercase `g1` address. The Bureau rejects it, as is tradition.\n")
		footer(&b)
		return b.String()
	}
	who := address(arg)
	_, held := heldPermits(who)
	b.WriteString("# Citizen file\n\n")
	b.WriteString("`" + who.String() + "`\n\n")
	b.WriteString("**" + titleFor(held) + "**")
	for _, badge := range citizenBadges(who) {
		b.WriteString(" · *" + badge + "*")
	}
	b.WriteString("\n\n")
	b.WriteString(disclaimer + "\n\n")

	b.WriteString("| Permit | Status | Case Reference | Appeals left | Credential | Next step |\n")
	b.WriteString("|---|---|---|---:|---|---|\n")
	hasFile := false
	for i := range permitIDs {
		p := permitByIndex(i)
		app := getApplication(i, who)
		status, ref, left, cred := StatusNotApplied, "-", itoa(MaxAppeals), "-"
		if app != nil {
			hasFile = true
			status = app.Status
			ref = "`" + caseRef(p, caseOf(app)) + "`"
			left = itoa(MaxAppeals - app.Appeals)
			if app.Status == StatusApproved {
				left = "-"
				cred = verifyLink(app.CredentialID)
			} else if app.Appeals >= MaxAppeals {
				status = "REJECTED (no appeals left)"
			}
		}
		b.WriteString("| " + link(p.Title, "permit/"+p.ID) + " | " + status + " | " + ref + " | " + left + " | " + cred + " | " + fileNextStep(p, app) + " |\n")
	}
	b.WriteString("\n")
	if !hasFile {
		b.WriteString("This citizen has never been rejected. The Bureau finds this suspicious.\n")
		footer(&b)
		return b.String()
	}

	b.WriteString("## Notices\n\n")
	b.WriteString("| Notice | Permit | Action | Result | Reason | Law |\n|---|---|---|---|---|---|\n")
	for i := range permitIDs {
		p := permitByIndex(i)
		app := getApplication(i, who)
		if app == nil {
			continue
		}
		for j := len(app.Notices) - 1; j >= 0; j-- {
			o, ok := getOutcome(app.Notices[j])
			if !ok {
				continue
			}
			b.WriteString("| " + noticeLink(o.ID) + " | " + p.Code + " | " + o.Action() + " | " + o.Status() + " | " + o.Reason + " | " + reasonLaw(p, o.Reason) + " |\n")
		}
	}
	b.WriteString("\n")

	// Both lists are bounded: Given by MaxWitnessSlots, Received by
	// MaxReceivedShown, per permit.
	b.WriteString("## Witness authorizations given\n\n")
	given := false
	for i := range permitIDs {
		p := permitByIndex(i)
		app := getApplication(i, who)
		if app == nil {
			continue
		}
		for _, g := range app.Given {
			target, st := splitGiven(g)
			if !given {
				b.WriteString("| Permit | Applicant | State |\n|---|---|---|\n")
				given = true
			}
			b.WriteString("| " + p.Code + " | " + citizenLink(target) + " | " + consentLabel(st) + " |\n")
		}
	}
	if !given {
		b.WriteString("None yet. Rejected citizens can witness for each other.\n")
	}
	b.WriteString("\n## Witness authorizations received\n\n")
	received := false
	for i := range permitIDs {
		p := permitByIndex(i)
		app := getApplication(i, who)
		if app == nil {
			continue
		}
		for _, w := range app.Received {
			if !received {
				b.WriteString("| Permit | Witness | State |\n|---|---|---|\n")
				received = true
			}
			b.WriteString("| " + p.Code + " | " + citizenLink(w) + " | " + consentLabel(consentOf(i, who, w)) + " |\n")
		}
	}
	if !received {
		b.WriteString("None yet.\n")
	}

	b.WriteString("\n## Witness Pool offers\n\n")
	offers := false
	for i := range permitIDs {
		p := permitByIndex(i)
		app := getApplication(i, who)
		if app == nil || (len(app.PoolOffers) == 0 && app.PoolUsed == 0) {
			continue
		}
		if !offers {
			b.WriteString("| Permit | Open offers | Used by strangers |\n|---|---:|---:|\n")
			offers = true
		}
		b.WriteString("| " + p.Code + " | " + itoa(len(app.PoolOffers)) + " | " + itoa(app.PoolUsed) + " |\n")
	}
	if !offers {
		b.WriteString("None. " + link("The Witness Pool", "pool") + " is how citizens help strangers.\n")
	}
	footer(&b)
	return b.String()
}

func consentLabel(state string) string {
	switch state {
	case consentActive:
		return "ACTIVE"
	case consentRevoked:
		return "REVOKED"
	case consentUsed:
		return "USED"
	}
	return "NONE"
}

func renderNotice(arg string) string {
	var b strings.Builder
	n, err := strconv.Atoi(arg)
	var o outcome
	ok := false
	if err == nil {
		o, ok = getOutcome(n)
	}
	if !ok {
		b.WriteString("# Notice not found\n\n")
		b.WriteString("There is no notice numbered `" + safeEcho(arg) + "`. The Bureau has issued " + itoa(outcomeCount) + " notices so far.\n")
		footer(&b)
		return b.String()
	}
	p := permitByIndex(o.PermitIdx)
	b.WriteString("# Notice #" + padNotice(o.ID) + "\n\n")
	b.WriteString("```\n")
	b.WriteString("BUREAU 404 | " + strings.ToUpper(p.Department) + "\n")
	b.WriteString(noticeHeader(o) + "\n")
	b.WriteString("Notice:      " + padNotice(o.ID) + "\n")
	b.WriteString("Permit:      " + p.Title + "\n")
	b.WriteString("Applicant:   " + o.Applicant.String() + "\n")
	b.WriteString("Case:        " + outcomeCaseRef(o) + "\n")
	switch o.Action() {
	case ActionApply:
		b.WriteString("Action:      INITIAL APPLICATION\n")
	case ActionReopen:
		b.WriteString("Action:      REOPENING\n")
	default:
		b.WriteString("Action:      APPEAL " + itoa(o.Attempt) + " OF " + itoa(MaxAppeals) + "\n")
	}
	if o.Witness != "" {
		b.WriteString("Witness:     " + witnessText(o.Witness, o.ViaPool) + "\n")
	} else if o.ViaPool {
		b.WriteString("Witness:     POOL (no offer used)\n")
	}
	b.WriteString("Status:      " + o.Status() + "\n")
	b.WriteString("Law:         " + reasonLaw(p, o.Reason) + "\n")
	b.WriteString("Reason code: " + o.Reason + "\n")
	b.WriteString("Block:       " + strconv.FormatInt(o.Height, 10) + "\n")
	b.WriteString("This notice is fictional and has no legal effect.\n")
	b.WriteString("```\n\n")
	writeNoticeBody(&b, o)
	if o.Status() == StatusApproved {
		cred := credentialOf(o)
		b.WriteString("**Certificate:** " + verifyLink(cred) + " · " + link("share it", "share/"+cred) + "\n\n")
	} else if app := getApplication(o.PermitIdx, o.Applicant); app != nil && app.Status != StatusApproved && isOpen(p, blockTime()) {
		b.WriteString(poolAppealLink("Appeal again via the Witness Pool", p) + "\n\n")
	}
	b.WriteString("Citizen file: " + citizenLink(o.Applicant) + " · Permit: " + link(p.Title, "permit/"+p.ID) + " · Law: " + link(lawRange(p), "laws/"+p.ID) + "\n")
	footer(&b)
	return b.String()
}

func renderNotOnFile(b *strings.Builder, arg string) {
	b.WriteString("# Not on file\n\n")
	b.WriteString("```\nBUREAU 404 | REGISTER OF CREDENTIALS\nID:     " + safeEcho(arg) + "\nStatus: NOT FOUND\n```\n\n")
	b.WriteString("This credential is not in the register. It may be forged, misspelled, or merely aspirational.\n")
	footer(b)
}

func renderVerify(arg string) string {
	var b strings.Builder
	if arg == "" {
		b.WriteString("# Verify a certificate\n\n")
		b.WriteString(disclaimer + "\n\n")
		b.WriteString("Append a credential ID to the route, for example `" + webPath() + ":verify/B404-" + PolicyVersion + "-GRASS-1`.\n\n")
		b.WriteString("A screenshot proves nothing. A credential is genuine only if this realm's register holds it. " +
			"Other realms can check with `HasPermit(holder, permitID)` and `GetCredentialHolder(credentialID)`.\n")
		footer(&b)
		return b.String()
	}
	app, idx := lookupCredential(arg)
	if app == nil {
		renderNotOnFile(&b, arg)
		return b.String()
	}
	p := permitByIndex(idx)
	b.WriteString("# Certificate of Administrative Survival\n\n")
	b.WriteString(disclaimer + "\n\n")
	b.WriteString("```\n")
	b.WriteString("BUREAU 404 | CERTIFICATE OF ADMINISTRATIVE SURVIVAL\n")
	b.WriteString(strings.ToUpper(p.Title) + "\n")
	b.WriteString("Issued by:  " + strings.ToUpper(p.Department) + "\n")
	b.WriteString("ID:         " + app.CredentialID + "\n")
	b.WriteString("Holder:     " + app.Applicant.String() + "\n")
	b.WriteString("Status:     VALID\n")
	b.WriteString("Policy:     " + PolicyVersion + "\n")
	b.WriteString("Witness:    " + witnessText(app.CredWitness, app.CredViaPool) + "\n")
	b.WriteString("Clean:      " + yesNo(app.CleanAppeal) + " (approved on the first appeal of its Case Reference)\n")
	b.WriteString("Issuance:   #" + itoa(app.CredSeq) + " of this permit, block " + strconv.FormatInt(app.CredHeight, 10) + "\n")
	b.WriteString("Authority:  " + selfPath + "\n")
	b.WriteString("Chain:      " + runtime.ChainID() + "\n")
	b.WriteString("For entertainment only. No legal validity.\n")
	b.WriteString("```\n\n")
	b.WriteString("Holder file: " + citizenLink(app.Applicant) + " · Witness file: " + citizenLink(app.CredWitness) + " · Approval: " + noticeLink(app.CredNotice) +
		" · " + link("Share", "share/"+app.CredentialID) + "\n\n")
	b.WriteString("Check it yourself without trusting this page:\n\n")
	b.WriteString("```\ngnokey query vm/qeval -remote <rpc> -data '" + selfPath + ".GetCredentialHolder(\"" + app.CredentialID + "\")'\n```\n")
	footer(&b)
	return b.String()
}

// cardLine pads one line of the share card to its fixed width.
func cardLine(s string) string {
	if len(s) > cardWidth {
		s = s[:cardWidth]
	}
	return "| " + s + strings.Repeat(" ", cardWidth-len(s)) + " |\n"
}

// cardCenter centres s within the share card.
func cardCenter(s string) string {
	left := (cardWidth - len(s)) / 2
	if left < 0 {
		left = 0
	}
	return cardLine(strings.Repeat(" ", left) + s)
}

// shareText is the text of the X post a holder may choose to publish.
func shareText(credID string) string {
	verifyURL := webHost() + webPath() + ":verify/" + credID
	return "I was rejected by Bureau 404 and found the loophole. " + credID + " - verify it on chain: " + verifyURL
}

func renderShare(arg string) string {
	var b strings.Builder
	if arg == "" {
		b.WriteString("# Share a certificate\n\n")
		b.WriteString("Append a credential ID to the route, for example `" + webPath() + ":share/B404-" + PolicyVersion + "-GRASS-1`.\n")
		footer(&b)
		return b.String()
	}
	app, idx := lookupCredential(arg)
	if app == nil {
		renderNotOnFile(&b, arg)
		return b.String()
	}
	p := permitByIndex(idx)
	_, held := heldPermits(app.Applicant)
	edge := "+" + strings.Repeat("-", cardWidth+2) + "+\n"
	b.WriteString("# " + p.Title + "\n\n")
	b.WriteString("```\n")
	b.WriteString(edge)
	b.WriteString(cardCenter("BUREAU 404"))
	b.WriteString(cardCenter("CERTIFICATE OF ADMINISTRATIVE SURVIVAL"))
	b.WriteString(cardLine(""))
	b.WriteString(cardLine(strings.ToUpper(p.Title)))
	b.WriteString(cardLine(app.CredentialID))
	b.WriteString(cardLine("Holder: " + app.Applicant.String()))
	b.WriteString(cardLine("Rank:   " + titleFor(held)))
	if app.CredViaPool {
		b.WriteString(cardLine("Witness: a stranger from the Witness Pool"))
	}
	if app.CleanAppeal {
		b.WriteString(cardLine("Clean appeal: approved on the first try"))
	}
	b.WriteString(cardLine("Block:  " + i64toa(app.CredHeight)))
	b.WriteString(cardLine(""))
	b.WriteString(cardCenter("+--------------+"))
	b.WriteString(cardCenter("|   APPROVED   |"))
	b.WriteString(cardCenter("|  BUREAU 404  |"))
	b.WriteString(cardCenter("+--------------+"))
	b.WriteString(cardLine(""))
	b.WriteString(cardCenter("For entertainment only. No legal validity."))
	b.WriteString(edge)
	b.WriteString("```\n\n")
	b.WriteString("Verify it: " + verifyLink(app.CredentialID) + "\n\n")
	b.WriteString("[Post it on X](https://x.com/intent/post?text=" + url.QueryEscape(shareText(app.CredentialID)) + ")\n\n")
	b.WriteString("*The Bureau posts nothing. The link opens X with the text filled in, and you decide.*\n")
	footer(&b)
	return b.String()
}

func renderPool() string {
	var b strings.Builder
	b.WriteString("# The Witness Pool\n\n")
	b.WriteString(disclaimer + "\n\n")
	b.WriteString("Every appeal needs a witness (§7). A citizen who holds a file for a permit may leave up to " + itoa(MaxPoolCount) +
		" single-use offers in its pool. Anyone else may appeal with the witness `POOL` and is matched with the oldest offer. " +
		"An offer is used only by an approval: a wrong appeal leaves it in the pool. Offers can be withdrawn at any time.\n\n")
	b.WriteString("| Permit | Open offers | Status | |\n|---|---:|---|---|\n")
	for i := range permitIDs {
		p := permitByIndex(i)
		action := "-"
		if isOpen(p, blockTime()) {
			action = offerLink("Offer "+itoa(MaxPoolCount), p) + " · " + poolAppealLink("Appeal via the pool", p)
		}
		b.WriteString("| " + link(p.Title, "permit/"+p.ID) + " | " + itoa(poolCount[i]) + " / " + itoa(MaxPoolSize) + " | " + statusCell(p) + " | " + action + " |\n")
	}
	b.WriteString("\n")
	for i := range permitIDs {
		if poolCount[i] == 0 {
			continue
		}
		p := permitByIndex(i)
		b.WriteString("### " + p.Title + ": next in line\n\n")
		start, end := poolRange(i)
		n := 0
		pool.Iterate(start, end, func(k string, v any) bool {
			n++
			b.WriteString(itoa(n) + ". " + citizenLink(v.(address)) + "\n")
			return n >= poolShown
		})
		b.WriteString("\n")
	}
	open, claimed, _ := PoolStats()
	b.WriteString("Open offers: " + itoa(open) + " · Offers used for an approval: " + itoa(claimed) + "\n")
	footer(&b)
	return b.String()
}

// writeHall writes up to n rows of the Hall of Records.
func writeHall(b *strings.Builder, n int) {
	rows := hallRows(n)
	if len(rows) == 0 {
		b.WriteString("Empty. Nobody has found a loophole yet.\n\n")
		return
	}
	b.WriteString("| Rank | Citizen | Permits held | Title | Since block |\n|---:|---|---:|---|---:|\n")
	for i, r := range rows {
		b.WriteString("| " + itoa(i+1) + " | " + citizenLink(r.Address) + " | " + itoa(r.Held) + " | " + titleFor(r.Held) + " | " + i64toa(r.Height) + " |\n")
	}
	b.WriteString("\n")
}

func renderRecords() string {
	var b strings.Builder
	b.WriteString("# Hall of Records\n\n")
	b.WriteString(disclaimer + "\n\n")
	b.WriteString("Ranked by permits held, then by who got there first.\n\n")
	writeHall(&b, HallSize)
	b.WriteString("## The First Ten\n\n")
	b.WriteString("The first ten holders of each permit, in order of issuance. A clean appeal was approved on the first try.\n\n")
	for i := range permitIDs {
		p := permitByIndex(i)
		b.WriteString("### " + p.Title + "\n\n")
		rows := firstTen(i)
		if len(rows) == 0 {
			b.WriteString("No credential issued yet.\n\n")
			continue
		}
		b.WriteString("| # | Credential | Holder | Clean appeal | Witness |\n|---:|---|---|---|---|\n")
		for _, r := range rows {
			w := "named"
			if r.ViaPool {
				w = "pool"
			}
			b.WriteString("| " + itoa(r.Seq) + " | " + verifyLink(r.Cred) + " | " + citizenLink(r.Holder) + " | " + yesNo(r.Clean) + " | " + w + " |\n")
		}
		b.WriteString("\n")
	}
	apps, seen, outs, rej, issued, cons := Stats()
	open, claimed, reopened := PoolStats()
	b.WriteString("## Totals\n\n")
	b.WriteString("| Files | Citizens | Notices | Rejections | Issued | Witness authorizations | Pool offers open | Pool offers used | Files reopened |\n")
	b.WriteString("|---:|---:|---:|---:|---:|---:|---:|---:|---:|\n")
	b.WriteString("| " + itoa(apps) + " | " + itoa(seen) + " | " + itoa(outs) + " | " + itoa(rej) + " | " + itoa(issued) + " | " + itoa(cons) + " | " +
		itoa(open) + " | " + itoa(claimed) + " | " + itoa(reopened) + " |\n\n")
	b.WriteString("*Counts are of wallet addresses, not people. One person may hold many wallets.*\n")
	footer(&b)
	return b.String()
}

// credentialOf returns the credential ID issued by an approval outcome.
func credentialOf(o outcome) string {
	app := getApplication(o.PermitIdx, o.Applicant)
	if app == nil {
		return ""
	}
	return app.CredentialID
}

func renderArchive(arg string) string {
	var b strings.Builder
	page := 1
	if arg != "" {
		n, err := strconv.Atoi(arg)
		if err != nil || n < 1 {
			b.WriteString("# Archive\n\nPage `" + safeEcho(arg) + "` does not exist. Pages are numbered from 1.\n")
			footer(&b)
			return b.String()
		}
		page = n
	}
	pages := (outcomeCount + PageSize - 1) / PageSize
	if pages == 0 {
		pages = 1
	}
	b.WriteString("# Archive of Notices\n\n")
	b.WriteString("Every rejection, approval and reopening, newest first. Page " + itoa(page) + " of " + itoa(pages) + ".\n\n")
	if page > pages {
		b.WriteString("This page is beyond the end of the archive.\n")
	} else if outcomeCount == 0 {
		b.WriteString("No notices yet. The Bureau is idle, which it resents.\n")
	} else {
		top := outcomeCount - (page-1)*PageSize
		bottom := top - PageSize + 1
		if bottom < 1 {
			bottom = 1
		}
		b.WriteString("| Notice | Permit | Citizen | Action | Result | Reason | Law | Block |\n")
		b.WriteString("|---|---|---|---|---|---|---|---:|\n")
		for id := top; id >= bottom; id-- {
			o, ok := getOutcome(id)
			if !ok {
				continue
			}
			p := permitByIndex(o.PermitIdx)
			result := o.Status()
			if result == StatusApproved {
				result = "**APPROVED** " + verifyLink(credentialOf(o))
				if o.ViaPool {
					result += " (pool)"
				}
			}
			b.WriteString("| " + noticeLink(o.ID) + " | " + p.ID + " | " + citizenLink(o.Applicant) + " | " +
				o.Action() + " | " + result + " | " + o.Reason + " | " + reasonLaw(p, o.Reason) + " | " + strconv.FormatInt(o.Height, 10) + " |\n")
		}
	}
	b.WriteString("\n")
	if page > 1 {
		prev := page - 1
		if prev > pages {
			prev = pages
		}
		b.WriteString(link("« Newer", "archive/"+itoa(prev)) + " ")
	}
	if page < pages {
		b.WriteString(link("Older »", "archive/"+itoa(page+1)))
	}
	b.WriteString("\n")
	footer(&b)
	return b.String()
}

func renderHelp() string {
	var b strings.Builder
	chainID := runtime.ChainID()
	b.WriteString("# Help Desk\n\n")
	b.WriteString("*Please take a number. Your number is 404.*\n\n")
	b.WriteString(disclaimer + "\n\n")
	b.WriteString("## What you need\n\n")
	b.WriteString("- A wallet for this network (chain ID `" + chainID + "`): the Adena browser wallet, or `gnokey` on the command line.\n")
	b.WriteString("- A little test GNOT for transaction fees, from the network's faucet. Test tokens have no value. The Bureau charges no fee of its own.\n")
	b.WriteString("- A witness. Either a citizen who signs `AuthorizeWitness` naming you, or nobody you know: appeal with the witness `POOL` and a stranger from the " +
		link("Witness Pool", "pool") + " is matched to you.\n\n")
	b.WriteString("## Signing actions\n\n")
	b.WriteString("Each permit page has links that open the Actions form with the permit filled in. You always type the form and the declaration yourself. From a terminal:\n\n")
	b.WriteString("```\n")
	b.WriteString("gnokey maketx call -pkgpath " + selfPath + " -func Apply -args grass \\\n")
	b.WriteString("  -gas-fee <fee>ugnot -gas-wanted <gas> -chainid " + chainID + " -remote <rpc> <your key>\n\n")
	b.WriteString("gnokey maketx call -pkgpath " + selfPath + " -func Appeal -args grass -args <form> -args <declaration> -args POOL ...\n")
	b.WriteString("gnokey maketx call -pkgpath " + selfPath + " -func OfferPoolWitness -args grass -args 5 ...\n")
	b.WriteString("```\n\n")
	b.WriteString("Free, read-only checks (no signature, no fee):\n\n")
	b.WriteString("```\n")
	b.WriteString("gnokey query vm/qeval -remote <rpc> -data '" + selfPath + ".GetCaseRef(\"<address>\",\"grass\")'\n")
	b.WriteString("gnokey query vm/qeval -remote <rpc> -data '" + selfPath + ".PreviewAppeal(\"<address>\",\"grass\",\"<form>\",\"<declaration>\",\"POOL\")'\n")
	b.WriteString("```\n\n")
	b.WriteString("`PreviewAppeal` checks everything except your answers: the Bureau does not grade homework in advance.\n\n")
	b.WriteString("## Result codes\n\n")
	b.WriteString("| Result | Meaning |\n|---|---|\n")
	b.WriteString("| `REJECTED:<reason>` | Your act was examined and rejected. A notice was recorded and, for an appeal, one appeal was used. |\n")
	b.WriteString("| `APPROVED:<id>` | Your credential was issued. |\n")
	b.WriteString("| `REOPENED` | Your exhausted file was reopened with a new Case Reference. |\n")
	b.WriteString("| `ALREADY_ISSUED:<id>` / `ALREADY_APPLIED:...` | Nothing changed. You already have this. |\n")
	b.WriteString("| `AUTHORIZED` / `REVOKED` / `OFFERED` | Your witness authorization or pool offer was recorded or withdrawn. |\n")
	b.WriteString("| `ERROR:<code>` | Nothing was recorded and no appeal was used. |\n\n")
	b.WriteString("Common `ERROR` codes: `USER_SIGNATURE_REQUIRED` (sign from your own wallet, not through another realm), " +
		"`UNKNOWN_PERMIT`, `NOT_YET_OPEN` (the department opens later), `NOT_APPLIED` (apply first), " +
		"`OFFICE_CLOSED_FOR_LUNCH` (busy: wait for the next hundred blocks), `TOO_EARLY` and `OFFICE_OPEN` (procrastinate: read P-02 and P-03), " +
		"`PREREQUISITES_MISSING` (exit: read X-02), `POOL_EMPTY` (no stranger is offering; name a witness or offer yourself), " +
		"`ATTEMPT_LIMIT` (no appeals left: reopen after the cooling-off), `COOLING_OFF`, " +
		"`MALFORMED_*` (an address must be a lowercase `g1...`; answers are at most " + itoa(MaxAnswerLen) + " ASCII characters).\n\n")
	b.WriteString("## Realms that recognise Bureau papers\n\n")
	b.WriteString("- [The Grass Club](" + clubWebPath() + "): admits holders of a Permit to Touch Grass, checked on chain at the door.\n\n")
	b.WriteString("## Troubleshooting\n\n")
	b.WriteString("- *Insufficient funds*: request test tokens from the faucet. Each act also locks a small storage deposit for the bytes it records.\n")
	b.WriteString("- *Out of gas*: raise the gas limit. Rejections and approvals are ordinary successful transactions.\n")
	b.WriteString("- *My rejection disappeared*: it did not. Open your " + link("citizen file", "citizen") + " with your address.\n")
	footer(&b)
	return b.String()
}

func renderNotFound(path string) string {
	var b strings.Builder
	b.WriteString("# 404: Page Not Found\n\n")
	b.WriteString("The Bureau has no record of the page `" + safeEcho(path) + "`. This is, admittedly, on brand.\n\n")
	b.WriteString("Try the " + link("front desk", "") + ".\n")
	footer(&b)
	return b.String()
}
