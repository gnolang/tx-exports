package bureau404

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// render.gno builds the read-only Markdown views served by gnoweb.
//
// Render never writes state. Every page reads a bounded number of records:
// lookups are by key, lists are capped (at most 9 outcomes per file, 20
// witness slots given and 20 received per permit, 20 archive rows).
// Nothing a player typed is ever stored, and route segments are only echoed
// after being reduced to a safe character set by safeEcho.

const disclaimer = "> **Notice.** Bureau 404 is a fictional, satirical bureaucracy running on a test network. " +
	"It is not a real government, identity authority, or official gno.land product. " +
	"All permits are for entertainment and confer no legal rights."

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
	case "citizen":
		return renderCitizen(arg)
	case "notice":
		return renderNotice(arg)
	case "verify":
		return renderVerify(arg)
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

// webPath is this realm's path as gnoweb serves it, e.g. "/r/ns/bureau404/v1".
func webPath() string {
	if i := strings.IndexByte(selfPath, '/'); i >= 0 {
		return selfPath[i:]
	}
	return "/" + selfPath
}

// link returns a Markdown link to one of this realm's routes.
func link(label, route string) string {
	if route == "" {
		return "[" + label + "](" + webPath() + ")"
	}
	return "[" + label + "](" + webPath() + ":" + route + ")"
}

// txLink returns a gnoweb transaction link (the Actions form for fn, with
// the given arguments prefilled). kv alternates parameter names and values;
// values are always permit IDs or canonical addresses.
func txLink(label, fn string, kv ...string) string {
	u := webPath() + "$help&func=" + fn
	for i := 0; i+1 < len(kv); i += 2 {
		u += "&" + kv[i] + "=" + kv[i+1]
	}
	return "[" + label + "](" + u + ")"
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
	b.WriteString(link("Home", "") + " · " + link("Departments", "departments") + " · " +
		link("Lawbook", "laws") + " · " + link("Archive", "archive") + " · " +
		link("Verify", "verify") + " · " + link("Help", "help") + "\n\n")
	b.WriteString("*Bureau 404 · Policy " + PolicyVersion + " · For entertainment only. No legal validity.*\n")
}

// ---------------------------------------------------------------------------
// Pages

func renderHome() string {
	var b strings.Builder
	b.WriteString("# BUREAU 404\n\n")
	b.WriteString("### Ministry of Administrative Denial\n\n")
	b.WriteString("**Permission denied. Find the loophole.**\n\n")
	b.WriteString(disclaimer + "\n\n")
	b.WriteString("The Bureau rejects every application. It then publishes the law it used to reject you, " +
		"and the law is also the source code of this realm. Read it, recruit another rejected citizen as your witness, " +
		"and appeal. A conforming appeal is approved by the contract itself: no clerk, no admin, no exceptions.\n\n")

	b.WriteString("## Permits on offer\n\n")
	b.WriteString("| Permit | Applicants | Rejections | Issued | |\n")
	b.WriteString("|---|---:|---:|---:|---|\n")
	for i := range permitIDs {
		p := permitByIndex(i)
		b.WriteString("| " + link(p.Title, "permit/"+p.ID) + " | " +
			itoa(permitApplicants[i]) + " | " + itoa(permitRejections[i]) + " | " + itoa(permitIssued[i]) + " | " +
			txLink("Apply", "Apply", "permitID", p.ID) + " |\n")
	}
	b.WriteString("\nEach permit is issued by its own " + link("department", "departments") + ".\n")

	b.WriteString("\n## How to get approved (it is technically allowed)\n\n")
	b.WriteString("1. **Apply.** Sign `Apply` for a permit. You will be rejected. This is progress.\n")
	b.WriteString("2. **Read the law.** The " + link("lawbook", "laws") + " (or the Source tab) states exactly what an appeal needs.\n")
	b.WriteString("3. **Find a fellow reject.** Your witness must be a different citizen who was also rejected for the same permit.\n")
	b.WriteString("4. **Get countersigned.** Your witness signs `AuthorizeWitness` naming your address. Consent is explicit and revocable until used.\n")
	b.WriteString("5. **Appeal.** Sign `Appeal` with the correct form, the correct declaration and your witness's address. You have " +
		itoa(MaxAppeals) + " appeals per permit, so check yours for free first with `PreviewAppeal`.\n")
	b.WriteString("6. **Show it off.** Your certificate is publicly verifiable and other realms can check it. Return the favour: witness for someone else.\n\n")

	apps, seen, outs, rej, issued, cons := Stats()
	b.WriteString("## Bureau statistics\n\n")
	b.WriteString("| Files opened | Citizens processed | Notices issued | Rejections | Permits issued | Witness authorizations |\n")
	b.WriteString("|---:|---:|---:|---:|---:|---:|\n")
	b.WriteString("| " + itoa(apps) + " | " + itoa(seen) + " | " + itoa(outs) + " | " + itoa(rej) + " | " + itoa(issued) + " | " + itoa(cons) + " |\n\n")
	b.WriteString("*Counts are of wallet addresses, not people. One person may hold many wallets.*\n\n")

	b.WriteString("## Public records\n\n")
	b.WriteString("- " + link("Rejection archive", "archive") + ": every notice, newest first.\n")
	b.WriteString("- " + link("Verify a certificate", "verify") + ": check a credential ID against the register.\n")
	b.WriteString("- " + link("Citizen files", "citizen") + ": look up any address.\n")
	b.WriteString("- " + link("Help", "help") + ": wallets, faucet, commands and troubleshooting.\n")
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
		b.WriteString("Issues the **" + p.Title + "** (`" + p.ID + "`). Laws " + lawCode(p, 1) + " to " + lawCode(p, 5) + ".\n\n")
		b.WriteString("> " + lawCode(p, 1) + ": " + p.Laws[0] + "\n\n")
		b.WriteString(link("Read the full permit procedure", "permit/"+p.ID) + "\n\n")
	}
	footer(&b)
	return b.String()
}

func renderPermit(id string) string {
	p, idx, ok := lookupPermit(id)
	if !ok {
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
	var b strings.Builder
	b.WriteString("# " + p.Title + "\n\n")
	b.WriteString("**" + p.Department + "** · *" + p.Motto + "*\n\n")
	b.WriteString(disclaimer + "\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Permit ID | `" + p.ID + "` |\n")
	b.WriteString("| Policy | " + PolicyVersion + " |\n")
	b.WriteString("| Correct form | see law " + lawCode(p, 2) + " |\n")
	b.WriteString("| Correct declaration | see law " + lawCode(p, 3) + " |\n")
	b.WriteString("| Witness | a different citizen rejected for this permit, who authorizes you (law " + lawCode(p, 4) + ") |\n")
	b.WriteString("| Appeals allowed | " + itoa(MaxAppeals) + " per citizen, after the initial application |\n")
	b.WriteString("| Applicants / rejections / issued | " + itoa(permitApplicants[idx]) + " / " + itoa(permitRejections[idx]) + " / " + itoa(permitIssued[idx]) + " |\n\n")

	b.WriteString("## The law\n\n")
	for n := 1; n <= 5; n++ {
		b.WriteString("**" + lawCode(p, n) + ".** " + p.Laws[n-1] + "\n\n")
	}

	b.WriteString("## Procedure\n\n")
	b.WriteString("1. " + txLink("Apply", "Apply", "permitID", p.ID) + ": sign `Apply(\"" + p.ID + "\")`. You are rejected under " + lawCode(p, 1) + ".\n")
	b.WriteString("2. Find another citizen who was also rejected for `" + p.ID + "`. They sign " +
		txLink("AuthorizeWitness", "AuthorizeWitness", "permitID", p.ID) + " with your address as `applicant`. " +
		"They can " + txLink("revoke", "RevokeWitness", "permitID", p.ID) + " it until it is used.\n")
	b.WriteString("3. Check your appeal for free (no transaction, no attempt used): paste this into the expression evaluator at the bottom of the Actions tab, with your values:\n\n")
	b.WriteString("   ```\n   PreviewAppeal(\"<your address>\", \"" + p.ID + "\", \"<form>\", \"<declaration>\", \"<witness address>\")\n   ```\n\n")
	b.WriteString("   or from a terminal: `gnokey query vm/qeval -remote <rpc> -data '" + selfPath + ".PreviewAppeal(...)'`.\n\n")
	b.WriteString("4. " + txLink("Appeal", "Appeal", "permitID", p.ID) + ": sign `Appeal(\"" + p.ID + "\", form, declaration, witness)`. " +
		"A conforming appeal issues your certificate and uses up the witness's authorization.\n")
	b.WriteString("5. Return the favour: " + txLink("authorize someone else", "AuthorizeWitness", "permitID", p.ID) + ". Approved citizens keep their rejection history and may still witness.\n\n")

	b.WriteString("## Hint\n\n")
	b.WriteString("> " + p.Hint + "\n\n")
	b.WriteString("Track your own file at " + link("citizen/<your address>", "citizen") + ".\n")
	footer(&b)
	return b.String()
}

func renderLaws() string {
	var b strings.Builder
	b.WriteString("# The Lawbook\n\n")
	b.WriteString("**Policy " + PolicyVersion + "**, fixed at deployment. There is no administrator, no amendment procedure and no appeal of an appeal. " +
		"A new policy would be a new, separately deployed realm.\n\n")
	b.WriteString(disclaimer + "\n\n")
	b.WriteString("## General provisions\n\n")
	b.WriteString("- **§1 Signature.** Every act must be signed by the citizen performing it, directly from their wallet " +
		"(a call, or their own `run` script). Acts relayed through another realm are refused. Nobody can act in another citizen's name.\n")
	b.WriteString("- **§2 Rejection is a record.** A rejection is not an error. It is committed on chain as a numbered notice.\n")
	b.WriteString("- **§3 Appeals.** A citizen may file " + itoa(MaxAppeals) + " appeals per permit. Every evaluated appeal counts, " +
		"including the one that succeeds. After the last one, that permit cannot be obtained under this policy. " +
		"The citizen may still act as a witness. Use `PreviewAppeal` to check an appeal for free.\n")
	b.WriteString("- **§4 Order of examination.** Appeals are examined in this order: the form, then the declaration, then the witness " +
		"(named, not yourself, rejected for the same permit, with an active authorization naming you). The first defect found is the reason given.\n")
	b.WriteString("- **§5 Witnesses.** A witness may authorize at most " + itoa(MaxWitnessSlots) + " distinct applicants per permit, " +
		"revoked and used authorizations included. An authorization is used up by the approval it enables and cannot be reissued for the same pair.\n")
	b.WriteString("- **§6 Issuance.** Each citizen receives at most one credential per permit, with the ID `B404-" + PolicyVersion + "-<PERMIT>-<SEQUENCE>`. " +
		"Credentials cannot be transferred or revoked. A credential is only genuine if this realm's register says so.\n")
	b.WriteString("- **§7 Identity.** The Bureau counts wallet addresses. It does not know or claim to know who is behind them.\n\n")
	b.WriteString("Answers are case-sensitive ASCII.\n\n")
	for i := range permitIDs {
		p := permitByIndex(i)
		b.WriteString("## " + p.Department + ": " + p.Title + "\n\n")
		for n := 1; n <= 5; n++ {
			b.WriteString("**" + lawCode(p, n) + ".** " + p.Laws[n-1] + "\n\n")
		}
	}
	footer(&b)
	return b.String()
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
	b.WriteString("# Citizen file\n\n")
	b.WriteString("`" + who.String() + "`\n\n")
	b.WriteString(disclaimer + "\n\n")

	b.WriteString("| Permit | Status | Appeals used | Appeals left | Credential |\n")
	b.WriteString("|---|---|---:|---:|---|\n")
	hasFile := false
	for i := range permitIDs {
		p := permitByIndex(i)
		app := getApplication(i, who)
		status, used, left, cred := StatusNotApplied, "0", itoa(MaxAppeals), "-"
		if app != nil {
			hasFile = true
			status = app.Status
			used = itoa(app.Appeals)
			left = itoa(MaxAppeals - app.Appeals)
			if app.Status == StatusApproved {
				left = "-"
				cred = verifyLink(app.CredentialID)
			} else if app.Appeals >= MaxAppeals {
				status = "REJECTED (no appeals left)"
			}
		}
		b.WriteString("| " + link(p.Title, "permit/"+p.ID) + " | " + status + " | " + used + " | " + left + " | " + cred + " |\n")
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
	law := reasonLaw(p, o.Reason)
	title := "NOTICE OF ADMINISTRATIVE FAILURE"
	if o.Status() == StatusApproved {
		title = "NOTICE OF ADMINISTRATIVE SURRENDER"
	}
	b.WriteString("# Notice #" + padNotice(o.ID) + "\n\n")
	b.WriteString("```\n")
	b.WriteString("BUREAU 404 | " + strings.ToUpper(p.Department) + "\n")
	b.WriteString(title + "\n")
	b.WriteString("Notice:      " + padNotice(o.ID) + "\n")
	b.WriteString("Permit:      " + p.Title + "\n")
	b.WriteString("Applicant:   " + o.Applicant.String() + "\n")
	if o.Action() == ActionApply {
		b.WriteString("Action:      INITIAL APPLICATION\n")
	} else {
		b.WriteString("Action:      APPEAL " + itoa(o.Attempt) + " OF " + itoa(MaxAppeals) + "\n")
	}
	if o.Witness != "" {
		b.WriteString("Witness:     " + o.Witness.String() + "\n")
	}
	b.WriteString("Status:      " + o.Status() + "\n")
	b.WriteString("Law:         " + law + "\n")
	b.WriteString("Reason code: " + o.Reason + "\n")
	b.WriteString("Block:       " + strconv.FormatInt(o.Height, 10) + "\n")
	b.WriteString("This notice is fictional and has no legal effect.\n")
	b.WriteString("```\n\n")
	b.WriteString("**" + law + ".** " + reasonText(p, o.Reason) + "\n\n")
	if o.Status() == StatusApproved {
		b.WriteString("**Certificate:** " + verifyLink(credentialOf(o)) + "\n\n")
	} else {
		b.WriteString("**Next step:** " + nextStep(p, o.Reason) + "\n\n")
	}
	b.WriteString("Citizen file: " + citizenLink(o.Applicant) + " · Permit: " + link(p.Title, "permit/"+p.ID) + "\n")
	footer(&b)
	return b.String()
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
		b.WriteString("# Not on file\n\n")
		b.WriteString("```\nBUREAU 404 | REGISTER OF CREDENTIALS\nID:     " + safeEcho(arg) + "\nStatus: NOT FOUND\n```\n\n")
		b.WriteString("This credential is not in the register. It may be forged, misspelled, or merely aspirational.\n")
		footer(&b)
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
	b.WriteString("Witness:    " + app.CredWitness.String() + "\n")
	b.WriteString("Issuance:   #" + itoa(app.CredSeq) + " of this permit, block " + strconv.FormatInt(app.CredHeight, 10) + "\n")
	b.WriteString("Authority:  " + selfPath + "\n")
	b.WriteString("Chain:      " + runtime.ChainID() + "\n")
	b.WriteString("For entertainment only. No legal validity.\n")
	b.WriteString("```\n\n")
	b.WriteString("Holder file: " + citizenLink(app.Applicant) + " · Witness file: " + citizenLink(app.CredWitness) + " · Approval: " + noticeLink(app.CredNotice) + "\n\n")
	b.WriteString("Check it yourself without trusting this page:\n\n")
	b.WriteString("```\ngnokey query vm/qeval -remote <rpc> -data '" + selfPath + ".GetCredentialHolder(\"" + app.CredentialID + "\")'\n```\n")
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
	b.WriteString("Every rejection and approval, newest first. Page " + itoa(page) + " of " + itoa(pages) + ".\n\n")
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
	b.WriteString("- A second citizen. You cannot be approved alone (law X-04 of each department). Bring a friend, or befriend a stranger in the " + link("archive", "archive") + ".\n\n")
	b.WriteString("## Signing actions\n\n")
	b.WriteString("Each permit page has links that open the Actions form with the permit prefilled. The Actions tab of this realm lists every action and shows the equivalent `gnokey` command. From a terminal:\n\n")
	b.WriteString("```\n")
	b.WriteString("gnokey maketx call -pkgpath " + selfPath + " -func Apply -args grass \\\n")
	b.WriteString("  -gas-fee <fee>ugnot -gas-wanted <gas> -chainid " + chainID + " -remote <rpc> <your key>\n\n")
	b.WriteString("gnokey maketx call -pkgpath " + selfPath + " -func AuthorizeWitness -args grass -args <applicant address> ...\n")
	b.WriteString("gnokey maketx call -pkgpath " + selfPath + " -func Appeal -args grass -args <form> -args <declaration> -args <witness address> ...\n")
	b.WriteString("```\n\n")
	b.WriteString("Free, read-only checks (no signature, no fee):\n\n")
	b.WriteString("```\n")
	b.WriteString("gnokey query vm/qeval -remote <rpc> -data '" + selfPath + ".GetApplicationStatus(\"<address>\",\"grass\")'\n")
	b.WriteString("gnokey query vm/qeval -remote <rpc> -data '" + selfPath + ".PreviewAppeal(\"<address>\",\"grass\",\"<form>\",\"<declaration>\",\"<witness>\")'\n")
	b.WriteString("```\n\n")
	b.WriteString("## Result codes\n\n")
	b.WriteString("| Result | Meaning |\n|---|---|\n")
	b.WriteString("| `REJECTED:<reason>` | Your act was examined and rejected. A notice was recorded and, for an appeal, one attempt was used. |\n")
	b.WriteString("| `APPROVED:<id>` | Your credential was issued. |\n")
	b.WriteString("| `ALREADY_ISSUED:<id>` / `ALREADY_APPLIED:...` | Nothing changed. You already have this. |\n")
	b.WriteString("| `AUTHORIZED` / `REVOKED` | Your witness authorization was recorded or withdrawn. |\n")
	b.WriteString("| `ERROR:<code>` | Nothing was recorded and no attempt was used. Fix the input and try again. |\n\n")
	b.WriteString("Common `ERROR` codes: `USER_SIGNATURE_REQUIRED` (sign from your own wallet, not through another realm), " +
		"`UNKNOWN_PERMIT` (use `grass`, `opinion` or `busy`), `NOT_APPLIED` (apply first), " +
		"`WITNESS_NOT_REJECTED` (a witness must apply for the same permit first), `APPLICANT_NOT_REJECTED` (the person you vouch for must apply first), " +
		"`MALFORMED_*` (an address must be a lowercase `g1...`; answers are at most " + itoa(MaxAnswerLen) + " ASCII characters), " +
		"`ATTEMPT_LIMIT` (no appeals left for this permit).\n\n")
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
