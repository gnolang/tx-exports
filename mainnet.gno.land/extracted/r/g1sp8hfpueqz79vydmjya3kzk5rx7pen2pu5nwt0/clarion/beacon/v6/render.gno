package beacon

import (
	"chain/runtime"
	"strconv"
)

// Render is the beacon's whole UI on gnoweb. Every fulfilled result is
// re-verified inside the VM each time its page is rendered, so the page
// proves itself: no website or script to trust.
//
// Paths: "" lists recent requests, "<id>" shows one request in full.
func Render(path string) string {
	if path != "" {
		id, err := strconv.ParseUint(path, 10, 64)
		if err != nil {
			return "# Not found\n\nUse a numeric request id, e.g. `:0`."
		}
		v := requests.Get(key(id))
		if v == nil {
			return "# Request " + path + " not found"
		}
		return renderOne(v.(*request))
	}
	return renderList()
}

func renderList() string {
	out := "# Clarion Beacon v6: Guaranteed Fairness\n\n"
	out += "Randomness where cheating always costs more than it can win. Every joiner bonds more GNOT than the value riding on the result, " +
		"a joiner who withholds their reveal has their whole bond burned (paid to nobody, so a cheater's other wallets can't collect it), " +
		"joins close before reveals open, and a request without enough honest reveals fails openly instead of returning weak randomness. " +
		"Burned so far: " + ugnot(burned) + ".\n\n"
	p := current()
	out += "**Rules in force:** commit phase " + i64(p.CommitBlocks) + " blocks, reveal phase " + i64(p.RevealBlocks) +
		" blocks, at least " + strconv.Itoa(p.MinRevealers) + " revealers, minimum bond " + ugnot(p.MinBond) + ". "
	if pending != nil {
		out += "A rule change is pending and can take effect at block " + i64(pendingAt) + "."
	} else {
		out += "Rule changes are timelocked for " + i64(TimelockBlocks) + " blocks."
	}
	out += "\n\n## Requests\n\n"
	if nextID == 0 {
		return out + "_No requests yet._\n"
	}
	out += "| # | status | joined / revealed | cost to cheat | at stake | verified on this view |\n|---|---|---|---|---|---|\n"
	shown := 0
	requests.ReverseIterate("", "", func(k string, v interface{}) bool {
		req := v.(*request)
		out += "| [" + strconv.FormatUint(req.ID, 10) + "](:" + strconv.FormatUint(req.ID, 10) + ") | " + status(req) + " | " +
			strconv.Itoa(len(req.commits)) + " / " + strconv.Itoa(len(req.reveals)) + " | " +
			ugnot(minBond(req)) + " | " + ugnot(req.StakeAtRisk) + " | " + verifyMark(req) + " |\n"
		shown++
		return shown >= 25
	})
	return out
}

func renderOne(req *request) string {
	id := strconv.FormatUint(req.ID, 10)
	out := "# Request #" + id + "\n\n"
	out += "**Status:** " + status(req) + "  \n"
	out += "**Consumer:** `" + req.ConsumerPkg + "`  \n"
	out += "**Opened at block** " + i64(req.RequestBlock) + ", commits until " + i64(req.CommitDeadline) +
		", reveals until " + i64(req.RevealDeadline) + " (now " + i64(runtime.ChainHeight()) + ")\n\n"

	out += "## Guarantee\n\n"
	cost := minBond(req)
	out += "- Value at stake: **" + ugnot(req.StakeAtRisk) + "**\n"
	out += "- Required bond per joiner: **" + ugnot(req.RequiredBond) + "**\n"
	if cost > 0 {
		out += "- Cheapest way to bias this result: withhold a reveal and lose **" + ugnot(cost) + "**, which is more than everything at stake.\n"
	} else {
		out += "- Nobody has joined yet.\n"
	}
	out += "- Needs at least " + strconv.Itoa(req.MinRevealers) + " revealers.\n\n"

	out += "## Result\n\n"
	switch {
	case req.done && !req.failed:
		out += "`" + toHex(req.Result[:]) + "`\n\n"
		out += verifyMark(req) + "\n\n"
		out += "Re-verified on-chain by request (Recheck): " + strconv.Itoa(req.rechecks) + " times"
		if req.rechecks > 0 {
			out += ", last by `" + req.lastBy + "` at block " + i64(req.lastAt)
		}
		out += ".\n\n"
	case req.failed:
		out += "**Failed:** only " + strconv.Itoa(len(req.reveals)) + " of the required " + strconv.Itoa(req.MinRevealers) +
			" reveals arrived. No result was published, withheld bonds went to the honest revealers (or back to the requester if nobody revealed).\n\n"
	default:
		out += "_Not published yet._\n\n"
	}

	out += "## Participants\n\n"
	if len(req.commits) == 0 {
		out += "_None yet._\n\n"
	} else {
		out += "| address | bond | revealed |\n|---|---|---|\n"
		for _, a := range sortedCommits(req) {
			_, rev := req.reveals[a]
			mark := "no"
			if rev {
				mark = "yes"
			}
			out += "| `" + a + "` | " + ugnot(req.bonds[a]) + " | " + mark + " |\n"
		}
		out += "\n"
	}
	if req.reward > 0 {
		out += "Reward for honest revealers: " + ugnot(req.reward) + "\n\n"
	}

	out += "## Check it yourself\n\n"
	out += "result = sha256 of the length-prefixed list `\"" + domain(req.ID) + "\"`, then every revealed secret in ascending address order " +
		"(p/clarion/beacon `Combine`). The secrets are listed by `GetReveals(" + id + ")`; the Proof Room on the Clarion dashboard does this in your browser.\n"
	return out
}

func verifyMark(req *request) string {
	if !req.done {
		return "pending"
	}
	if req.failed {
		return "no result"
	}
	if compute(req) == req.Result {
		return "✓ re-verified in the VM at block " + i64(runtime.ChainHeight())
	}
	return "✗ MISMATCH"
}

// ugnot renders an amount as GNOT with up to 6 decimals.
func ugnot(v int64) string {
	whole := v / 1_000_000
	frac := v % 1_000_000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		f := strconv.FormatInt(frac+1_000_000, 10)[1:]
		for len(f) > 0 && f[len(f)-1] == '0' {
			f = f[:len(f)-1]
		}
		s += "." + f
	}
	return s + " GNOT"
}
