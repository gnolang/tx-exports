package arena

import (
	"chain/runtime"
	"strconv"

	"gno.land/p/g194dl0jcucqzqmzlzvhm9vpwq6lev5kn7hxcvpz/falsis/life"
)

const listLimit = 25

// Render draws the arena in gnoweb. Paths: "" (home) and "claim/<id>".
func Render(path string) string {
	if hasPrefix(path, "claim/") {
		id, err := strconv.Atoi(path[len("claim/"):])
		if err != nil || id < 1 || id > len(claims) {
			return "# Claim not found\n\n[Back to the arena](/r/g194dl0jcucqzqmzlzvhm9vpwq6lev5kn7hxcvpz/falsis/cost2/arena/v2)\n"
		}
		return renderClaim(claims[id-1])
	}
	return renderHome()
}

func renderHome() string {
	open, slashed, final := openCount, slashedCount, finalCount
	out := "# Falsis — Life Arena v2\n\n"
	out += "**Compute anywhere. Verify on Gno.land.** 1,024 generations off-chain. One disputed step on-chain. One verdict.\n\n"
	out += "A proposer simulates Conway's Game of Life off-chain and posts the result with the Merkle root of every generation and a GNOT bond. " +
		"Anyone can recompute it. If a single generation is wrong, a one-step fraud proof makes this realm recompute **just that generation**; " +
		"the liar loses the bond to whoever caught them. The chain never runs the whole simulation.\n\n"

	out += "| Claims | Open | Slashed | Final | Bonds at stake | Bonds slashed |\n|---|---|---|---|---|---|\n"
	out += "| " + strconv.Itoa(len(claims)) + " | " + strconv.Itoa(open) + " | " + strconv.Itoa(slashed) + " | " +
		strconv.Itoa(final) + " | " + gnot(totalLocked) + " | " + gnot(slashedSum) + " |\n\n"

	out += "## Claims\n\n"
	if len(claims) == 0 {
		out += "_No claims yet. Be the first proposer._\n\n"
	} else {
		out += "| # | Status | Generations | Final population | Bond | Proposer |\n|---|---|---|---|---|---|\n"
		shown := 0
		for i := len(claims) - 1; i >= 0 && shown < listLimit; i-- {
			c := claims[i]
			out += "| [" + strconv.Itoa(c.ID) + "](/r/g194dl0jcucqzqmzlzvhm9vpwq6lev5kn7hxcvpz/falsis/cost2/arena/v2:claim/" + strconv.Itoa(c.ID) + ") | " +
				badge(c) + " | " + strconv.Itoa(c.Gens) + " | " + strconv.Itoa(c.Final.Population()) + " | " +
				gnot(c.Bond) + " | " + short(c.Proposer.String()) + " |\n"
			shown++
		}
		out += "\n"
	}

	out += "## How it works\n\n"
	out += "1. **Claim.** `OpenClaim` stores the seed, the final board, the trace root and the bond. Both ends are checked against the root, so neither can be swapped later.\n"
	out += "2. **Watch.** The proposer publishes the leaf hashes. Any watcher recomputes the trace with the same engine and compares leaf by leaf.\n"
	out += "3. **Catch.** At the first wrong generation `g`, the watcher calls `Challenge` with board `g-1`, the proposer's leaf `g` and two Merkle paths. The realm runs `Step` once.\n"
	out += "4. **Settle.** Fraud proven: the bond goes to the challenger. No fraud before the deadline: `Finalize` returns the bond.\n"
	out += "5. **No trace? Ask for it.** `RequestLeaf` makes the proposer reveal one committed leaf within " + i64(RevealWindow) +
		" blocks or lose the bond (`SlashSilent`). A watcher binary-searches the revealed leaves to the first wrong generation, then challenges as usual. " +
		"Request bonds are escrowed: refunded to the watchers if the claim is slashed, paid to the proposer if it is finalized.\n\n"
	out += "Rules live in two pure packages anyone can import: `p/.../falsis/life` (64×64 torus, B3/S23, bit-parallel) and `p/.../falsis/trace` (domain-separated SHA-256 Merkle trace, one-step fraud proofs).\n"
	return out
}

func renderClaim(c *Claim) string {
	h := runtime.ChainHeight()
	out := "# Claim #" + strconv.Itoa(c.ID) + " " + badge(c) + "\n\n"
	out += "> **Claim:** this seed, after **" + strconv.Itoa(c.Gens) + "** generations, becomes the board on the right with **" +
		strconv.Itoa(c.Final.Population()) + "** live cells.\n\n"
	out += life.Image("seed", life.SVG(c.Seed, 256)) + " " + life.Image("claimed final board", life.SVG(c.Final, 256)) + "\n\n"
	out += "_Left: seed (generation 0, " + strconv.Itoa(c.Seed.Population()) + " cells). Right: claimed generation " + strconv.Itoa(c.Gens) + "._\n\n"

	switch c.Status {
	case StatusSlashed:
		if c.Unavailable {
			out += "## Slashed: data withheld\n\n"
			out += "A watcher asked for the committed leaf of generation " + strconv.Itoa(c.FraudGen) + ". The proposer did not reveal it in time, " +
				"so nobody could check the claim. At block " + i64(c.ClosedAt) + " the " + gnot(c.Bond) + " bond went to " + short(c.Challenger.String()) + ".\n\n"
			break
		}
		out += "## Fraud proven at generation " + strconv.Itoa(c.FraudGen) + "\n\n"
		out += "The proposer committed a board for generation " + strconv.Itoa(c.FraudGen) + " that does not follow from generation " +
			strconv.Itoa(c.FraudGen-1) + ". The realm recomputed that one step at block " + i64(c.ClosedAt) + " and paid the " +
			gnot(c.Bond) + " bond to " + short(c.Challenger.String()) + ".\n\n"
		if c.HasClaimed {
			out += life.Image("computed vs claimed", life.DiffSVG(c.Computed, c.ClaimedBoard(), 384)) + "\n\n"
			out += "_Generation " + strconv.Itoa(c.FraudGen) + " as computed on-chain. **" + strconv.Itoa(c.DiffCount) +
				"** cell(s) disagree with the claim: red = claimed alive but dead, green = alive but claimed dead._"
			if c.DiffCount > len(c.DiffCells) {
				out += " _(first " + strconv.Itoa(len(c.DiffCells)) + " shown)_"
			}
			out += "\n\n"
		} else {
			out += life.Image("computed", life.SVG(c.Computed, 384)) + "\n\n"
			out += "_Generation " + strconv.Itoa(c.FraudGen) + " as computed on-chain. Its leaf hash does not match the committed leaf `" +
				c.ClaimedLeaf.Hex() + "`._\n\n"
		}
	case StatusFinalized:
		out += "## Final\n\nNo valid fraud proof arrived before block " + i64(c.Deadline) + ". The bond of " + gnot(c.Bond) +
			" returned to the proposer at block " + i64(c.ClosedAt) + ".\n\n"
	default:
		if h <= c.Deadline {
			out += "## Open for challenges\n\n**" + i64(c.Deadline-h) + "** block(s) left (until block " + i64(c.Deadline) +
				"). Bond at stake: **" + gnot(c.Bond) + "**.\n\n"
			out += "Recompute the trace and look for a wrong generation:\n\n```\nfalsis watch -claim " + strconv.Itoa(c.ID) + " -trace <leaves.json>\n```\n\n"
			out += "No trace? Ask for the data on-chain: `RequestLeaf(" + strconv.Itoa(c.ID) + ", gen)` with " + gnot(RequestBond) +
				". The proposer has " + i64(RevealWindow) + " blocks to reveal it, or loses the bond (`falsis bisect`).\n\n"
		} else {
			out += "## Window closed\n\nNo fraud was proven before block " + i64(c.Deadline) + ". Anyone can call `Finalize(" +
				strconv.Itoa(c.ID) + ")` to return the bond to the proposer.\n\n"
		}
	}

	out += "| Field | Value |\n|---|---|\n"
	out += "| Proposer | " + c.Proposer.String() + " |\n"
	out += "| Trace root | `" + c.Root.Hex() + "` |\n"
	out += "| Generations | " + strconv.Itoa(c.Gens) + " (tree depth " + strconv.Itoa(depthOf(c.Gens)) + ") |\n"
	out += "| Published trace | " + c.TraceURI + " |\n"
	out += "| Opened at block | " + i64(c.OpenedAt) + " |\n"
	out += "| Challenge deadline | block " + i64(c.Deadline) + " |\n"
	if c.Pending {
		out += "| Pending data request | generation " + strconv.Itoa(c.PendingGen) + ", due block " + i64(c.PendingDue) + " |\n"
	}
	out += "| Revealed leaves | " + RevealedGens(c.ID) + " (" + strconv.Itoa(c.Requests) + " request(s)) |\n"
	if len(c.Escrow) > 0 {
		out += "| Request bonds in escrow | " + gnot(int64(len(c.Escrow))*RequestBond) + " |\n"
	}
	out += "\n"
	out += "[Back to the arena](/r/g194dl0jcucqzqmzlzvhm9vpwq6lev5kn7hxcvpz/falsis/cost2/arena/v2)\n"
	return out
}

func depthOf(gens int) int {
	d := 0
	for (1 << uint(d)) < gens+1 {
		d++
	}
	return d
}

func badge(c *Claim) string {
	switch c.Status {
	case StatusSlashed:
		return "🔴 slashed"
	case StatusFinalized:
		return "🟢 final"
	}
	if runtime.ChainHeight() > c.Deadline {
		return "⚪ awaiting finalize"
	}
	return "🟡 open"
}

func short(a string) string {
	if len(a) <= 14 {
		return a
	}
	return a[:8] + "…" + a[len(a)-4:]
}

// gnot formats ugnot as GNOT with up to 6 decimals.
func gnot(u int64) string {
	whole := u / 1000000
	frac := u % 1000000
	s := i64(whole)
	if frac != 0 {
		f := strconv.FormatInt(frac+1000000, 10)[1:]
		for len(f) > 0 && f[len(f)-1] == '0' {
			f = f[:len(f)-1]
		}
		s += "." + f
	}
	return s + " GNOT"
}
