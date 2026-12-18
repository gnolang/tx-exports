package readfirst

import (
	"net/url"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nym-readfirst000/review/v0"
)

func bpsOf(amount, bps int64) int64 { return review.BPS(amount, bps) }

// gnotStr formats ugnot as GNOT with up to six decimals.
func gnotStr(ugnot int64) string {
	whole := strconv.FormatInt(ugnot/gnot, 10)
	frac := ugnot % gnot
	if frac == 0 {
		return whole + " GNOT"
	}
	f := strconv.FormatInt(frac+gnot, 10)[1:]
	return whole + "." + strings.TrimRight(f, "0") + " GNOT"
}

func dateStr(t time.Time) string {
	if t.IsZero() {
		return "-"
	}
	return t.UTC().Format("Jan 2, 2006 15:04 UTC")
}

// relTime says how far t is from the current block time: "in 2h 10m",
// "5m ago".
func relTime(t time.Time) string {
	d := t.Sub(time.Now())
	if d > -time.Minute && d < time.Minute {
		return "just now"
	}
	suffix, prefix := "", "in "
	if d < 0 {
		d, suffix, prefix = -d, " ago", ""
	}
	var s string
	switch {
	case d < time.Hour:
		s = strconv.Itoa(int(d/time.Minute)) + "m"
	case d < 48*time.Hour:
		s = strconv.Itoa(int(d/time.Hour)) + "h " + strconv.Itoa(int(d%time.Hour/time.Minute)) + "m"
	default:
		s = strconv.Itoa(int(d/(24*time.Hour))) + " days"
	}
	return prefix + s + suffix
}

// durStr prints a parameter duration in words.
func durStr(d time.Duration) string {
	switch {
	case d == 0:
		return "no delay"
	case d%(24*time.Hour) == 0:
		return plural(int(d/(24*time.Hour)), "day", "days")
	case d%time.Hour == 0:
		return plural(int(d/time.Hour), "hour", "hours")
	default:
		return plural(int(d/time.Minute), "minute", "minutes")
	}
}

func bpsStr(bps int64) string {
	if bps%100 == 0 {
		return strconv.FormatInt(bps/100, 10) + "%"
	}
	return strconv.FormatInt(bps/100, 10) + "." + strconv.FormatInt(bps%100, 10) + "%"
}

// action is a gnoweb transaction link; send attaches ugnot.
func action(fn string, send int64, args ...string) string {
	u := realmPath + "$help&func=" + fn
	if send > 0 {
		u += "&.send=" + strconv.FormatInt(send, 10) + denom
	}
	for i := 0; i+1 < len(args); i += 2 {
		u += "&" + args[i] + "=" + url.QueryEscape(args[i+1])
	}
	return u
}

// idForm is an inline form that calls fn(id) from the page.
func idForm(fn string, id uint64, label string) string {
	return "<gno-form exec=\"" + fn + "\">\n  <gno-input name=\"id\" type=\"number\" value=\"" +
		strconv.FormatUint(id, 10) + "\" readonly=\"true\" description=\"" + label + "\" />\n</gno-form>\n\n"
}

func button(href, label, variant string) string {
	v := ""
	if variant != "" {
		v = " variant=\"" + variant + "\""
	}
	return "<gno-button href=\"" + href + "\" label=\"" + label + "\"" + v + " />\n"
}

func page(p string) string { return realmPath + ":" + p }

func ids(id uint64) string { return strconv.FormatUint(id, 10) }

func plural(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return strconv.Itoa(n) + " " + many
}

func pathPage(path string) string {
	return "[" + sanitize.InlineText(path) + "](" + page("path/"+path) + ")"
}

func handle(a address) string {
	if r := getReviewer(a); r != nil {
		return "@" + r.Handle
	}
	return a.String()[:10] + "…"
}

func reviewerLink(a address) string {
	return "[" + handle(a) + "](" + page("reviewer/"+a.String()) + ")"
}

func reviewerLinks(list []address) string {
	var out []string
	for _, a := range list {
		out = append(out, reviewerLink(a))
	}
	if len(out) == 0 {
		return "-"
	}
	return strings.Join(out, ", ")
}

func short(h string) string {
	if len(h) < 12 {
		return h
	}
	return "`" + h[:12] + "`"
}

func nav(b *strings.Builder) {
	b.WriteString("[Readfirst](" + realmPath + ") · [Trusted list](" + page("list") + ") · [How it works](" + page("how") + ")\n\n")
}

// Render serves the Readfirst pages.
func Render(path string) string {
	path, rawQuery, _ := strings.Cut(path, "?")
	route, arg, _ := strings.Cut(path, "/")
	switch route {
	case "":
		return renderHome()
	case "check":
		q, _ := url.ParseQuery(rawQuery)
		return renderPath(strings.TrimSpace(q.Get("pkgpath")))
	case "list":
		return renderList()
	case "how":
		return renderHow()
	case "path":
		return renderPath(arg)
	case "request":
		return renderRequest(arg)
	case "challenge":
		return renderChallenge(arg)
	case "reviewer":
		return renderReviewer(arg)
	}
	return "# Not found\n\n[Back to Readfirst](" + realmPath + ")\n"
}

// --- home ---------------------------------------------------------------

func renderHome() string {
	p := Network()
	var b strings.Builder
	b.WriteString("# Readfirst\n\n")
	b.WriteString("**Know what a realm does before you send it coins.**\n\n")
	b.WriteString("gnoweb marks every community package *\"Read the code before you interact or send coins.\"* ")
	b.WriteString("Readfirst pays staked Gno developers to read it for you. They publish what they find, and the packages they clear lose the warning.\n\n")

	cleared, inReview := 0, 0
	records.Iterate("", "", func(_ string, v any) bool {
		switch v.(*Record).Status {
		case StatusCleared:
			cleared++
		case StatusRequested, StatusInReview:
			inReview++
		}
		return false
	})
	b.WriteString(plural(cleared, "package cleared", "packages cleared") + " · " + plural(inReview, "review in progress", "reviews in progress") +
		" · " + plural(reviewers.Size(), "staked reviewer", "staked reviewers") + " · " + gnotStr(totalPaid) + " paid to reviewers\n\n")

	b.WriteString("## Check a package\n\n")
	b.WriteString("<gno-form path=\"check\">\n  <gno-input name=\"pkgpath\" placeholder=\"gno.land/r/namespace/realm\" description=\"Package path\" />\n</gno-form>\n\n")

	b.WriteString("## Cleared\n\n")
	n := 0
	records.Iterate("", "", func(path string, v any) bool {
		r := v.(*Record)
		if r.Status != StatusCleared {
			return false
		}
		if n == 0 {
			b.WriteString("| Package | Cleared | Read by |\n|---|---|---|\n")
		}
		n++
		b.WriteString("| " + pathPage(path) + " | " + relTime(r.ClearedAt) + " | " + reviewerLinks(r.Clearers) + " |\n")
		return false
	})
	if n == 0 {
		b.WriteString("No package cleared yet.\n")
	}

	b.WriteString("\n## In review\n\n")
	n = 0
	requests.ReverseIterate("", "", func(_ string, v any) bool {
		req := v.(*Request)
		if req.Closed {
			return false
		}
		if n == 0 {
			b.WriteString("| Package | Fee | Stage | |\n|---|---|---|---|\n")
		}
		n++
		b.WriteString("| " + sanitize.TableCell(req.Path) + " | " + gnotStr(req.Funds) + " | " + stageLine(req) +
			" | [Open](" + page("request/"+ids(req.ID)) + ") |\n")
		return n >= 20
	})
	if n == 0 {
		b.WriteString("No review in progress.\n")
	}
	if challenges.Size() > 0 {
		b.WriteString("\n## Challenges\n\n| Package | Bond | Stage | |\n|---|---|---|---|\n")
		challenges.ReverseIterate("", "", func(_ string, v any) bool {
			c := v.(*Challenge)
			b.WriteString("| " + sanitize.TableCell(c.Path) + " | " + gnotStr(c.Bond) + " | " + challengeStage(c) +
				" | [Open](" + page("challenge/"+ids(c.ID)) + ") |\n")
			return false
		})
	}

	b.WriteString("\n## Take part\n\n<gno-columns>\n")
	b.WriteString("### Ask for a review\n\nFund a review of any package from " + gnotStr(p.MinFee) + ". Three reviewers answer a 16-point checklist, item by item.\n\n")
	b.WriteString(button(action("RequestReview", p.MinFee, "pkgpath", "gno.land/r/", "note", ""), "Request a review", ""))
	b.WriteString("\n<gno-columns-sep>\n\n")
	b.WriteString("### Review and earn\n\nStake " + gnotStr(p.MinStake) + ", get drawn, read the code, share the fee with the reviewers who agree with you.\n\n")
	b.WriteString(button(action("Register", p.MinStake), "Become a reviewer", "outline"))
	b.WriteString("\n<gno-columns-sep>\n\n")
	b.WriteString("### Catch a bad clearance\n\nChallenge with a " + gnotStr(p.ChallengeBond) + " bond. If the jury agrees, you take " +
		"70% of what the clearers lose.\n\n")
	b.WriteString(button(page("list"), "See the trusted list", "outline"))
	b.WriteString("</gno-columns>\n\n")

	if reviewers.Size() > 0 {
		b.WriteString("## Reviewers\n\n| Reviewer | Stake | Reviews | Agreed | Earned |\n|---|---|---|---|---|\n")
		reviewers.Iterate("", "", func(_ string, v any) bool {
			r := v.(*Reviewer)
			b.WriteString("| " + reviewerLink(r.Addr) + " | " + gnotStr(r.Stake) + " | " + strconv.Itoa(r.Seated) + " | " +
				strconv.Itoa(r.Agreed) + " | " + gnotStr(r.Earned) + " |\n")
			return false
		})
		b.WriteString("\n")
	}

	if len(activity) > 0 {
		b.WriteString("## Latest\n\n")
		for i := len(activity) - 1; i >= 0 && i >= len(activity)-8; i-- {
			b.WriteString("- " + sanitize.InlineText(activity[i]) + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("---\n\n[How it works](" + page("how") + ") · [Trusted list](" + page("list") + ") · ")
	b.WriteString("No admin key: the rules are fixed in the code.\n")
	return b.String()
}

// --- package status -----------------------------------------------------

func renderPath(path string) string {
	var b strings.Builder
	if review.ValidatePkgPath(path) != nil {
		b.WriteString("# Check a package\n\n")
		nav(&b)
		b.WriteString("> [!WARNING] Not a package path\n> Use the full path, such as `gno.land/r/namespace/realm`.\n\n")
		b.WriteString("<gno-form path=\"check\">\n  <gno-input name=\"pkgpath\" placeholder=\"gno.land/r/namespace/realm\" description=\"Package path\" />\n</gno-form>\n")
		return b.String()
	}
	p := Network()
	rec := getRecord(path)
	b.WriteString("# " + sanitize.InlineText(strings.TrimPrefix(path, "gno.land")) + "\n\n")
	nav(&b)
	status := StatusNone
	if rec != nil {
		status = rec.Status
	}
	switch status {
	case StatusNone:
		b.WriteString("> [!NOTE] Not reviewed yet\n> Nobody has reviewed this package. Fund a review and three staked reviewers will read it against the checklist.\n\n")
		b.WriteString(button(action("RequestReview", p.MinFee, "pkgpath", path, "note", ""), "Request a review", ""))
	case StatusRequested, StatusInReview:
		req := getRequest(rec.RequestID)
		b.WriteString("> [!NOTE] In review\n> " + stageLine(req) + ". [Follow the review](" + page("request/"+ids(req.ID)) + ").\n\n")
	case StatusCleared:
		b.WriteString("> [!SUCCESS] Cleared\n> Read by " + reviewerLinks(rec.Clearers) + ", " + dateStr(rec.ClearedAt) + ". ")
		b.WriteString("Their stake answers for this clearance until " + dateStr(rec.LiableUntil) + ".\n\n")
		b.WriteString("Each reviewer who cleared it passed every applicable check of the " + strconv.Itoa(review.NumChecks) +
			"-point checklist. Code hash `" + rec.CodeHash + "`; check it against the chain with `readfirst verify " + path + "`.\n\n")
		b.WriteString(button(page("request/"+ids(rec.RequestID)), "Read the review", "outline"))
		b.WriteString(button(action("OpenChallenge", p.ChallengeBond, "pkgpath", path, "claim", ""), "Challenge this clearance", "caution outline"))
	case StatusConcerns:
		b.WriteString("> [!WARNING] Concerns\n> The reviewers found problems. Read them before you send this realm coins.\n\n")
		if failed := failedChecks(getRequest(rec.RequestID)); len(failed) > 0 {
			b.WriteString("**Failed checks**\n\n")
			for _, i := range failed {
				b.WriteString("- " + strconv.Itoa(i+1) + ". " + review.Checks[i].Title + "\n")
			}
			b.WriteString("\n")
		}
		b.WriteString(button(page("request/"+ids(rec.RequestID)), "Read the review", "outline"))
		b.WriteString(button(action("RequestReview", p.MinFee, "pkgpath", path, "note", ""), "Request a new review", "outline"))
	case StatusInvalid:
		b.WriteString("> [!WARNING] Not reviewable\n> The reviewers could not review this path: it is missing, private, or not live.\n\n")
		b.WriteString(button(page("request/"+ids(rec.RequestID)), "Read the review", "outline"))
	case StatusChallenged:
		b.WriteString("> [!CAUTION] Under challenge\n> Out of the trusted list until a jury decides. [Follow the challenge](" + page("challenge/"+ids(rec.ChallengeID)) + ").\n\n")
	case StatusRevoked:
		b.WriteString("> [!CAUTION] Revoked\n> A jury upheld a challenge against this clearance. [Read the challenge](" + page("challenge/"+ids(rec.ChallengeID)) + ").\n\n")
		b.WriteString(button(action("RequestReview", p.MinFee, "pkgpath", path, "note", ""), "Request a new review", "outline"))
	}
	b.WriteString("\n[Open the package](" + strings.TrimPrefix(path, "gno.land") + ")\n")
	return b.String()
}

// failedChecks lists the checks the deciding reviewers failed.
func failedChecks(req *Request) []int {
	if req == nil || req.Round == nil {
		return nil
	}
	seen := map[int]bool{}
	var out []int
	for _, s := range req.Round.Seats {
		if !s.Revealed || s.Verdict != req.Outcome {
			continue
		}
		for i := 0; i < len(s.Checklist); i++ {
			if s.Checklist[i] == review.Fail && !seen[i] {
				seen[i] = true
				out = append(out, i)
			}
		}
	}
	return out
}

// --- reviews ------------------------------------------------------------

func roundCounts(r *round) (committed, revealed int) {
	for _, s := range r.Seats {
		if s.Commit != "" {
			committed++
		}
		if s.Revealed {
			revealed++
		}
	}
	return
}

// stageLine sums up where a request stands, in a few words.
func stageLine(req *Request) string {
	p := Network()
	switch {
	case req.Closed && req.Round == nil:
		return "Cancelled"
	case req.Closed && req.Outcome == review.NoVerdict:
		return "Closed without a decision"
	case req.Closed && req.Outcome == review.Clear:
		return "Cleared"
	case req.Closed:
		return "Decided: " + req.Outcome.String()
	case req.Round == nil && req.Funds < p.MinFee:
		return "Funding, " + gnotStr(req.Funds) + " of " + gnotStr(p.MinFee)
	case req.Round == nil:
		return "Waiting for the draw"
	}
	c, r := roundCounts(req.Round)
	switch req.Round.phase() {
	case "commit":
		return "Sealing verdicts, " + strconv.Itoa(c) + " of " + strconv.Itoa(len(req.Round.Seats))
	case "reveal":
		return "Revealing verdicts, " + strconv.Itoa(r) + " of " + strconv.Itoa(c)
	}
	return "Ready to finalize"
}

func requestStage(req *Request) string { return stageLine(req) }

func renderRequest(arg string) string {
	id, err := strconv.ParseUint(arg, 10, 64)
	v := requests.Get(pad(id))
	if err != nil || v == nil {
		return "# Unknown review\n\n[Back](" + realmPath + ")\n"
	}
	req := v.(*Request)
	p := Network()
	var b strings.Builder
	b.WriteString("# Review " + arg + "\n\n")
	nav(&b)
	b.WriteString("### " + pathPage(req.Path) + "\n\n")
	b.WriteString("Requested " + dateStr(req.CreatedAt) + " · fee " + gnotStr(req.Funds) + " from " + plural(len(req.Funders), "funder", "funders") + "\n\n")
	if req.Note != "" {
		b.WriteString(sanitize.Blockquote(req.Note) + "\n\n")
	}

	// Timeline.
	b.WriteString("| Step | Status |\n|---|---|\n")
	b.WriteString("| Funded | " + fundedStep(req, p) + " |\n")
	if req.Round == nil {
		b.WriteString("| Reviewers drawn | " + pending(req.Closed) + " |\n| Verdicts sealed | - |\n| Verdicts revealed | - |\n")
	} else {
		r := req.Round
		c, rv := roundCounts(r)
		b.WriteString("| Reviewers drawn | " + reviewerLinks(addrs(r)) + ", " + relTime(r.DrawnAt) + " |\n")
		b.WriteString("| Verdicts sealed | " + strconv.Itoa(c) + " of " + strconv.Itoa(len(r.Seats)) + windowNote(r.commitOpen(), r.CommitDeadline) + " |\n")
		b.WriteString("| Verdicts revealed | " + strconv.Itoa(rv) + " of " + strconv.Itoa(c) + windowNote(!r.commitOpen() && !r.done(), r.revealDeadline()) + " |\n")
	}
	b.WriteString("| Decision | " + decisionStep(req) + " |\n\n")

	// What happens next.
	if !req.Closed {
		b.WriteString("## Next step\n\n")
		switch {
		case req.Round == nil && req.Funds < p.MinFee:
			b.WriteString("This review needs " + gnotStr(p.MinFee-req.Funds) + " more before the draw. Anyone can add to the fee.\n\n")
			b.WriteString(button(action("Fund", p.MinFee-req.Funds, "id", arg), "Add to the fee", ""))
		case req.Round == nil && time.Now().Before(req.CreatedAt.Add(p.DrawDelay)):
			b.WriteString("The draw opens " + relTime(req.CreatedAt.Add(p.DrawDelay)) + ". Anyone can trigger it then.\n\n")
		case req.Round == nil:
			b.WriteString("Anyone can draw the three reviewers now.\n\n")
			b.WriteString(idForm("Draw", req.ID, "Review number"))
			b.WriteString(button(action("Fund", p.MinFee, "id", arg), "Add to the fee", "outline"))
		case req.Round.commitOpen():
			b.WriteString("The drawn reviewers read the code and seal their verdicts, " + relTime(req.Round.CommitDeadline) + " at most. ")
			b.WriteString("A reviewer seals with the readfirst CLI, which keeps the secret salt on their machine:\n\n")
			b.WriteString("```sh\nreadfirst commit -id " + arg + " -pkg " + req.Path + " -reviewer <your g1 address> \\\n  -verdict clear -checklist yyyyyyyyyyyyyyyy -note \"...\" -key <key> -exec\n```\n\n")
		case !req.Round.done():
			b.WriteString("The reviewers reveal what they sealed, " + relTime(req.Round.revealDeadline()) + " at most.\n\n")
			b.WriteString("```sh\nreadfirst reveal -id " + arg + " -reviewer <your g1 address> -key <key> -exec\n```\n\n")
		default:
			b.WriteString("Every verdict is in. Anyone can finalize: the fee goes to the reviewers who formed the decision.\n\n")
			b.WriteString(idForm("FinalizeReview", req.ID, "Review number"))
		}
		if req.Round == nil {
			b.WriteString("\nUntil the draw, the requester can cancel and every funder gets their GNOT back.\n\n")
			b.WriteString(button(action("CancelRequest", 0, "id", arg), "Cancel this review", "caution outline"))
		}
	}

	if req.Round != nil {
		renderVerdicts(&b, req.Round)
	}
	return b.String()
}

func fundedStep(req *Request, p Params) string {
	if req.Funds >= p.MinFee {
		return gnotStr(req.Funds)
	}
	return gnotStr(req.Funds) + " of " + gnotStr(p.MinFee)
}

func pending(closed bool) string {
	if closed {
		return "-"
	}
	return "waiting"
}

func windowNote(open bool, until time.Time) string {
	if !open {
		return ""
	}
	return ", closes " + relTime(until)
}

func decisionStep(req *Request) string {
	if !req.Closed {
		return "-"
	}
	return "**" + stageLine(req) + "**, " + dateStr(req.ClosedAt)
}

func addrs(r *round) []address {
	out := make([]address, len(r.Seats))
	for i, s := range r.Seats {
		out[i] = s.Addr
	}
	return out
}

// renderVerdicts shows each seat, then the checklist side by side, then
// the notes. Sealed verdicts stay hidden until revealed.
func renderVerdicts(b *strings.Builder, r *round) {
	b.WriteString("## Verdicts\n\n| Reviewer | Verdict | Code hash |\n|---|---|---|\n")
	var revealed []*seat
	for _, s := range r.Seats {
		verdict, hash := "not sealed", "-"
		switch {
		case s.Revealed:
			verdict, hash = "**"+s.Verdict.String()+"**", short(s.CodeHash)
			revealed = append(revealed, s)
		case s.Commit != "":
			verdict = "sealed"
		}
		b.WriteString("| " + reviewerLink(s.Addr) + " | " + verdict + " | " + hash + " |\n")
	}
	if len(revealed) == 0 || revealed[0].Checklist == "" {
		renderNotes(b, revealed)
		return
	}
	b.WriteString("\n## Checklist\n\n| Check |")
	for _, s := range revealed {
		b.WriteString(" " + handle(s.Addr) + " |")
	}
	b.WriteString("\n|---|" + strings.Repeat("---|", len(revealed)) + "\n")
	for i, c := range review.Checks {
		b.WriteString("| " + strconv.Itoa(i+1) + ". " + c.Title + " |")
		for _, s := range revealed {
			mark := "n/a"
			if i < len(s.Checklist) {
				switch s.Checklist[i] {
				case review.Pass:
					mark = "pass"
				case review.Fail:
					mark = "**fail**"
				}
			}
			b.WriteString(" " + mark + " |")
		}
		b.WriteString("\n")
	}
	renderNotes(b, revealed)
}

func renderNotes(b *strings.Builder, revealed []*seat) {
	wrote := false
	for _, s := range revealed {
		if s.Note == "" {
			continue
		}
		if !wrote {
			b.WriteString("\n## Notes\n")
			wrote = true
		}
		b.WriteString("\n**" + reviewerLink(s.Addr) + "**\n\n" + sanitize.Blockquote(s.Note) + "\n")
	}
}

// --- challenges ---------------------------------------------------------

func challengeStage(c *Challenge) string {
	switch {
	case c.Closed && c.Outcome == review.Uphold:
		return "Upheld"
	case c.Closed && c.Outcome == review.Dismiss:
		return "Dismissed"
	case c.Closed:
		return "Closed without a decision"
	case c.Round == nil:
		return "Waiting for the jury draw"
	}
	n, r := roundCounts(c.Round)
	switch c.Round.phase() {
	case "commit":
		return "Jury sealing votes, " + strconv.Itoa(n) + " of " + strconv.Itoa(len(c.Round.Seats))
	case "reveal":
		return "Jury revealing votes, " + strconv.Itoa(r) + " of " + strconv.Itoa(n)
	}
	return "Ready to finalize"
}

func renderChallenge(arg string) string {
	id, err := strconv.ParseUint(arg, 10, 64)
	v := challenges.Get(pad(id))
	if err != nil || v == nil {
		return "# Unknown challenge\n\n[Back](" + realmPath + ")\n"
	}
	c := v.(*Challenge)
	p := Network()
	var b strings.Builder
	b.WriteString("# Challenge " + arg + "\n\n")
	nav(&b)
	b.WriteString("### " + pathPage(c.Path) + "\n\n")
	b.WriteString("Opened " + dateStr(c.CreatedAt) + " with a " + gnotStr(c.Bond) + " bond, against the clearance by " + reviewerLinks(c.Clearers) + ".\n\n")
	b.WriteString("**The claim**\n\n" + sanitize.Blockquote(c.Claim) + "\n\n")
	if c.Liable {
		b.WriteString("The clearance was still within its liability period: if the jury upholds the claim, each clearer loses " + bpsStr(p.SlashBps) + " of their stake.\n\n")
	} else {
		b.WriteString("The clearance was past its liability period: an upheld claim revokes it without slashing.\n\n")
	}
	b.WriteString("| Step | Status |\n|---|---|\n")
	b.WriteString("| Stage | " + challengeStage(c) + " |\n")
	if c.Closed {
		b.WriteString("| Closed | " + dateStr(c.ClosedAt) + " |\n")
	}
	if c.Slashed > 0 {
		b.WriteString("| Slashed | " + gnotStr(c.Slashed) + " |\n")
	}
	b.WriteString("\n")
	if !c.Closed {
		b.WriteString("## Next step\n\n")
		switch {
		case c.Round == nil:
			b.WriteString("Anyone can draw the jury: three reviewers who neither cleared the package nor opened the challenge.\n\n")
			b.WriteString(idForm("DrawJury", c.ID, "Challenge number"))
		case c.Round.commitOpen():
			b.WriteString("The jurors seal their votes, " + relTime(c.Round.CommitDeadline) + " at most:\n\n")
			b.WriteString("```sh\nreadfirst commit -jury -id " + arg + " -reviewer <your g1 address> -verdict uphold -key <key> -exec\n```\n\n")
		case !c.Round.done():
			b.WriteString("The jurors reveal their votes, " + relTime(c.Round.revealDeadline()) + " at most:\n\n")
			b.WriteString("```sh\nreadfirst reveal -jury -id " + arg + " -reviewer <your g1 address> -key <key> -exec\n```\n\n")
		default:
			b.WriteString("Every vote is in. Anyone can finalize.\n\n")
			b.WriteString(idForm("FinalizeChallenge", c.ID, "Challenge number"))
		}
	}
	if c.Round != nil {
		renderVerdicts(&b, c.Round)
	}
	return b.String()
}

// --- reviewers ----------------------------------------------------------

func renderReviewer(arg string) string {
	r := getReviewer(address(arg))
	if r == nil {
		return "# Unknown reviewer\n\n[Back](" + realmPath + ")\n"
	}
	p := Network()
	var b strings.Builder
	b.WriteString("# @" + r.Handle + "\n\n")
	nav(&b)
	b.WriteString("`" + r.Addr.String() + "`")
	if r.Link != "" {
		b.WriteString(" · [" + sanitize.InlineText(r.Link) + "](" + sanitize.URL(r.Link) + ")")
	}
	b.WriteString(" · joined " + dateStr(r.Joined) + "\n\n")
	b.WriteString("| Record | |\n|---|---|\n")
	b.WriteString("| Staked | " + gnotStr(r.Stake) + " |\n")
	b.WriteString("| Verdicts that formed the decision | " + strconv.Itoa(r.Agreed) + " of " + strconv.Itoa(r.Seated) + " |\n")
	b.WriteString("| Earned | " + gnotStr(r.Earned) + " |\n")
	b.WriteString("| Open seats | " + strconv.Itoa(r.ActiveSeats) + " |\n")
	b.WriteString("| Missed seats | " + strconv.Itoa(r.Missed) + " |\n")
	b.WriteString("| Clearances revoked | " + strconv.Itoa(r.Slashes) + " |\n")
	b.WriteString("| Lost to slashing | " + gnotStr(r.SlashedAmt) + " |\n")
	if r.Unbonding > 0 {
		b.WriteString("| Unbonding | " + gnotStr(r.Unbonding) + ", free " + relTime(r.UnbondAt) + " |\n")
	}
	b.WriteString("| Ready to claim | " + gnotStr(Claimable(r.Addr)) + " |\n\n")
	if r.Stake < p.MinStake {
		b.WriteString("> [!WARNING] Below the minimum stake\n> This reviewer is not drawn until the stake is back to " + gnotStr(p.MinStake) + ".\n\n")
	}
	b.WriteString("## Manage your stake\n\nOnly this reviewer's own key can use these.\n\n")
	b.WriteString(button(action("Claim", 0), "Claim earnings", ""))
	b.WriteString(button(action("AddStake", p.MinStake), "Add stake", "outline"))
	b.WriteString(button(action("Withdraw", 0), "Withdraw unbonded stake", "outline"))
	b.WriteString("\nUnbonding takes " + durStr(p.UnbondPeriod) + ", and the stake stays at risk meanwhile.\n\n")
	b.WriteString("<gno-form exec=\"Unbond\">\n  <gno-input name=\"amount\" type=\"number\" placeholder=\"ugnot\" description=\"Amount to unbond, in ugnot\" />\n</gno-form>\n")
	return b.String()
}

// --- trusted list and rules ---------------------------------------------

func renderList() string {
	var b strings.Builder
	b.WriteString("# Trusted list\n\n")
	nav(&b)
	b.WriteString("Every package Readfirst reviewers have cleared, in the entry format of gnoweb's `-trusted-paths` flag. ")
	b.WriteString("A package under challenge leaves the list until its jury decides.\n\n")
	list := TrustedPaths()
	if list == "" {
		b.WriteString("> [!NOTE] Empty for now\n> The first cleared package will appear here.\n")
		return b.String()
	}
	b.WriteString("```\n" + strings.ReplaceAll(list, ",", "\n") + "\n```\n\n")
	b.WriteString("## Use it\n\nRun a gnoweb that trusts these packages on top of its own defaults:\n\n")
	b.WriteString("```sh\ngnoweb -remote https://rpc.gno.land:443 -chainid gnoland-1 \\\n  -trusted-paths \"$(readfirst list -defaults)\"\n```\n\n")
	b.WriteString("Or check a package from your own realm:\n\n")
	b.WriteString("```go\nimport \"gno.land" + realmPath + "\"\n\nif readfirst.IsCleared(\"gno.land/r/namespace/realm\") { ... }\n```\n")
	return b.String()
}

func renderHow() string {
	p := Network()
	var b strings.Builder
	b.WriteString("# How Readfirst works\n\n")
	nav(&b)
	b.WriteString("1. **Request.** Anyone funds a review of a package path with at least " + gnotStr(p.MinFee) + ". Others can add to the fee.\n")
	b.WriteString("2. **Draw.** After " + durStr(p.DrawDelay) + ", anyone triggers the draw: " + strconv.Itoa(p.Seats) + " reviewers picked at random among those with at least " + gnotStr(p.MinStake) + " staked. Requesters, funders and the owner of a `g1` namespace are never drawn for their own package.\n")
	b.WriteString("3. **Seal.** Each reviewer reads the code, answers the checklist below and commits a hash of the verdict within " + durStr(p.CommitWindow) + ", so no one can copy another seat.\n")
	b.WriteString("4. **Reveal.** Each reviewer then reveals verdict, code hash, checklist and notes within " + durStr(p.RevealWindow) + ".\n")
	b.WriteString("5. **Decide.** " + strconv.Itoa(p.Quorum) + " matching reveals decide. The agreeing reviewers share the fee, less " + bpsStr(p.ProtocolBps) + " for the protocol. A seat that stays silent loses " + bpsStr(p.MissBps) + " of its stake.\n")
	b.WriteString("6. **Challenge.** Anyone can dispute a clearance with a " + gnotStr(p.ChallengeBond) + " bond. The package leaves the trusted list while a jury of other reviewers votes the same way. If the jury upholds the challenge within " + durStr(p.Liability) + " of the clearance, each clearer loses " + bpsStr(p.SlashBps) + " of their stake, 70% of it to the challenger.\n\n")

	b.WriteString("## The checklist\n\n")
	b.WriteString("Items 2 to 14 are the review checklist of the gno repository, `docs/resources/gno-ai-contract-review.md`, in order. A clear verdict fails none of them.\n\n")
	b.WriteString("| Check | Source |\n|---|---|\n")
	for i, c := range review.Checks {
		b.WriteString("| " + strconv.Itoa(i+1) + ". " + c.Title + " | " + c.Source + " |\n")
	}
	b.WriteString("\n## The code hash\n\n")
	b.WriteString("Reviewers agree on the exact code they read. The code hash is the chain's own package content hash, ")
	b.WriteString("`PackageContentHash` in gno.land's VM keeper: the hash a package approver signs in `MsgEnablePackage` before a package goes live. ")
	b.WriteString("`readfirst hash <pkgpath>` computes it from the deployed files, and `readfirst verify <pkgpath>` checks a clearance against the chain.\n\n")
	b.WriteString("A non-private package cannot change once deployed, so a clearance holds for as long as the path exists. Check 1 keeps private packages, which can be re-uploaded, out of the list.\n\n")

	b.WriteString("## Parameters\n\nFixed in the code for this network. There is no admin key.\n\n| Parameter | Value |\n|---|---|\n")
	rows := [][2]string{
		{"Minimum stake", gnotStr(p.MinStake)}, {"Minimum fee", gnotStr(p.MinFee)}, {"Challenge bond", gnotStr(p.ChallengeBond)},
		{"Seats and quorum", strconv.Itoa(p.Seats) + " seats, " + strconv.Itoa(p.Quorum) + " to decide"}, {"Open seats per reviewer", strconv.Itoa(p.MaxActiveSeats)},
		{"Draw delay", durStr(p.DrawDelay)}, {"Commit window", durStr(p.CommitWindow)}, {"Reveal window", durStr(p.RevealWindow)},
		{"Liability", durStr(p.Liability)}, {"Unbonding", durStr(p.UnbondPeriod)},
		{"Protocol share", bpsStr(p.ProtocolBps)}, {"Jury fee", bpsStr(p.JuryFeeBps) + " of the bond"},
		{"Missed seat", bpsStr(p.MissBps) + " of stake"}, {"Revoked clearance", bpsStr(p.SlashBps) + " of stake"},
	}
	for _, r := range rows {
		b.WriteString("| " + r[0] + " | " + r[1] + " |\n")
	}
	return b.String()
}
