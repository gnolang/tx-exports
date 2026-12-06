// SPDX-License-Identifier: MIT

package commitments

import (
	"strconv"
	"strings"
)

// Render is the gnoweb page for this realm.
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
	return renderHome() + "\nNo page at `" + path + "`.\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# uplift commitments\n\n")
	b.WriteString("A shared goal pool for a testnet commitment deposit. ")
	b.WriteString("People lock the same test deposit, a verifier records one photo-proof verdict per day, ")
	b.WriteString("and after the deadline each person pulls their own payout.\n\n")
	b.WriteString("Finishers receive their deposit back, plus a pro-rata share of 96 percent of the deposits from people who missed. ")
	b.WriteString("4 percent of missed deposits, plus any rounding dust, goes to the treasury. ")
	b.WriteString("A recorded miss cannot be rewritten as a pass.\n\n")
	b.WriteString("Testnet only. The UPLIFT token is a faucet deposit for this realm. It is not money.\n\n")
	b.WriteString("- token: " + TokenSymbol + " (" + strconv.Itoa(TokenDecimals) + " decimals)\n")
	b.WriteString("- token key: " + tokenKey + "\n")
	b.WriteString("- escrow: " + escrow.String() + "\n")
	b.WriteString("- admin: " + admin.String() + "\n")
	b.WriteString("- treasury: " + treasury.String() + "\n")
	b.WriteString("- verifier: " + verifier.String() + "\n")
	b.WriteString("- pools: " + strconv.Itoa(len(poolOrder)) + "\n\n")
	if len(poolOrder) == 0 {
		b.WriteString("No pools yet. Open one with OpenPool(goal id, deadline, required proof days).\n")
		return b.String()
	}
	b.WriteString("## pools\n\n")
	for _, goalID := range poolOrder {
		pool := pools[goalID]
		link := realmLink("pool/" + goalID)
		b.WriteString("- [" + goalID + "](" + link + ")")
		b.WriteString(" status " + poolStatus(pool))
		b.WriteString(", deposit " + formatTokens(pool.totalDeposited))
		b.WriteString(", people " + strconv.Itoa(len(participants[goalID])))
		b.WriteString(", proof days " + strconv.Itoa(pool.requiredProofDays))
		b.WriteString("\n")
	}
	b.WriteString("\n")
	return b.String()
}

func renderPool(goalID string) string {
	var b strings.Builder
	home := realmLink("")
	b.WriteString("[all pools](" + home + ")\n\n")
	pool := pools[goalID]
	if pool == nil || !pool.opened {
		b.WriteString("# pool not found\n\n`" + goalID + "` is not an open pool.\n")
		return b.String()
	}
	b.WriteString("# " + goalID + "\n\n")
	b.WriteString("- status: " + poolStatus(pool) + "\n")
	b.WriteString("- deadline: " + strconv.FormatInt(pool.deadline, 10) + "\n")
	b.WriteString("- required proof days: " + strconv.Itoa(pool.requiredProofDays) + "\n")
	b.WriteString("- total deposited: " + formatTokens(pool.totalDeposited) + "\n")
	b.WriteString("- people: " + strconv.Itoa(len(participants[goalID])) + " / " + strconv.Itoa(MaxParticipants) + "\n")
	if pool.settled {
		b.WriteString("- finishers: " + strconv.Itoa(pool.finisherCount) + "\n")
		b.WriteString("- missed deposits: " + formatTokens(pool.missedTotal) + "\n")
		b.WriteString("- treasury share: " + formatTokens(pool.treasuryAccrued))
		if pool.treasuryClaimed {
			b.WriteString(" (claimed)")
		} else {
			b.WriteString(" (unclaimed)")
		}
		b.WriteString("\n")
		if pool.nobodyFinished {
			b.WriteString("- nobody finished, so each person can pull 96 percent of their own deposit\n")
		}
	}
	b.WriteString("\n## people\n\n")
	people := participants[goalID]
	if len(people) == 0 {
		b.WriteString("Nobody has joined. Approve the escrow address, then call CreateCommitment with the same deadline.\n")
		return b.String()
	}
	for _, user := range people {
		commitment := commitments[goalID][user]
		b.WriteString("- " + user.String())
		b.WriteString(" deposit " + formatTokens(commitment.amount))
		b.WriteString(", passed " + strconv.Itoa(commitment.proofsPassed) + "/" + strconv.Itoa(pool.requiredProofDays))
		b.WriteString(", recorded " + strconv.Itoa(commitment.proofsRecorded))
		if pool.settled {
			b.WriteString(", claimable " + formatTokens(ClaimableOf(goalID, user)))
			if commitment.claimed {
				b.WriteString(", claimed")
			} else {
				b.WriteString(", not claimed")
			}
		}
		b.WriteString("\n")
		for day := 0; day < pool.requiredProofDays; day++ {
			if !proofSeen(goalID, user, day) {
				continue
			}
			label := "miss"
			if proofPassed(goalID, user, day) {
				label = "pass"
			}
			b.WriteString("  - day " + strconv.Itoa(day) + " " + label + " hash " + VerdictHash(goalID, user, day) + "\n")
		}
	}
	b.WriteString("\nAfter the deadline anyone can call Settle. Each person then calls Claim. Anyone can call ClaimTreasury, which pays the treasury address.\n")
	return b.String()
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

func timeNow() int64 { return ChainTime() }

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
