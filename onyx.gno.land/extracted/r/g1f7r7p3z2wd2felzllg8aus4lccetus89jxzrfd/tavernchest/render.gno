// Render for gnoweb: the whole interface is the realm's Render output,
// so judges need no install, wallet, or backend to look around.
// Action buttons are txlink links: they open the call in the wallet.
//
// Routes (the path after the realm path; ":c" is also accepted as "c"):
//
//	/                    open and finished competitions, totals
//	/c/<id>              one competition: rubric, judges, prize table,
//	                     deadlines, phase, leaderboard after finalising
//	/c/<id>/e/<n>        one entry: links, each judge's scores and
//	                     reason (raw and adjusted side by side), recusals,
//	                     final score and rank
//	/c/<id>/j/<addr>     one judge's scorecard
//	/c/<id>/audit        pool locked, paid, owed, reclaimable; every payout
//	/guide               how it works, with gnokey commands to copy
//
// Judges' two-minute path: open the Cup's /c/1 page, then one entry,
// then the audit page. They see a finished competition with real money
// paid out, without signing anything.
//
// User-supplied text (titles, links, reasons) is sanitised: the path
// argument and stored strings are attacker-controlled input.
package tavernchest

import (
	"strconv"
	"strings"

	"gno.land/p/g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd/chest/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render returns the markdown page for the given path.
func Render(path string) string {
	parts := splitPath(path)
	if len(parts) == 0 {
		return renderIndex()
	}
	switch parts[0] {
	case "guide":
		return renderGuide()
	case "c":
		if len(parts) < 2 {
			return renderIndex()
		}
		compID := parts[1]
		if len(parts) >= 3 && parts[2] == "audit" {
			return renderAudit(compID)
		}
		if len(parts) >= 4 && parts[2] == "e" {
			return renderEntry(compID, parts[3])
		}
		if len(parts) >= 4 && parts[2] == "j" {
			return renderJudge(compID, parts[3])
		}
		return renderCompetition(compID)
	default:
		return renderIndex()
	}
}

// splitPath splits a gnoweb path into segments, accepting a leading
// "/" and a ":c" first segment (the plan's notation) as well as "c".
func splitPath(path string) []string {
	path = strings.Trim(path, "/")
	if path == "" {
		return nil
	}
	raw := strings.Split(path, "/")
	out := make([]string, 0, len(raw))
	for _, seg := range raw {
		if seg == "" {
			continue
		}
		if seg == ":c" {
			seg = "c"
		}
		out = append(out, seg)
	}
	return out
}

// txButton renders a txlink action button as a markdown link.
func txButton(label string, fn string, args ...string) string {
	link := txlink.NewLink(fn).AddArgs(args...).URL()
	return "[" + label + "](" + link + ")"
}

// renderIndex lists all competitions with realm totals.
func renderIndex() string {
	var b strings.Builder
	b.WriteString("# Tavern Chest\n\n")
	b.WriteString("Judged prize competitions, run entirely in this realm. ")
	b.WriteString("An organiser locks the full prize pool on day one, in public. ")
	b.WriteString("Judges score each entry on a weighted rubric, with hidden scores ")
	b.WriteString("and public reasons. The realm ranks the entries and pays the ")
	b.WriteString("winners who claim. No one can move the money after the lock.\n\n")
	b.WriteString("This is an unofficial community project. It is not affiliated ")
	b.WriteString("with Gno.land or the Gnome Tavern organisers.\n\n")
	locked, paid, refunded := Totals()
	b.WriteString("- Total locked: " + formatGNOT(locked) + "\n")
	b.WriteString("- Total paid: " + formatGNOT(paid) + "\n")
	b.WriteString("- Total refunded: " + formatGNOT(refunded) + "\n")
	b.WriteString("- Realm balance: " + formatGNOT(Balance()) + "\n")
	b.WriteString("- Current block height: " + strconv.FormatInt(height(), 10) + "\n")

	comps := ListCompetitions()
	b.WriteString("\n## Competitions\n\n")
	if len(comps) == 0 {
		b.WriteString("No competitions yet. Create one from the $help page ")
		b.WriteString("(CreateCompetition) or with gnokey — see [/guide](/guide).\n")
		return b.String()
	}
	for _, c := range comps {
		b.WriteString("- [" + sanitize.InlineText(c.Title) + "](/c/" + c.ID + ") — ")
		b.WriteString(string(phaseOf(&c)) + ", pool " + formatGNOT(c.Locked) +
			", " + strconv.Itoa(len(c.Entries)) + " entries\n")
	}
	return b.String()
}

// renderCompetition shows one competition in full.
func renderCompetition(compID string) string {
	comp := GetCompetition(compID)
	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(comp.Title) + "\n\n")
	b.WriteString("- Competition: `" + comp.ID + "`\n")
	b.WriteString("- Phase: " + string(phaseOf(&comp)) + "\n")
	b.WriteString("- Organiser: `" + string(comp.Organiser) + "`\n")
	b.WriteString("- Prize pool locked: " + formatGNOT(comp.Locked) + "\n")
	b.WriteString("- Paid out: " + formatGNOT(comp.PaidOut) + "\n")
	b.WriteString("- Created at height: " + strconv.FormatInt(comp.CreatedAt, 10) + "\n")
	b.WriteString("- Submissions close at height: " + strconv.FormatInt(comp.SubmitEnd, 10) + "\n")
	b.WriteString("- Commits close at height: " + strconv.FormatInt(comp.CommitEnd, 10) + "\n")
	b.WriteString("- Reveals close at height: " + strconv.FormatInt(comp.RevealEnd, 10) + "\n")
	b.WriteString("- Claims close at height: " + strconv.FormatInt(comp.ClaimEnd, 10) + "\n")
	b.WriteString("- Current height: " + strconv.FormatInt(height(), 10) + "\n")

	b.WriteString("\n## Rubric\n\n")
	for _, c := range comp.Rubric.Criteria {
		b.WriteString("- " + sanitize.InlineText(c.Name) + ": " +
			strconv.FormatInt(c.Weight, 10) + " points (score 0–10)\n")
	}

	b.WriteString("\n## Judges\n\n")
	for _, j := range comp.Judges {
		b.WriteString("- [`" + string(j) + "`](/c/" + comp.ID + "/j/" + string(j) + ")\n")
	}

	b.WriteString("\n## Prize table\n\n")
	for rank, amt := range comp.PrizeTable {
		b.WriteString("- Rank " + strconv.Itoa(rank+1) + ": " + formatGNOT(amt) +
			" — tranches " + formatTranches(amt) + "\n")
	}
	b.WriteString("\nPrizes are split 25% upfront, 25% at checkpoint 1, 50% at ")
	b.WriteString("checkpoint 2. The upfront tranche is claimed with Claim; later ")
	b.WriteString("tranches need a majority of judges to approve them first.\n")

	b.WriteString("\n## Leaderboard\n\n")
	board := GetLeaderboard(compID)
	if len(board) == 0 {
		b.WriteString("No entries yet.\n")
	} else {
		for _, e := range board {
			score := "not scored yet"
			if comp.Finalised {
				if e.FinalScore100 == chest.Missing {
					score = "unranked (fewer than 2 judges revealed)"
				} else {
					score = formatScore100(e.FinalScore100) + " — rank " +
						strconv.Itoa(e.Rank) + ", prize " + formatGNOT(e.Prize)
				}
			}
			b.WriteString("- [" + sanitize.InlineText(e.Title) + "](/c/" + comp.ID + "/e/" + e.ID + ") — " +
				score + "\n")
			b.WriteString("  Builder: `" + string(e.Builder) + "` — " + sanitize.URL(e.Link) + "\n")
		}
	}

	b.WriteString("\n## Actions\n\n")
	b.WriteString("- " + txButton("Submit an entry", "Submit", "compID", comp.ID, "title", "", "link", "", "realmPath", "") + "\n")
	b.WriteString("- " + txButton("Finalise (after the reveal deadline)", "Finalize", "compID", comp.ID) + "\n")
	b.WriteString("- " + txButton("Claim my upfront prize", "Claim", "compID", comp.ID) + "\n")
	b.WriteString("- [Audit this pool](/c/" + comp.ID + "/audit)\n")
	b.WriteString("- [How it works](/guide)\n")
	return b.String()
}

// renderEntry shows one entry with every judge's scores and reasons.
func renderEntry(compID string, entryID string) string {
	comp := GetCompetition(compID)
	entry := GetEntry(compID, entryID)
	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(entry.Title) + "\n\n")
	b.WriteString("- Competition: [" + sanitize.InlineText(comp.Title) + "](/c/" + comp.ID + ")\n")
	b.WriteString("- Builder: `" + string(entry.Builder) + "`\n")
	b.WriteString("- Project: " + sanitize.URL(entry.Link) + "\n")
	if entry.RealmPath != "" {
		b.WriteString("- Realm: `" + sanitize.InlineText(entry.RealmPath) + "`\n")
	}
	b.WriteString("- Submitted at height: " + strconv.FormatInt(entry.SubmittedAt, 10) + "\n")
	if comp.Finalised {
		if entry.FinalScore100 == chest.Missing {
			b.WriteString("- Final score: unranked (fewer than 2 judges revealed)\n")
		} else {
			b.WriteString("- Final score: " + formatScore100(entry.FinalScore100) + "\n")
			b.WriteString("- Rank: " + strconv.Itoa(entry.Rank) + "\n")
			b.WriteString("- Prize: " + formatGNOT(entry.Prize) + "\n")
			b.WriteString("- Claimed: upfront " + boolWord(entry.Claimed[0]) +
				", checkpoint 1 " + boolWord(entry.Claimed[1]) +
				", checkpoint 2 " + boolWord(entry.Claimed[2]) + "\n")
		}
	}

	b.WriteString("\n## Scores\n\n")
	b.WriteString("Raw scores are the weighted total (0–100). Adjusted scores are ")
	b.WriteString("the normalised score (raw − judge mean + global mean, clamped 0–100), ")
	b.WriteString("shown after finalising. A judge who commits but never reveals has ")
	b.WriteString("their scores dropped.\n\n")
	anyScores := false
	for _, judge := range comp.Judges {
		// Recusal first: a recused judge has no scores for this entry.
		recused := false
		if comp.Recused[entry.ID] != nil && comp.Recused[entry.ID][judge] {
			recused = true
		}
		if recused {
			b.WriteString("- Judge `" + sanitize.InlineText(string(judge)) + "`: recused (conflict of interest)\n")
			anyScores = true
			continue
		}
		rev, ok := comp.Revealed[entry.ID][judge]
		if !ok {
			committed := comp.Commits[entry.ID] != nil && comp.Commits[entry.ID][judge] != ""
			if committed {
				b.WriteString("- Judge `" + sanitize.InlineText(string(judge)) + "`: committed but never revealed — scores dropped\n")
				anyScores = true
			} else {
				b.WriteString("- Judge `" + sanitize.InlineText(string(judge)) + "`: no scores yet\n")
			}
			continue
		}
		anyScores = true
		b.WriteString("- Judge `" + sanitize.InlineText(string(judge)) + "`: raw " + strconv.FormatInt(rev.Raw, 10) + "/100")
		if comp.Finalised {
			sc := GetScorecard(compID, judge)
			for _, js := range sc.Scores {
				if js.EntryID == entry.ID && js.Adjusted100 != chest.Missing {
					b.WriteString(", adjusted " + formatScore100(js.Adjusted100))
				}
			}
		}
		b.WriteString(" — " + sanitize.InlineText(rev.Reason) + "\n")
		b.WriteString("  Scores: ")
		for i, s := range rev.Scores {
			if i > 0 {
				b.WriteString(", ")
			}
			b.WriteString(sanitize.InlineText(comp.Rubric.Criteria[i].Name) + " " +
				strconv.FormatInt(s, 10) + "/10")
		}
		b.WriteString("\n")
	}
	if !anyScores {
		b.WriteString("No scores yet.\n")
	}

	b.WriteString("\n## Actions\n\n")
	b.WriteString("- " + txButton("Commit scores (judges, before the commit deadline)", "CommitScores", "compID", comp.ID, "entryID", entry.ID, "commitHash", "") + "\n")
	b.WriteString("- " + txButton("Reveal scores (judges, after the commit deadline)", "RevealScores", "compID", comp.ID, "entryID", entry.ID, "scores", "", "reason", "", "salt", "") + "\n")
	b.WriteString("- " + txButton("Declare a conflict (judges)", "DeclareConflict", "compID", comp.ID, "entryID", entry.ID) + "\n")
	return b.String()
}

// renderJudge shows one judge's scorecard.
func renderJudge(compID string, addr string) string {
	comp := GetCompetition(compID)
	card := GetScorecard(compID, address(addr))
	var b strings.Builder
	b.WriteString("# Judge scorecard\n\n")
	b.WriteString("- Competition: [" + sanitize.InlineText(comp.Title) + "](/c/" + comp.ID + ")\n")
	b.WriteString("- Judge: `" + sanitize.InlineText(string(card.Judge)) + "`\n")
	if card.MeanRaw100 != chest.Missing {
		b.WriteString("- Mean raw score: " + formatScore100(card.MeanRaw100) + "\n")
	}
	if card.Offset100 != chest.Missing {
		b.WriteString("- Normalisation offset (global mean − judge mean): " + formatSigned100(card.Offset100) + "\n")
	}
	b.WriteString("\n## Scores\n\n")
	for _, js := range card.Scores {
		entry := GetEntry(compID, js.EntryID)
		line := "- [" + sanitize.InlineText(entry.Title) + "](/c/" + comp.ID + "/e/" + js.EntryID + "): "
		if js.Recused {
			line += "recused"
		} else if js.Missed {
			line += "committed but never revealed — scores dropped"
		} else if !js.Revealed {
			line += "no scores yet"
		} else {
			line += "raw " + strconv.FormatInt(js.Raw, 10) + "/100"
			if js.Adjusted100 != chest.Missing {
				line += ", adjusted " + formatScore100(js.Adjusted100)
			}
		}
		b.WriteString(line + "\n")
	}
	return b.String()
}

// renderAudit shows the pool audit for one competition.
func renderAudit(compID string) string {
	comp := GetCompetition(compID)
	rep := Solvency(compID)
	var b strings.Builder
	b.WriteString("# Pool audit\n\n")
	b.WriteString("- Competition: [" + sanitize.InlineText(comp.Title) + "](/c/" + comp.ID + ")\n")
	b.WriteString("- Locked: " + formatGNOT(rep.Locked) + "\n")
	b.WriteString("- Paid out: " + formatGNOT(rep.Paid) + "\n")
	b.WriteString("- Still owed to winners: " + formatGNOT(rep.Owed) + "\n")
	b.WriteString("- Reclaimable by the organiser: " + formatGNOT(rep.Reclaimable) + "\n")
	b.WriteString("- Realm balance: " + formatGNOT(rep.RealmBalance) + "\n")
	if rep.Solvent {
		b.WriteString("- Solvent: yes — the realm balance covers everything still owed\n")
	} else {
		b.WriteString("- Solvent: NO — the realm balance does not cover what is owed\n")
	}
	b.WriteString("\n## Payouts\n\n")
	anyPaid := false
	for _, e := range comp.Entries {
		if e.Prize <= 0 {
			continue
		}
		amounts := trancheAmounts(e.Prize)
		for t := 0; t < 3; t++ {
			if e.Claimed[t] {
				anyPaid = true
				b.WriteString("- Rank " + strconv.Itoa(e.Rank) + " (" + sanitize.InlineText(e.Title) + "): tranche " +
					strconv.Itoa(t) + " paid " + formatGNOT(amounts[t]) + " to `" + string(e.Builder) + "`\n")
			}
		}
	}
	if !anyPaid {
		b.WriteString("No payouts yet.\n")
	}
	b.WriteString("\n## Actions\n\n")
	b.WriteString("- " + txButton("Reclaim the remainder (organiser, after the claim deadline)", "Reclaim", "compID", comp.ID) + "\n")
	return b.String()
}

// renderGuide explains how Tavern Chest works, with gnokey commands.
func renderGuide() string {
	var b strings.Builder
	b.WriteString("# How Tavern Chest works\n\n")
	b.WriteString("1. An organiser creates a competition and locks the full prize pool.\n")
	b.WriteString("2. Builders submit entries before the submission deadline.\n")
	b.WriteString("3. Judges commit hidden scores before the commit deadline, then\n")
	b.WriteString("   reveal them with a reason before the reveal deadline.\n")
	b.WriteString("4. Anyone finalises after the reveal deadline. The realm normalises\n")
	b.WriteString("   the scores (removing harsh/lenient bias), ranks the entries, and\n")
	b.WriteString("   fixes each winner's prize.\n")
	b.WriteString("5. Winners claim the upfront tranche (25%). Later tranches (25% /\n")
	b.WriteString("   50%) need a majority of judges to approve them first.\n")
	b.WriteString("6. After the claim deadline, the organiser reclaims whatever is left.\n\n")
	b.WriteString("Deadlines are block heights (about 5 seconds per block on Onyx).\n")
	b.WriteString("A judge who commits but never reveals has those scores dropped. An\n")
	b.WriteString("entry with fewer than 2 revealing judges is unranked. Ties go to the\n")
	b.WriteString("higher score on the first criterion, then to the earlier submission.\n\n")
	b.WriteString("## Try it with gnokey\n\n")
	b.WriteString("```\n")
	b.WriteString("# Create a competition (30 GNOT = 30000000 ugnot, prizes 15/10/5)\n")
	b.WriteString("gnokey maketx call -pkgpath \"gno.land/r/<your-address>/tavernchest\" \\\n")
	b.WriteString("  -func CreateCompetition -args '\"Tavern Chest Cup\"' \\\n")
	b.WriteString("  -args '[\"Clarity\",\"Setup steps that work\",\"Explains the Gno design\"]' \\\n")
	b.WriteString("  -args '[40,30,30]' -args '[\"<judge1>\",\"<judge2>\",\"<judge3>\"]' \\\n")
	b.WriteString("  -args '[15000000,10000000,5000000]' -args 34560 -args 17280 -args 17280 -args 86400 \\\n")
	b.WriteString("  -send 30000000ugnot -gas-fee 1ugnot -gas-wanted 20000000 \\\n")
	b.WriteString("  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\n")
	b.WriteString("```\n\n")
	b.WriteString("Commit hash for a reveal (sha256 of entry ID, scores, reason, salt):\n\n")
	b.WriteString("```\n")
	b.WriteString("echo -n '1|8,9,7|clear and complete|my-salt' | sha256sum\n")
	b.WriteString("```\n\n")
	b.WriteString("This is an unofficial community project, not affiliated with\n")
	b.WriteString("Gno.land or the Gnome Tavern organisers.\n")
	return b.String()
}

// formatScore100 renders an x100 score as e.g. "87.42".
func formatScore100(score100 int64) string {
	if score100 == chest.Missing {
		return "—"
	}
	whole := score100 / 100
	frac := score100 % 100
	fracStr := strconv.FormatInt(frac, 10)
	if len(fracStr) < 2 {
		fracStr = "0" + fracStr
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr
}

// formatSigned100 renders a signed x100 value as e.g. "+3.50" or "-2.00".
func formatSigned100(v int64) string {
	if v < 0 {
		return "-" + formatScore100(-v)
	}
	return "+" + formatScore100(v)
}

// formatTranches renders tranche amounts as e.g. "3.75 / 3.75 / 7.5 GNOT".
func formatTranches(prize int64) string {
	amounts := trancheAmounts(prize)
	return formatGNOTShort(amounts[0]) + " / " + formatGNOTShort(amounts[1]) + " / " + formatGNOTShort(amounts[2])
}

// boolWord renders a bool as "yes" or "no".
func boolWord(v bool) string {
	if v {
		return "yes"
	}
	return "no"
}

// formatGNOT renders ugnot as e.g. "1000 GNOT (1000000000 ugnot)".
func formatGNOT(ugnot int64) string {
	return formatGNOTShort(ugnot) + " (" + strconv.FormatInt(ugnot, 10) + " ugnot)"
}

// formatGNOTShort renders ugnot as e.g. "1000 GNOT" or "3.75 GNOT".
func formatGNOTShort(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	for len(fracStr) > 0 && fracStr[len(fracStr)-1] == '0' {
		fracStr = fracStr[:len(fracStr)-1]
	}
	gnot := strconv.FormatInt(whole, 10)
	if len(fracStr) > 0 {
		gnot += "." + fracStr
	}
	return gnot + " GNOT"
}
