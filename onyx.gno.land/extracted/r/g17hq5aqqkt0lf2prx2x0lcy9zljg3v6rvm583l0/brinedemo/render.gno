package brinedemo

import (
	"strconv"
	"strings"

	"gno.land/p/g17hq5aqqkt0lf2prx2x0lcy9zljg3v6rvm583l0/brine/v0"
)

// renderRuns keeps a page view cheap: the planted bug shows up within a few
// dozen cases, and every view reruns both ledgers.
const renderRuns = 40

func itoa(i int) string { return strconv.Itoa(i) }

// defaultPage is the finished page for seed 1, stored as a constant so a plain
// view costs almost no gas and deploying does not run Brine. TestRender checks
// that it equals page(1); after changing the page, copy the live output here.
const defaultPage = "# Brine: property tests, on chain\n\nBrine throws random inputs at a property, and when one breaks it, **shrinks** the input to the smallest case that still breaks. This page shows a real run against a token ledger with a planted bug.\n\n**The property:** after any sequence of transfers between 5 accounts, the sum of all balances still equals the supply (100).\n\n## Buggy ledger\n\nFAIL after 8 cases.\n\n- First failing input: `[[transfer([addr0, addr4, 120]), transfer([addr4, addr0, 0]), transfer([addr0, addr0, 64]), transfer([addr2, addr4, 0])]]`\n- **Shrunk counterexample:** `[[transfer([addr0, addr0, 1])]]` (8 shrink steps)\n- Why: step 1 transfer([addr0, addr0, 1]): total is 101, supply is 100\n\nEach step is `transfer([from, to, amount])`.\n\n## Fixed ledger\n\nPASS: 40 random cases, nothing broke.\n\n## Shrink trace (buggy ledger)\n\nBrine tried 25 smaller inputs and kept the 8 that still failed.\n\n| step | input (each op is `transfer([from, to, amount])`) |\n|---|---|\n| start | `[[transfer([addr0, addr4, 120]), transfer([addr4, addr0, 0]), transfer([addr0, addr0, 64]), transfer([addr2, addr4, 0])]]` |\n| 1 | `[[transfer([addr0, addr0, 64]), transfer([addr2, addr4, 0])]]` |\n| 2 | `[[transfer([addr0, addr0, 64])]]` |\n| 3 | `[[transfer([addr0, addr0, 32])]]` |\n| 4 | `[[transfer([addr0, addr0, 16])]]` |\n| 5 | `[[transfer([addr0, addr0, 8])]]` |\n| 6 | `[[transfer([addr0, addr0, 4])]]` |\n| 7 | `[[transfer([addr0, addr0, 2])]]` |\n| 8 | `[[transfer([addr0, addr0, 1])]]` |\n\n## What was the bug?\n\n`TransferBuggy` reads both balances, then writes both. When `from == to` the second write wins, so the sender is credited without being debited and tokens appear from nothing. The shrunk case above is exactly that: one self-transfer. A raw failing run has up to 12 steps and hides this in noise.\n\n## Try another seed\n\nSeed 1: [next seed (2)](/r/g17hq5aqqkt0lf2prx2x0lcy9zljg3v6rvm583l0/brinedemo:2) | [reset](/r/g17hq5aqqkt0lf2prx2x0lcy9zljg3v6rvm583l0/brinedemo)\n\nPackage: `gno.land/p/g17hq5aqqkt0lf2prx2x0lcy9zljg3v6rvm583l0/brine/v0`\n"

// Render shows a Brine run. Path "" uses seed 1 (precomputed); "7" runs seed 7 live.
func Render(path string) string {
	seed := uint64(1)
	if n, err := strconv.ParseUint(strings.Trim(path, "/"), 10, 64); err == nil {
		seed = n
	}
	if seed == 1 {
		return defaultPage
	}
	return page(seed)
}

func page(seed uint64) string {
	bad, good := Run(true, seed, renderRuns), Run(false, seed, renderRuns)

	var b strings.Builder
	b.WriteString("# Brine: property tests, on chain\n\n")
	b.WriteString("Brine throws random inputs at a property, and when one breaks it, " +
		"**shrinks** the input to the smallest case that still breaks. " +
		"This page shows a real run against a token ledger with a planted bug.\n\n")
	b.WriteString("**The property:** after any sequence of transfers between 5 accounts, " +
		"the sum of all balances still equals the supply (" + itoa(startSupply) + ").\n\n")

	b.WriteString("## Buggy ledger\n\n")
	b.WriteString(verdict(bad))
	b.WriteString("\n## Fixed ledger\n\n")
	b.WriteString(verdict(good))

	b.WriteString("\n## Shrink trace (buggy ledger)\n\n")
	b.WriteString(trace(bad))
	b.WriteString("\n## What was the bug?\n\n")
	b.WriteString("`TransferBuggy` reads both balances, then writes both. " +
		"When `from == to` the second write wins, so the sender is credited without being debited and tokens appear from nothing. " +
		"The shrunk case above is exactly that: one self-transfer. " +
		"A raw failing run has up to 12 steps and hides this in noise.\n\n")
	b.WriteString("## Try another seed\n\n")
	b.WriteString("Seed " + strconv.FormatUint(seed, 10) + ": ")
	b.WriteString("[next seed (" + itoa(int(seed)+1) + ")](/r/g17hq5aqqkt0lf2prx2x0lcy9zljg3v6rvm583l0/brinedemo:" + itoa(int(seed)+1) + ") | ")
	b.WriteString("[reset](/r/g17hq5aqqkt0lf2prx2x0lcy9zljg3v6rvm583l0/brinedemo)\n\n")
	b.WriteString("Package: `gno.land/p/g17hq5aqqkt0lf2prx2x0lcy9zljg3v6rvm583l0/brine/v0`\n")
	return b.String()
}

func verdict(r brine.Result) string {
	if r.Passed {
		return "PASS: " + itoa(r.Runs) + " random cases, nothing broke.\n"
	}
	return "FAIL after " + itoa(r.Runs) + " cases.\n\n" +
		"- First failing input: `" + brine.Show(r.Original) + "`\n" +
		"- **Shrunk counterexample:** `" + brine.Show(r.Shrunk) + "` (" + itoa(r.Steps) + " shrink steps)\n" +
		"- Why: " + r.Err + "\n\n" +
		"Each step is `transfer([from, to, amount])`.\n"
}

// trace lists every accepted shrink step, from the first failing input to the
// minimal one. A step is a smaller input that still fails.
func trace(r brine.Result) string {
	if r.Passed {
		return "Nothing to shrink: the property held.\n"
	}
	var b strings.Builder
	b.WriteString("Brine tried " + itoa(r.Tried) + " smaller inputs and kept the " + itoa(r.Steps) + " that still failed.\n\n")
	b.WriteString("| step | input (each op is `transfer([from, to, amount])`) |\n|---|---|\n")
	b.WriteString("| start | `" + brine.Show(r.Original) + "` |\n")
	for i, t := range r.Trace {
		b.WriteString("| " + itoa(i+1) + " | `" + brine.Show(t) + "` |\n")
	}
	return b.String()
}
