// SPDX-License-Identifier: MIT

package commitments

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render is the gnoweb scoreboard for this realm.
// The home page lists pools. A pool page is pool/<goal id>.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if !ready {
		return "# uplift commitments\n\nThis realm is not initialized. The admin calls Init with a treasury address and a verifier address.\n"
	}
	if path == "" {
		return renderHome()
	}
	if strings.HasPrefix(path, "pool/") {
		return renderPool(strings.TrimPrefix(path, "pool/"))
	}
	return renderHome() + "\nNo page at `" + sanitize.InlineCode(path) + "`.\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# uplift commitments\n\n")
	b.WriteString("A public scoreboard for a shared goal. People lock a testnet commitment deposit. ")
	b.WriteString("A verifier records one photo-proof verdict a day. A miss cannot be rewritten. ")
	b.WriteString("Finishers get rewarded.\n\n")
	b.WriteString("> [!NOTE]\n")
	b.WriteString("> Testnet only. UPLIFT is a faucet token for this realm. It is not money.\n\n")
	b.WriteString("> [!TIP]\n")
	b.WriteString("> Finishers get rewarded with their deposit back, plus a pro-rata share of 96 percent of missed deposits. ")
	b.WriteString("4 percent of missed deposits, plus rounding dust, is the treasury share.\n\n")

	b.WriteString("## the rule\n\n")
	b.WriteString("| rule | what it means |\n| --- | --- |\n")
	b.WriteString("| finishers | deposit back, plus 96 percent of missed deposits |\n")
	b.WriteString("| treasury | 4 percent of missed deposits, plus dust |\n")
	b.WriteString("| miss | one write per day, and it stays a miss |\n")
	b.WriteString("| cap | " + strconv.Itoa(MaxParticipants) + " deposits, " + strconv.Itoa(MaxProofDays) + " proof days |\n\n")

	b.WriteString("## this realm\n\n")
	b.WriteString("| field | detail |\n| --- | --- |\n")
	b.WriteString("| token | " + TokenSymbol + ", " + strconv.Itoa(TokenDecimals) + " decimals |\n")
	b.WriteString("| token key | " + sanitize.InlineCode(tokenKey) + " |\n")
	b.WriteString("| escrow | " + sanitize.InlineCode(escrow.String()) + " |\n")
	b.WriteString("| admin | " + sanitize.InlineCode(admin.String()) + " |\n")
	b.WriteString("| treasury | " + sanitize.InlineCode(treasury.String()) + " |\n")
	b.WriteString("| verifier | " + sanitize.InlineCode(verifier.String()) + " |\n")
	b.WriteString("| pools | " + strconv.Itoa(len(poolOrder)) + " |\n")
	b.WriteString("| chain time | " + formatTime(timeNow()) + " |\n\n")

	b.WriteString("## how to join\n\n")
	b.WriteString("1. Mint test UPLIFT, then Approve the escrow address.\n")
	b.WriteString("2. CreateCommitment with the same deadline the pool stores.\n")
	b.WriteString("3. The verifier calls RecordProof once per day. A second call for that day aborts.\n")
	b.WriteString("4. After the deadline, anyone calls Settle. Each person calls Claim. Anyone calls ClaimTreasury, which sends the treasury share to the treasury address.\n\n")

	if len(poolOrder) == 0 {
		b.WriteString("## pools\n\nNo pools yet. Open one with OpenPool(goal id, deadline, required proof days).\n")
		return b.String()
	}
	b.WriteString("## pools\n\n")
	b.WriteString("| goal | status | deposited | people | days | deadline |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
	for _, goalID := range poolOrder {
		pool := pools[goalID]
		link := realmLink("pool/" + goalID)
		b.WriteString("| [" + goalID + "](" + link + ")")
		b.WriteString(" | " + poolStatus(pool))
		b.WriteString(" | " + formatTokens(pool.totalDeposited))
		b.WriteString(" | " + strconv.Itoa(len(participants[goalID])) + "/" + strconv.Itoa(MaxParticipants))
		b.WriteString(" | " + strconv.Itoa(pool.requiredProofDays))
		b.WriteString(" | " + formatTime(pool.deadline))
		b.WriteString(" |\n")
	}
	b.WriteString("\n")
	return b.String()
}

func renderPool(goalID string) string {
	var b strings.Builder
	b.WriteString("[all pools](" + realmLink("") + ")\n\n")
	pool := pools[goalID]
	if pool == nil || !pool.opened {
		label := sanitize.InlineCode(goalID)
		if label == "" {
			label = "(empty)"
		}
		b.WriteString("# pool not found\n\n" + label + " is not an open pool.\n")
		return b.String()
	}

	view := previewResult(goalID)
	people := participants[goalID]
	b.WriteString("# " + goalID + "\n\n")
	b.WriteString(poolBanner(pool, view, len(people)))
	b.WriteString("## scoreboard\n\n")
	b.WriteString("| field | detail |\n| --- | --- |\n")
	b.WriteString("| status | " + poolStatus(pool) + " |\n")
	b.WriteString("| deadline | " + formatTime(pool.deadline) + " |\n")
	b.WriteString("| chain time | " + formatTime(timeNow()) + " |\n")
	b.WriteString("| proof days | " + strconv.Itoa(pool.requiredProofDays) + " |\n")
	b.WriteString("| deposited | " + formatTokens(pool.totalDeposited) + " |\n")
	b.WriteString("| people | " + strconv.Itoa(len(participants[goalID])) + " / " + strconv.Itoa(MaxParticipants) + " |\n")
	b.WriteString("| finishers | " + strconv.Itoa(view.finisherCount) + " |\n")
	b.WriteString("| missed deposits | " + formatTokens(view.missed) + " |\n")
	b.WriteString("| treasury share | " + formatTokens(view.treasury))
	if pool.settled {
		if pool.treasuryClaimed {
			b.WriteString(", claimed")
		} else {
			b.WriteString(", not claimed")
		}
	}
	b.WriteString(" |\n\n")

	if len(people) == 0 {
		b.WriteString("Nobody has joined. Approve the escrow address, then call CreateCommitment with the same deadline.\n")
		return b.String()
	}

	claimHeader := "if settled now"
	if pool.settled {
		claimHeader = "claim"
	}
	b.WriteString("| person | deposit | days | state | " + claimHeader + " |\n")
	b.WriteString("| --- | --- | --- | --- | --- |\n")
	for _, user := range people {
		commitment := commitments[goalID][user]
		b.WriteString("| " + user.String())
		b.WriteString(" | " + formatTokens(commitment.amount))
		b.WriteString(" | " + dayStrip(goalID, user, pool.requiredProofDays, commitment))
		b.WriteString(" | " + standingOf(pool, commitment))
		b.WriteString(" | " + formatTokens(view.pay[user]))
		if pool.settled && commitment.claimed {
			b.WriteString(", claimed")
		}
		b.WriteString(" |\n")
	}
	b.WriteString("\n")

	b.WriteString("## verdicts\n\n")
	b.WriteString("The realm stores the verdict string the verifier submitted. It does not recompute it, and it does not see the photo.\n\n")
	anyProof := false
	for _, user := range people {
		for day := 0; day < pool.requiredProofDays; day++ {
			if !proofSeen(goalID, user, day) {
				continue
			}
			anyProof = true
			label := "miss"
			if proofPassed(goalID, user, day) {
				label = "pass"
			}
			b.WriteString("**" + user.String() + "**, day " + strconv.Itoa(day) + ", " + label + "\n\n")
			b.WriteString(sanitize.CodeBlock(VerdictHash(goalID, user, day)))
			b.WriteString("\n")
		}
	}
	if !anyProof {
		b.WriteString("No verdicts yet.\n\n")
	}
	b.WriteString("After the deadline anyone can call Settle. Each person then calls Claim. Anyone can call ClaimTreasury, which sends the treasury share to the treasury address.\n")
	return b.String()
}

func poolBanner(pool *Pool, view settlement, people int) string {
	if !pool.settled {
		return "> [!INFO]\n> Not settled. The last column is what each person would claim if Settle were called at this chain time. An open day is not a pass.\n\n"
	}
	if people == 0 {
		return "> [!NOTE]\n> Settled. Nobody joined, so there is nothing to claim.\n\n"
	}
	if view.nobodyFinished {
		return "> [!WARNING]\n> Settled, and nobody finished. Each person can claim 96 percent of their own deposit. The rest is the treasury share.\n\n"
	}
	if view.missed == 0 {
		return "> [!SUCCESS]\n> Settled. Everyone finished, so each person claims exactly their own deposit. The treasury share is zero.\n\n"
	}
	return "> [!SUCCESS]\n> Settled. Finishers get rewarded with their deposit back, plus a share of 96 percent of missed deposits.\n\n"
}

func poolStatus(pool *Pool) string {
	if pool.settled {
		if pool.nobodyFinished {
			return "settled, nobody finished"
		}
		return "settled"
	}
	if timeNow() >= pool.deadline {
		return "ready to settle"
	}
	return "open"
}

func dayStrip(goalID string, user address, days int, commitment *Commitment) string {
	if days > 14 {
		return strconv.Itoa(commitment.proofsPassed) + "/" + strconv.Itoa(days) + " passed"
	}
	var b strings.Builder
	for day := 0; day < days; day++ {
		if day > 0 {
			b.WriteString(" ")
		}
		if !proofSeen(goalID, user, day) {
			b.WriteString("open")
			continue
		}
		if proofPassed(goalID, user, day) {
			b.WriteString("pass")
		} else {
			b.WriteString("miss")
		}
	}
	return b.String()
}

func timeNow() int64 { return ChainTime() }

func formatTime(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04:05 UTC")
}

func realmLink(suffix string) string {
	web := strings.TrimPrefix(selfPath, "gno.land")
	if suffix == "" {
		return web
	}
	return web + ":" + suffix
}

func formatTokens(amount int64) string {
	sign := ""
	if amount < 0 {
		sign = "-"
		amount = -amount
	}
	scale := int64(1)
	for i := 0; i < TokenDecimals; i++ {
		scale *= 10
	}
	whole := amount / scale
	frac := amount % scale
	return sign + strconv.FormatInt(whole, 10) + "." + padFrac(frac, TokenDecimals) + " " + TokenSymbol
}

func padFrac(n int64, width int) string {
	s := strconv.FormatInt(n, 10)
	for len(s) < width {
		s = "0" + s
	}
	return s
}
