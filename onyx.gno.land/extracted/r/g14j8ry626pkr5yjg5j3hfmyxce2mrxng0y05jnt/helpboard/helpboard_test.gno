package helpboard

import (
	"strings"
	"testing"
)

var (
	amyAddr = address("g1mtmrdmqfu0aryqfl4aw65n35haw2wdjkh5p4cp")
	benAddr = address("g1w4ek2u33ta047h6lta047h6lta047h6ldvdwpn")
	catAddr = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
)

func as(cur realm, addr address) {
	testing.SetRealm(testing.NewUserRealm(addr))
	_ = cur
}

func TestHelpFlow(cur realm, t *testing.T) {
	requests = nil
	helped = map[address]int{}
	thanks = map[address]int{}

	// Amy posts a request; it shows up open on the board.
	as(cur, amyAddr)
	id := PostRequest(cross(cur), "Carry groceries upstairs", "groceries",
		"Two bags, third floor, elevator is broken", "Riverside Block C")
	if id != 1 {
		t.Fatalf("requestID = %d, want 1", id)
	}
	if RequestCount() != 1 || OpenCount() != 1 || StatusOf(id) != "open" {
		t.Fatalf("counts/status = %d/%d/%s, want 1/1/open",
			RequestCount(), OpenCount(), StatusOf(id))
	}
	board := Render("")
	if !strings.Contains(board, "Carry groceries upstairs") ||
		!strings.Contains(board, "Groceries") ||
		!strings.Contains(board, "Riverside Block C") {
		t.Fatalf("board missing open request:\n%s", board)
	}

	// Ben claims, releases (life happens), then claims again.
	as(cur, benAddr)
	Claim(cross(cur), id)
	if StatusOf(id) != "claimed" || OpenCount() != 0 {
		t.Fatalf("after claim status/open = %s/%d, want claimed/0", StatusOf(id), OpenCount())
	}
	Release(cross(cur), id)
	if StatusOf(id) != "open" || OpenCount() != 1 {
		t.Fatalf("after release status/open = %s/%d, want open/1", StatusOf(id), OpenCount())
	}
	Claim(cross(cur), id)

	// Amy confirms: Ben's reputation and Amy's thanks both go up by one.
	as(cur, amyAddr)
	ConfirmDone(cross(cur), id)
	if StatusOf(id) != "done" {
		t.Fatalf("status = %s, want done", StatusOf(id))
	}
	if HelpedCount(benAddr) != 1 || ThanksCount(amyAddr) != 1 {
		t.Fatalf("helped/thanks = %d/%d, want 1/1", HelpedCount(benAddr), ThanksCount(amyAddr))
	}
	board = Render("")
	if !strings.Contains(board, "Recently done") ||
		!strings.Contains(board, "Top helpers") ||
		!strings.Contains(board, "1 confirmed helps") {
		t.Fatalf("board missing done/leaderboard state:\n%s", board)
	}

	// A second request can be cancelled while still open.
	as(cur, catAddr)
	id2 := PostRequest(cross(cur), "Set up a printer", "Tech",
		"Wi-Fi printer will not connect", "Old Town")
	if StatusOf(id2) != "open" || OpenCount() != 1 {
		t.Fatalf("second request status/open = %s/%d, want open/1", StatusOf(id2), OpenCount())
	}
	Cancel(cross(cur), id2)
	if StatusOf(id2) != "cancelled" || OpenCount() != 0 || RequestCount() != 2 {
		t.Fatalf("after cancel status/open/total = %s/%d/%d, want cancelled/0/2",
			StatusOf(id2), OpenCount(), RequestCount())
	}
}
