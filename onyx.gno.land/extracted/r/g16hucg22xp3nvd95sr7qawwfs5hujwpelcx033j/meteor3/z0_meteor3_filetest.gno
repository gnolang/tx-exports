// PKGPATH: gno.land/r/test
package test

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g16hucg22xp3nvd95sr7qawwfs5hujwpelcx033j/meteor2"
	"gno.land/r/g16hucg22xp3nvd95sr7qawwfs5hujwpelcx033j/meteor3"
)

// Filetest: main runs as the message origin, exactly like a real
// transaction, so SubmitScore's origin + user-call guards pass.
// Seeds two scores in meteor2, then checks the display realm's
// markdown reads them back live.
func main(cur realm) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	testing.SetOriginCaller(alice)
	meteor2.SubmitScore(cross(cur), 1500, "astra", "")
	testing.SetOriginCaller(bob)
	meteor2.SubmitScore(cross(cur), 2500, "raven", "")
	testing.SetOriginCaller(carol)
	meteor2.SubmitScore(cross(cur), 3000, "zero", "METEOR-2026-12-02")

	out := meteor3.Render("")
	if !strings.Contains(out, "| 1 | "+bob.String()+" | 2500 | raven |") {
		panic("top row missing bob 2500 raven")
	}
	if !strings.Contains(out, "| 2 | "+alice.String()+" | 1500 | astra |") {
		panic("second row missing alice 1500 astra")
	}
	if strings.Contains(out, carol.String()) {
		panic("daily-only score must not appear on the all-time board")
	}

	daily := meteor3.Render("daily/METEOR-2026-12-02")
	if !strings.Contains(daily, "| 1 | "+carol.String()+" | 3000 | zero |") {
		panic("daily row missing carol 3000 zero")
	}
}
