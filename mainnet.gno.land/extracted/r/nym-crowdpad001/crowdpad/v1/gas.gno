package crowdpad

import (
	"strconv"
	"strings"
)

const repoURL = "https://github.com/edycutjong/crowdpad/tree/main/"

// renderGas is the /gas page. Every number comes from gas_table.gno (generated
// by scripts/measure.py from receipt files) or from params.gno, which the
// generator checks against the same receipts.
func renderGas() string {
	var b strings.Builder
	b.WriteString("# Crowdpad · gas\n\n")
	b.WriteString("What a keypress costs, measured. Two kinds of number, never mixed up: **chain receipts** (gas per transaction, " + gasRunWhere + ") and the **GnoVM meter** (gas per CHIP-8 cycle, read inside `gno test`). This page is generated from the receipt files listed at the bottom: `scripts/measure.py` writes `gas_table.gno`, so a number here that is not in a receipt is a bug.\n\n")

	b.WriteString("## What a transaction costs\n\n")
	b.WriteString("| | Value |\n|---|--:|\n")
	b.WriteString("| Default cycles per press (`DefaultCycles`) | " + group(defaultCycles) + " |\n")
	b.WriteString("| Largest batch one tx accepts (`MaxCycles`) | " + group(maxCycles) + " |\n")
	b.WriteString("| `maxGasPerFuel`: the costliest cycle (a 15-row wrapping `DXYN`) | " + group(gasMaxPerFuel) + " gas |\n")
	b.WriteString("| Fixed cost of every Press or Run (`intercept`) | " + group(gasIntercept) + " gas |\n")
	b.WriteString("| Worst case at `DefaultCycles`, a private `Run` of the costliest ROM, measured directly | " + group(gasDirect300) + " gas |\n")
	b.WriteString("| The same ROM as a first press on the shared arcade (adds the cooldown write) | " + group(gasSharedWorst) + " gas |\n")
	b.WriteString("| Design budget that `DefaultCycles` must fit: the private `Run` above | " + group(gasBudget) + " gas |\n")
	b.WriteString("| Recommended `-gas-wanted` for any press (covers both rows above) | " + group(atoiOr0(pressGasWanted)) + " gas |\n")
	b.WriteString("| Seed ROMs at `DefaultCycles` | " + typicalPressGas + " gas |\n\n")
	diff, side := gasDirectOver, "above"
	if diff < 0 {
		diff, side = -diff, "below"
	}
	b.WriteString("`DefaultCycles` is 300: half a virtual second, and the floor Maze Walker needs (up to 299 cycles for one step). " +
		"The costliest ROM at that batch measured " + group(gasDirect300) + " gas as a private `Run`, under the " + group(gasBudget) + " gas design budget " +
		"(Onyx's floor gas price is 1 ugnot per 1,000 gas wanted, so a `-gas-wanted` of N needs a `-gas-fee` of at least N ÷ 1,000 ugnot; " +
		"the chain raises the price when blocks run above 70 % of their gas target, so the fees printed below carry a 20 % margin, and a tx refused for insufficient fees needs a higher `-gas-fee`). " +
		"The first press on the shared arcade also writes a cooldown entry, so the " + worstPressGas + " is for a table holding one other address. " +
		"That write costs more as the table grows: " + cooldownGrowth + " gas more with " + cooldownMaxAddrs + " addresses in it (GnoVM gas measured in `gno test`), " +
		"inside the " + pressHeadroom + " of headroom the printed `-gas-wanted` leaves over the worst press. " +
		"The straight-line fit `intercept + 300 × maxGasPerFuel` is " + group(gasFit300) + " gas; the direct measurement is " +
		group(diff) + " gas " + side + " it, so the gate is the direct number. " +
		"`MaxCycles` uses the same fit against half of the 3 B block gas limit. " +
		"The fixed cost grows with the realm's size, because every call loads the package: 9.4 M before the shared arcade, score board and wall were added, " + group(gasIntercept) + " now.\n\n")

	b.WriteString("The fee is the `-gas-fee` you set, paid whole whatever the tx uses (the storage deposit is separate, paid on top and refunded for freed bytes). " +
		"For the seed ROMs `-gas-wanted " + seedGasWanted + " -gas-fee " + seedGasFee + "ugnot` is enough; for an unknown ROM use the safe pair below.\n\n")
	b.WriteString("Recommended gnokey flags for any ROM at `DefaultCycles`: Press or Run `-gas-wanted " + pressGasWanted + " -gas-fee " + pressGasFee +
		"ugnot -max-deposit " + pressMaxDeposit + "ugnot`; New, Reset or Fork `-gas-wanted " + newGasWanted + " -gas-fee " + newGasFee +
		"ugnot -max-deposit " + machineMaxDeposit + "ugnot`. A private Run or custom press of more cycles needs more gas, up to `intercept + cycles × maxGasPerFuel`: " +
		group(gasIntercept+maxCycles*gasMaxPerFuel) + " gas at `MaxCycles` (" + group(maxCycles) + "), which the press pair does not cover. A gnoweb call link prints `-gas-wanted 1_000_000_000 -gas-fee 1000000ugnot`: 1 GNOT per tx, charged in full; replace both flags with the pair for your batch.\n\n")

	b.WriteString("## The fixed cost, itemized\n\n")
	b.WriteString("| Part | Gas | Receipt |\n|---|--:|---|\n")
	b.WriteString("| A realm call with no machine in it (tx base, call, one field write) | " + group(gasCallOverhead) + " | `hide-drawwall` |\n")
	b.WriteString("| Plus loading the machine, running one cycle, storing it | " + group(gasPressOne-gasCallOverhead) + " | `press-cycles-1` minus `hide-drawwall` |\n")
	b.WriteString("| A one-cycle Press | " + group(gasPressOne) + " | `press-cycles-1` |\n\n")
	b.WriteString("The split is a difference of two different calls, so read it as a bound, not an accounting: a receipt gives one gas number per transaction.\n\n")

	b.WriteString("## Gas per cycle, by opcode class\n\n")
	b.WriteString("GnoVM meter inside `gno test` (not a chain receipt): `(gas of 5,500 cycles − gas of 500 cycles) / 5,000`, so setup cancels. ")
	b.WriteString("Costliest first. `DXYN` with the `vip` profile idles to the next frame (display wait), which costs fuel but almost no gas.\n\n")
	b.WriteString("| Opcode class | Gas per cycle |\n|---|--:|\n")
	cls := gasClasses()
	for _, c := range cls {
		b.WriteString("| `" + c.Name + "` | " + group(c.PerFuel) + " |\n")
	}
	b.WriteString("\n")
	if len(cls) > 0 && cls[0].PerFuel < gasMaxPerFuel {
		b.WriteString("The two meters differ on the same instruction: `" + cls[0].Name + "` is " + group(cls[0].PerFuel) + " here and " + group(gasMaxPerFuel) +
			" as `maxGasPerFuel`, " + group(gasMaxPerFuel-cls[0].PerFuel) + " gas more. That one is the slope between two chain receipts of one ROM (340 and 700 cycles); " +
			"this table times 5,000 cycles inside `gno test`. The difference is not itemized; the fee flags use the larger, chain figure.\n\n")
	}

	b.WriteString("## Ladders (chain receipts)\n\n")
	b.WriteString("**Draw-heavy, the worst case**: a ROM that does nothing but 15-row wrapping draws, `Run` n cycles.\n\n")
	b.WriteString("| Batch | Gas |\n|---|--:|\n")
	for _, r := range gasLadder() {
		b.WriteString("| " + r.Label + " | " + group(r.Gas) + " |\n")
	}
	b.WriteString("\n**Typical**: the seed ROMs, one default batch per tx. Idle cycles cost fuel, not gas, so a ROM waiting for a key sits near the fixed cost.\n\n")
	b.WriteString("| Transaction | Gas |\n|---|--:|\n")
	for _, r := range gasTypical() {
		b.WriteString("| " + r.Label + " | " + group(r.Gas) + " |\n")
	}
	b.WriteString("\n**The shared arcade and the press that writes a score** (P1d rehearsal, same run):\n\n")
	b.WriteString("| Transaction | Gas | Storage |\n|---|--:|---|\n")
	for _, r := range gasShared() {
		b.WriteString("| " + r.Label + " | " + group(r.Gas) + " | " + r.Extra + " |\n")
	}
	b.WriteString("\n**Creating, copying and resetting machines** (boots `DefaultCycles`, stores the machine):\n\n")
	b.WriteString("| Transaction | Gas | Storage |\n|---|--:|---|\n")
	for _, r := range gasTx() {
		b.WriteString("| " + r.Label + " | " + group(r.Gas) + " | " + r.Extra + " |\n")
	}
	b.WriteString("\nStorage deposit is 100 ugnot per byte: " + newDepositGNOT + " GNOT for New, " + forkDepositGNOT + " GNOT for Fork.\n\n")

	b.WriteString("## When a transaction runs out\n\n")
	b.WriteString("- **Out of gas** (`-gas-wanted` too low): the whole tx reverts, no state changes, and the fee is still charged. Raise `-gas-wanted`.\n")
	b.WriteString("- **OUT OF FUEL** (the batch of cycles ended while the ROM was still running): not an error. Progress is kept and the status line says so; `Run` resumes it.\n\n")

	b.WriteString("## No allocations in the hot loop\n\n")
	b.WriteString("`go test` (`conformance/allocs_test.go`, log `evidence/p1d/allocs.log`) runs three ROMs under both profiles (a pure-draw loop, an ALU loop, a key-wait loop) and requires 0 allocations per 1,000 cycles. Measured under Go: GnoVM has no allocation counter, so this is a property of the source, not a GnoVM gas figure.\n\n")

	b.WriteString("## Receipts\n\n")
	b.WriteString("Sources: " + gasSources + ".\n\n")
	b.WriteString("- [`evidence/p1a/gas-vm.tsv`](" + repoURL + "evidence/p1a/gas-vm.tsv): the per-class table\n")
	b.WriteString("- [`" + gasRunDir + "/constants.txt`](" + repoURL + gasRunDir + "/constants.txt): `maxGasPerFuel`, intercept, `DefaultCycles`, `MaxCycles`, derived from the receipts of the same run\n")
	b.WriteString("- [`" + gasRunDir + "/receipts.tsv`](" + repoURL + gasRunDir + "/receipts.tsv) and [`" + gasRunDir + "/p1d/receipts.tsv`](" + repoURL + gasRunDir + "/p1d/receipts.tsv): every transaction above, with the raw `gnokey` output beside them\n\n")
	b.WriteString("[Home](" + link("") + ")\n\n---\n\n" + footer())
	return b.String()
}

// group formats n with thousands separators: 49755036 -> "49,755,036".
func atoiOr0(s string) int {
	n, err := strconv.Atoi(s)
	if err != nil {
		return 0
	}
	return n
}

func group(n int) string {
	s := strconv.Itoa(n)
	neg := strings.HasPrefix(s, "-")
	if neg {
		s = s[1:]
	}
	for i := len(s) - 3; i > 0; i -= 3 {
		s = s[:i] + "," + s[i:]
	}
	if neg {
		return "-" + s
	}
	return s
}
