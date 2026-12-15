package samego

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// These experiments need a real transaction: a caller, a write that must
// survive, or a panic that must undo one. A page view can't show them,
// because a read-only query has no caller and saves nothing.

type visit struct {
	caller string // cur.Previous().Address(): who called this realm
	origin string // unsafe.OriginCaller(): who signed the transaction
	height int64
}

var (
	visits      []visit // the last 10 Visit calls
	totalVisits int     // a package-level variable: in Go it resets each run
	writes      int     // times Write was called
	undone      int     // incremented by PanicAfterWrite, which then panics
)

// Visit records who called it. Call it from gnoweb's form or with gnokey.
func Visit(cur realm) string {
	v := visit{
		caller: cur.Previous().Address().String(),
		origin: unsafe.OriginCaller().String(),
		height: runtime.ChainHeight(),
	}
	visits = append(visits, v)
	if len(visits) > 10 {
		visits = visits[len(visits)-10:]
	}
	totalVisits++
	return "recorded: caller " + v.caller
}

// Write increments a counter that stays written after the transaction.
func Write(cur realm) int {
	writes++
	return writes
}

// PanicAfterWrite increments a counter, then panics. The whole transaction
// fails, so the increment is undone: the counter on the page never moves.
func PanicAfterWrite(cur realm) {
	undone++
	panic("this panic undoes the write above it")
}

func renderTx() string {
	name := realmName()
	var b strings.Builder
	b.WriteString("## Habits that need a transaction\n\n")
	b.WriteString("A page view can't show these: it has no caller and saves nothing. Each link opens a form that sends one transaction from your wallet.\n\n")
	b.WriteString("| Go habit | What Gno does | Try it |\n|---|---|---|\n")
	b.WriteString("| A package-level variable starts fresh every time the program runs | It is saved on chain between transactions: `totalVisits` is now **" + strconv.Itoa(totalVisits) + "** | [Visit](/r/" + name + "$help&func=Visit) |\n")
	b.WriteString("| There is no caller: a Go function doesn't know who called it | `cur.Previous().Address()` is the address that called this realm" + lastCaller() + " | [Visit](/r/" + name + "$help&func=Visit) |\n")
	b.WriteString("| A write before a panic stays written unless you undo it | A panic fails the transaction and undoes every write in it: `undone` is **" + strconv.Itoa(undone) + "**, while `writes` is **" + strconv.Itoa(writes) + "** | [PanicAfterWrite](/r/" + name + "$help&func=PanicAfterWrite) · [Write](/r/" + name + "$help&func=Write) |\n")
	return b.String()
}

func lastCaller() string {
	if len(visits) == 0 {
		return ". No visits yet."
	}
	v := visits[len(visits)-1]
	return ". Last visit: `" + v.caller + "` at block " + strconv.FormatInt(v.height, 10)
}

func txLLMs() string {
	return "Transaction-only differences:\n" +
		"- Package-level variables in a realm persist between transactions (Go: they reset every run).\n" +
		"- A crossing function `func F(cur realm)` knows its caller: cur.Previous().Address() (Go: no caller identity).\n" +
		"- A panic fails the whole transaction and undoes every state write in it (Go: writes before a panic stay).\n"
}
