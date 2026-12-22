package crowdpad

import (
	"chain/markdown"
	"chain/runtime"
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"

	chip8 "gno.land/p/nym-crowdpad001/dev1/chip8/v0"
)

const faucetURL = "https://faucet.gno.land"

// keypadRows is the COSMAC VIP hex keypad layout.
var keypadRows = [4][4]int{{1, 2, 3, 0xC}, {4, 5, 6, 0xD}, {7, 8, 9, 0xE}, {0xA, 0, 0xB, 0xF}}

// Render serves the realm's pages:
//
//	""                 home: hero, how it works, exhibit, shared arcade, positions wall, start a machine, gallery
//	"m/<id>[?preview=k]" a machine: screen, status, fork, preview, keypad, registers
//	"rom/<id>[?page=]" a ROM: metadata, disassembly, hexdump
//	"owner?addr=g1..." an address's machines
//	"gas"              measured gas: per opcode class, per tx, receipts
func Render(path string) string {
	route, query, _ := strings.Cut(path, "?")
	switch {
	case route == "":
		return renderHome(query)
	case strings.HasPrefix(route, "m/"):
		return renderMachine(strings.TrimPrefix(route, "m/"), query)
	case strings.HasPrefix(route, "rom/"):
		return renderRom(strings.TrimPrefix(route, "rom/"), query)
	case route == "owner":
		return renderOwner(queryValue(query, "addr"))
	case route == "gas":
		return renderGas()
	}
	return "# Not found\n\nNo page " + sanitize.InlineCode(clip(path, 60)) + ". [Home](" + link("") + ")\n"
}

// --- home ---

func renderHome(query string) string {
	var b strings.Builder
	b.WriteString("# Crowdpad\n\n")
	b.WriteString("A CHIP-8 computer inside a Gno realm. Fork anyone's game and keep playing from where they stopped.\n\n")
	warned := false // the gnokey fee warning goes once per page, under the first button
	writeHero(&b, &warned)
	writeHow(&b)

	writeExhibit(&b, &warned)
	writeSharedBlock(&b, &warned)

	writeWall(&b, &warned)

	b.WriteString("## Start your own machine\n\n")
	b.WriteString("Pick a ROM. `New` creates a machine you own and boots it to its first frame. " + costLine() + "\n\n")
	warnOnce(&b, &warned)
	n := 0
	listed.IterateByOffset(0, 8, func(_ string, v any) bool {
		r := v.(*Rom)
		b.WriteString(`<gno-button href="` + tx("New", "romID", r.ID) + `" label="New · ` + buttonText(r.Name) + `" /> `)
		n++
		return false
	})
	if n == 0 {
		b.WriteString("No reviewed ROM yet.")
	}
	b.WriteString("\n\n")

	b.WriteString("### Find my machines\n\n")
	b.WriteString("<gno-form path=\"owner\">\n  <gno-input name=\"addr\" placeholder=\"g1... (your address)\" />\n</gno-form>\n\n")

	renderGallery(&b, query)
	b.WriteString("---\n\n" + footer())
	return b.String()
}

func renderGallery(b *strings.Builder, query string) {
	page := queryInt(query, "page", 1)
	total := listed.Size()
	pages := (total + galleryPageSize - 1) / galleryPageSize
	if pages < 1 {
		pages = 1
	}
	if page > pages {
		page = pages
	}
	b.WriteString("## ROM gallery\n\n")
	if total == 0 {
		b.WriteString("Empty.\n\n")
	} else {
		b.WriteString("| ROM | Author | Licence | Profile | Size | Started |\n|---|---|---|---|--:|--:|\n")
		listed.IterateByOffset((page-1)*galleryPageSize, galleryPageSize, func(_ string, v any) bool {
			r := v.(*Rom)
			b.WriteString("| [" + sanitize.TableCell(r.Name) + "](" + link("rom/"+r.ID) + ") | " +
				sanitize.TableCell(r.Author) + " | " + sanitize.TableCell(r.Licence) + " | " + r.Profile + " | " +
				strconv.Itoa(len(r.Bytes)) + " B | " + strconv.Itoa(r.Plays) + " |\n")
			return false
		})
		b.WriteString("\n")
		if pages > 1 {
			b.WriteString("Page " + strconv.Itoa(page) + " of " + strconv.Itoa(pages))
			if page > 1 {
				b.WriteString(" · [previous](" + link("?page="+strconv.Itoa(page-1)) + ")")
			}
			if page < pages {
				b.WriteString(" · [next](" + link("?page="+strconv.Itoa(page+1)) + ")")
			}
			b.WriteString("\n\n")
		}
	}
	if n := pending.Size(); n > 0 {
		b.WriteString("### Unreviewed uploads\n\nText only until the admin reviews them; only the uploader (and the admin) can run one. Newest first.\n\n")
		pending.ReverseIterateByOffset(0, 20, func(_ string, v any) bool {
			r := v.(*Rom)
			b.WriteString("- [ROM " + r.ID + "](" + link("rom/"+r.ID) + "): " + sanitize.InlineText(r.Name) +
				" by " + sanitize.InlineText(r.Author) + " (" + sanitize.InlineText(r.Licence) + ")\n")
			return false
		})
		if n > 20 {
			b.WriteString("- and " + strconv.Itoa(n-20) + " older\n")
		}
		b.WriteString("\n")
	}
}

// --- machine ---

func renderMachine(id, query string) string {
	v := findBox(id)
	ok := v != nil
	if !ok {
		return "# Not found\n\nNo machine " + sanitize.InlineCode(clip(id, 20)) + ". [Home](" + link("") + ")\n"
	}
	bx := v.(*Box)
	r := romOf(bx)
	m := bx.machine()
	var b strings.Builder
	b.WriteString("# Crowdpad · machine " + bx.ID + " · " + romName(r) + "\n\n")
	b.WriteString(screen(bx, m, "machine "+bx.ID) + "\n\n")
	b.WriteString(statusLine(bx, m) + "\n\n")
	b.WriteString("Frame `" + m.FrameHash()[:16] + "` · bright = drawn by the last tx, amber = unchanged, hollow = erased by it. Bezel: that tx's height and the frame hash, in this machine's own font (0x050).\n\n")

	b.WriteString(`<gno-button href="` + tx("Fork", "id", bx.ID, "into", "") + `" label="Fork this position" /> ` +
		"Anyone can fork: you get your own copy of this exact state and play on. " + depositNote() + "\n\n" + signBox() + "\n\n")
	if m.State == chip8.Halted && m.V[0] == 1 {
		b.WriteString("Share this finish (triple-click the quote to select it):\n\n" + shareLine(bx, m))
	} else {
		b.WriteString("Share this position (triple-click the quote to select it):\n\n" + shareLine(bx, m))
	}
	writeForkOver(&b, bx)
	writePreview(&b, bx, m, query)

	sh := isShared(bx)
	if bx.ID == exhibit && !sh {
		// The exhibit stays put so everyone forks the same position; only the admin's scripts advance it, so a keypad,
		// Run, Reset or custom press here would revert for every visitor.
		b.WriteString("### Fork-only\n\n")
		b.WriteString("This is the exhibit: it stays at this position so everyone forks the same one, and only the admin can advance it. " +
			"Fork it above and press on your fork, or try keys for free with the preview above.\n\n")
		if stopped(m) {
			b.WriteString("It is **" + stateWord(bx, m) + "**. " + finishLine(bx, m) + "\n\n")
		}
		writeRegisters(&b, m)
		writeNext(&b, m)
		b.WriteString("Owner " + short(bx.Owner) + " (the admin) · " + plural(bx.Moves, "move") + " · " + plural(bx.Forks, "fork"))
		if r != nil {
			b.WriteString(" · ROM [" + sanitize.InlineText(r.Name) + "](" + link("rom/"+r.ID) + "), " + sanitize.InlineText(r.Licence))
		}
		b.WriteString("\n\n---\n\n" + footer())
		return b.String()
	}
	if sh {
		b.WriteString("### Shared arcade: anyone can press\n\n")
		b.WriteString(sharedRules() + "\n\n")
	} else {
		b.WriteString("### Owner controls\n\n")
		b.WriteString("Only " + short(bx.Owner) + " can press this machine. Other wallets: fork it first.\n\n")
	}
	if stopped(m) {
		// No keypad, Run or custom press here: each would revert (mustRunning, mustSharedPress).
		b.WriteString("This machine is **" + stateWord(bx, m) + "**. " + finishLine(bx, m))
		if sh {
			b.WriteString("Keys do nothing until someone resets it (anyone can).\n\n")
			b.WriteString(`<gno-button href="` + tx("Reset", "id", bx.ID, "romID", "") + `" label="Reset the arcade" variant="outline caution" />` + "\n\n")
		} else {
			b.WriteString("Keys do nothing until its owner resets it.\n\n")
			b.WriteString(`<gno-button href="` + tx("Reset", "id", bx.ID, "romID", "") + `" label="Reset" variant="outline caution" />` + "\n\n")
		}
	} else {
		capCycles := maxCycles
		writeKeypad(&b, bx, r)
		if sh {
			capCycles = defaultCycles
			b.WriteString("Each key holds the key down for up to 6 frames, releases it and runs up to " +
				strconv.Itoa(defaultCycles) + " cycles in one transaction.\n\n")
		} else {
			b.WriteString("Each key holds the key down for up to 6 frames, releases it and runs " +
				strconv.Itoa(defaultCycles) + " cycles in one transaction.\n\n")
			b.WriteString(`<gno-button href="` + tx("Run", "id", bx.ID, "cycles", strconv.Itoa(defaultCycles)) + `" label="Run ▸" variant="outline" /> ` +
				`<gno-button href="` + tx("Reset", "id", bx.ID, "romID", "") + `" label="Reset" variant="outline caution" />` + "\n\n")
		}
		b.WriteString("<gno-frame>\n\n#### Custom press\n\n")
		b.WriteString("<gno-form exec=\"Press\">\n")
		b.WriteString("  <gno-input name=\"id\" value=\"" + bx.ID + "\" readonly=\"true\" />\n")
		for _, row := range keypadRows {
			for _, k := range row {
				attrs := ""
				if k == 1 {
					attrs = ` description="Key"`
				}
				if k == 5 {
					attrs += ` selected="true"`
				}
				b.WriteString("  <gno-select name=\"key\" value=\"" + strconv.Itoa(k) + "\"" + attrs + " />\n")
			}
		}
		desc := "Cycles in this batch (1-" + strconv.Itoa(capCycles) + ")"
		if capCycles > defaultCycles {
			desc += ". The recommended -gas-wanted " + pressGasWanted + " covers " + strconv.Itoa(defaultCycles) +
				" cycles; a larger batch needs up to " + group(gasIntercept) + " + cycles x " + group(gasMaxPerFuel) + " gas, so " +
				strconv.Itoa(capCycles) + " cycles can need " + group(gasIntercept+capCycles*gasMaxPerFuel) + ", more than the 1,000,000,000 gnoweb's printed command asks for (see the gas page)"
		}
		b.WriteString("  <gno-input name=\"cycles\" value=\"" + strconv.Itoa(defaultCycles) + "\" description=\"" + desc + "\" />\n")
		b.WriteString("</gno-form>\n\n")
		b.WriteString("</gno-frame>\n\n")
		b.WriteString(gasNote(bx.ID))
	}

	writeRegisters(&b, m)
	writeNext(&b, m)

	if sh {
		b.WriteString("Shared arcade (the realm owns it) · " + plural(bx.Moves, "move") + " · " + plural(bx.Forks, "fork"))
	} else {
		b.WriteString("Owner " + short(bx.Owner) + " · " + plural(bx.Moves, "move") + " · " + plural(bx.Forks, "fork"))
	}
	if bx.ForkedFrom != "" {
		b.WriteString(" · forked from [machine " + bx.ForkedFrom + "](" + link("m/"+bx.ForkedFrom) + ")")
		if v := machines.Get(key(bx.ForkedFrom)); v != nil { // credit the author of the position
			if src := v.(*Box); isShared(src) {
				b.WriteString(" (the shared arcade)")
			} else {
				b.WriteString(" by " + short(src.Owner))
			}
		}
	}
	if r != nil {
		b.WriteString(" · ROM [" + sanitize.InlineText(r.Name) + "](" + link("rom/"+r.ID) + "), " + sanitize.InlineText(r.Licence))
	}
	b.WriteString("\n\n\"Forks\" counts forks into a new machine; forking over one of your own machines does not add to it.")
	b.WriteString("\n\n---\n\n" + footer())
	return b.String()
}

// writeForkOver is the Fork form with an "into" field: once an address owns
// 4 machines, a plain Fork panics at the cap, and this is the way on (fork
// over one of your own machines, no new deposit).
func writeForkOver(b *strings.Builder, bx *Box) {
	b.WriteString("<gno-frame>\n\n#### Fork over one of your machines\n\n")
	b.WriteString("Own " + strconv.Itoa(MaxMachinesPerAddress) + " machines already (the cap)? Put this position on one of them instead: no new deposit, that machine's old state is replaced.\n\n")
	b.WriteString("<gno-form exec=\"Fork\">\n")
	b.WriteString("  <gno-input name=\"id\" value=\"" + bx.ID + "\" readonly=\"true\" />\n")
	b.WriteString("  <gno-input name=\"into\" placeholder=\"id of a machine you own\" description=\"Your machine to overwrite\" />\n")
	b.WriteString("</gno-form>\n\n</gno-frame>\n\n")
}

// writeKeypad prints the 16 Press buttons; every keypad (machine page, shared
// arcade on the home page) goes through it. The fee warning is signBox, once per page.
func writeKeypad(b *strings.Builder, bx *Box, r *Rom) {
	for i, row := range keypadRows {
		b.WriteString("|")
		for _, k := range row {
			label := strings.ToUpper(strconv.FormatInt(int64(k), 16))
			label += keyLabel(r, k)
			b.WriteString(` <gno-button href="` + tx("Press", "id", bx.ID, "key", strconv.Itoa(k), "cycles", strconv.Itoa(defaultCycles)) +
				`" label="` + buttonText(label) + `" /> |`)
		}
		b.WriteString("\n")
		if i == 0 {
			b.WriteString("|:-:|:-:|:-:|:-:|\n")
		}
	}
	b.WriteString("\n")
}

func writeRegisters(b *strings.Builder, m *chip8.Machine) {
	b.WriteString("<gno-frame>\n\n### Registers\n\n```\n")
	for row := 0; row < 4; row++ {
		for col := 0; col < 4; col++ {
			i := row*4 + col
			if col > 0 {
				b.WriteString("  ")
			}
			b.WriteString("V" + hexDigit(i) + " " + hex2(m.V[i]))
		}
		b.WriteString("\n")
	}
	b.WriteString("I  " + hex3(m.I) + "   PC " + hex3(m.PC) + "   SP " + strconv.Itoa(int(m.SP)) + "\n")
	b.WriteString("DT " + hex2(m.DT) + "     ST " + hex2(m.ST) + "     cycle " + strconv.FormatUint(m.Cycle, 10) + "\n")
	b.WriteString("stack")
	if m.SP == 0 {
		b.WriteString(" empty")
	}
	for i := 0; i < int(m.SP) && i < chip8.StackDepth; i++ {
		b.WriteString(" " + hex3(m.Stack[i]))
	}
	b.WriteString("\n```\n\n")
	if m.ST > 0 {
		b.WriteString("Sound timer running: beep.\n\n")
	}
	b.WriteString("</gno-frame>\n\n")
}

func writeNext(b *strings.Builder, m *chip8.Machine) {
	b.WriteString("<gno-frame>\n\n### Next instructions\n\n```\n")
	pc := m.PC
	for i := 0; i < 4; i++ {
		a := (pc + uint16(2*i)) & 0x0FFF
		op := m.OpAt(a)
		line := hex3(a) + "  " + chip8.Hex4(op) + "  " + chip8.Disasm(op)
		if i == 0 {
			line = padRight(line, 28) + "<- PC"
		}
		b.WriteString(line + "\n")
	}
	b.WriteString("```\n\n</gno-frame>\n\n")
}

// --- ROM ---

func renderRom(id, query string) string {
	var v any
	if canonID(id) {
		v = roms.Get(key(id))
	}
	ok := v != nil
	if !ok {
		return "# Not found\n\nNo ROM " + sanitize.InlineCode(clip(id, 20)) + ". [Home](" + link("") + ")\n"
	}
	r := v.(*Rom)
	var b strings.Builder
	b.WriteString("# Crowdpad · ROM " + r.ID + " · " + romName(r) + "\n\n")
	state := "reviewed"
	switch {
	case r.Hidden:
		state = "hidden by the admin"
	case !r.Reviewed:
		state = "unreviewed (not checked by anyone)"
	}
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Author | " + sanitize.TableCell(r.Author) + " |\n")
	b.WriteString("| Licence | " + sanitize.TableCell(r.Licence) + " |\n")
	b.WriteString("| Quirk profile | " + r.Profile + " |\n")
	if r.KeyMap != "" {
		b.WriteString("| Key map | " + sanitize.TableCell(r.KeyMap) + " |\n")
	}
	b.WriteString("| Size | " + strconv.Itoa(len(r.Bytes)) + " bytes |\n")
	b.WriteString("| SHA-256 | `" + r.Hash + "` |\n")
	b.WriteString("| Uploaded | by " + short(r.Uploader) + " at height " + strconv.FormatInt(r.Height, 10) + " |\n")
	b.WriteString("| Started | " + strconv.Itoa(r.Plays) + " machines with New (forks and the arcade not counted) |\n")
	b.WriteString("| Status | " + state + " |\n\n")
	switch {
	case r.Hidden:
	case r.Reviewed:
		b.WriteString(`<gno-button href="` + tx("New", "romID", r.ID) + `" label="New machine from this ROM" /> ` + depositNote() + "\n\n" + signBox() + "\n\n")
	default:
		b.WriteString("Unreviewed: only its uploader (and the admin) can start a machine from it until the admin reviews it.\n\n")
	}

	writeBoard(&b, r, 10)

	rows := (len(r.Bytes) + 1) / 2
	pages := (rows + disasmPageRows - 1) / disasmPageRows
	page := queryInt(query, "page", 1)
	if page > pages {
		page = pages
	}
	b.WriteString("## Disassembly\n\nPage " + strconv.Itoa(page) + " of " + strconv.Itoa(pages) +
		". Data bytes disassemble too: CHIP-8 has no code/data split.\n\n```\n")
	for i := (page - 1) * disasmPageRows; i < rows && i < page*disasmPageRows; i++ {
		a := 2 * i
		op := uint16(r.Bytes[a]) << 8
		if a+1 < len(r.Bytes) {
			op |= uint16(r.Bytes[a+1])
		}
		b.WriteString(hex3(uint16(chip8.RomAddr+a)) + "  " + chip8.Hex4(op) + "  " + chip8.Disasm(op) + "\n")
	}
	b.WriteString("```\n\n")
	if pages > 1 {
		if page > 1 {
			b.WriteString("[previous page](" + link("rom/"+r.ID+"?page="+strconv.Itoa(page-1)) + ") ")
		}
		if page < pages {
			b.WriteString("[next page](" + link("rom/"+r.ID+"?page="+strconv.Itoa(page+1)) + ")")
		}
		b.WriteString("\n\n")
	}
	b.WriteString("## Hexdump\n\n```\n")
	for a := 0; a < len(r.Bytes); a += 16 {
		b.WriteString(hex3(uint16(chip8.RomAddr + a)))
		for j := a; j < a+16 && j < len(r.Bytes); j++ {
			b.WriteString(" " + hex2(r.Bytes[j]))
		}
		b.WriteString("\n")
	}
	b.WriteString("```\n\n---\n\n" + footer())
	return b.String()
}

// --- owner ---

func renderOwner(addr string) string {
	a := address(strings.TrimSpace(addr))
	if !a.IsValid() {
		return "# Find my machines\n\nThat is not a valid address. [Home](" + link("") + ")\n"
	}
	ids := ownerIDs(a)
	var b strings.Builder
	b.WriteString("# Machines of " + short(a) + "\n\n")
	if len(ids) == 0 {
		b.WriteString("None yet. [Start one](" + link("") + ").\n")
		return b.String()
	}
	b.WriteString("| Machine | ROM | Status | Moves |\n|---|---|---|--:|\n")
	for _, id := range ids {
		bx := mustBox(id)
		b.WriteString("| [" + id + "](" + link("m/"+id) + ") | " + romName(romOf(bx)) + " | " + stateWord(bx, bx.machine()) + " | " + strconv.Itoa(bx.Moves) + " |\n")
	}
	b.WriteString("\n" + strconv.Itoa(len(ids)) + " of " + strconv.Itoa(MaxMachinesPerAddress) + " machines. [Home](" + link("") + ")\n")
	return b.String()
}

// --- pieces ---

// screen is the machine as the monitor of the home page's hero (monitorSVG):
// the framebuffer with the afterglow diff against Prev (bright = drawn by the
// last tx, hollow = erased by it), the last tx's height and the frame hash on
// the bezel, as a base64 SVG data URI.
func screen(bx *Box, m *chip8.Machine, alt string) string {
	svg := monitorSVG(m, bx.prevFB(), bx.LastTx)
	return "![" + alt + " screen](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func stateWord(bx *Box, m *chip8.Machine) string {
	switch m.State {
	case chip8.Halted:
		return "HALTED"
	case chip8.Trapped:
		return "TRAPPED: " + m.Fault.String() + " at " + hex3(m.FaultPC)
	}
	switch bx.LastStatus {
	case chip8.WaitingKey:
		return "WAITING KEY"
	case chip8.OutOfFuel:
		if isShared(bx) {
			return "OUT OF FUEL (press a key to continue)" // the shared arcade has no Run
		}
		return "OUT OF FUEL (resume with Run)"
	}
	return "RUNNING"
}

func statusLine(bx *Box, m *chip8.Machine) string {
	s := stateWord(bx, m) + " · cycle " + strconv.FormatUint(m.Cycle, 10) + " · last tx @ height " +
		strconv.FormatInt(bx.LastTx, 10) + " · " + plural(int(bx.LastUsed), "cycle")
	if k := m.LastKey; k >= 0 {
		if m.KeyRead {
			s += " · key " + hexDigit(int(k)) + " read"
		} else {
			s += " · key " + hexDigit(int(k)) + " not read (ROM busy), press again"
		}
	}
	return sanitize.InlineCode(s)
}

func romOf(bx *Box) *Rom {
	v := roms.Get(key(bx.RomID))
	ok := v != nil
	if !ok {
		return nil
	}
	return v.(*Rom)
}

func romName(r *Rom) string {
	if r == nil {
		return "(no ROM)"
	}
	return "“" + sanitize.InlineText(r.Name) + "”"
}

// buttonText makes s safe inside a gno-button label="..." attribute.
func buttonText(s string) string {
	s = markdown.StripBidiAndZeroWidth(s)
	return strings.Map(func(c rune) rune {
		switch c {
		case '"', '<', '>', '&', '\'', '`', '|':
			return -1
		}
		return c
	}, s)
}

func costLine() string {
	if runtime.ChainID() == "gnoland-1" {
		return depositNote() // mainnet has no faucet
	}
	return depositNote() + " No funds? Get testnet GNOT at the [faucet](" + faucetURL + ")."
}

// depositNote sits beside every New and Fork button: the measured storage deposit.
func depositNote() string {
	return "Storage deposit (paid on top of the fee): at most " + newDepositGNOT + " GNOT for New, " + forkDepositGNOT + " GNOT for Fork (the largest measured deposit plus 5 %)."
}

// signBox is the one fee warning per page (it used to sit beside every
// button). Every button here opens gnoweb's call page, whose printed gnokey
// command pays a fee of 1 GNOT (gnoweb's constant), charged in full whatever
// the tx uses; these are the measured flags. Reset reboots and stores the
// machine like New, so it takes the New pair; Run takes the press pair.
func signBox() string {
	return "**Signing with gnokey?** The Fork, key, Run, New and Reset buttons open gnoweb's call page, and the command it prints overpays: a 1 GNOT fee (`-gas-fee 1000000ugnot`, charged in full). " +
		"Use the measured flags. Keys and Run: `-gas-wanted " + pressGasWanted + " -gas-fee " + pressGasFee + "ugnot -max-deposit " + pressMaxDeposit + "ugnot`. " +
		"New, Fork and Reset: `-gas-wanted " + newGasWanted + " -gas-fee " + newGasFee + "ugnot -max-deposit " + machineMaxDeposit + "ugnot` ([gas](" + link("gas") + "))."
}

// warnOnce writes signBox the first time a home-page section with a button asks for it (the hero's Fork, if any).
func warnOnce(b *strings.Builder, warned *bool) {
	if !*warned {
		b.WriteString(signBox() + "\n\n")
		*warned = true
	}
}

func gasNote(id string) string {
	return "A press needs far less than gnoweb's printed `-gas-wanted 1_000_000_000`: the seed ROMs used " + typicalPressGas + " gas, and the costliest ROM measured " + worstPressGas + " at the default batch. " +
		"No new frame after a confirmed tx? Check the tx result: an out-of-gas tx reverts and the fee is still charged.\n\n" +
		"```\ngnokey maketx call \\\n  -pkgpath " + self + " \\\n  -func Press -args " + id + " -args 5 -args " + strconv.Itoa(defaultCycles) + " \\\n" +
		"  -gas-wanted " + pressGasWanted + " -gas-fee " + pressGasFee + "ugnot \\\n  -max-deposit " + pressMaxDeposit + "ugnot \\\n" +
		"  -broadcast -chainid " + runtime.ChainID() + " \\\n  -remote " + rpcHint() + " \\\n  YOURKEY\n```\n\n"
}

func footer() string {
	return "Crowdpad · CHIP-8 in a Gno realm · [gas](" + link("gas") + ") · [source](" + link("") + "$source) · interpreter `p/chip8` (pure, importable)\n"
}

// link returns an absolute gnoweb path into this realm: "" = home,
// "m/3" = a render route, "?page=2" = home with a query.
func link(route string) string {
	base := strings.TrimPrefix(self, "gno.land")
	if route == "" || route[0] == '?' || route[0] == '$' {
		return base + route
	}
	return base + ":" + route
}

func short(a address) string {
	s := a.String()
	if len(s) > 14 {
		return "`" + s[:8] + "…" + s[len(s)-4:] + "`"
	}
	return "`" + s + "`"
}

func plural(n int, word string) string {
	if n == 1 {
		return "1 " + word
	}
	return strconv.Itoa(n) + " " + word + "s"
}

func queryValue(query, key string) string {
	for _, kv := range strings.Split(query, "&") {
		k, v, _ := strings.Cut(kv, "=")
		if k == key {
			return v
		}
	}
	return ""
}

func queryInt(query, key string, def int) int {
	n, err := strconv.Atoi(queryValue(query, key))
	if err != nil || n < 1 {
		return def
	}
	return n
}

func padRight(s string, n int) string {
	for len(s) < n {
		s += " "
	}
	return s
}

const hexChars = "0123456789ABCDEF"

func hexDigit(i int) string { return string(hexChars[i&0xF]) }

func hex2(v uint8) string { return string([]byte{hexChars[v>>4], hexChars[v&0xF]}) }

// hex3 prints v as 0xNNN, or 0xNNNN when v > 0xFFF (I is not masked by FX1E).
func hex3(v uint16) string {
	if v > 0xFFF {
		return "0x" + string([]byte{hexChars[v>>12], hexChars[(v>>8)&0xF], hexChars[(v>>4)&0xF], hexChars[v&0xF]})
	}
	return "0x" + string([]byte{hexChars[(v>>8)&0xF], hexChars[(v>>4)&0xF], hexChars[v&0xF]})
}

// rpcHint is the RPC the printed gnokey command points at.
func rpcHint() string {
	if runtime.ChainID() == "gnoland-1" {
		return "https://rpc.gno.land:443"
	}
	if runtime.ChainID() == "onyx-1" {
		return "https://rpc.onyx.testnets.gno.land:443"
	}
	if runtime.ChainID() == "dev" {
		return "tcp://127.0.0.1:26657"
	}
	return "<RPC of chain " + runtime.ChainID() + ">" // an unknown chain id never prints a localhost RPC
}

// tx is a gnoweb transaction link ($help page prefilled) to fn in this realm.
func tx(fn string, args ...string) string {
	return txlink.Realm(self).Call(fn, args...)
}
