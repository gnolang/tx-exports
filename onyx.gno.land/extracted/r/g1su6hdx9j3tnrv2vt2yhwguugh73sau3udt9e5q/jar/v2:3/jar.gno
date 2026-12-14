// Package jar is version 2 of the savings jar. It records the block of each
// jar's last change. It takes over v1's jars and coins with a Molt Sink, the
// same way v1 took over v1's, and holds a Molt Source for the version after.
package jar

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/molt/v0"
	"gno.land/p/nt/avl/v0"
	jarv1 "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v1"
)

const (
	self        = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v2"
	predecessor = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v1"

	admin address = "g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q"

	minDeposit     = 1_000
	maxNote        = 80
	noticeBlocks   = 30
	deadlineBlocks = 120
)

// Jar is one user's savings. Updated is new in v2.
type Jar struct {
	Amount  int64 // ugnot
	Opened  int64 // block height of the first deposit
	Goal    int64 // ugnot, 0 when unset
	Updated int64 // block height of the last change
	Note    string
}

var (
	jars  = avl.NewTree() // address -> *Jar
	total int64
	snk   *molt.Sink   // takes over v1
	src   *molt.Source // hands over to a later version
)

func init(cur realm) {
	snk = molt.NewSink(0, cur, predecessor, importer{})
	src = molt.NewSource(0, cur, exporter{}, snk, noticeBlocks, deadlineBlocks)
}

// Pull copies up to max records from v1. Anyone can call it once v1's
// notice period is over.
func Pull(cur realm, max int) int {
	return snk.Ingest(0, cur, jarv1.Export(cross(cur), max))
}

// Ready checks this version in with v1 once v1 has announced it, which
// starts the notice period. Anyone can call it.
func Ready(cur realm) {
	jarv1.CheckIn(cross(cur))
}

// Finish seals v1, receives its coins, and opens this version if the count,
// the digest and the coins match v1's. Anyone can call it.
func Finish(cur realm) {
	snk.Finish(0, cur, func() (int, string, int64) { return jarv1.Seal(cross(cur)) })
}

// Deposit adds the GNOT sent with the call to the caller's jar.
func Deposit(cur realm, note string) {
	assertOpen()
	// These two checks go together (effective-gno, "Verifying inbound Coin
	// payments"): only a direct call from a user guarantees that the coins
	// in OriginSend landed in this realm.
	if !cur.Previous().IsUserCall() {
		panic("jar: call Deposit directly from your wallet")
	}
	amount := unsafe.OriginSend().AmountOf("ugnot")
	if amount < minDeposit {
		panic("jar: send at least " + strconv.Itoa(minDeposit) + "ugnot with the call")
	}
	if len(note) > maxNote {
		panic("jar: note too long")
	}
	caller := cur.Previous().Address()
	j := get(caller)
	if j == nil {
		j = &Jar{Opened: runtime.ChainHeight()}
		jars.Set(caller.String(), j)
	}
	j.Amount += amount
	j.Updated = runtime.ChainHeight()
	if note != "" {
		j.Note = note
	}
	total += amount
	chain.Emit("Deposit", "jar", caller.String(), "amount", strconv.FormatInt(amount, 10))
}

// Withdraw sends amount ugnot from the caller's jar back to the caller.
func Withdraw(cur realm, amount int64) {
	assertOpen()
	caller := cur.Previous().Address()
	j := get(caller)
	if j == nil || amount <= 0 || amount > j.Amount {
		panic("jar: nothing to withdraw, or more than the jar holds")
	}
	j.Amount -= amount
	j.Updated = runtime.ChainHeight()
	total -= amount
	if j.Amount == 0 {
		jars.Remove(caller.String())
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), caller, chain.Coins{{"ugnot", amount}})
	chain.Emit("Withdraw", "jar", caller.String(), "amount", strconv.FormatInt(amount, 10))
}

// SetNote changes the note on the caller's jar.
func SetNote(cur realm, note string) {
	assertOpen()
	if len(note) > maxNote {
		panic("jar: note too long")
	}
	j := mustJar(cur)
	j.Note = note
	j.Updated = runtime.ChainHeight()
}

// SetGoal sets how many ugnot the caller is saving towards. 0 clears it.
func SetGoal(cur realm, goal int64) {
	assertOpen()
	if goal < 0 {
		panic("jar: goal must not be negative")
	}
	j := mustJar(cur)
	j.Goal = goal
	j.Updated = runtime.ChainHeight()
}

// Announce, Cancel, CheckIn, Export, Seal and Thaw let this version move on
// to the next one, exactly as v1 moved here. Announce is refused until this
// version has opened.
func Announce(cur realm, successor, note string) {
	assertAdmin(cur)
	src.Announce(0, cur, successor, note)
}

func Cancel(cur realm) {
	assertAdmin(cur)
	src.Cancel(0, cur)
}

func CheckIn(cur realm) { src.CheckIn(0, cur) }

func Export(cur realm, max int) string { return src.Export(0, cur, max) }

func Seal(cur realm) (count int, digest string, coins int64) { return src.Seal(0, cur) }

func Thaw(cur realm) { src.Thaw(0, cur) }

// Status says where this version stands: pending or importing while it
// takes over v1, then live, announced, frozen or moved, like v1.
func Status() string {
	if snk.State() != molt.Open {
		return snk.State().String()
	}
	return src.State().String()
}

// Move is the state of both moves as JSON, for clients:
// {"in": the sink that took over v1, "out": the source for the next version}.
func Move() string { return `{"in":` + snk.JSON() + `,"out":` + src.JSON() + `}` }

// Successor, ExportFrom and Copied describe the move to the next version,
// for that version's page.
func Successor() string         { return src.Successor() }
func ExportFrom() int64         { return src.ExportFrom() }
func Copied() (done, total int) { return src.Cursor(), src.Total() }

func assertOpen() {
	snk.AssertLive()
	src.AssertWritable()
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("jar: admin only")
	}
}

func get(addr address) *Jar {
	v := jars.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*Jar)
}

func mustJar(cur realm) *Jar {
	j := get(cur.Previous().Address())
	if j == nil {
		panic("jar: no jar")
	}
	return j
}

// importer stores v1's records in v2's data model, and rebuilds them in
// v1's encoding ("<amount>:<opened>:<goal>:<note>") for Molt's check. A
// moved jar's last change is the block it arrived.
type importer struct{}

func (importer) Put(key, value string) {
	addr, ok := strings.CutPrefix(key, "jar/")
	if !ok {
		panic("jar: unexpected record " + key)
	}
	parts := strings.SplitN(value, ":", 4)
	if len(parts) != 4 {
		panic("jar: malformed record " + key)
	}
	j := &Jar{Amount: atoi64(parts[0]), Opened: atoi64(parts[1]), Goal: atoi64(parts[2]),
		Updated: runtime.ChainHeight(), Note: parts[3]}
	jars.Set(addr, j)
	total += j.Amount
}

func (importer) Get(key string) (string, bool) {
	addr, ok := strings.CutPrefix(key, "jar/")
	if !ok {
		return "", false
	}
	v := jars.Get(addr)
	if v == nil {
		return "", false
	}
	j := v.(*Jar)
	return strconv.FormatInt(j.Amount, 10) + ":" + strconv.FormatInt(j.Opened, 10) + ":" +
		strconv.FormatInt(j.Goal, 10) + ":" + j.Note, true
}

func (importer) Len() int { return jars.Size() }

func (importer) Escrow() int64 { return total }

// exporter hands v2's jars to a later version:
//
//	key   "jar/<address>"
//	value "<amount>:<opened>:<goal>:<updated>:<note>"
type exporter struct{}

func (exporter) Len() int { return jars.Size() }

func (exporter) At(i int) (key, value string) {
	addr, v := jars.GetByIndex(i)
	j := v.(*Jar)
	return "jar/" + addr, strconv.FormatInt(j.Amount, 10) + ":" + strconv.FormatInt(j.Opened, 10) + ":" +
		strconv.FormatInt(j.Goal, 10) + ":" + strconv.FormatInt(j.Updated, 10) + ":" + j.Note
}

func (exporter) Escrow() int64 { return total }

func atoi64(s string) int64 {
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil || n < 0 {
		panic("jar: bad number " + s)
	}
	return n
}

// Render shows the jars with their goals, the forms to use them, and where
// this version's state came from.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Jar v2\n\n")
	b.WriteString("Put GNOT in a jar with a note, set a goal, and take it out whenever you like. " +
		"New in v2: each jar shows the block of its last change.\n\n")
	stopped := snk.State() != molt.Open && jarv1.Stopped(self)
	if stopped {
		b.WriteString("> [!CAUTION]\n> **Stopped.** v1's deadline passed before this version could finish, and " +
			"v1 was thawed. This version can never take over v1. Any jars below are a partial copy with no coins behind them.\n\n")
	} else {
		b.WriteString(snk.Banner("jar"))
	}
	b.WriteString(src.Banner("jar"))
	if snk.State() != molt.Open && !stopped {
		moveIn(&b)
	}

	if src.State() == molt.Moved {
		b.WriteString("## Jars when they moved\n\n")
	} else {
		b.WriteString("## Jars\n\n")
	}
	if jars.Size() == 0 {
		b.WriteString("No jars yet.\n\n")
	} else {
		b.WriteString("| Owner | Saved | Goal | Last change | Note |\n| --- | --- | --- | --- | --- |\n")
		jars.Iterate("", "", func(addr string, v any) bool {
			j := v.(*Jar)
			b.WriteString("| " + addr + " | " + gnot(j.Amount) + " | " + progress(j) + " | " + strconv.FormatInt(j.Updated, 10) + " | " + cell(j.Note) + " |\n")
			return false
		})
		// Before Finish the coins are still in the old version, so only an
		// open version that has not moved on says what its jars hold.
		if src.State() == molt.Moved || snk.State() != molt.Open {
			b.WriteString("\n")
		} else {
			b.WriteString("\n" + holding(jars.Size(), total) + "\n\n")
		}
	}

	if snk.State() == molt.Open && (src.State() == molt.Live || src.State() == molt.Announced) {
		b.WriteString("## Use it\n\n")
		b.WriteString("Deposit sends GNOT with the call, so use your wallet or gnokey:\n\n")
		b.WriteString(depositCommand())
		b.WriteString("<gno-form exec=\"SetGoal\">\n  <gno-input name=\"goal\" type=\"number\" placeholder=\"ugnot\" description=\"What you are saving towards, in ugnot (1 GNOT = 1000000 ugnot)\" />\n</gno-form>\n\n")
		b.WriteString("<gno-form exec=\"Withdraw\">\n  <gno-input name=\"amount\" type=\"number\" placeholder=\"ugnot\" description=\"Take ugnot out of your jar (1 GNOT = 1000000 ugnot)\" />\n</gno-form>\n\n")
		b.WriteString("<gno-form exec=\"SetNote\">\n  <gno-input name=\"note\" placeholder=\"What are you saving for?\" />\n</gno-form>\n\n")
	}
	if src.State() == molt.Frozen && runtime.ChainHeight() >= src.ThawFrom() {
		b.WriteString("## Reopen\n\nThe move missed its deadline. Anyone can reopen this realm:\n\n<gno-form exec=\"Thaw\">\n</gno-form>\n\n")
	}
	return b.String()
}

// moveIn shows the next step of the move from v1, with the form for it.
// Every step can be run by anyone.
func moveIn(b *strings.Builder) {
	b.WriteString("## Move in\n\n")
	h := runtime.ChainHeight()
	switch {
	case jarv1.Successor() != self:
		b.WriteString("Waiting for v1 to announce this version.\n\n")
	case jarv1.Status() == "announced" && jarv1.ExportFrom() == 0:
		b.WriteString("v1 has announced this version. Check it in to start the notice period:\n\n")
		b.WriteString("<gno-form exec=\"Ready\">\n</gno-form>\n\n")
	case jarv1.Status() == "announced" && h < jarv1.ExportFrom():
		b.WriteString("Checked in. The notice period ends at block " + strconv.FormatInt(jarv1.ExportFrom(), 10) +
			", in " + strconv.FormatInt(jarv1.ExportFrom()-h, 10) + " blocks. Then anyone can copy the jars.\n\n")
	default:
		done, all := jarv1.Copied()
		switch {
		case jarv1.Status() == "announced":
			b.WriteString("The notice period is over. Copy the jars, up to 100 per call:\n\n")
		case done < all:
			b.WriteString(strconv.Itoa(done) + " of " + strconv.Itoa(all) + " jars copied. Copy the rest, up to 100 per call:\n\n")
		default:
			b.WriteString("All jars are copied. `Finish` checks the copy against v1 and opens this version:\n\n")
			b.WriteString("<gno-form exec=\"Finish\">\n</gno-form>\n\n")
			return
		}
		b.WriteString("<gno-form exec=\"Pull\">\n  <gno-input name=\"max\" type=\"number\" value=\"50\" description=\"Jars per call\" />\n</gno-form>\n\n")
	}
}

func progress(j *Jar) string {
	if j.Goal == 0 {
		return "no goal"
	}
	pct := j.Amount * 100 / j.Goal
	if pct > 100 {
		pct = 100
	}
	filled := int(pct / 10)
	return strings.Repeat("▓", filled) + strings.Repeat("░", 10-filled) + " " + strconv.FormatInt(pct, 10) + "% of " + gnot(j.Goal)
}

func gnot(ugnot int64) string {
	s := strconv.FormatInt(ugnot/1_000_000, 10)
	if frac := ugnot % 1_000_000; frac != 0 {
		s += "." + strings.TrimRight(strconv.FormatInt(frac+1_000_000, 10)[1:], "0")
	}
	return s + " GNOT"
}

// cell escapes a user's text for a table cell, so it can't add links,
// images or markup to the page.
func cell(s string) string {
	return strings.NewReplacer("\\", "\\\\", "|", "\\|", "\n", " ", "<", "&lt;", "[", "\\[", "]", "\\]", "`", "\\`", "*", "\\*", "_", "\\_").Replace(s)
}

func holding(n int, ugnot int64) string {
	if n == 1 {
		return "1 jar holds " + gnot(ugnot) + "."
	}
	return strconv.Itoa(n) + " jars hold " + gnot(ugnot) + "."
}

func depositCommand() string {
	return "```\ngnokey maketx call \\\n" +
		"  -pkgpath " + self + " \\\n" +
		"  -func Deposit -args \"my note\" -send 1000000ugnot \\\n" +
		"  -gas-fee 100000ugnot -gas-wanted 20000000 -broadcast \\\n" +
		"  -chainid " + runtime.ChainID() + " -remote " + remote() + " \\\n" +
		"  YOURKEY\n```\n\n"
}

// remote is the public RPC of the chain this realm runs on.
func remote() string {
	switch runtime.ChainID() {
	case "gnoland-1":
		return "https://rpc.gno.land:443"
	case "onyx-1":
		return "https://rpc.onyx.testnets.gno.land:443"
	}
	return "127.0.0.1:26657"
}
