package thaw

import (
	"strconv"
	"strings"

	sheet "gno.land/p/g1pw2490das7ve8khtfeewmmn0fgrhlkwusg9880/thaw"
)

const day = int64(86400)

// Render serves:
//
//	/r/.../thaw            the whole sheet: what is locked, what has been proven
//	/r/.../thaw:g1...      one address: proven allocation, locked, calendar
//	/r/.../thaw:recent     the latest proven rows
func Render(path string) string {
	path = strings.TrimSpace(path)
	switch {
	case path == "":
		return renderHome(now())
	case path == "recent":
		return renderRecent()
	case isAddr(path):
		return renderAddress(address(path), now())
	default:
		return "# Thaw\n\n`" + path + "` is not a gno.land address. [Back](" + link("") + ")\n"
	}
}

func link(sub string) string {
	if sub == "" {
		return "/r/g1pw2490das7ve8khtfeewmmn0fgrhlkwusg9880/thaw"
	}
	return "/r/g1pw2490das7ve8khtfeewmmn0fgrhlkwusg9880/thaw:" + sub
}

func renderHome(t int64) string {
	locked := LockedSupply(t)
	perDay := MainVestingUgnot / ((MainEnd - MainStart) / day)
	var b strings.Builder
	b.WriteString("# Thaw\n\n")
	b.WriteString("## " + gnot(locked) + " is still locked\n\n")
	b.WriteString("That is " + pct(locked, SheetTotalUgnot) + " of all GNOT. No realm can see it: `banker.GetCoins` reports " +
		"locked and spendable coins as one number ([gno#6235](https://github.com/gnolang/gno/issues/6235)).\n\n")
	b.WriteString("Thaw commits the whole genesis allocation, " + group(SheetRows) + " rows, as one 32-byte Merkle root. " +
		"Prove your row once and every realm can read your allocation, what is locked, and when it thaws.\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Genesis supply | " + gnot(SheetTotalUgnot) + " on " + group(SheetRows) + " accounts |\n")
	b.WriteString("| Vesting at genesis | " + gnot(SheetVestingUgnot) + " on " + group(SheetVestingRows) + " accounts |\n")
	b.WriteString("| Locked now | " + gnot(locked) + " (about) |\n")
	b.WriteString("| Thawing per day | about " + gnot(perDay) + " |\n")
	b.WriteString("| Fully thawed | " + date(MainEnd) + " |\n")
	b.WriteString("| Proven so far | " + group(int64(Count())) + " accounts, " + gnot(provenUgnot) + " |\n\n")
	b.WriteString("## Check an address\n\nAppend it to this page: `" + link("g1...") + "`. ")
	b.WriteString("To prove a row, open the [proof page](" + ProveURL + "): it finds your row, builds the proof in your browser and hands you the transaction.\n\n")
	b.WriteString("## For realms\n\n```go\nimport \"gno.land/r/g1pw2490das7ve8khtfeewmmn0fgrhlkwusg9880/thaw\"\n\nlocked, ok := thaw.LockedOf(addr)       // vesting-locked now\n" +
		"spend, ok := thaw.SpendableOf(addr)     // balance minus locked\nalloc, ok := thaw.AllocationOf(addr)    // genesis allocation\n" +
		"holder := thaw.IsProven(addr)          // a proven genesis holder\n```\n\n")
	b.WriteString("Core PR [gno#6549](https://github.com/gnolang/gno/pull/6549) proposes `banker.GetLockedCoins`, which returns what an " +
		"address has locked right now. Thaw covers what it leaves out: the genesis allocation, the schedule (`ScheduleOf`, and " +
		"`LockedAt` for any future time) and network totals (`LockedSupply`). Once it ships, a realm can check `thaw.LockedOf` against it.\n\n")
	b.WriteString("## Check it yourself\n\nRoot `" + Root + "` is built from [the genesis sheet](" + SheetURL + ") " +
		"(sha256 `" + SheetSHA256 + "`), the file mainnet was built from. There is no admin and no way to change the root. " +
		"[Recent proofs](" + link("recent") + ")\n")
	return b.String()
}

func renderAddress(addr address, t int64) string {
	rec, ok := lookup(addr)
	var b strings.Builder
	b.WriteString("# Thaw: " + short(addr) + "\n\n")
	if !ok {
		b.WriteString("`" + addr.String() + "` has not been proven yet.\n\n")
		b.WriteString("[Find its row and prove it](" + ProveURL + "/?addr=" + addr.String() + ") - anyone can, it is public data.\n\n")
		b.WriteString("[Back](" + link("") + ")\n")
		return b.String()
	}
	r := rec.row
	locked := r.Locked(t)
	b.WriteString("`" + addr.String() + "` - proven at block " + strconv.FormatInt(rec.height, 10) + "\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Genesis allocation | " + gnot(r.Total) + " |\n")
	if r.Vesting == 0 {
		b.WriteString("| Vesting | none: everything was liquid at genesis |\n\n")
		b.WriteString("[Back](" + link("") + ")\n")
		return b.String()
	}
	b.WriteString("| Vesting at genesis | " + gnot(r.Vesting) + " |\n")
	b.WriteString("| Locked now | **" + gnot(locked) + "** (" + pct(locked, r.Vesting) + " of the schedule) |\n")
	if onMainnet() {
		b.WriteString("| Balance now | " + gnot(balanceOf(addr)) + " |\n")
		b.WriteString("| Can move now | **" + gnot(r.Spendable(balanceOf(addr), t)) + "** |\n")
	}
	if r.Delayed {
		b.WriteString("| Unlocks | all at once on " + date(r.End) + " (a cliff) |\n\n")
	} else {
		perDay := r.ThawedBetween(r.Start, r.Start+day)
		b.WriteString("| Thaws per day | " + gnot(perDay) + " |\n")
		b.WriteString("| Fully thawed | " + date(r.End) + " |\n\n")
		b.WriteString(calendar(r, t))
	}
	if !onMainnet() {
		b.WriteString("Balances on this chain are not the genesis account's, so \"can move now\" is shown on mainnet only.\n\n")
	}
	b.WriteString("[Back](" + link("") + ")\n")
	return b.String()
}

// calendar lists the next quarters of the schedule: how much unlocks in each and
// what is still locked at the end of it.
func calendar(r sheet.Row, t int64) string {
	var b strings.Builder
	b.WriteString("## Unlock calendar\n\n| Until | Unlocks | Still locked |\n|---|---:|---:|\n")
	from := t
	if from < r.Start {
		from = r.Start
	}
	for i := 0; i < 8 && from < r.End; i++ {
		to := from + 91*day
		if to > r.End {
			to = r.End
		}
		b.WriteString("| " + date(to) + " | " + gnot(r.ThawedBetween(from, to)) + " | " + gnot(r.Locked(to)) + " |\n")
		from = to
	}
	b.WriteString("\n")
	return b.String()
}

func renderRecent() string {
	var b strings.Builder
	b.WriteString("# Thaw: recent proofs\n\n")
	if len(order) == 0 {
		b.WriteString("No rows proven yet. [Prove yours](" + ProveURL + ").\n")
		return b.String()
	}
	b.WriteString("| Address | Genesis allocation | Proven by | Block |\n|---|---:|---|---:|\n")
	for i := len(order) - 1; i >= 0 && i >= len(order)-20; i-- {
		rec, _ := lookup(order[i])
		b.WriteString("| [" + short(order[i]) + "](" + link(order[i].String()) + ") | " + gnot(rec.row.Total) +
			" | " + short(rec.by) + " | " + strconv.FormatInt(rec.height, 10) + " |\n")
	}
	b.WriteString("\n[Back](" + link("") + ")\n")
	return b.String()
}
