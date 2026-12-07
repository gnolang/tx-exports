package echoshop

import "testing"

const (
	alice = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
	bob   = "g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec"
	phone = "g125elae0x5mhgeaqhkeqfp0wux85ug4wnvutqw3"
)

func reset() {
	agent = map[string]string{}
	lastDay = map[string]string{}
	bought = map[string]int{}
	saves = map[string]string{}
	savedAt = map[string]int64{}
	bets = map[string]bet{}
	wins = map[string]int{}
	price, priceAt = InitPrice, 0
	listings = []listing{}
	openCount = map[string]int{}
	admin = bob
	poster = InitPoster
}

func TestAttendOncePerDay(t *testing.T) {
	reset()
	must(attend(alice, "2026-12-05"))
	if err := attend(alice, "2026-12-05"); err != ErrAttended {
		t.Fatalf("same day must be blocked: %v", err)
	}
	must(attend(alice, "2026-12-06"))
}

func TestCostFollowsPrice(t *testing.T) {
	reset()
	// 입장권 $0.012, 시세 $0.037754 → 0.3178… GNOT → 0.01 단위로 올려 0.32 GNOT
	if c := cost("ticket"); c != 320_000 {
		t.Fatalf("ticket cost at init price: %d", c)
	}
	must(postPrice(bob, 75_508, 10)) // 시세가 두 배면 값은 절반
	if c := cost("ticket"); c != 160_000 {
		t.Fatalf("ticket cost at double price: %d", c)
	}
	if cost("nope") != -1 {
		t.Fatalf("unknown item must be -1")
	}
}

func TestBuyWithGnot(t *testing.T) {
	reset()
	if _, err := buy(alice, "ticket", 1, 319_999); err != ErrInsufficient || bought[alice+"|ticket"] != 0 {
		t.Fatalf("underpay must be blocked: %v", err)
	}
	back, err := buy(alice, "ticket", 2, 1_000_000)
	if err != nil || back != 360_000 || bought[alice+"|ticket"] != 2 {
		t.Fatalf("buy 2 with change: back=%d err=%v", back, err)
	}
	if _, err := buy(alice, "nope", 1, 1_000_000); err != ErrUnknownItem {
		t.Fatalf("unknown item: %v", err)
	}
	if _, err := buy(alice, "ticket", 0, 1_000_000); err != ErrAmount {
		t.Fatalf("zero count: %v", err)
	}
	if _, err := buy(alice, "cos_halo", 2, 100_000_000); err != ErrLimit || bought[alice+"|cos_halo"] != 0 {
		t.Fatalf("limit: %v", err)
	}
}

func TestSaveLoad(t *testing.T) {
	reset()
	if err := save(alice, "", 1); err != ErrSaveSize {
		t.Fatalf("empty save: %v", err)
	}
	must(save(alice, "abc", 7))
	if LoadGame(alice) != "abc" || SavedAt(alice) != 7 || LoadGame(bob) != "" {
		t.Fatalf("save must be per account")
	}
}

func TestMarket(t *testing.T) {
	reset()
	if _, err := list(alice, "bad|name", 1, 5); err != ErrListing {
		t.Fatalf("bad name: %v", err)
	}
	if _, err := list(alice, "potion", 1, 0); err != ErrListing {
		t.Fatalf("zero price: %v", err)
	}
	id, err := list(alice, "potion", 2, 500_000)
	if err != nil || id != 1 || openCount[alice] != 1 {
		t.Fatalf("list: %d %v", id, err)
	}
	if _, err := buyListing(alice, 1, 500_000); err != ErrOwnListing {
		t.Fatalf("own listing: %v", err)
	}
	if _, err := buyListing(bob, 1, 499_999); err != ErrExact || listings[0].state != 0 {
		t.Fatalf("wrong amount must not close the listing: %v", err)
	}
	seller, err := buyListing(bob, 1, 500_000)
	if err != nil || seller != alice || listings[0].state != 1 || listings[0].buyer != bob || openCount[alice] != 0 {
		t.Fatalf("buy: %s %v", seller, err)
	}
	if _, err := buyListing(bob, 1, 500_000); err != ErrNoListing {
		t.Fatalf("sold listing: %v", err)
	}
	id2, _ := list(alice, "seal", 1, 200_000)
	if err := unlist(bob, id2); err != ErrNotSeller {
		t.Fatalf("only seller cancels: %v", err)
	}
	must(unlist(alice, id2))
	if _, err := buyListing(bob, id2, 200_000); err != ErrNoListing {
		t.Fatalf("cancelled listing: %v", err)
	}
	if Market() != "" || Mine(bob) != "1|potion|2|500000|"+alice+"|1|"+bob {
		t.Fatalf("views: %q %q", Market(), Mine(bob))
	}
	for i := 0; i < MaxOpen; i++ {
		must2(list(alice, "herb", 1, 1))
	}
	if _, err := list(alice, "herb", 1, 1); err != ErrTooMany {
		t.Fatalf("open limit: %v", err)
	}
}

func must2(_ int, err error) { must(err) }

func TestDelegate(t *testing.T) {
	reset()
	if err := delegate(alice, "short"); err != ErrPhone {
		t.Fatalf("bad address: %v", err)
	}
	if err := delegate(alice, alice); err != ErrPhone {
		t.Fatalf("self: %v", err)
	}
	must(delegate(alice, phone))
	if who(phone) != alice || who(alice) != alice || who(bob) != bob || MainOf(phone) != alice {
		t.Fatalf("phone must act as alice")
	}
	if err := delegate(phone, bob); err != ErrPhone {
		t.Fatalf("an agent cannot delegate: %v", err)
	}
	// 휴대폰이 올린 매물은 본 계정의 것
	id, _ := list(who(phone), "potion", 1, 100)
	if listings[id-1].seller != alice {
		t.Fatalf("listing must belong to the main account")
	}
	if err := undelegate(bob, phone); err != ErrPhone {
		t.Fatalf("only the main account removes: %v", err)
	}
	must(undelegate(alice, phone))
	if who(phone) != phone {
		t.Fatalf("removed agent must act as itself")
	}
}

func TestPredict(t *testing.T) {
	reset()
	if err := postPrice(alice, 100, 1); err != ErrNotAdmin {
		t.Fatalf("only admin or poster: %v", err)
	}
	must(postPrice(InitPoster, 100_000, 1000))
	if err := placeBet(alice, 7, true, 1000); err != ErrWindow {
		t.Fatalf("window: %v", err)
	}
	must(placeBet(alice, 60, true, 1000))
	if err := placeBet(alice, 60, false, 1001); err != ErrBetOpen {
		t.Fatalf("one at a time: %v", err)
	}
	if _, err := settle(alice, 1030); err != ErrTooEarly {
		t.Fatalf("too early: %v", err)
	}
	if _, err := settle(alice, 1070); err != ErrTooEarly {
		t.Fatalf("needs a newer price: %v", err)
	}
	must(postPrice(bob, 110_000, 1065))
	r, err := settle(alice, 1070)
	if err != nil || r != 1 || wins[alice] != 1 || OpenBet(alice) != "" {
		t.Fatalf("win: %d %v", r, err)
	}
	must(placeBet(alice, 60, true, 2000))
	must(postPrice(bob, 90_000, 2100))
	if r, _ := settle(alice, 2100); r != 0 || wins[alice] != 1 {
		t.Fatalf("lose: %d", r)
	}
	if _, err := settle(alice, 2200); err != ErrNoBet {
		t.Fatalf("no bet: %v", err)
	}
}

func TestCrossingCallUsesSigner(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(address(alice)))
	SaveGame(cross(cur), "hello")
	if LoadGame(alice) != "hello" {
		t.Fatalf("signer must own the save")
	}
	Delegate(cross(cur), phone)
	testing.SetRealm(testing.NewUserRealm(address(phone)))
	SaveGame(cross(cur), "from phone")
	if LoadGame(alice) != "from phone" || LoadGame(phone) != "" {
		t.Fatalf("phone must write to the main account")
	}
}
