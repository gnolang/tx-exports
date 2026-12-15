package gibbor

import (
	"net/url"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1z5trycum6hhq253xddmpsj8ec20mt2ql8pc8jt/evidence"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render serves the gnoweb UI:
//
//	(home)              live board, stats and quick actions
//	:incident/<id>      incident page: status, evidence, timeline, actions
//	:verify             verify form · :verify/<sha256> or :verify?hash=<sha256>
//	:user/<address>     profile: guardians, relayer, incidents
//	:inbox/<address>    guardian inbox: open SOS and safe walks of the people you protect
//	:walk/<id>          safe walk page: deadline, check-in, escalation
//	:me?address=<addr>  shortcut form target that redirects to the profile
//	:build              how other realms can build on Gibbor
func Render(path string) string {
	route, query := splitQuery(path)
	parts := strings.Split(strings.Trim(route, "/"), "/")
	switch parts[0] {
	case "":
		return renderHome()
	case "incident":
		if len(parts) == 2 {
			return renderIncident(parts[1])
		}
	case "verify":
		if len(parts) == 2 {
			return renderVerify(parts[1])
		}
		return renderVerify(query.Get("hash"))
	case "user", "me":
		if len(parts) == 2 {
			return renderUser(parts[1])
		}
		return renderUser(query.Get("address"))
	case "inbox":
		if len(parts) == 2 {
			return renderInbox(parts[1])
		}
		return renderInbox(query.Get("address"))
	case "walk":
		if len(parts) == 2 {
			return renderWalk(parts[1])
		}
	case "build":
		return renderBuild()
	}
	return header("Not found") + "> [!WARNING]\n> This page does not exist.\n\n" + backHome()
}

// ---------------------------------------------------------------------------
// Pages
// ---------------------------------------------------------------------------

func renderHome() string {
	var b strings.Builder
	total, open, anchored, people, responses := Stats()

	b.WriteString("# <gno-icon name=\"shield\" /> Gibbor\n\n")
	b.WriteString("### Your SOS, witnessed by the chain.\n\n")
	b.WriteString("One press — on your phone, on a $4 Bluetooth panic button, or right here — and **your guardians are alerted, your location is sealed, and every second of audio and video you record is fingerprinted on Gno.land.** Nobody can delete it. Nobody can quietly edit it. Not even us.\n\n")

	b.WriteString("<gno-columns>\n")
	b.WriteString(statCard(strconv.Itoa(open), "SOS open right now"))
	b.WriteString("<gno-columns-sep>\n")
	b.WriteString(statCard(strconv.Itoa(total), "incidents raised"))
	b.WriteString("<gno-columns-sep>\n")
	b.WriteString(statCard(strconv.Itoa(anchored), "evidence files sealed"))
	b.WriteString("<gno-columns-sep>\n")
	b.WriteString(statCard(strconv.Itoa(responses), "guardian responses"))
	b.WriteString("<gno-columns-sep>\n")
	b.WriteString(statCard(strconv.Itoa(people), "people protected"))
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("<gno-button href=\"" + txlink.Call("TriggerSOS") + "\" label=\"Raise an SOS\" variant=\"caution\" /> ")
	b.WriteString("<gno-button href=\"" + txlink.Call("StartWalk", "minutes", "20") + "\" label=\"Start a safe walk\" variant=\"primary\" /> ")
	b.WriteString("<gno-button href=\"" + txlink.Call("AddGuardian") + "\" label=\"Add a guardian\" variant=\"outline\" /> ")
	b.WriteString("<gno-button href=\"" + link("verify") + "\" label=\"Verify a file\" variant=\"outline\" /> ")
	b.WriteString("<gno-button href=\"" + txlink.Call("Notarize", "kind", "document") + "\" label=\"Notarize a file\" variant=\"outline\" />\n\n")

	b.WriteString("## <gno-icon name=\"activity\" /> Live board\n\n")
	b.WriteString(incidentTable(recentIncidents(10)))

	wt, wr, wa, we := WalkStats()
	b.WriteString("\n## <gno-icon name=\"map-pin\" /> Safe walks\n\n")
	b.WriteString("Start a check-in timer before you walk home. Check in when you arrive — or, if you don't, your guardians see you **overdue** and can escalate it to an SOS for you. No button press needed when you can't press one.\n\n")
	b.WriteString(walkTable(runningWalks(10)))
	b.WriteString("\n*" + strconv.Itoa(wt) + " walks started · " + strconv.Itoa(wr) + " running · " + strconv.Itoa(wa) + " arrived · " + strconv.Itoa(we) + " escalated*\n")

	b.WriteString("\n## <gno-icon name=\"user\" /> Open your space\n\n")
	b.WriteString("<gno-columns>\n")
	b.WriteString("<gno-form path=\"me\">\n  <gno-input name=\"address\" placeholder=\"Your g1… address\" description=\"My profile & guardians\" required=\"true\" />\n</gno-form>\n")
	b.WriteString("<gno-columns-sep>\n")
	b.WriteString("<gno-form path=\"inbox\">\n  <gno-input name=\"address\" placeholder=\"Your g1… address\" description=\"My guardian inbox\" required=\"true\" />\n</gno-form>\n")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("## <gno-icon name=\"zap\" /> How it works\n\n")
	b.WriteString("1. **Build your circle.** Add up to " + strconv.Itoa(MaxGuardians) + " guardians — family, friends, a campus security desk. They see your SOS in their inbox the moment it is on chain.\n")
	b.WriteString("2. **Walking somewhere alone? Start a safe walk.** Check in when you arrive. If you don't, your guardians see you overdue and one tap turns it into an SOS — even if your phone is gone.\n")
	b.WriteString("3. **Press SOS.** From gnoweb, the web app, the Android app or the ESP32 key-fob. Your phone computes a *salted* SHA-256 of your GPS position and seals it in the incident — public chain, private location.\n")
	b.WriteString("4. **Record.** The phone films with the rear camera and records audio. When it stops, only the file's SHA-256 goes on chain. The file stays with you.\n")
	b.WriteString("5. **Guardians answer.** Each response (\"on my way\", \"called 911\") is a signed, timestamped transaction on your incident's timeline.\n")
	b.WriteString("6. **Prove it, any time.** A lawyer, a judge or a journalist drops the file into the verifier: if its hash matches, it existed — unmodified — at that block. Reveal your location only if *you* decide to; the realm checks it against the seal.\n\n")

	b.WriteString("> [!TIP] Privacy by design\n")
	b.WriteString("> No video, audio or raw coordinates are ever written on chain — only fingerprints and a salted location commitment. Notes are optional and public, so keep them short (\"walking home\", \"taxi plate ABC-123\").\n\n")

	b.WriteString("---\n\n")
	b.WriteString("[Verify a file](" + link("verify") + ") · [Build on Gibbor](" + link("build") + ") · Gibbor is an independent project built for the Gnome Tavern hackathon. In a real emergency, also call your local emergency number.\n")
	return b.String()
}

func renderIncident(idStr string) string {
	id, ok := parseIncidentID(idStr)
	if !ok {
		return header("Incident") + "> [!WARNING]\n> Invalid incident id.\n\n" + backHome()
	}
	inc, found := getIncident(id)
	if !found {
		return header("Incident") + "> [!WARNING]\n> Incident #" + strconv.FormatUint(id, 10) + " does not exist (yet).\n\n" + backHome()
	}
	u, _ := getUser(inc.Owner)
	var b strings.Builder
	sid := inc.IDString()

	b.WriteString("# Incident #" + sid + " · " + inc.Status.Badge() + "\n\n")
	b.WriteString(alertFor(inc))

	b.WriteString("| Incident | #" + sid + " |\n|---|---|\n")
	b.WriteString("| **Person** | " + userLink(inc.Owner) + " |\n")
	b.WriteString("| **Raised** | " + fmtTime(inc.Created) + " · block " + strconv.FormatInt(inc.CreatedHeight, 10) + " |\n")
	if !inc.Resolved.IsZero() {
		b.WriteString("| **Closed** | " + fmtTime(inc.Resolved) + " (after " + fmtDuration(inc.Resolved.Sub(inc.Created)) + ") |\n")
	}
	if inc.Note != "" {
		b.WriteString("| **Note** | " + sanitize.InlineText(inc.Note) + " |\n")
	}
	b.WriteString("| **Location** | " + locationCell(inc) + " |\n")
	guardians := 0
	if u != nil {
		guardians = len(u.Guardians)
	}
	b.WriteString("| **Guardians** | " + strconv.Itoa(len(inc.Responders)) + " of " + strconv.Itoa(guardians) + " answered |\n")
	b.WriteString("| **Evidence** | " + strconv.Itoa(len(inc.Evidence)) + " file(s) sealed |\n\n")

	b.WriteString("## <gno-icon name=\"lock\" /> Sealed evidence\n\n")
	if len(inc.Evidence) == 0 {
		b.WriteString("*No files sealed yet. The Gibbor app anchors each recording's SHA-256 as soon as it stops.*\n\n")
	} else {
		b.WriteString("| | Kind | Label | SHA-256 | Sealed at |\n|---|---|---|---|---|\n")
		for _, h := range inc.Evidence {
			ev, ok := getEvidence(h)
			if !ok {
				continue
			}
			b.WriteString("| " + evidence.KindIcon(ev.Kind) + " | " + ev.Kind + " | " + cell(ev.Label) + " | [`" + evidence.ShortHash(ev.Hash) + "`](" + link("verify/"+ev.Hash) + ") | block " + strconv.FormatInt(ev.Height, 10) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## <gno-icon name=\"clock\" /> Timeline\n\n")
	for _, e := range inc.Timeline {
		b.WriteString("- **" + fmtClock(e.Time) + "** · " + entryIcon(e.Kind) + " " + actorName(inc, e.Actor) + " — " + sanitize.InlineText(e.Text) + " <small>(block " + strconv.FormatInt(e.Height, 10) + ")</small>\n")
	}
	b.WriteString("\n")

	if inc.Status.IsOpen() {
		b.WriteString("## <gno-icon name=\"users\" /> Are you a guardian?\n\n")
		b.WriteString("Answer on chain — it shows up instantly on this timeline and on the person's phone.\n\n")
		b.WriteString("<gno-form exec=\"Acknowledge\">\n")
		b.WriteString("  <gno-input name=\"incidentID\" value=\"" + sid + "\" description=\"Incident\" readonly=\"true\" />\n")
		b.WriteString("  <gno-input name=\"message\" placeholder=\"On my way · Called 911 · Calling you now\" description=\"Your answer\" />\n")
		b.WriteString("</gno-form>\n\n")
	}

	b.WriteString("## <gno-icon name=\"settings\" /> Owner actions\n\n")
	if inc.Status.IsOpen() {
		b.WriteString("<gno-button href=\"" + txlink.Call("MarkSafe", "incidentID", sid, "message", "I'm safe") + "\" label=\"I'm safe — close this SOS\" variant=\"success\" /> ")
	}
	b.WriteString("<gno-button href=\"" + txlink.Call("AttachEvidence", "incidentID", sid, "kind", "video") + "\" label=\"Seal a file\" variant=\"outline\" /> ")
	if inc.LocationCommit != "" && !inc.LocationRevealed() {
		b.WriteString("<gno-button href=\"" + txlink.Call("RevealLocation", "incidentID", sid) + "\" label=\"Reveal sealed location\" variant=\"outline\" />")
	}
	b.WriteString("\n\n---\n\n" + backHome())
	return b.String()
}

func renderVerify(hash string) string {
	var b strings.Builder
	b.WriteString("# <gno-icon name=\"search\" /> Verify a file\n\n")
	b.WriteString("Compute the file's SHA-256 (`sha256sum file.mp4` on Linux/macOS, `Get-FileHash file.mp4` on Windows, or drag it into the Gibbor web app — it never leaves your computer) and paste it below.\n\n")
	b.WriteString("<gno-form path=\"verify\">\n  <gno-input name=\"hash\" placeholder=\"64 hex characters\" description=\"SHA-256 of the file\" required=\"true\" />\n</gno-form>\n\n")

	if strings.TrimSpace(hash) == "" {
		return b.String() + backHome()
	}
	h, ok := evidence.NormalizeHash(hash)
	if !ok {
		b.WriteString("> [!WARNING]\n> That is not a SHA-256 digest (expected 64 hexadecimal characters).\n\n")
		return b.String() + backHome()
	}
	ev, found := getEvidence(h)
	if !found {
		b.WriteString("> [!CAUTION] Not found\n> No file with fingerprint `" + h + "` has been sealed on Gibbor. Either it was never anchored, or **the file was modified** — a single changed byte produces a completely different hash.\n\n")
		return b.String() + backHome()
	}
	b.WriteString("> [!SUCCESS] Authentic — certificate of existence\n")
	b.WriteString("> A file with this exact fingerprint was sealed on Gno.land at **block " + strconv.FormatInt(ev.Height, 10) + "** (" + fmtTime(ev.Time) + "). It cannot have been created or edited after that moment.\n\n")
	b.WriteString("| Certificate | |\n|---|---|\n")
	b.WriteString("| **SHA-256** | `" + ev.Hash + "` |\n")
	b.WriteString("| **Kind** | " + evidence.KindIcon(ev.Kind) + " " + ev.Kind + " |\n")
	if ev.Label != "" {
		b.WriteString("| **Label** | " + cell(ev.Label) + " |\n")
	}
	b.WriteString("| **Sealed by** | " + userLink(ev.Owner) + " |\n")
	if ev.Submitter != ev.Owner {
		b.WriteString("| **Submitted via** | authorised relayer `" + evidence.ShortAddr(ev.Submitter.String()) + "` |\n")
	}
	if ev.Incident != 0 {
		sid := strconv.FormatUint(ev.Incident, 10)
		b.WriteString("| **Incident** | [#" + sid + "](" + link("incident/"+sid) + ") |\n")
	} else {
		b.WriteString("| **Context** | standalone notarisation |\n")
	}
	b.WriteString("\n" + backHome())
	return b.String()
}

func renderUser(addrStr string) string {
	a := address(strings.TrimSpace(addrStr))
	if !a.IsValid() {
		return header("Profile") + "> [!WARNING]\n> Enter a valid g1… address.\n\n" +
			"<gno-form path=\"me\">\n  <gno-input name=\"address\" placeholder=\"Your g1… address\" required=\"true\" />\n</gno-form>\n\n" + backHome()
	}
	var b strings.Builder
	u, ok := getUser(a)
	name := evidence.ShortAddr(a.String())
	if ok && u.Alias != "" {
		name = sanitize.InlineText(u.Alias)
	}
	b.WriteString("# <gno-icon name=\"user\" /> " + name + "\n\n")
	b.WriteString("`" + a.String() + "`\n\n")

	if !ok || len(u.Guardians) == 0 {
		b.WriteString("> [!INFO] Start here\n> You have no guardians yet. Add at least one person you trust: they will be alerted when you raise an SOS.\n\n")
	}

	b.WriteString("## <gno-icon name=\"users\" /> Guardians\n\n")
	if ok && len(u.Guardians) > 0 {
		b.WriteString("| Guardian | Label | Since |\n|---|---|---|\n")
		for _, g := range u.Guardians {
			b.WriteString("| " + userLink(g.Addr) + " | " + cell(g.Label) + " | " + fmtDate(g.Since) + " |\n")
		}
		b.WriteString("\n")
	} else {
		b.WriteString("*None yet.*\n\n")
	}
	b.WriteString("<gno-form exec=\"AddGuardian\">\n  <gno-input name=\"guardian\" placeholder=\"Guardian g1… address\" required=\"true\" />\n  <gno-input name=\"label\" placeholder=\"Mom · Roommate · Campus security\" />\n</gno-form>\n\n")

	b.WriteString("## <gno-icon name=\"map-pin\" /> Safe walk\n\n")
	if w, running := currentWalk(a); running {
		b.WriteString(walkAlert(w))
		b.WriteString("<gno-button href=\"" + txlink.Call("CheckIn", "message", "Arrived safely") + "\" label=\"I arrived — check in\" variant=\"success\" /> ")
		b.WriteString("<gno-button href=\"" + txlink.Call("ExtendWalk", "minutes", "10") + "\" label=\"+10 min\" variant=\"outline\" /> ")
		b.WriteString("<gno-button href=\"" + link("walk/"+w.IDString()) + "\" label=\"Open walk #" + w.IDString() + "\" variant=\"outline\" />\n\n")
	} else {
		b.WriteString("No walk running. Going somewhere alone? Set a timer — if you don't check in, your guardians will know.\n\n")
		b.WriteString("<gno-form exec=\"StartWalk\">\n  <gno-input name=\"minutes\" type=\"number\" value=\"20\" description=\"Minutes until you check in (5–240)\" />\n  <gno-input name=\"locationCommit\" placeholder=\"optional: salted sha256 of your position\" />\n  <gno-input name=\"note\" placeholder=\"Walking home from the library (public)\" />\n</gno-form>\n\n")
	}

	b.WriteString("## <gno-icon name=\"smartphone\" /> Device relayer\n\n")
	if ok && u.Relayer != "" {
		b.WriteString("Authorised relayer: `" + u.Relayer.String() + "` — it may raise SOS, seal evidence and close incidents for you, but can never change your guardians. [Revoke](" + txlink.Call("ClearRelayer") + ")\n\n")
	} else {
		b.WriteString("No relayer. Link the Gibbor Android app / ESP32 panic button by authorising its key with [SetRelayer](" + txlink.Call("SetRelayer") + ").\n\n")
	}

	b.WriteString("## <gno-icon name=\"alert-triangle\" /> Incidents\n\n")
	var list []*Incident
	if ok {
		for i := len(u.Incidents) - 1; i >= 0 && len(list) < 20; i-- {
			if inc, found := getIncident(u.Incidents[i]); found {
				list = append(list, inc)
			}
		}
	}
	b.WriteString(incidentTable(list))
	if ok && u.Notarized > 0 {
		b.WriteString("\nStandalone notarisations: **" + strconv.Itoa(u.Notarized) + "**\n")
	}

	b.WriteString("\n[Guardian inbox](" + link("inbox/"+a.String()) + ") · [Set alias](" + txlink.Call("SetAlias") + ")\n\n")
	b.WriteString(backHome())
	return b.String()
}

func renderInbox(addrStr string) string {
	a := address(strings.TrimSpace(addrStr))
	if !a.IsValid() {
		return header("Guardian inbox") + "> [!WARNING]\n> Enter a valid g1… address.\n\n" +
			"<gno-form path=\"inbox\">\n  <gno-input name=\"address\" placeholder=\"Your g1… address\" required=\"true\" />\n</gno-form>\n\n" + backHome()
	}
	var b strings.Builder
	b.WriteString("# <gno-icon name=\"bell\" /> Guardian inbox\n\n")
	b.WriteString("For `" + a.String() + "`\n\n")
	open := inboxFor(a, true)
	watch := watchFor(a)
	overdue := 0
	for _, w := range watch {
		if w.IsOverdue() {
			overdue++
		}
	}
	if len(open) == 0 && overdue == 0 {
		b.WriteString("> [!SUCCESS] All quiet\n> Nobody you protect needs help right now.\n\n")
	}
	if len(open) > 0 {
		b.WriteString("> [!CAUTION] " + strconv.Itoa(len(open)) + " open SOS\n> Someone who trusts you needs help. Open the incident and answer.\n\n")
		b.WriteString(incidentTable(open))
	}
	if len(watch) > 0 {
		b.WriteString("\n## <gno-icon name=\"map-pin\" /> Safe walks you are watching\n\n")
		for _, w := range watch {
			if !w.IsOverdue() {
				continue
			}
			b.WriteString("> [!CAUTION] " + plainName(w.Owner) + " missed a check-in\n")
			b.WriteString("> Their safe walk was due " + fmtAgo(w.Due) + ". Try to reach them. If you can't, escalate: it raises an SOS for them right now.\n\n")
			b.WriteString("<gno-form exec=\"EscalateWalk\">\n  <gno-input name=\"owner\" value=\"" + w.Owner.String() + "\" description=\"Escalate the walk of " + plainName(w.Owner) + " to an SOS\" readonly=\"true\" />\n</gno-form>\n\n")
		}
		b.WriteString(walkTable(watch))
	}
	var people []address
	if v := protecting.Get(a.String()); v != nil {
		people = v.(*addrList).list
	}
	b.WriteString("\n## You protect\n\n")
	if len(people) == 0 {
		b.WriteString("*Nobody has added you as a guardian yet.*\n\n")
	} else {
		for _, p := range people {
			b.WriteString("- " + userLink(p) + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString(backHome())
	return b.String()
}

func renderWalk(idStr string) string {
	w, ok := getWalkByIDString(idStr)
	if !ok {
		return header("Safe walk") + "> [!WARNING]\n> This safe walk does not exist.\n\n" + backHome()
	}
	var b strings.Builder
	sid := w.IDString()
	b.WriteString("# <gno-icon name=\"map-pin\" /> Safe walk #" + sid + " · " + w.Badge() + "\n\n")
	b.WriteString(walkAlert(w))

	b.WriteString("| Safe walk | #" + sid + " |\n|---|---|\n")
	b.WriteString("| **Person** | " + userLink(w.Owner) + " |\n")
	b.WriteString("| **Started** | " + fmtTime(w.Started) + " · block " + strconv.FormatInt(w.StartedHeight, 10) + " |\n")
	b.WriteString("| **Check-in due** | " + fmtTime(w.Due) + extensionsNote(w) + " |\n")
	if w.Note != "" {
		b.WriteString("| **Note** | " + cell(w.Note) + " |\n")
	}
	if w.LocationCommit != "" {
		b.WriteString("| **Starting point** | 🔒 sealed · commitment `" + evidence.ShortHash(w.LocationCommit) + "` |\n")
	}
	if !w.IsOpen() {
		b.WriteString("| **Ended** | " + fmtTime(w.Ended) + " by " + actorOfWalk(w, w.EndedBy) + " — " + cell(w.EndNote) + " |\n")
	}
	if w.Incident != 0 {
		iid := strconv.FormatUint(w.Incident, 10)
		b.WriteString("| **SOS** | [#" + iid + "](" + link("incident/"+iid) + ") |\n")
	}
	b.WriteString("\n")

	if w.IsOpen() {
		b.WriteString("## <gno-icon name=\"user\" /> Walker\n\n")
		b.WriteString("<gno-button href=\"" + txlink.Call("CheckIn", "message", "Arrived safely") + "\" label=\"I arrived — check in\" variant=\"success\" /> ")
		b.WriteString("<gno-button href=\"" + txlink.Call("ExtendWalk", "minutes", "10") + "\" label=\"+10 min\" variant=\"outline\" />\n\n")
		b.WriteString("## <gno-icon name=\"users\" /> Guardians\n\n")
		if w.IsOverdue() {
			b.WriteString("The walker missed the deadline. Escalating raises an SOS for them right now, with the same sealed starting point.\n\n")
		} else {
			b.WriteString("Escalation unlocks automatically once the deadline passes (" + fmtUntil(w.Due) + ").\n\n")
		}
		b.WriteString("<gno-form exec=\"EscalateWalk\">\n  <gno-input name=\"owner\" value=\"" + w.Owner.String() + "\" description=\"Walker\" readonly=\"true\" />\n</gno-form>\n\n")
	}
	b.WriteString("---\n\n" + backHome())
	return b.String()
}

func renderBuild() string {
	var b strings.Builder
	b.WriteString(header("Build on Gibbor"))
	b.WriteString("Gibbor is two composable pieces:\n\n")
	b.WriteString("- **`p/…/evidence`** — a pure package: SHA-256 validation, salted location commitments (`CommitLocation` / `VerifyLocation`) and display helpers. Import it in any realm that needs tamper-evident data.\n")
	b.WriteString("- **this realm** — exposes read-only functions any realm or client can call:\n\n")
	b.WriteString("```go\nIsAnchored(hash string) bool\nAnchoredAt(hash string) (height, unix int64, found bool)\nIsGuardianOf(owner, guardian address) bool\nStats() (incidents, open, anchored, people, responses int)\nWalkStats() (total, running, arrived, escalated int)\nVerifyJSON(hash string) string\nIncidentJSON(id string) string\nUserJSON(addr address) string\nInboxJSON(guardian address) string\nWatchJSON(guardian address) string\nWalkJSON(id string) string\nRecentJSON(n int) string\n```\n\n")
	b.WriteString("Ideas: an insurance realm that pays out only on anchored evidence; a newsroom DAO that rewards verified footage; a campus security dashboard reading `InboxJSON` and `WatchJSON`; a bot that calls `EscalateWalk` the second a walk goes overdue.\n\n")
	b.WriteString("Events emitted for indexers: `SOS`, `EvidenceAnchored`, `Notarized`, `GuardianResponded`, `LocationRevealed`, `Safe`, `WalkStarted`, `WalkExtended`, `WalkCompleted`, `WalkEscalated`, `GuardianAdded`, `GuardianRemoved`, `RelayerSet`, `RelayerCleared`.\n\n")
	b.WriteString(backHome())
	return b.String()
}

// ---------------------------------------------------------------------------
// Fragments
// ---------------------------------------------------------------------------

func recentIncidents(n int) []*Incident {
	var out []*Incident
	incidents.ReverseIterate("", "", func(_ string, v any) bool {
		out = append(out, v.(*Incident))
		return len(out) >= n
	})
	return out
}

func incidentTable(list []*Incident) string {
	if len(list) == 0 {
		return "*No incidents yet.*\n"
	}
	var b strings.Builder
	b.WriteString("| # | Status | Person | Raised | Files | Answers |\n|---|---|---|---|---|---|\n")
	for _, inc := range list {
		sid := inc.IDString()
		b.WriteString("| [#" + sid + "](" + link("incident/"+sid) + ") | " + inc.Status.Badge() + " | " + userLink(inc.Owner) + " | " + fmtClock(inc.Created) + " | " + strconv.Itoa(len(inc.Evidence)) + " | " + strconv.Itoa(len(inc.Responders)) + " |\n")
	}
	return b.String()
}

func walkTable(list []*Walk) string {
	if len(list) == 0 {
		return "*No safe walks running.*\n"
	}
	var b strings.Builder
	b.WriteString("| Walk | Status | Person | Check-in due | Note |\n|---|---|---|---|---|\n")
	for _, w := range list {
		due := fmtUntil(w.Due)
		if w.IsOverdue() {
			due = "**" + fmtAgo(w.Due) + "**"
		}
		b.WriteString("| [#" + w.IDString() + "](" + link("walk/"+w.IDString()) + ") | " + w.Badge() + " | " + userLink(w.Owner) + " | " + due + " | " + cell(w.Note) + " |\n")
	}
	return b.String()
}

func walkAlert(w *Walk) string {
	switch w.State() {
	case "overdue":
		return "> [!CAUTION] Missed check-in\n> " + plainName(w.Owner) + " should have checked in " + fmtAgo(w.Due) + ". Guardians can escalate this walk to an SOS.\n\n"
	case WalkArrived:
		return "> [!SUCCESS] Arrived\n> " + plainName(w.Owner) + " checked in " + fmtAgo(w.Ended) + ".\n\n"
	case WalkEscalated:
		return "> [!WARNING] Escalated\n> This walk became SOS #" + strconv.FormatUint(w.Incident, 10) + " when the check-in was missed.\n\n"
	}
	return "> [!INFO] On the way\n> " + plainName(w.Owner) + " is walking. Check-in is due " + fmtUntil(w.Due) + ".\n\n"
}

func extensionsNote(w *Walk) string {
	if w.Extensions == 0 {
		return ""
	}
	return " (extended " + strconv.Itoa(w.Extensions) + "×)"
}

func actorOfWalk(w *Walk, a address) string {
	if a == w.Owner {
		return userLink(a)
	}
	if u, ok := getUser(w.Owner); ok && a == u.Relayer {
		return "relayer of " + userLink(w.Owner)
	}
	return "guardian " + userLink(a)
}

// plainName is a display name without markdown links (safe inside alerts).
func plainName(a address) string {
	if u, ok := getUser(a); ok && u.Alias != "" {
		return sanitize.InlineText(u.Alias)
	}
	return evidence.ShortAddr(a.String())
}

func alertFor(inc *Incident) string {
	switch inc.Status {
	case StatusActive:
		if len(inc.Timeline) > 0 && strings.Contains(inc.Timeline[0].Text, "missed safe-walk check-in") {
			return "> [!CAUTION] SOS active · missed check-in\n> A guardian raised this SOS " + fmtAgo(inc.Created) + " because the person never checked in from a safe walk. No guardian has answered yet.\n\n"
		}
		return "> [!CAUTION] SOS active\n> This person asked for help " + fmtAgo(inc.Created) + ". No guardian has answered yet.\n\n"
	case StatusAcknowledged:
		return "> [!WARNING] Help on the way\n> " + strconv.Itoa(len(inc.Responders)) + " guardian(s) answered. The incident stays open until the person marks themselves safe.\n\n"
	}
	return "> [!SUCCESS] Safe\n> The person closed this incident. Its evidence remains sealed forever.\n\n"
}

func locationCell(inc *Incident) string {
	if inc.LocationCommit == "" {
		return "not shared"
	}
	if !inc.LocationRevealed() {
		return "🔒 sealed · commitment `" + evidence.ShortHash(inc.LocationCommit) + "`"
	}
	osm := "https://www.openstreetmap.org/?mlat=" + url.QueryEscape(inc.RevealedLat) + "&mlon=" + url.QueryEscape(inc.RevealedLon) + "#map=17/" + url.QueryEscape(inc.RevealedLat) + "/" + url.QueryEscape(inc.RevealedLon)
	return "📍 [" + inc.RevealedLat + ", " + inc.RevealedLon + "](" + osm + ") · ✅ matches the seal"
}

func statCard(value, label string) string {
	return "<gno-frame>\n\n**" + value + "**  \n" + label + "\n\n</gno-frame>\n"
}

func entryIcon(kind string) string {
	switch kind {
	case "sos":
		return "🚨"
	case "evidence":
		return "🔏"
	case "ack":
		return "🙋"
	case "location":
		return "📍"
	case "safe":
		return "🟢"
	}
	return "•"
}

func actorName(inc *Incident, a address) string {
	if a == inc.Owner {
		return userLink(a)
	}
	if u, ok := getUser(inc.Owner); ok {
		if a == u.Relayer {
			return "relayer of " + userLink(inc.Owner)
		}
		for _, g := range u.Guardians {
			if g.Addr == a && g.Label != "" {
				return userLink(a) + " (" + sanitize.InlineText(g.Label) + ")"
			}
		}
	}
	return userLink(a)
}

func userLink(a address) string {
	name := evidence.ShortAddr(a.String())
	if u, ok := getUser(a); ok && u.Alias != "" {
		name = sanitize.InlineText(u.Alias)
	}
	return "[" + name + "](" + link("user/"+a.String()) + ")"
}

// cell sanitises user text for a table cell (pipes would split the row).
func cell(s string) string {
	if s == "" {
		return "—"
	}
	return strings.ReplaceAll(sanitize.InlineText(s), "|", "\\|")
}

func header(title string) string {
	return "# " + title + "\n\n"
}

func backHome() string {
	return "[← Gibbor home](" + realmPrefix() + ")\n"
}

func link(subpath string) string {
	return realmPrefix() + ":" + subpath
}

// realmPrefix returns the gnoweb path of this realm ("/r/…/gibbor"),
// derived from txlink so the realm works under any deploy path.
func realmPrefix() string {
	return strings.SplitN(txlink.Call("Render"), "$", 2)[0]
}

func splitQuery(path string) (string, url.Values) {
	i := strings.Index(path, "?")
	if i < 0 {
		return path, url.Values{}
	}
	q, err := url.ParseQuery(path[i+1:])
	if err != nil {
		q = url.Values{}
	}
	return path[:i], q
}

func shortAddr(a address) string {
	return evidence.ShortAddr(a.String())
}

func fmtTime(t time.Time) string {
	return t.UTC().Format("2006-01-02 15:04 UTC")
}

func fmtDate(t time.Time) string {
	return t.UTC().Format("2006-01-02")
}

func fmtClock(t time.Time) string {
	return t.UTC().Format("Jan 02 15:04")
}

func fmtAgo(t time.Time) string {
	return fmtDuration(time.Now().Sub(t)) + " ago"
}

func fmtUntil(t time.Time) string {
	d := t.Sub(time.Now())
	if d <= 0 {
		return "now"
	}
	return "in " + fmtDuration(d)
}

func fmtDuration(d time.Duration) string {
	if d < 0 {
		d = 0
	}
	s := int64(d / time.Second)
	switch {
	case s < 60:
		return strconv.FormatInt(s, 10) + "s"
	case s < 3600:
		return strconv.FormatInt(s/60, 10) + " min"
	case s < 86400:
		return strconv.FormatInt(s/3600, 10) + " h " + strconv.FormatInt((s%3600)/60, 10) + " min"
	}
	return strconv.FormatInt(s/86400, 10) + " days"
}
