package snowball

import (
	"strconv"
	"strings"
	"time"

	sb "gno.land/p/g1pw2490das7ve8khtfeewmmn0fgrhlkwusg9880/snowball/v1"
)

const yearSeconds = 365 * 24 * 3600

// Render shows the vault ("") or one address ("g1...").
func Render(path string) string {
	if strings.HasPrefix(path, "g1") && len(path) == 40 {
		return renderAddress(address(path))
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Snowball\n\n")
	b.WriteString("Auto-compounding GNS staking on GnoSwap. Deposit GNS once; anyone can call `Harvest`, " +
		"which claims the vault's staking reward, pays the caller a 0.5% bounty and restakes the rest. " +
		"No more claiming by hand, and every share is worth more GNS over time.\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Total in vault | " + gnsStr(totalAssets()) + " |\n")
	b.WriteString("| GNS per share | " + decimal(PricePerShare(), 6) + " |\n")
	b.WriteString("| Depositors | " + strconv.Itoa(depositors) + " |\n")
	b.WriteString("| Staked on GnoSwap | " + gnsStr(staked) + " |\n")
	b.WriteString("| Unstaking (7-day lockup) | " + gnsStr(unbonding) + " |\n")
	b.WriteString("| Owed to withdrawals | " + gnsStr(queue.Total()) + " |\n")
	b.WriteString("| Reward waiting to harvest | " + gnsStr(Pending()) + " |\n")
	b.WriteString("| Compounded so far | " + gnsStr(totalReward-totalBounty) + " in " + strconv.Itoa(len(harvests)) + " harvests |\n")
	b.WriteString("| Estimated APR | " + aprStr() + " |\n\n")

	b.WriteString("## Use it\n\n")
	b.WriteString("1. Approve the vault on GNS: [`gns.Approve(" + vault.String() + ", amount)`](/r/gnoswap/gns$help&func=Approve&spender=" + vault.String() + ")\n")
	b.WriteString("2. [`Deposit(amount)`](" + self() + "$help&func=Deposit) in GNS base units (1 GNS = 1000000).\n")
	b.WriteString("3. Anyone: [`Harvest()`](" + self() + "$help&func=Harvest) and earn the bounty.\n")
	b.WriteString("4. Leave: [`RequestWithdraw(shares)`](" + self() + "$help&func=RequestWithdraw), then [`Claim()`](" + self() + "$help&func=Claim) once the lockup ends.\n\n")
	b.WriteString("Check a position: `" + self() + ":g1...`\n\n")

	if len(harvests) > 0 {
		b.WriteString("## Recent harvests\n\n| Block | Reward | Bounty | Vault after | Keeper |\n|---|---|---|---|---|\n")
		for i := len(harvests) - 1; i >= 0 && i >= len(harvests)-10; i-- {
			h := harvests[i]
			b.WriteString("| " + strconv.FormatInt(h.Height, 10) + " | " + gnsStr(h.Reward) + " | " + gnsStr(h.Bounty) +
				" | " + gnsStr(h.Assets) + " | " + short(h.Keeper) + " |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("No admin, no fee switch, no upgrade. Stakes go to GnoSwap's own `gov/staker` under the vault's address `" +
		vault.String() + "`.\n")
	return b.String()
}

func renderAddress(a address) string {
	var b strings.Builder
	b.WriteString("# Snowball: " + short(a) + "\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Shares | " + decimal(sharesOf(a), 6) + " |\n")
	b.WriteString("| Worth now | " + gnsStr(ValueOf(a)) + " |\n\n")
	reqs := queue.Of(a)
	if len(reqs) > 0 {
		now := time.Now().Unix()
		b.WriteString("## Withdrawals\n\n| ID | GNS | Status |\n|---|---|---|\n")
		for _, r := range reqs {
			status := "ready: call Claim"
			if r.ReadyAt > now {
				status = "unlocks " + time.Unix(r.ReadyAt, 0).UTC().Format("2 Jan 2006 15:04 UTC")
			}
			b.WriteString("| " + strconv.FormatInt(r.ID, 10) + " | " + gnsStr(r.Assets) + " | " + status + " |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("[Back](" + self() + ")\n")
	return b.String()
}

// aprStr annualizes the growth of GNS per share between the first and the latest harvest.
func aprStr() string {
	if len(harvests) < 2 {
		return "needs two harvests"
	}
	first, last := harvests[0], harvests[len(harvests)-1]
	span := last.Time - first.Time
	if span <= 0 || first.Shares == 0 || last.Shares == 0 {
		return "needs two harvests"
	}
	p0 := sb.AssetsFor(sb.Unit, first.Shares, first.Assets)
	p1 := sb.AssetsFor(sb.Unit, last.Shares, last.Assets)
	if p0 <= 0 || p1 <= p0 {
		return "0%"
	}
	// growth in basis points per year
	bps := sb.MulDiv(sb.MulDiv(p1-p0, 10_000, p0), yearSeconds, span)
	return strconv.FormatInt(bps/100, 10) + "." + pad2(bps%100) + "%"
}

func self() string { return "/r/g1pw2490das7ve8khtfeewmmn0fgrhlkwusg9880/snowball/v1" }

func gnsStr(u int64) string { return decimal(u, 6) + " GNS" }

// decimal formats u with d decimals, trimming trailing zeros.
func decimal(u int64, d int) string {
	neg := u < 0
	if neg {
		u = -u
	}
	scale := int64(1)
	for i := 0; i < d; i++ {
		scale *= 10
	}
	whole := strconv.FormatInt(u/scale, 10)
	frac := strconv.FormatInt(u%scale+scale, 10)[1:]
	frac = strings.TrimRight(frac, "0")
	out := whole
	if frac != "" {
		out += "." + frac
	}
	if neg {
		return "-" + out
	}
	return out
}

func pad2(n int64) string {
	if n < 10 {
		return "0" + strconv.FormatInt(n, 10)
	}
	return strconv.FormatInt(n, 10)
}

func short(a address) string {
	s := a.String()
	if len(s) < 12 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}
