// Package jar is version 1 of the savings jar. It adds savings goals. It
// takes over v0's jars and coins with a Molt Sink, and holds a Molt Source
// of its own so it can move to a later version the same way.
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
	jarv0 "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0"
)

const (
	self        = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v1"
	predecessor = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0"

	admin address = "g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q"

	minDeposit     = 1_000
	maxNote        = 80
	noticeBlocks   = 30
	deadlineBlocks = 120
)

// Jar is one user's savings. Goal is new in v1.
type Jar struct {
	Amount int64 // ugnot
	Opened int64 // block height of the first deposit
	Goal   int64 // ugnot, 0 when unset
	Note   string
}

var (
	jars  = avl.NewTree() // address -> *Jar
	total int64
	snk   *molt.Sink   // takes over v0
	src   *molt.Source // hands over to a later version
)

func init(cur realm) {
	snk = molt.NewSink(0, cur, predecessor, importer{})
	src = molt.NewSource(0, cur, exporter{}, noticeBlocks, deadlineBlocks)
}

// Pull copies up to max records from v0. Anyone can call it once v0's
// notice period is over.
func Pull(cur realm, max int) int {
	return snk.Ingest(0, cur, jarv0.Export(cross(cur), max))
}

// Finish seals v0, receives its coins, and opens this version if the count,
// the digest and the coins match v0's. Anyone can call it.
func Finish(cur realm) {
	snk.Prepare(0, cur)
	count, digest, coins := jarv0.Seal(cross(cur))
	snk.Finish(0, cur, count, digest, coins)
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
	mustJar(cur).Note = note
}

// SetGoal sets how many ugnot the caller is saving towards. 0 clears it.
func SetGoal(cur realm, goal int64) {
	assertOpen()
	if goal < 0 {
		panic("jar: goal must not be negative")
	}
	mustJar(cur).Goal = goal
}

// Announce, Cancel, Export, Seal and Thaw let this version move on to the
// next one, exactly as v0 moved here.
func Announce(cur realm, successor, note string) {
	assertAdmin(cur)
	src.Announce(0, cur, successor, note)
}

func Cancel(cur realm) {
	assertAdmin(cur)
	src.Cancel(0, cur)
}

func Export(cur realm, max int) string { return src.Export(0, cur, max) }

func Seal(cur realm) (count int, digest string, coins int64) { return src.Seal(0, cur) }

func Thaw(cur realm) { src.Thaw(0, cur) }

// Status says where this version stands: pending or importing while it
// takes over v0, then live, announced, frozen or moved, like v0.
func Status() string {
	if snk.State() != molt.Open {
		return snk.State().String()
	}
	return src.State().String()
}

// Move is the state of both moves as JSON, for clients:
// {"in": the sink that took over v0, "out": the source for the next version}.
func Move() string { return `{"in":` + snk.JSON() + `,"out":` + src.JSON() + `}` }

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

// importer stores v0's records in v1's data model, and rebuilds them in
// v0's encoding ("<amount>:<opened>:<note>") for Molt's check.
type importer struct{}

func (importer) Put(key, value string) {
	addr, ok := strings.CutPrefix(key, "jar/")
	if !ok {
		panic("jar: unexpected record " + key)
	}
	parts := strings.SplitN(value, ":", 3)
	if len(parts) != 3 {
		panic("jar: malformed record " + key)
	}
	j := &Jar{Amount: atoi64(parts[0]), Opened: atoi64(parts[1]), Note: parts[2]}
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
	return strconv.FormatInt(j.Amount, 10) + ":" + strconv.FormatInt(j.Opened, 10) + ":" + j.Note, true
}

func (importer) Escrow() int64 { return total }

// exporter hands v1's jars to a later version:
//
//	key   "jar/<address>"
//	value "<amount>:<opened>:<goal>:<note>"
type exporter struct{}

func (exporter) Len() int { return jars.Size() }

func (exporter) At(i int) (key, value string) {
	addr, v := jars.GetByIndex(i)
	j := v.(*Jar)
	return "jar/" + addr, strconv.FormatInt(j.Amount, 10) + ":" + strconv.FormatInt(j.Opened, 10) + ":" +
		strconv.FormatInt(j.Goal, 10) + ":" + j.Note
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
	b.WriteString("# Jar v1\n\n")
	b.WriteString("Put GNOT in a jar with a note, set a goal, and take it out whenever you like.\n\n")
	b.WriteString(snk.Banner())
	b.WriteString(src.Banner())
	if src.State() == molt.Moved {
		return b.String() // the jars live in the next version now
	}

	b.WriteString("## Jars\n\n")
	if jars.Size() == 0 {
		b.WriteString("No jars yet.\n\n")
	} else {
		b.WriteString("| Owner | Saved | Goal | Note |\n| --- | --- | --- | --- |\n")
		jars.Iterate("", "", func(addr string, v any) bool {
			j := v.(*Jar)
			b.WriteString("| " + addr + " | " + gnot(j.Amount) + " | " + progress(j) + " | " + cell(j.Note) + " |\n")
			return false
		})
		b.WriteString("\n" + holding(jars.Size(), total) + "\n\n")
	}

	if snk.State() == molt.Open && (src.State() == molt.Live || src.State() == molt.Announced) {
		b.WriteString("## Use it\n\n")
		b.WriteString("Deposit sends GNOT with the call, so use your wallet or gnokey:\n\n")
		b.WriteString(depositCommand())
		b.WriteString("<gno-form exec=\"SetGoal\">\n  <gno-input name=\"goal\" type=\"number\" placeholder=\"ugnot\" description=\"What you are saving towards, in ugnot\" />\n</gno-form>\n\n")
		b.WriteString("<gno-form exec=\"Withdraw\">\n  <gno-input name=\"amount\" type=\"number\" placeholder=\"ugnot\" description=\"Take ugnot out of your jar\" />\n</gno-form>\n\n")
		b.WriteString("<gno-form exec=\"SetNote\">\n  <gno-input name=\"note\" placeholder=\"What are you saving for?\" />\n</gno-form>\n\n")
	}
	if snk.State() != molt.Open {
		b.WriteString("## Move in\n\n")
		b.WriteString("Anyone can run the move once v0's notice period is over: call `Pull` until it returns 0, then `Finish`.\n\n")
		b.WriteString("<gno-form exec=\"Pull\">\n  <gno-input name=\"max\" type=\"number\" value=\"50\" description=\"Records per call, up to 100\" />\n</gno-form>\n\n")
		b.WriteString("<gno-form exec=\"Finish\">\n</gno-form>\n\n")
	}
	if src.State() == molt.Frozen && runtime.ChainHeight() >= src.ThawFrom() {
		b.WriteString("## Reopen\n\nThe move missed its deadline. Anyone can reopen this realm:\n\n<gno-form exec=\"Thaw\">\n</gno-form>\n\n")
	}
	return b.String()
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

func cell(s string) string {
	return strings.NewReplacer("|", "\\|", "\n", " ", "<", "&lt;").Replace(s)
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
		"  -gas-fee 1000000ugnot -gas-wanted 20000000 -broadcast \\\n" +
		"  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \\\n" +
		"  YOURKEY\n```\n\n"
}
