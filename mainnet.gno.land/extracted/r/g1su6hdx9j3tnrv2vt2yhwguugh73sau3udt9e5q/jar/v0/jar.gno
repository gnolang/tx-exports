// Package jar is a savings jar: put GNOT in a jar with a note, take it out
// whenever you like. This is version 0. It holds a Molt Source, so it can
// hand its jars and coins to a later version.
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
)

const (
	self = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0"

	// admin decides when the jar moves to a new version.
	admin address = "g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q"

	minDeposit = 1_000
	maxNote    = 80

	// Short windows so the demo runs in minutes on a testnet. A realm that
	// holds real funds would give users days.
	noticeBlocks   = 30
	deadlineBlocks = 120
)

// Jar is one user's savings.
type Jar struct {
	Amount int64 // ugnot
	Opened int64 // block height of the first deposit
	Note   string
}

var (
	jars  = avl.NewTree() // address -> *Jar
	total int64           // ugnot held for all jars
	src   *molt.Source
)

func init(cur realm) {
	src = molt.NewSource(0, cur, exporter{}, nil, noticeBlocks, deadlineBlocks)
}

// Deposit adds the GNOT sent with the call to the caller's jar.
func Deposit(cur realm, note string) {
	src.AssertWritable()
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
	if note != "" {
		j.Note = note
	}
	total += amount
	chain.Emit("Deposit", "jar", caller.String(), "amount", strconv.FormatInt(amount, 10))
}

// Withdraw sends amount ugnot from the caller's jar back to the caller.
func Withdraw(cur realm, amount int64) {
	src.AssertWritable()
	caller := cur.Previous().Address()
	j := get(caller)
	if j == nil || amount <= 0 || amount > j.Amount {
		panic("jar: nothing to withdraw, or more than the jar holds")
	}
	j.Amount -= amount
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
	src.AssertWritable()
	j := get(cur.Previous().Address())
	if j == nil {
		panic("jar: no jar")
	}
	if len(note) > maxNote {
		panic("jar: note too long")
	}
	j.Note = note
}

// Announce names the next version and starts the notice period.
func Announce(cur realm, successor, note string) {
	assertAdmin(cur)
	src.Announce(0, cur, successor, note)
}

// Cancel withdraws the announcement, or stops a move in progress.
func Cancel(cur realm) {
	assertAdmin(cur)
	src.Cancel(0, cur)
}

// CheckIn is called by the announced successor from its own code. The
// notice period starts here.
func CheckIn(cur realm) {
	src.CheckIn(0, cur)
}

// Export hands the next records to the announced successor. Only the
// successor realm can call it.
func Export(cur realm, max int) string {
	return src.Export(0, cur, max)
}

// Seal ends the move and sends the jars' coins to the successor. Only the
// successor realm can call it.
func Seal(cur realm) (count int, digest string, coins int64) {
	return src.Seal(0, cur)
}

// Thaw reopens this realm if a move stalled past its deadline. Anyone can
// call it.
func Thaw(cur realm) {
	src.Thaw(0, cur)
}

// Status says where the move to a new version stands: live, announced,
// frozen or moved.
func Status() string { return src.State().String() }

// Move is the state of the move as JSON, for clients: {"out": source}.
func Move() string { return `{"out":` + src.JSON() + `}` }

// Successor is the announced next version, or "".
func Successor() string { return src.Successor() }

// ExportFrom is the block from which the successor can copy, or 0 until it
// has checked in.
func ExportFrom() int64 { return src.ExportFrom() }

// Copied is how many jars the successor has copied, out of how many.
func Copied() (done, total int) { return src.Cursor(), src.Total() }

// Stopped reports whether a move to path was stopped. That realm can never
// take over this one.
func Stopped(path string) bool {
	for _, p := range src.Burned() {
		if p == path {
			return true
		}
	}
	return false
}

// NoteOf is the note on a jar, as this version holds it.
func NoteOf(addr string) string {
	v := jars.Get(addr)
	if v == nil {
		return ""
	}
	return v.(*Jar).Note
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

// exporter hands the jars to Molt as records:
//
//	key   "jar/<address>"
//	value "<amount>:<opened>:<note>"
type exporter struct{}

func (exporter) Len() int { return jars.Size() }

func (exporter) At(i int) (key, value string) {
	addr, v := jars.GetByIndex(i)
	j := v.(*Jar)
	return "jar/" + addr, strconv.FormatInt(j.Amount, 10) + ":" + strconv.FormatInt(j.Opened, 10) + ":" + j.Note
}

func (exporter) Escrow() int64 { return total }

// Render shows the jars, the forms to use them, and the move status.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Jar\n\n")
	b.WriteString("Put GNOT in a jar with a note and take it out whenever you like.\n\n")
	b.WriteString(src.Banner("jar"))

	if src.State() == molt.Moved {
		b.WriteString("## Jars when they moved\n\n")
	} else {
		b.WriteString("## Jars\n\n")
	}
	if jars.Size() == 0 {
		b.WriteString("No jars yet.\n\n")
	} else {
		b.WriteString("| Owner | Saved | Note |\n| --- | --- | --- |\n")
		jars.Iterate("", "", func(addr string, v any) bool {
			j := v.(*Jar)
			b.WriteString("| " + addr + " | " + gnot(j.Amount) + " | " + cell(j.Note) + " |\n")
			return false
		})
		if src.State() == molt.Moved {
			b.WriteString("\n")
		} else {
			b.WriteString("\n" + holding(jars.Size(), total) + "\n\n")
		}
	}

	if src.State() == molt.Live || src.State() == molt.Announced {
		b.WriteString("## Use it\n\n")
		b.WriteString("Deposit sends GNOT with the call, so use your wallet or gnokey:\n\n")
		b.WriteString(depositCommand())
		b.WriteString("<gno-form exec=\"Withdraw\">\n  <gno-input name=\"amount\" type=\"number\" placeholder=\"ugnot\" description=\"Take ugnot out of your jar (1 GNOT = 1000000 ugnot)\" />\n</gno-form>\n\n")
		b.WriteString("<gno-form exec=\"SetNote\">\n  <gno-input name=\"note\" placeholder=\"What are you saving for?\" />\n</gno-form>\n\n")
	}
	if src.State() == molt.Frozen && runtime.ChainHeight() >= src.ThawFrom() {
		b.WriteString("## Reopen\n\nThe move missed its deadline. Anyone can reopen this realm:\n\n<gno-form exec=\"Thaw\">\n</gno-form>\n\n")
	}
	return b.String()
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
