package signalboard

import (
	"crypto/bech32"
	"strings"
	"testing"
)

// testAddress derives a deterministic bech32 address from a name,
// so tests need no external package dependencies.
func testAddress(name string) address {
	addr := []byte("____________________")
	copy(addr[:], name)
	converted, err := bech32.ConvertBits(addr, 8, 5, true)
	if err != nil {
		panic(err)
	}
	enc, err := bech32.Encode("g", converted)
	if err != nil {
		panic(err)
	}
	return address(enc)
}

var (
	alice = testAddress("alice")
	bob   = testAddress("bob")
)

func reset() {
	signals = nil
	stats = map[address]*AuthorStats{}
	authors = nil
}

func TestPostAndCloseLongWin(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := PostSignal(cross(cur), "btc/usdt", "long", 100000000, 110000000, 95000000, "daily trend up")
	if id != 1 || Count() != 1 {
		t.Fatalf("id=%d count=%d", id, Count())
	}
	// Exit 102.5 vs entry 100 => +2.50% = +250 bps.
	pnl := CloseSignal(cross(cur), id, 102500000)
	if pnl != 250 {
		t.Fatalf("pnl=%d want 250", pnl)
	}
	if rec := AuthorRecord(alice); rec != "1 1 1 250 250" {
		t.Fatalf("record=%q", rec)
	}
	if got := GetSignal(1); !strings.Contains(got, "LONG BTC/USDT") ||
		!strings.Contains(got, "+2.50%") {
		t.Fatalf("describe=%q", got)
	}
}

func TestShortLoss(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := PostSignal(cross(cur), "ETH", "SHORT", 200000000, 180000000, 210000000, "")
	// Short, price rises 200 -> 206 => -3.00% = -300 bps.
	if pnl := CloseSignal(cross(cur), id, 206000000); pnl != -300 {
		t.Fatalf("pnl=%d want -300", pnl)
	}
	if rec := AuthorRecord(alice); rec != "1 1 0 -300 -300" {
		t.Fatalf("record=%q", rec)
	}
}

func TestOnlyAuthorCanClose(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := PostSignal(cross(cur), "SOL", "LONG", 10000000, 0, 0, "")
	// closeAs is the internal path CloseSignal delegates to with the
	// caller's address; a foreign-realm panic is not recoverable in
	// tests, so exercise the author check here.
	func() {
		defer func() {
			if recover() == nil {
				t.Fatalf("bob closing alice's signal should panic")
			}
		}()
		closeAs(bob, id, 11000000)
	}()
	if GetSignal(id) == "" || signals[id-1].Status != StatusOpen {
		t.Fatalf("signal must stay open after rejected close")
	}
}

func TestDoubleClosePanics(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := PostSignal(cross(cur), "SOL", "LONG", 10000000, 0, 0, "")
	CloseSignal(cross(cur), id, 11000000)
	func() {
		defer func() {
			if recover() == nil {
				t.Fatalf("second close should panic")
			}
		}()
		closeAs(alice, id, 12000000)
	}()
}

func TestValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	bad := []func(){
		func() { postAs(alice, "B", "LONG", 100, 0, 0, "") },
		func() { postAs(alice, "BTC", "HOLD", 100, 0, 0, "") },
		func() { postAs(alice, "BTC", "LONG", 0, 0, 0, "") },
		func() { postAs(alice, "BTC", "LONG", 100, 90, 0, "") },
		func() { postAs(alice, "BTC", "SHORT", 100, 0, 90, "") },
		func() { postAs(alice, "BTC!", "LONG", 100, 0, 0, "") },
	}
	for i, fn := range bad {
		func() {
			defer func() {
				if recover() == nil {
					t.Fatalf("case %d should panic", i)
				}
			}()
			fn()
		}()
	}
	if Count() != 0 {
		t.Fatalf("invalid posts recorded: %d", Count())
	}
}

func TestRenderAndLeaderboard(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := PostSignal(cross(cur), "BTC", "LONG", 100000000, 0, 0, "a|b <script>")
	CloseSignal(cross(cur), id, 110000000)
	postAs(bob, "ETH", "SHORT", 200000000, 0, 0, "")
	out := Render("")
	if !strings.Contains(out, "# SignalBoard") ||
		!strings.Contains(out, "2 signals") ||
		!strings.Contains(out, "+10.00%") ||
		strings.Contains(out, "<script>") {
		t.Fatalf("render:\n%s", out)
	}
	// Alice (closed +1000bps) ranks above bob (0).
	board := out[strings.Index(out, "## Leaderboard"):]
	if strings.Index(board, alice.String()) > strings.Index(board, bob.String()) {
		t.Fatalf("leaderboard order wrong:\n%s", out)
	}
}

func TestFormatMicro(t *testing.T) {
	cases := map[int64]string{
		97500250000: "97500.25",
		100000000:   "100",
		1:           "0.000001",
		1500000:     "1.5",
	}
	for in, want := range cases {
		if got := formatMicro(in); got != want {
			t.Fatalf("formatMicro(%d)=%q want %q", in, got, want)
		}
	}
}
