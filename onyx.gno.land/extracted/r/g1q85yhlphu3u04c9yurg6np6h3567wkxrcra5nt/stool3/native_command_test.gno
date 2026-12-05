package stool3

import (
	"strconv"
	"testing"
)

// Opt-in offline regression run by scripts/test-native-command.sh with the pinned gnokey.
func TestNativeBookingCommandWithGnokey(cur realm, t *testing.T) {
	const window = int64(100000)
	id := openTable(cur, 2, 1500000, window)
	round := CurrentRound(window) + 1
	page := Render("book/" + strconv.Itoa(id))
	t.Log("BOOKING PAGE:\n" + page)
	if !contains(page, "-args 1 -args "+strconv.FormatInt(round, 10)) || contains(page, "-password-stdin") {
		t.Fatalf("booking command is not raw interactive gnokey syntax:\n%s", page)
	}
}
