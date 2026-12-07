// Package sealview renders sealwax rounds as gnoweb markdown: phase
// timeline, countdown, progress and participant tables, plus a "seal
// helper" that shows users how to build their commitment.
//
// It only reads rounds (through value copies) and never mutates them.
package sealview

import (
	"strconv"
	"strings"

	"gno.land/p/g1d26su85r8rxtr4lwjz4vlecektqqknlet2ez60/sealwax/v1"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// Timeline renders the three phases with the current one highlighted.
func Timeline(p sealwax.Phase) string {
	steps := []string{"🔒 Commit", "🔓 Reveal", "🏁 Results"}
	out := make([]string, len(steps))
	for i, s := range steps {
		switch {
		case i == int(p):
			out[i] = "**" + s + " ◀ now**"
		case i < int(p):
			out[i] = "~~" + s + "~~"
		default:
			out[i] = s
		}
	}
	return strings.Join(out, " → ")
}

// Countdown formats a number of blocks with an approximate duration.
func Countdown(blocks, secsPerBlock int64) string {
	if blocks <= 0 {
		return "—"
	}
	s := Plural(blocks, "block")
	if secsPerBlock > 0 {
		s += " (≈ " + Duration(blocks*secsPerBlock) + ")"
	}
	return s
}

// Duration formats seconds as a short human duration.
func Duration(secs int64) string {
	switch {
	case secs < 60:
		return strconv.FormatInt(secs, 10) + " s"
	case secs < 3600:
		return strconv.FormatInt((secs+30)/60, 10) + " min"
	case secs < 48*3600:
		h := secs / 3600
		m := (secs % 3600) / 60
		if m == 0 {
			return strconv.FormatInt(h, 10) + " h"
		}
		return strconv.FormatInt(h, 10) + " h " + strconv.FormatInt(m, 10) + " min"
	}
	return strconv.FormatInt((secs+43200)/86400, 10) + " days"
}

// Plural formats "1 block" / "3 blocks".
func Plural(n int64, word string) string {
	s := strconv.FormatInt(n, 10) + " " + word
	if n != 1 {
		s += "s"
	}
	return s
}

// Progress renders a text progress bar such as "▰▰▰▱▱ 3/5".
func Progress(done, total, width int) string {
	if total <= 0 {
		return strings.Repeat("▱", width) + " 0/0"
	}
	if done > total {
		done = total
	}
	filled := done * width / total
	return strings.Repeat("▰", filled) + strings.Repeat("▱", width-filled) +
		" " + strconv.Itoa(done) + "/" + strconv.Itoa(total)
}

// ShortAddr abbreviates an address for tables.
func ShortAddr(a address) string {
	s := string(a)
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-5:]
}

// UserLink renders an abbreviated address. Plain text on purpose: links to
// user profile realms differ between networks.
func UserLink(a address) string {
	return "`" + ShortAddr(a) + "`"
}

// Status renders a compact status block for a round.
func Status(r *sealwax.Round, height, secsPerBlock int64) string {
	cfg := r.Config()
	p := r.PhaseAt(height)
	var b strings.Builder
	b.WriteString(Timeline(p) + "\n\n")
	b.WriteString("| Round | Status |\n|---|---|\n")
	switch p {
	case sealwax.PhaseCommit:
		b.WriteString("| Sealing closes | block " + i64(cfg.CommitEnd) + " — in " + Countdown(cfg.CommitEnd-height, secsPerBlock) + " |\n")
		b.WriteString("| Reveal window | blocks " + i64(cfg.CommitEnd) + "–" + i64(cfg.RevealEnd-1) + " |\n")
	case sealwax.PhaseReveal:
		b.WriteString("| Reveal closes | block " + i64(cfg.RevealEnd) + " — in " + Countdown(cfg.RevealEnd-height, secsPerBlock) + " |\n")
	default:
		b.WriteString("| Results | final — nothing can change any more |\n")
	}
	b.WriteString("| Sealed entries | " + strconv.Itoa(r.Size()) + " / max " + strconv.Itoa(cfg.MaxEntries) + " |\n")
	b.WriteString("| Opened | " + Progress(r.RevealedCount(), r.Size(), 10) + " |\n")
	b.WriteString("| Current block | " + i64(height) + " |\n")
	return b.String()
}

// ValueFormatter turns an opened entry into the table's "value" cell. The
// returned string is inserted as-is, so it must already be sanitized.
type ValueFormatter func(e sealwax.Entry) string

// EntriesTable renders participants in commit order. Values are shown only
// for opened entries, formatted by fv (nil = sanitized raw value).
func EntriesTable(r *sealwax.Round, height int64, valueHeader string, fv ValueFormatter) string {
	entries := r.Entries()
	if len(entries) == 0 {
		return "_No seals yet._\n"
	}
	closed := r.PhaseAt(height) == sealwax.PhaseClosed
	if valueHeader == "" {
		valueHeader = "Value"
	}
	var b strings.Builder
	b.WriteString("| # | Who | Sealed at | Status | " + valueHeader + " |\n|---|---|---|---|---|\n")
	for _, e := range entries {
		status := "🔒 sealed"
		val := "_hidden_"
		if e.Revealed {
			status = "✅ opened @" + i64(e.RevealedAt)
			if fv != nil {
				val = fv(e)
			} else {
				val = sanitize.TableCell(e.Value)
			}
		} else if closed {
			status = "❌ never opened"
			val = "_forfeited_"
		}
		b.WriteString("| " + strconv.Itoa(e.Seq) + " | " + UserLink(e.Who) + " | " + i64(e.CommittedAt) +
			" | " + status + " | " + val + " |\n")
	}
	return b.String()
}

// SealRecipe explains how to compute a seal locally for a round.
func SealRecipe(roundID, valueHint string) string {
	var b strings.Builder
	b.WriteString("Compute your seal **locally** (your value stays on your machine):\n\n")
	b.WriteString("```sh\n")
	b.WriteString("ROUND='" + roundID + "'\n")
	b.WriteString("ADDR=g1...           # the address that will send the transaction\n")
	b.WriteString("VALUE='" + valueHint + "'\n")
	b.WriteString("SALT=$(openssl rand -hex 16)   # keep it! you need it to reveal\n")
	b.WriteString("printf '%s' \"sealwax/v1|$ROUND|$ADDR|$(printf '%s' \"$VALUE\" | wc -c | tr -d ' ')|$VALUE|$SALT\" | shasum -a 256\n")
	b.WriteString("```\n")
	return b.String()
}

// SealHelper renders the result of the on-page seal calculator. The values
// travel to the gnoweb server you are browsing, so it is meant for demos and
// low-stakes rounds; SealRecipe is the private alternative.
func SealHelper(roundID string, who address, value, salt string) string {
	var b strings.Builder
	b.WriteString("> [!WARNING] Convenience calculator\n")
	b.WriteString("> The page is computed by the gnoweb node you are browsing, which therefore sees your value and salt. For anything that matters, compute the seal locally (recipe below).\n\n")
	switch {
	case !who.IsValid():
		b.WriteString("Enter the address that will send the transaction.\n")
	case !sealwax.ValidSalt(salt):
		b.WriteString("The salt must be 16–128 characters of `0-9 A-Z a-z - _` — e.g. the output of `openssl rand -hex 16`.\n")
	default:
		c := sealwax.Commitment(roundID, who, value, salt)
		b.WriteString("| Seal input | Value |\n|---|---|\n")
		b.WriteString("| Round | `" + roundID + "` |\n")
		b.WriteString("| Address | `" + string(who) + "` |\n")
		b.WriteString("| Value | " + sanitize.TableCell(value) + " |\n")
		b.WriteString("| Salt | `" + salt + "` |\n")
		b.WriteString("| **Seal** | `" + c + "` |\n\n")
		b.WriteString("Write down the value and the salt: they are the only way to open your seal.\n")
	}
	return b.String()
}

func i64(n int64) string { return strconv.FormatInt(n, 10) }

// GNOT formats an ugnot amount as GNOT, e.g. 1500000 -> "1.5 GNOT".
func GNOT(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		f := strconv.FormatInt(frac, 10)
		f = strings.Repeat("0", 6-len(f)) + f
		s += "." + strings.TrimRight(f, "0")
	}
	if neg {
		s = "-" + s
	}
	return s + " GNOT"
}
