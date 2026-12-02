// Proofly board (display realm, Onyx testnet).
//
// Read-only markdown view over the Proofly raffle realm
// (gno.land/r/g16hucg22xp3nvd95sr7qawwfs5hujwpelcx033j/proofly3).
// This realm holds no funds and no campaigns of its own: every
// number below is read live from proofly3 through its exported
// getters (CampaignIDs, GetCampaign, GetStake, HasClaimed,
// GasRebate).
//
// Read this honestly: Pool below is the on-chain GNOT pool held by
// proofly3. USDC/USDT campaign prizes are paid on EVM, not from
// this realm, so those campaigns show a 0 pool here. The realm
// stores no reward-token field, so this page cannot tell which
// campaigns are which; check the Proofly app for the reward token.
package proofly4

import (
	"strconv"
	"strings"
	"time"

	"gno.land/r/g16hucg22xp3nvd95sr7qawwfs5hujwpelcx033j/proofly3"
)

// Render prints Proofly state as markdown.
//   ""                  every campaign + how it works
//   "campaign/<id>"     one campaign: pool, gas, winners, entries
//   "stake/<address>"   one wallet's stake
//   "help"              this list
func Render(path string) string {
	if path == "" {
		return renderSummary()
	}
	if path == "help" {
		return "# Proofly\n\nPaths:\n  (empty) every campaign\n  campaign/<id> one campaign\n  stake/<address> one wallet's stake\n  help this list\n"
	}
	if strings.HasPrefix(path, "campaign/") {
		return renderCampaign(path[len("campaign/"):])
	}
	if strings.HasPrefix(path, "stake/") {
		return renderStake(path[len("stake/"):])
	}
	return "# Proofly\n\nUnknown path. Try `help`.\n"
}

func renderSummary() string {
	out := "# Proofly\n\n"
	out += "Web3 quest platform on Gno.land. Creators publish quests with a real reward pool. Proofers complete quests, join the raffle, and winners claim on chain.\n\n"
	out += "## How it works\n\n"
	out += "1. A creator deposits a prize pool, a platform fee, and a gas budget for one campaign.\n"
	out += "2. Proofers verify quests, then join with a 1 GNOT raffle fee, waived while 500+ GNOT is staked in this realm.\n"
	out += "3. After the campaign ends, the creator or the platform draws winners on chain.\n"
	out += "4. Winners claim their share (pool divided by winner count) within 14 days of the draw.\n"
	out += "5. Joiners get a gas rebate out of the campaign gas budget while it lasts. Current rebate: " + fmtGnot(proofly3.GasRebate()) + " GNOT per join.\n\n"
	ids := proofly3.CampaignIDs()
	if len(ids) == 0 {
		out += "No campaigns yet.\n"
		return out
	}
	out += "## Campaigns\n\n"
	out += "| Campaign | Pool (GNOT) | Gas left (GNOT) | Winners | Entries | Claimed | Status |\n| --- | --- | --- | --- | --- | --- | --- |\n"
	now := time.Now().Unix()
	for _, id := range ids {
		v := proofly3.GetCampaign(id)
		out += campaignRow(id, v.Pool, v.GasBudget, v.WinnerCount, v.EntryCount, v.ClaimedCount, v.Drawn, v.EndUnix, now)
	}
	out += "\nPool is the on-chain GNOT pool held by this realm. USDC/USDT campaign prizes are paid on EVM, not from this realm, so those campaigns show a 0 pool here.\n"
	drawn := false
	for _, id := range ids {
		v := proofly3.GetCampaign(id)
		if !v.Drawn {
			continue
		}
		if !drawn {
			out += "\n## Winners\n\n"
			drawn = true
		}
		out += "### " + id + "\n\n"
		out += "| Winner | Claimed |\n| --- | --- |\n"
		for _, w := range v.Winners {
			claimed := "no"
			if proofly3.HasClaimed(id, w) {
				claimed = "yes"
			}
			out += "| " + w + " | " + claimed + " |\n"
		}
		out += "\n"
	}
	out += "## Stake\n\n"
	out += "Stake 500+ GNOT to waive the 1 GNOT raffle fee. See `stake/<address>` for one wallet's stake.\n\n"
	out += "## App\n\n"
	out += "Create and join quests at https://proofly-gno.vercel.app\n"
	return out
}

func renderCampaign(id string) string {
	v := proofly3.GetCampaign(id)
	if v.WinnerCount == 0 {
		return "# Proofly\n\nUnknown campaign: " + id + "\n"
	}
	now := time.Now().Unix()
	out := "# Proofly\n\n"
	out += "## Campaign " + id + "\n\n"
	out += "| Field | Value |\n| --- | --- |\n"
	out += "| Creator | " + v.Creator + " |\n"
	out += "| Pool | " + fmtGnot(v.Pool) + " GNOT |\n"
	out += "| Gas budget left | " + fmtGnot(v.GasBudget) + " GNOT |\n"
	out += "| Gas spent on rebates | " + fmtGnot(v.GasSpent) + " GNOT |\n"
	out += "| Winner count | " + strconv.FormatInt(v.WinnerCount, 10) + " |\n"
	out += "| Ends (unix) | " + strconv.FormatInt(v.EndUnix, 10) + " |\n"
	out += "| Status | " + campaignStatus(v.Drawn, v.EndUnix, now) + " |\n"
	if v.Drawn {
		out += "| Drawn at (unix) | " + strconv.FormatInt(v.DrawnAt, 10) + " |\n"
	}
	out += "\n"
	if v.Drawn {
		out += "### Winners (" + strconv.Itoa(len(v.Winners)) + ")\n\n"
		out += "| Winner | Claimed |\n| --- | --- |\n"
		for _, w := range v.Winners {
			claimed := "no"
			if proofly3.HasClaimed(id, w) {
				claimed = "yes"
			}
			out += "| " + w + " | " + claimed + " |\n"
		}
		out += "\n"
	} else {
		out += "Not drawn yet.\n\n"
	}
	out += "### Entries (" + strconv.Itoa(v.EntryCount) + ")\n\n"
	if v.EntryCount == 0 {
		out += "No entries yet.\n"
		return out
	}
	out += "| # | Proofer |\n| --- | --- |\n"
	for i, e := range v.Entries {
		out += "| " + strconv.Itoa(i+1) + " | " + e + " |\n"
	}
	return out
}

func renderStake(addr string) string {
	if addr == "" {
		return "# Proofly\n\nBad stake path, use stake/<address>.\n"
	}
	v := proofly3.GetStake(addr)
	if !v.Staked {
		return "# Proofly\n\nNo active stake for " + addr + "\n"
	}
	out := "# Proofly\n\n"
	out += "## Stake for " + addr + "\n\n"
	out += "| Field | Value |\n| --- | --- |\n"
	out += "| Amount | " + fmtGnot(v.Amount) + " GNOT |\n"
	out += "| Staked at (unix) | " + strconv.FormatInt(v.StakedAt, 10) + " |\n"
	waived := "no"
	if v.Amount >= 500_000_000 {
		waived = "yes"
	}
	out += "| Raffle fee waived (500+ GNOT) | " + waived + " |\n"
	return out
}

// campaignRow renders one summary-table row. It takes primitives,
// not a CampaignView: realm-declared structs cannot be allocated
// outside their own realm, so tests build rows from plain values.
func campaignRow(id string, pool, gasBudget, winnerCount int64, entryCount, claimedCount int, drawn bool, endUnix, now int64) string {
	return "| " + id + " | " + fmtGnot(pool) + " | " + fmtGnot(gasBudget) + " | " + strconv.FormatInt(winnerCount, 10) + " | " + strconv.Itoa(entryCount) + " | " + strconv.Itoa(claimedCount) + " | " + campaignStatus(drawn, endUnix, now) + " |\n"
}

// campaignStatus is Drawn, Ended (awaiting draw), or Open.
func campaignStatus(drawn bool, endUnix, now int64) string {
	if drawn {
		return "Drawn"
	}
	if now >= endUnix {
		return "Ended, awaiting draw"
	}
	return "Open"
}

// fmtGnot prints ugnot as GNOT with up to 6 decimals, trimming
// trailing zeros: 101000000 -> "101", 200000 -> "0.2".
func fmtGnot(ugnot int64) string {
	if ugnot == 0 {
		return "0"
	}
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	sign := ""
	if neg {
		sign = "-"
	}
	if frac == 0 {
		return sign + strconv.FormatInt(whole, 10)
	}
	fs := strconv.FormatInt(frac, 10)
	for len(fs) < 6 {
		fs = "0" + fs
	}
	for len(fs) > 0 && fs[len(fs)-1] == '0' {
		fs = fs[:len(fs)-1]
	}
	return sign + strconv.FormatInt(whole, 10) + "." + fs
}
