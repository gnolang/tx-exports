// Package hello is a setup smoke test for Rubric: it proves the deploy
// pipeline and exercises the stdlib calls the jury package will rely on.
package hello

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

type entry struct {
	msg    string
	height int64
	unix   int64
	sent   int64 // ugnot attached to the call
	digest string
}

var guestbook = avl.NewTree() // address string -> *entry

// Sign records a message from the caller. It must be called directly by a
// user transaction (not through another realm).
func Sign(cur realm, msg string) string {
	runtime.AssertOriginCall()
	if len(msg) == 0 || len(msg) > 140 {
		panic("message must be 1-140 bytes")
	}
	caller := cur.Previous().Address()
	sum := sha256.Sum256([]byte(msg + caller.String()))
	e := &entry{
		msg:    msg,
		height: runtime.ChainHeight(),
		unix:   time.Now().Unix(),
		sent:   unsafe.OriginSend().AmountOf("ugnot"),
		digest: hex.EncodeToString(sum[:]),
	}
	guestbook.Set(caller.String(), e)
	return e.digest
}

func Render(path string) string {
	out := "# Hello from Rubric\n\nSetup smoke test on " + runtime.ChainID() +
		", block " + strconv.FormatInt(runtime.ChainHeight(), 10) + ".\n\n"
	if guestbook.Size() == 0 {
		return out + "_No signatures yet._\n"
	}
	guestbook.Iterate("", "", func(key string, value any) bool {
		e := value.(*entry)
		out += "- `" + key + "`: " + e.msg +
			" (block " + strconv.FormatInt(e.height, 10) +
			", unix " + strconv.FormatInt(e.unix, 10) +
			", sent " + strconv.FormatInt(e.sent, 10) + "ugnot" +
			", sha256 " + e.digest[:12] + "…)\n"
		return false
	})
	return out
}
