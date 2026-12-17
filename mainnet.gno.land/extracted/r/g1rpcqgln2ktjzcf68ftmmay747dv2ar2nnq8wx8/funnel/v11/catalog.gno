package funnel

import (
	"net/url"
	"strconv"
	"strings"

	u256 "gno.land/p/gnoswap/uint256/v1"
	"gno.land/r/gnoswap/pool"
)

func strategyURL(id uint64) string {
	return homeLink() + ":strategy?id=" + strconv.FormatUint(id, 10)
}

func copyURL(s Strategy) string {
	q := url.Values{}
	q.Set("asset", symbol(s.TokenIn))
	q.Set("weights", s.Weights)
	q.Set("amount", i64(s.Amount))
	q.Set("range", i64(s.Band))
	return homeLink() + ":blocks?" + q.Encode()
}

func activeShare(s Strategy, tick int32) string {
	for _, part := range splitBudget(s.Amount, s.Lower, s.Upper, 60, s.Weights) {
		if part.Lower <= tick && tick < part.Upper {
			bps := u256.MulDiv(u256.NewUint(uint64(part.Budget)), u256.NewUint(10000), u256.NewUint(uint64(s.Amount)))
			return formatDecimal(toInt64(bps), 2) + "%"
		}
	}
	return "0%"
}

func renderStrategies(query string) string {
	head := "# Strategies\n\nOriginal wugnot / GNS allocations. In range is the share of the initial budget at today's tick. Closed or transferred NFTs remain in the history.\n\n"
	head += button(homeLink()+":blocks", "Plan a strategy", "") + "\n\n"
	if lastStrategy == 0 {
		return head + "No strategies minted here yet.\n\n" + backButton()
	}
	q, err := url.ParseQuery(query)
	id := lastStrategy
	if err == nil && q.Get("from") != "" {
		id, err = strconv.ParseUint(q.Get("from"), 10, 64)
	}
	if err != nil || id > lastStrategy || id == 0 {
		return head + "[Latest strategies](" + homeLink() + ":strategies)\n"
	}
	tick, priceErr := pool.GetSlot0Tick(GetStrategy(id).PoolPath)
	table := "| Strategy | Weights | Initial deposit | In range |\n| --- | --- | ---: | ---: |\n"
	for i := 0; i < 8 && id > 0; i++ {
		s := GetStrategy(id)
		pct := "Unavailable"
		if priceErr == nil {
			pct = activeShare(s, tick)
		}
		table += "| [#" + strconv.FormatUint(id, 10) + "](" + strategyURL(id) + ") | " + s.Weights + " | " + amountLabel(s.TokenIn, s.Amount) + " | " + pct + " |\n"
		id--
	}
	if id > 0 {
		table += "\n[Older strategies](" + homeLink() + ":strategies?from=" + strconv.FormatUint(id, 10) + ")\n"
	}
	return head + table + "\n" + backButton()
}

func renderStrategy(query string) string {
	q, err := url.ParseQuery(query)
	id, parseErr := strconv.ParseUint(q.Get("id"), 10, 64)
	if err != nil || parseErr != nil || id == 0 || id > lastStrategy {
		return "# Strategy unavailable\n\n[View strategies](" + homeLink() + ":strategies)\n"
	}
	s := GetStrategy(id)
	tick, err := pool.GetSlot0Tick(s.PoolPath)
	spot := "Price unavailable"
	if err == nil {
		spot = activeShare(s, tick) + " of the initial budget in range"
	}
	head := "# Strategy " + strconv.FormatUint(id, 10) + "\n\n**" + shortPool(s.PoolPath) + "** · " + spot + "\n\n"
	head += frame("**" + amountLabel(s.TokenIn, s.Amount) + "** · weights " + s.Weights +
		"\n\nTicks " + itoa(int(s.Lower)) + " → " + itoa(int(s.Upper)) + " · created at block " + i64(s.Height) +
		"\n\nOriginal owner `" + s.Owner.String() + "` · NFTs #" + strings.ReplaceAll(s.IDs, ",", ", #"))
	head += "Copy the allocation at a fresh price. Review your own amount before approving.\n\n" +
		button(copyURL(s), "Copy to planner", "") + " " + button(homeLink()+":strategies", "All strategies", "outline") + "\n\n"
	if err == nil && strings.Contains(s.IDs, ",") {
		head += details("Exit original positions", exitGroupForm(s, tick))
	}
	return head
}

func exitGroupForm(s Strategy, tick int32) string {
	body := "Only the current owner of every selected position can exit. Remove any closed or transferred IDs. Each included NFT needs its own approval.\n\n"
	for _, id := range strings.Split(s.IDs, ",") {
		body += button(approveNFTURL(id), "Approve #"+id, "outline") + " "
	}
	return body + "\n\n<gno-form exec=\"ZapOutMany\">\n" +
		input("positionIds", s.IDs, "2 to 9 NFT IDs") + input("tokenOut", s.TokenIn, "Receive token") +
		input("refTick", itoa(int(tick)), "Quoted tick") + input("slippageBps", "100", "Slippage in bps") +
		input("deadline", "0", "Deadline") + "</gno-form>\n\n"
}
