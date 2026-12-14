package durecore

import (
	"crypto/bech32"
	"strings"
	"testing"
)

// testAddr builds a valid g1 address from a short label, the same way the gno
// testutils package does, so the tests exercise real bech32 checksums.
func testAddr(label string) address {
	buf := make([]byte, 20)
	copy(buf, []byte(label))
	enc, err := bech32.EncodeFromBase256("g", buf)
	if err != nil {
		panic(err)
	}
	return address(enc)
}

func TestIsValidAddress(t *testing.T) {
	alice := testAddr("alice")
	if !IsValidAddress(alice) {
		t.Fatalf("expected %s to be valid", alice)
	}

	bad := []string{
		"",
		"g1",
		"notanaddress",
		"cosmos1qypqxpq9qcrsszg2pvxq6rs0zqg3yyc5lzv7xu",
		"g1gqaajf07kxxh8p0z02hda2rk8rxkr7rnlj9s3d", // last char flipped
	}
	for _, s := range bad {
		if IsValidAddress(address(s)) {
			t.Fatalf("expected %q to be rejected", s)
		}
	}
}

func TestParseMemberList(t *testing.T) {
	alice := testAddr("alice")
	bob := testAddr("bob")
	carol := testAddr("carol")

	for _, sep := range []string{",", ", ", " ", ";", "\n"} {
		raw := alice.String() + sep + bob.String() + sep + carol.String()
		got, err := ParseMemberList(raw)
		if err != nil {
			t.Fatalf("sep %q: unexpected error %v", sep, err)
		}
		if len(got) != 3 || got[0] != alice || got[1] != bob || got[2] != carol {
			t.Fatalf("sep %q: unexpected list %v", sep, got)
		}
	}

	// Order is preserved: it is the payout order.
	raw := carol.String() + "," + alice.String()
	got, err := ParseMemberList(raw)
	if err != nil {
		t.Fatalf("unexpected error %v", err)
	}
	if got[0] != carol || got[1] != alice {
		t.Fatalf("order not preserved: %v", got)
	}

	if _, err := ParseMemberList(alice.String()); err != ErrTooFewMembers {
		t.Fatalf("expected ErrTooFewMembers, got %v", err)
	}
	if _, err := ParseMemberList(alice.String() + "," + alice.String()); err != ErrDuplicateMember {
		t.Fatalf("expected ErrDuplicateMember, got %v", err)
	}
	if _, err := ParseMemberList(alice.String() + ",g1broken"); err != ErrBadAddress {
		t.Fatalf("expected ErrBadAddress, got %v", err)
	}

	many := ""
	for i := 0; i < MaxMembers+1; i++ {
		if i > 0 {
			many += ","
		}
		many += testAddr("m" + string(rune('a'+i))).String()
	}
	if _, err := ParseMemberList(many); err != ErrTooManyMembers {
		t.Fatalf("expected ErrTooManyMembers, got %v", err)
	}
}

func TestCleanName(t *testing.T) {
	got, err := CleanName("  부산 5인 계  ")
	if err != nil {
		t.Fatalf("unexpected error %v", err)
	}
	if got != "부산 5인 계" {
		t.Fatalf("unexpected name %q", got)
	}

	if _, err := CleanName("   "); err != ErrBadName {
		t.Fatalf("expected ErrBadName for blank, got %v", err)
	}
	long := strings.Repeat("가", NameMaxRunes+1)
	if _, err := CleanName(long); err != ErrBadName {
		t.Fatalf("expected ErrBadName for long name, got %v", err)
	}
	// Characters, not bytes: 48 Korean characters is 144 bytes and still fits.
	max := strings.Repeat("가", NameMaxRunes)
	if _, err := CleanName(max); err != nil {
		t.Fatalf("expected 48 chars to be accepted, got %v", err)
	}
}

func TestCheckAmount(t *testing.T) {
	if err := CheckAmount(1); err != nil {
		t.Fatalf("unexpected error %v", err)
	}
	if err := CheckAmount(0); err != ErrBadAmount {
		t.Fatalf("expected ErrBadAmount, got %v", err)
	}
	if err := CheckAmount(-5); err != ErrBadAmount {
		t.Fatalf("expected ErrBadAmount, got %v", err)
	}
}

func TestCheckRoundLength(t *testing.T) {
	if err := CheckRoundLength(MinRoundSecs); err != nil {
		t.Fatalf("unexpected error %v", err)
	}
	if err := CheckRoundLength(MaxRoundSecs); err != nil {
		t.Fatalf("unexpected error %v", err)
	}
	if err := CheckRoundLength(59); err != ErrBadRoundLength {
		t.Fatalf("expected ErrBadRoundLength, got %v", err)
	}
	if err := CheckRoundLength(MaxRoundSecs + 1); err != ErrBadRoundLength {
		t.Fatalf("expected ErrBadRoundLength, got %v", err)
	}
}

func TestRecipientIndex(t *testing.T) {
	cases := []struct{ round, members, want int }{
		{1, 3, 0},
		{2, 3, 1},
		{3, 3, 2},
		{4, 3, 0}, // wraps, though a circle never asks for it
		{0, 3, -1},
		{1, 0, -1},
	}
	for _, c := range cases {
		if got := RecipientIndex(c.round, c.members); got != c.want {
			t.Fatalf("RecipientIndex(%d,%d) = %d, want %d", c.round, c.members, got, c.want)
		}
	}
}

func TestPotFor(t *testing.T) {
	if got := PotFor(2000000, 5); got != 10000000 {
		t.Fatalf("PotFor = %d", got)
	}
	if got := PotFor(2000000, 0); got != 0 {
		t.Fatalf("PotFor empty = %d", got)
	}
	if got := PotFor(-1, 5); got != 0 {
		t.Fatalf("PotFor negative = %d", got)
	}
}

func TestTrustScore(t *testing.T) {
	cases := []struct {
		paid, missed, want int
	}{
		{0, 0, 0},
		{5, 0, 1000},
		{3, 1, 750},
		{1, 1, 500},
		{0, 2, 0},
	}
	for _, c := range cases {
		if got := TrustScore(c.paid, c.missed); got != c.want {
			t.Fatalf("TrustScore(%d,%d) = %d, want %d", c.paid, c.missed, got, c.want)
		}
	}

	if TrustLabel(0, 0) != "new" {
		t.Fatal("no history must read as new")
	}
	if TrustLabel(1000, 4) != "reliable" {
		t.Fatal("perfect record must read as reliable")
	}
	if TrustLabel(750, 4) != "watch" {
		t.Fatal("750 must read as watch")
	}
	if TrustLabel(100, 4) != "risky" {
		t.Fatal("100 must read as risky")
	}
}

func TestFormatGnot(t *testing.T) {
	cases := []struct {
		in   int64
		want string
	}{
		{0, "0 GNOT"},
		{1, "0.000001 GNOT"},
		{500000, "0.5 GNOT"},
		{1000000, "1 GNOT"},
		{2500000, "2.5 GNOT"},
		{12345678, "12.345678 GNOT"},
		{-2500000, "-2.5 GNOT"},
	}
	for _, c := range cases {
		if got := FormatGnot(c.in); got != c.want {
			t.Fatalf("FormatGnot(%d) = %q, want %q", c.in, got, c.want)
		}
	}
}

func TestHumanDuration(t *testing.T) {
	cases := []struct {
		in   int64
		want string
	}{
		{0, "0s"},
		{38, "38s"},
		{60, "1m 00s"},
		{3600, "1h 00m"},
		{3900, "1h 05m"},
		{86400 + 3*3600, "1d 3h"},
		{-5, "0s"},
	}
	for _, c := range cases {
		if got := HumanDuration(c.in); got != c.want {
			t.Fatalf("HumanDuration(%d) = %q, want %q", c.in, got, c.want)
		}
	}
}

func TestCountdown(t *testing.T) {
	if got := Countdown(1000, 900); got != "1m 40s left" {
		t.Fatalf("countdown = %q", got)
	}
	if got := Countdown(900, 1000); got != "1m 40s overdue" {
		t.Fatalf("countdown = %q", got)
	}
	if got := Countdown(0, 1000); got != "—" {
		t.Fatalf("countdown = %q", got)
	}
}

func TestShortAddr(t *testing.T) {
	alice := testAddr("alice")
	short := ShortAddr(alice)
	if !strings.HasPrefix(short, "g1") || !strings.Contains(short, "…") {
		t.Fatalf("unexpected short address %q", short)
	}
}
