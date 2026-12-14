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

func timeStr(t time.Time) string {
	if t.IsZero() {
		return "-"
	}
	return t.UTC().Format("2006-01-02 15:04 UTC")
}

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

func page(p string) string { return realmPath + ":" + p }

func pkgLink(path string) string {
	return "[" + sanitize.InlineText(path) + "](" + strings.TrimPrefix(path, "gno.land") + ")"
}

func reviewerLink(a address) string {
	label := a.String()[:10] + "…"
	if r := getReviewer(a); r != nil {
		label = "@" + r.Handle
	}
	return "[" + label + "](" + page("reviewer/"+a.String()) + ")"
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

// Render serves the Readfirst pages.
func Render(path string) string {
	route, arg, _ := strings.Cut(path, "/")
	switch route {
	case "":
		return renderHome()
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

func header(b *strings.Builder) {
	b.WriteString("[Readfirst](" + realmPath + ") · [Trusted list](" + page("list") + ") · [How it works](" + page("how") + ")\n\n")
}

func renderHome() string {
	p := Network()
	var b strings.Builder
	b.WriteString("# Readfirst\n\n")
	b.WriteString("gnoweb shows **\"Community realm. Read the code before you interact or send coins.\"** on every package outside its trusted list. ")
	b.WriteString("Readfirst pays staked Gno developers to read that code, publishes what they find, and lifts the notice for the packages they clear.\n\n")

	cleared, open, inReview := 0, 0, 0
	records.Iterate("", "", func(_ string, v any) bool {
		switch v.(*Record).Status {
		case StatusCleared:
			cleared++
		case StatusRequested:
			open++
		case StatusInReview:
			inReview++
		}
		return false
	})
	b.WriteString("<gno-columns>\n")
	b.WriteString("### " + strconv.Itoa(cleared) + "\npackages cleared\n\n<gno-columns-sep>\n\n")
	b.WriteString("### " + strconv.Itoa(open+inReview) + "\nreviews open\n\n<gno-columns-sep>\n\n")
	b.WriteString("### " + strconv.Itoa(reviewers.Size()) + "\nstaked reviewers\n\n<gno-columns-sep>\n\n")
	b.WriteString("### " + gnotStr(totalPaid) + "\npaid to reviewers\n")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("<gno-button href=\"" + action("RequestReview", p.MinFee, "pkgpath", "gno.land/r/", "note", "") + "\" label=\"Request a review\" />\n")
	b.WriteString("<gno-button href=\"" + action("Register", p.MinStake) + "\" label=\"Become a reviewer\" variant=\"outline\" />\n")
	b.WriteString("<gno-button href=\"" + page("list") + "\" label=\"Trusted list\" variant=\"outline\" />\n")
	b.WriteString("<gno-button href=\"" + page("how") + "\" label=\"How it works\" variant=\"outline\" />\n\n")

	b.WriteString("## Cleared packages\n\n")
	n := 0
	records.Iterate("", "", func(path string, v any) bool {
		r := v.(*Record)
		if r.Status != StatusCleared && r.Status != StatusChallenged {
			return false
		}
		if n == 0 {
			b.WriteString("| Package | Status | Code hash | Cleared | Reviewers |\n|---|---|---|---|---|\n")
		}
		n++
		b.WriteString("| [" + sanitize.TableCell(path) + "](" + page("path/"+path) + ") | " + r.Status.String() + " | " + short(r.CodeHash) + " | " + timeStr(r.ClearedAt) + " | " + reviewerLinks(r.Clearers) + " |\n")
		return false
	})
	if n == 0 {
		b.WriteString("None yet.\n")
	}

	b.WriteString("\n## Reviews\n\n")
	n = 0
	requests.ReverseIterate("", "", func(_ string, v any) bool {
		req := v.(*Request)
		if n == 0 {
			b.WriteString("| # | Package | Fee | Stage | Deadline |\n|---|---|---|---|---|\n")
		}
		n++
		b.WriteString("| [" + strconv.FormatUint(req.ID, 10) + "](" + page("request/"+strconv.FormatUint(req.ID, 10)) + ") | " + sanitize.TableCell(req.Path) + " | " + gnotStr(req.Funds) + " | " + requestStage(req) + " | " + requestDeadline(req) + " |\n")
		return n >= 20
	})
	if n == 0 {
		b.WriteString("No review requested yet.\n")
	}

	if challenges.Size() > 0 {
		b.WriteString("\n## Challenges\n\n| # | Package | Bond | Stage |\n|---|---|---|---|\n")
		challenges.ReverseIterate("", "", func(_ string, v any) bool {
			c := v.(*Challenge)
			b.WriteString("| [" + strconv.FormatUint(c.ID, 10) + "](" + page("challenge/"+strconv.FormatUint(c.ID, 10)) + ") | " + sanitize.TableCell(c.Path) + " | " + gnotStr(c.Bond) + " | " + challengeStage(c) + " |\n")
			return false
		})
	}

	b.WriteString("\n## Reviewers\n\n")
	if reviewers.Size() == 0 {
		b.WriteString("No reviewer yet. [Stake " + gnotStr(p.MinStake) + " and join](" + action("Register", p.MinStake) + ").\n")
	} else {
		b.WriteString("| Reviewer | Stake | Seats | Agreed | Missed | Earned |\n|---|---|---|---|---|---|\n")
		reviewers.Iterate("", "", func(_ string, v any) bool {
			r := v.(*Reviewer)
			b.WriteString("| " + reviewerLink(r.Addr) + " | " + gnotStr(r.Stake) + " | " + strconv.Itoa(r.Seated) + " | " + strconv.Itoa(r.Agreed) + " | " + strconv.Itoa(r.Missed) + " | " + gnotStr(r.Earned) + " |\n")
			return false
		})
	}

	if len(activity) > 0 {
		b.WriteString("\n## Latest activity\n\n")
		for i := len(activity) - 1; i >= 0 && i >= len(activity)-10; i-- {
			b.WriteString("- " + sanitize.InlineText(activity[i]) + "\n")
		}
	}
	b.WriteString("\n---\n\nNo admin key: parameters are fixed per network ([see them](" + page("how") + "#parameters)). Protocol share goes to " + treasury.String() + ".\n")
	return b.String()
}

func requestStage(req *Request) string {
	switch {
	case req.Closed && req.Outcome == review.NoVerdict && req.Round == nil:
		return "cancelled"
	case req.Closed && req.Outcome == review.NoVerdict:
		return "no decision"
	case req.Closed && req.Outcome == review.Clear:
		return "cleared"
	case req.Closed:
		return req.Outcome.String()
	case req.Round == nil:
		if req.Funds < Network().MinFee {
			return "funding"
		}
		return "awaiting draw"
	default:
		return req.Round.phase()
	}
}

func requestDeadline(req *Request) string {
	if req.Closed || req.Round == nil {
		return "-"
	}
	if req.Round.commitOpen() {
		return timeStr(req.Round.CommitDeadline)
	}
	return timeStr(req.Round.revealDeadline())
}

func challengeStage(c *Challenge) string {
	switch {
	case c.Closed && c.Outcome == review.NoVerdict:
		return "no decision"
	case c.Closed:
		return c.Outcome.String()
	case c.Round == nil:
		return "awaiting jury"
	default:
		return "jury " + c.Round.phase()
	}
}

func renderList() string {
	var b strings.Builder
	b.WriteString("# Trusted list\n\n")
	header(&b)
	b.WriteString("Packages cleared by Readfirst reviewers, in the entry format of gnoweb's `-trusted-paths` flag. ")
	b.WriteString("A path under challenge leaves the list until its jury decides.\n\n")
	list := TrustedPaths()
	if list == "" {
		b.WriteString("The list is empty for now.\n")
		return b.String()
	}
	b.WriteString("```\n" + strings.ReplaceAll(list, ",", "\n") + "\n```\n\n")
	b.WriteString("Run a gnoweb that trusts these packages on top of its defaults:\n\n")
	b.WriteString("```sh\ngnoweb -remote https://rpc.gno.land:443 -chainid gnoland-1 \\\n  -trusted-paths \"$(readfirst list)\"\n```\n\n")
	b.WriteString("Realms can check a path themselves: `readfirst.IsCleared(\"gno.land/r/...\")`.\n")
	return b.String()
}

func renderHow() string {
	p := Network()
	var b strings.Builder
	b.WriteString("# How Readfirst works\n\n")
	header(&b)
	b.WriteString("1. **Request.** Anyone funds a review of a package path with at least " + gnotStr(p.MinFee) + ". Others can add to the fee.\n")
	b.WriteString("2. **Draw.** After " + p.DrawDelay.String() + ", anyone triggers the draw: " + strconv.Itoa(p.Seats) + " reviewers picked at random among those with at least " + gnotStr(p.MinStake) + " staked. Requesters, funders and the owner of a `g1` namespace are never drawn for their own package.\n")
	b.WriteString("3. **Commit.** Each reviewer reads the code, answers the checklist below and commits a hash of the verdict within " + p.CommitWindow.String() + ", so no one can copy another seat.\n")
	b.WriteString("4. **Reveal.** Each reviewer then reveals verdict, code hash, checklist and notes within " + p.RevealWindow.String() + ".\n")
	b.WriteString("5. **Decide.** " + strconv.Itoa(p.Quorum) + " matching reveals decide. Agreeing reviewers share the fee, less " + bpsStr(p.ProtocolBps) + " for the protocol. A seat that stays silent loses " + bpsStr(p.MissBps) + " of its stake.\n")
	b.WriteString("6. **Challenge.** Anyone can dispute a clearance with a " + gnotStr(p.ChallengeBond) + " bond. The path leaves the trusted list while a jury of other reviewers votes the same way. If the jury upholds the challenge within " + p.Liability.String() + " of the clearance, each clearer loses " + bpsStr(p.SlashBps) + " of its stake, 70% of it to the challenger.\n\n")

	b.WriteString("## The checklist\n\n")
	b.WriteString("Items 2 to 14 are the review checklist of the gno repository's `docs/resources/gno-ai-contract-review.md`, in order. A clear verdict fails none of them.\n\n")
	b.WriteString("| # | Check | Source |\n|---|---|---|\n")
	for i, c := range review.Checks {
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + c.Title + " | " + c.Source + " |\n")
	}
	b.WriteString("\n## The code hash\n\n")
	b.WriteString("Reviewers agree on the exact code they read. The code hash is the chain's own package content hash, ")
	b.WriteString("`PackageContentHash` in gno.land's VM keeper: the hash a package approver signs in `MsgEnablePackage` before a package goes live. ")
	b.WriteString("`readfirst hash <pkgpath>` computes it from the deployed files, and `readfirst verify <pkgpath>` checks a clearance against the chain.\n\n")
	b.WriteString("A non-private package cannot change once deployed, so a clearance holds for as long as the path exists. Check 1 keeps private packages, which can be re-uploaded, out of the list.\n\n")

	b.WriteString("## Parameters\n\n| Parameter | Value |\n|---|---|\n")
	rows := [][2]string{
		{"Minimum stake", gnotStr(p.MinStake)}, {"Minimum fee", gnotStr(p.MinFee)}, {"Challenge bond", gnotStr(p.ChallengeBond)},
		{"Seats / quorum", strconv.Itoa(p.Seats) + " / " + strconv.Itoa(p.Quorum)}, {"Open seats per reviewer", strconv.Itoa(p.MaxActiveSeats)},
		{"Draw delay", p.DrawDelay.String()}, {"Commit window", p.CommitWindow.String()}, {"Reveal window", p.RevealWindow.String()},
		{"Liability", p.Liability.String()}, {"Unbond period", p.UnbondPeriod.String()},
		{"Protocol share", bpsStr(p.ProtocolBps)}, {"Jury fee", bpsStr(p.JuryFeeBps) + " of the bond"},
		{"Missed seat", bpsStr(p.MissBps) + " of stake"}, {"Revoked clearance", bpsStr(p.SlashBps) + " of stake"},
	}
	for _, r := range rows {
		b.WriteString("| " + r[0] + " | " + r[1] + " |\n")
	}
	return b.String()
}

func bpsStr(bps int64) string {
	if bps%100 == 0 {
		return strconv.FormatInt(bps/100, 10) + "%"
	}
	return strconv.FormatInt(bps/100, 10) + "." + strconv.FormatInt(bps%100, 10) + "%"
}

func renderPath(path string) string {
	var b strings.Builder
	rec := getRecord(path)
	b.WriteString("# " + sanitize.InlineText(path) + "\n\n")
	header(&b)
	if rec == nil {
		b.WriteString("Not reviewed yet.\n\n")
		if review.ValidatePkgPath(path) == nil {
			b.WriteString("<gno-button href=\"" + action("RequestReview", Network().MinFee, "pkgpath", path, "note", "") + "\" label=\"Request a review\" />\n")
		}
		return b.String()
	}
	b.WriteString("**Status: " + rec.Status.String() + "** · package: " + pkgLink(path) + "\n\n")
	switch rec.Status {
	case StatusCleared:
		b.WriteString("> [!SUCCESS] Cleared\n> Code hash `" + rec.CodeHash + "`, cleared " + timeStr(rec.ClearedAt) + " by " + reviewerLinks(rec.Clearers) + ". Their stake answers for it until " + timeStr(rec.LiableUntil) + ".\n\n")
		b.WriteString("<gno-button href=\"" + action("OpenChallenge", Network().ChallengeBond, "pkgpath", path, "claim", "") + "\" label=\"Challenge this clearance\" variant=\"caution outline\" />\n\n")
	case StatusConcerns:
		b.WriteString("> [!WARNING] Concerns\n> The reviewers found problems. Read their notes below before you send this realm coins.\n\n")
	case StatusChallenged:
		b.WriteString("> [!CAUTION] Under challenge\n> Out of the trusted list until [challenge " + strconv.FormatUint(rec.ChallengeID, 10) + "](" + page("challenge/"+strconv.FormatUint(rec.ChallengeID, 10)) + ") is decided.\n\n")
	case StatusRevoked:
		b.WriteString("> [!CAUTION] Revoked\n> A jury upheld [challenge " + strconv.FormatUint(rec.ChallengeID, 10) + "](" + page("challenge/"+strconv.FormatUint(rec.ChallengeID, 10)) + ").\n\n")
	}
	if rec.RequestID != 0 {
		b.WriteString("Latest review: [request " + strconv.FormatUint(rec.RequestID, 10) + "](" + page("request/"+strconv.FormatUint(rec.RequestID, 10)) + ")\n")
	}
	return b.String()
}

func renderRequest(arg string) string {
	id, err := strconv.ParseUint(arg, 10, 64)
	v := requests.Get(pad(id))
	ok := v != nil
	if err != nil || !ok {
		return "# Unknown request\n\n[Back](" + realmPath + ")\n"
	}
	req := v.(*Request)
	p := Network()
	var b strings.Builder
	b.WriteString("# Review " + arg + "\n\n")
	header(&b)
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Package | [" + sanitize.TableCell(req.Path) + "](" + page("path/"+req.Path) + ") |\n")
	b.WriteString("| Stage | " + requestStage(req) + " |\n")
	b.WriteString("| Fee | " + gnotStr(req.Funds) + " from " + strconv.Itoa(len(req.Funders)) + " funder(s) |\n")
	b.WriteString("| Requested | " + timeStr(req.CreatedAt) + " by " + req.Requester.String() + " |\n")
	if req.CodeHash != "" {
		b.WriteString("| Code hash | `" + req.CodeHash + "` |\n")
	}
	if req.Note != "" {
		b.WriteString("| Note | " + sanitize.TableCell(req.Note) + " |\n")
	}
	b.WriteString("\n")
	idStr := strconv.FormatUint(req.ID, 10)
	if !req.Closed {
		switch {
		case req.Round == nil:
			b.WriteString("<gno-button href=\"" + action("Fund", p.MinFee, "id", idStr) + "\" label=\"Add to the fee\" variant=\"outline\" />\n")
			if req.Funds >= p.MinFee {
				b.WriteString("<gno-button href=\"" + action("Draw", 0, "id", idStr) + "\" label=\"Draw the reviewers\" />\n")
			}
		case req.Round.commitOpen():
			b.WriteString("<gno-button href=\"" + action("CommitReview", 0, "id", idStr) + "\" label=\"Commit my verdict\" />\n")
		case !req.Round.done():
			b.WriteString("<gno-button href=\"" + action("RevealReview", 0, "id", idStr) + "\" label=\"Reveal my verdict\" />\n")
		default:
			b.WriteString("<gno-button href=\"" + action("FinalizeReview", 0, "id", idStr) + "\" label=\"Finalize\" />\n")
		}
		b.WriteString("\n")
	}
	if req.Round != nil {
		renderSeats(&b, req.Round, req.ClosedAt, true)
	}
	return b.String()
}

func renderSeats(b *strings.Builder, r *round, closedAt time.Time, checklist bool) {
	b.WriteString("## Seats\n\nDrawn " + timeStr(r.DrawnAt) + ". ")
	if closedAt.IsZero() {
		b.WriteString("Commits close " + timeStr(r.CommitDeadline) + ", reveals close " + timeStr(r.revealDeadline()) + ".\n\n")
	} else {
		b.WriteString("Closed " + timeStr(closedAt) + ".\n\n")
	}
	b.WriteString("| Seat | Committed | Verdict | Code hash |\n|---|---|---|---|\n")
	for _, s := range r.Seats {
		verdict, hash := "sealed", "-"
		if s.Revealed {
			verdict, hash = "**"+s.Verdict.String()+"**", short(s.CodeHash)
		} else if s.Commit == "" {
			verdict = "-"
		}
		committed := "no"
		if s.Commit != "" {
			committed = "yes"
		}
		b.WriteString("| " + reviewerLink(s.Addr) + " | " + committed + " | " + verdict + " | " + hash + " |\n")
	}
	if !checklist {
		for _, s := range r.Seats {
			if s.Revealed && s.Note != "" {
				b.WriteString("\n" + reviewerLink(s.Addr) + ":\n\n" + sanitize.Blockquote(s.Note) + "\n")
			}
		}
		return
	}
	var revealed []*seat
	for _, s := range r.Seats {
		if s.Revealed {
			revealed = append(revealed, s)
		}
	}
	if len(revealed) == 0 {
		return
	}
	b.WriteString("\n## Checklist\n\n| # | Check |")
	for _, s := range revealed {
		b.WriteString(" " + reviewerLink(s.Addr) + " |")
	}
	b.WriteString("\n|---|---|" + strings.Repeat("---|", len(revealed)) + "\n")
	for i, c := range review.Checks {
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + c.Title + " |")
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
	b.WriteString("\n## Notes\n")
	for _, s := range revealed {
		if s.Note != "" {
			b.WriteString("\n" + reviewerLink(s.Addr) + ":\n\n" + sanitize.Blockquote(s.Note) + "\n")
		}
	}
}

func renderChallenge(arg string) string {
	id, err := strconv.ParseUint(arg, 10, 64)
	v := challenges.Get(pad(id))
	ok := v != nil
	if err != nil || !ok {
		return "# Unknown challenge\n\n[Back](" + realmPath + ")\n"
	}
	c := v.(*Challenge)
	var b strings.Builder
	b.WriteString("# Challenge " + arg + "\n\n")
	header(&b)
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Package | [" + sanitize.TableCell(c.Path) + "](" + page("path/"+c.Path) + ") |\n")
	b.WriteString("| Stage | " + challengeStage(c) + " |\n")
	b.WriteString("| Bond | " + gnotStr(c.Bond) + " |\n")
	b.WriteString("| Opened | " + timeStr(c.CreatedAt) + " by " + c.Challenger.String() + " |\n")
	b.WriteString("| Clearers | " + reviewerLinks(c.Clearers) + " |\n")
	liable := "no, the liability period had ended"
	if c.Liable {
		liable = "yes"
	}
	b.WriteString("| Clearers' stake at risk | " + liable + " |\n")
	if c.Slashed > 0 {
		b.WriteString("| Slashed | " + gnotStr(c.Slashed) + " |\n")
	}
	b.WriteString("\n**Claim**\n\n" + sanitize.Blockquote(c.Claim) + "\n\n")
	idStr := strconv.FormatUint(c.ID, 10)
	if !c.Closed {
		switch {
		case c.Round == nil:
			b.WriteString("<gno-button href=\"" + action("DrawJury", 0, "id", idStr) + "\" label=\"Draw the jury\" />\n")
		case c.Round.commitOpen():
			b.WriteString("<gno-button href=\"" + action("CommitJury", 0, "id", idStr) + "\" label=\"Commit my vote\" />\n")
		case !c.Round.done():
			b.WriteString("<gno-button href=\"" + action("RevealJury", 0, "id", idStr) + "\" label=\"Reveal my vote\" />\n")
		default:
			b.WriteString("<gno-button href=\"" + action("FinalizeChallenge", 0, "id", idStr) + "\" label=\"Finalize\" />\n")
		}
		b.WriteString("\n")
	}
	if c.Round != nil {
		renderSeats(&b, c.Round, c.ClosedAt, false)
	}
	return b.String()
}

func renderReviewer(arg string) string {
	r := getReviewer(address(arg))
	if r == nil {
		return "# Unknown reviewer\n\n[Back](" + realmPath + ")\n"
	}
	var b strings.Builder
	b.WriteString("# @" + r.Handle + "\n\n")
	header(&b)
	b.WriteString("`" + r.Addr.String() + "`")
	if r.Link != "" {
		b.WriteString(" · [" + sanitize.InlineText(r.Link) + "](" + sanitize.URL(r.Link) + ")")
	}
	b.WriteString("\n\n| | |\n|---|---|\n")
	b.WriteString("| Stake | " + gnotStr(r.Stake) + " |\n")
	if r.Unbonding > 0 {
		b.WriteString("| Unbonding | " + gnotStr(r.Unbonding) + " until " + timeStr(r.UnbondAt) + " |\n")
	}
	b.WriteString("| Joined | " + timeStr(r.Joined) + " |\n")
	b.WriteString("| Seats | " + strconv.Itoa(r.Seated) + " (" + strconv.Itoa(r.ActiveSeats) + " open) |\n")
	b.WriteString("| Agreed with the decision | " + strconv.Itoa(r.Agreed) + " |\n")
	b.WriteString("| Missed | " + strconv.Itoa(r.Missed) + " |\n")
	b.WriteString("| Clearances revoked | " + strconv.Itoa(r.Slashes) + " |\n")
	b.WriteString("| Earned | " + gnotStr(r.Earned) + " |\n")
	b.WriteString("| Lost to slashing | " + gnotStr(r.SlashedAmt) + " |\n")
	b.WriteString("| Claimable | " + gnotStr(Claimable(r.Addr)) + " |\n")
	return b.String()
}
