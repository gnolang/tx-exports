// Package signgate is the smallest useful Redline import: an address may
// post a short message only if it has signed the exact current head of the
// charter (redline.HasSignedHead). After every amendment, earlier
// signatures stop counting until the signer reads the redline and signs
// again. It uses only read functions of the deployed redline/v0.
package signgate

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	redline "gno.land/r/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/v0"
)

const (
	// CharterRepo is the charter owned by the charterdao/v1 realm.
	CharterRepo   = "gno.land/r/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/charterdao/v1/charter"
	CharterBranch = "main"
	MaxMsgBytes   = 140
)

var posts []string // "<author>\t<charter head signed>\t<message>"

// Post appends msg; it panics unless the caller signed the charter head.
func Post(cur realm, msg string) int {
	who := cur.Previous().Address()
	if !redline.HasSignedHead(CharterRepo, CharterBranch, who) {
		panic("signgate: " + who.String() + " has not signed the current head of " + CharterRepo +
			" (read it, Sign it on redline/v0, then post)")
	}
	if len(msg) == 0 || len(msg) > MaxMsgBytes {
		panic("signgate: message must be 1.." + strconv.Itoa(MaxMsgBytes) + " bytes")
	}
	posts = append(posts, who.String()+"\t"+redline.Head(CharterRepo, CharterBranch)+"\t"+msg)
	return len(posts)
}

// Render shows the rule and the messages, newest first. It makes no call
// that can panic, so it works before the charter repo exists.
func Render(_ string) string {
	out := "# Sign-gated board\n\nRule: `Post(msg)` succeeds only if the caller signed the current head of " +
		"[`" + CharterRepo + "`](/r/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/v0:" + CharterRepo + ") " +
		"(`redline.HasSignedHead`). Amending the charter makes every signature stale until re-signed.\n\n## Messages\n\n"
	if len(posts) == 0 {
		return out + "_None yet._\n"
	}
	for i := len(posts) - 1; i >= 0; i-- {
		f := strings.SplitN(posts[i], "\t", 3)
		out += "- #" + strconv.Itoa(i+1) + " `" + f[0] + "` (signed " + f[1][:8] + "): " + sanitize.InlineText(f[2]) + "\n"
	}
	return out
}
