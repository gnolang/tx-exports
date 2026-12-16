// Package sandbox holds one number that anyone may change. Articles on Kini
// make claims about it, so a reader can break an article and fix it again in
// a few seconds, and watch every conclusion that rests on it change too.
package sandbox

import (
	"strconv"

	"gno.land/r/nym-kiniapp001/kini/v5"
)

const most = 1000

var number, uses = 7, 0

// Set changes the number. Anyone may call it: that is the point.
func Set(cur realm, n int) {
	if n < 0 || n > most {
		panic("the number must be between 0 and " + strconv.Itoa(most))
	}
	number = n
	uses++
	kini.Record(cross(cur), "number", strconv.Itoa(number))
	kini.Record(cross(cur), "uses", strconv.Itoa(uses))
}

// Render shows the number and two buttons.
func Render(_ string) string {
	self := "/r/nym-kiniapp001/sandbox/v5"
	return "# Sandbox\n\nThe number is **" + strconv.Itoa(number) + "**. It has been changed " + strconv.Itoa(uses) + " times.\n\n" +
		"Anyone can change it. Articles on [Kini](/r/nym-kiniapp001/kini/v5) make claims about it, so their status changes in the same transaction.\n\n" +
		"<gno-button href=\"" + self + "$help&func=Set&n=11\" label=\"Set it to 11\" variant=\"caution\" />\n" +
		"<gno-button href=\"" + self + "$help&func=Set&n=7\" label=\"Set it to 7\" variant=\"success\" />\n"
}
