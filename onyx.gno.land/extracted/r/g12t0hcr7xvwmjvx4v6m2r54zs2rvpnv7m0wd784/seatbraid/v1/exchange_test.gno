package seatbraid

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	hostAddr = address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")
	adaAddr  = address("g1sp8v98h2gadm5jggtzz9w5ksexqn68ympsd68h")
	boAddr   = address("g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh")
	cyAddr   = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	danAddr  = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")

	zeroAddr = "g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqluuxe"

	roster4 = "g1sp8v98h2gadm5jggtzz9w5ksexqn68ympsd68h,Printmaking\n" +
		"g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh,Ceramics\n" +
		"g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0,Bookbinding\n" +
		"g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c,Photography"

	roster2 = "g1sp8v98h2gadm5jggtzz9w5ksexqn68ympsd68h,Printmaking\n" +
		"g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh,Ceramics"
)

func resetState() {
	exchanges = avl.NewTree()
}

func panicContains(r any, want string) bool {
	if r == nil {
		return false
	}
	return strings.Contains(ufmt.Sprintf("%v", r), want)
}

func TestCreateStoresRoster(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	create(hostAddr, "print-fair", "Print Fair", 130, roster4)

	if exchanges.Size() != 1 {
		t.Fatalf("directory size = %d", exchanges.Size())
	}
	want := "seatbraid/v1|g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm|print-fair|Print Fair|130|4|false|0"
	if got := Header(hostAddr, "print-fair"); got != want {
		t.Fatalf("header = %q", got)
	}
	wantRow := "seatbraid/v1|1|g1sp8v98h2gadm5jggtzz9w5ksexqn68ympsd68h|Printmaking||0|0|0"
	if got := SeatRow(hostAddr, "print-fair", 1); got != wantRow {
		t.Fatalf("seat row = %q", got)
	}
}

func TestCreateRejectsDuplicate(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	create(hostAddr, "print-fair", "Print Fair", 130, roster4)
	panicked := false
	func() {
		defer func() {
			if r := recover(); r != nil {
				if !panicContains(r, "already exists") {
					panic(r)
				}
				panicked = true
			}
		}()
		create(hostAddr, "print-fair", "Print Fair", 130, roster4)
	}()
	if !panicked {
		t.Fatal("duplicate create did not panic")
	}
	if exchanges.Size() != 1 {
		t.Fatalf("directory size changed to %d", exchanges.Size())
	}
}

type createCase struct {
	name   string
	slug   string
	title  string
	close  int64
	roster string
	want   string
}

func TestCreateValidation(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)

	longRoster := ""
	for i := 0; i < 1025; i++ {
		longRoster += "a"
	}
	manyLines := ""
	for i := 0; i < 13; i++ {
		if i > 0 {
			manyLines += "\n"
		}
		manyLines += adaAddr.String() + ",Label" + ufmt.Sprintf("%d", i)
	}
	longSlug := "abcdefghijklmnopqrstuvwxyzabcdefg"
	longTitle := "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghijklmno"
	badBech := "g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq"

	cases := []createCase{
		{"uppercase slug", "Print-Fair", "Print Fair", 130, roster4, "slug"},
		{"leading hyphen", "-print", "Print Fair", 130, roster4, "slug"},
		{"long slug", longSlug, "Print Fair", 130, roster4, "slug"},
		{"empty slug", "", "Print Fair", 130, roster4, "slug"},
		{"pipe title", "case-title-pipe", "Print | Fair", 130, roster4, "title"},
		{"long title", "case-title-long", longTitle, 130, roster4, "title"},
		{"empty title", "case-title-empty", "", 130, roster4, "title"},
		{"close in past", "case-close-past", "Print Fair", 100, roster4, "future"},
		{"close too soon", "case-close-soon", "Print Fair", 110, roster4, "20-10000"},
		{"close too far", "case-close-far", "Print Fair", 10101, roster4, "20-10000"},
		{"one line", "case-one-line", "Print Fair", 130, adaAddr.String() + ",Printmaking", "2-12"},
		{"thirteen lines", "case-many-lines", "Print Fair", 130, manyLines, "2-12"},
		{"duplicate holder", "case-dup-holder", "Print Fair", 130,
			adaAddr.String() + ",Printmaking\n" + adaAddr.String() + ",Ceramics", "duplicate holder"},
		{"duplicate label", "case-dup-label", "Print Fair", 130,
			adaAddr.String() + ",Printmaking\n" + boAddr.String() + ",Printmaking", "duplicate seat label"},
		{"short address", "case-short-addr", "Print Fair", 130,
			"g1bad,Printmaking\n" + boAddr.String() + ",Ceramics", "40-byte"},
		{"bad bech32", "case-bad-bech", "Print Fair", 130,
			badBech + ",Printmaking\n" + boAddr.String() + ",Ceramics", "original-bech32"},
		{"trailing field", "case-trailing", "Print Fair", 130,
			adaAddr.String() + ",Printmaking,extra\n" + boAddr.String() + ",Ceramics", "exactly address,label"},
		{"crlf", "case-crlf", "Print Fair", 130,
			adaAddr.String() + ",Printmaking\r\n" + boAddr.String() + ",Ceramics", "LF line endings"},
		{"empty line", "case-empty-line", "Print Fair", 130,
			adaAddr.String() + ",Printmaking\n\n" + boAddr.String() + ",Ceramics", "empty line"},
		{"long roster", "case-long-roster", "Print Fair", 130, longRoster, "1-1024 bytes"},
	}

	for _, tc := range cases {
		panicked := false
		func() {
			defer func() {
				if r := recover(); r != nil {
					if !panicContains(r, tc.want) {
						panic(r)
					}
					panicked = true
				}
			}()
			create(hostAddr, tc.slug, tc.title, tc.close, tc.roster)
		}()
		if !panicked {
			t.Fatalf("%s did not panic", tc.name)
		}
	}
	if exchanges.Size() != 0 {
		t.Fatalf("state changed after validation failures: size %d", exchanges.Size())
	}
}

func TestCreateRejectsNonCanonicalHolders(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	cases := []createCase{
		{"encoded zero", "case-zero", "Print Fair", 130,
			zeroAddr + ",Printmaking\n" + boAddr.String() + ",Ceramics", "zero address"},
		{"uppercase", "case-upper", "Print Fair", 130,
			strings.ToUpper(adaAddr.String()) + ",Printmaking\n" + boAddr.String() + ",Ceramics", "canonical lowercase"},
		{"mixed case", "case-mixed", "Print Fair", 130,
			"G1" + adaAddr.String()[2:] + ",Printmaking\n" + boAddr.String() + ",Ceramics", "canonical lowercase"},
		{"uppercase duplicate spelling", "case-dup-spelling", "Print Fair", 130,
			adaAddr.String() + ",Printmaking\n" + strings.ToUpper(adaAddr.String()) + ",Ceramics", "canonical lowercase"},
		{"bad checksum", "case-checksum", "Print Fair", 130,
			"g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq96332f,Printmaking\n" + boAddr.String() + ",Ceramics", "original-bech32"},
	}
	for _, tc := range cases {
		panicked := false
		func() {
			defer func() {
				if r := recover(); r != nil {
					if !panicContains(r, tc.want) {
						panic(r)
					}
					panicked = true
				}
			}()
			create(hostAddr, tc.slug, tc.title, tc.close, tc.roster)
		}()
		if !panicked {
			t.Fatalf("%s did not panic", tc.name)
		}
	}
	if exchanges.Size() != 0 {
		t.Fatalf("invalid holders changed state: size %d", exchanges.Size())
	}
}

// bech32mVariant re-encodes the payload of a canonical 40-byte g1 address
// with the Bech32m checksum constant. The pinned VM decoder accepts the
// result, so the realm must reject it explicitly.
func bech32mVariant(t *testing.T, canonical string) string {
	t.Helper()
	if len(canonical) != 40 || canonical[0] != 'g' || canonical[1] != '1' {
		t.Fatalf("not a canonical g1 address: %q", canonical)
	}
	var payload [32]byte
	for i := 0; i < 32; i++ {
		value := strings.IndexByte(bech32Charset, canonical[i+2])
		if value < 0 {
			t.Fatalf("non-charset payload byte in %q", canonical)
		}
		payload[i] = byte(value)
	}
	values := make([]byte, 0, 41)
	values = append(values, byte(3), byte(0), byte(7))
	for i := 0; i < len(payload); i++ {
		values = append(values, payload[i])
	}
	values = append(values, 0, 0, 0, 0, 0, 0)
	checksum := bech32Polymod(values) ^ uint32(0x2bc830a3)
	var out string
	out = "g1"
	for i := 0; i < len(payload); i++ {
		out += string(bech32Charset[payload[i]])
	}
	for i := 0; i < 6; i++ {
		out += string(bech32Charset[(checksum>>uint(5*(5-i)))&31])
	}
	return out
}

func TestCanonicalAddressRequiresOriginalBech32(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)

	payload, ok := decodeCanonicalAddress(adaAddr.String())
	if !ok || len(payload) != 20 {
		t.Fatalf("canonical address did not decode: ok=%t len=%d", ok, len(payload))
	}
	adaM := bech32mVariant(t, adaAddr.String())
	zeroM := bech32mVariant(t, zeroAddr)
	if adaM == adaAddr.String() || zeroM == zeroAddr {
		t.Fatal("Bech32m fixture did not change the spelling")
	}
	if !address(adaM).IsValid() {
		t.Fatal("pinned VM decoder no longer accepts a Bech32m address")
	}
	if !address(zeroM).IsValid() {
		t.Fatal("pinned VM decoder no longer accepts a Bech32m zero address")
	}
	if _, ok := decodeCanonicalAddress(adaM); ok {
		t.Fatal("Bech32m address passed the original-Bech32 decoder")
	}
	if _, ok := decodeCanonicalAddress(zeroM); ok {
		t.Fatal("Bech32m zero address passed the original-Bech32 decoder")
	}
	if _, ok := decodeCanonicalAddress(strings.ToUpper(adaAddr.String())); ok {
		t.Fatal("uppercase address passed the lowercase decoder")
	}

	cases := []createCase{
		{"bech32m holder", "case-bech32m-holder", "Print Fair", 130,
			adaM + ",Printmaking\n" + boAddr.String() + ",Ceramics", "original-bech32"},
		{"bech32m duplicate spelling", "case-bech32m-dup", "Print Fair", 130,
			adaAddr.String() + ",Printmaking\n" + adaM + ",Ceramics", "original-bech32"},
		{"bech32m zero", "case-bech32m-zero", "Print Fair", 130,
			zeroM + ",Printmaking\n" + boAddr.String() + ",Ceramics", "original-bech32"},
	}
	for _, tc := range cases {
		panicked := false
		func() {
			defer func() {
				if r := recover(); r != nil {
					if !panicContains(r, tc.want) {
						panic(r)
					}
					panicked = true
				}
			}()
			create(hostAddr, tc.slug, tc.title, tc.close, tc.roster)
		}()
		if !panicked {
			t.Fatalf("Create accepted %s", tc.name)
		}

		panicked = false
		func() {
			defer func() {
				if r := recover(); r != nil {
					if !panicContains(r, tc.want) {
						panic(r)
					}
					panicked = true
				}
			}()
			parseRoster(hostAddr, tc.slug, tc.title, tc.close, tc.roster)
		}()
		if !panicked {
			t.Fatalf("parseRoster accepted %s", tc.name)
		}
	}
	if exchanges.Size() != 0 {
		t.Fatalf("Bech32m holders changed state: size %d", exchanges.Size())
	}
}

func TestRankFromEveryAcceptedHolder(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	create(hostAddr, "print-fair", "Print Fair", 130, roster4)
	holders := []address{adaAddr, boAddr, cyAddr, danAddr}
	for i, holder := range holders {
		choice := ufmt.Sprintf("%d", (i+1)%4+1)
		rank(holder, hostAddr, "print-fair", 0, choice)
		row := SeatRow(hostAddr, "print-fair", uint8(i+1))
		if !strings.Contains(row, "|"+choice+"|1|0|0") {
			t.Fatalf("seat %d row after rank = %q", i+1, row)
		}
	}
}

func TestQueriesRejectMalformedSlugBeforeLookup(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	create(hostAddr, "print-fair", "Print Fair", 130, roster4)
	for _, slug := range []string{"", "Bad", "-bad", "bad-", strings.Repeat("a", 33)} {
		panicked := false
		func() {
			defer func() {
				if r := recover(); r != nil {
					if !panicContains(r, "slug") {
						panic(r)
					}
					panicked = true
				}
			}()
			Header(hostAddr, slug)
		}()
		if !panicked {
			t.Fatalf("Header accepted malformed slug %q", slug)
		}
	}
}

func TestRankUpdatesRevisionAndClears(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	create(hostAddr, "print-fair", "Print Fair", 130, roster4)

	rank(adaAddr, hostAddr, "print-fair", 0, "2,3")
	want := "seatbraid/v1|1|g1sp8v98h2gadm5jggtzz9w5ksexqn68ympsd68h|Printmaking|2,3|1|0|0"
	if got := SeatRow(hostAddr, "print-fair", 1); got != want {
		t.Fatalf("ranked row = %q", got)
	}

	rank(adaAddr, hostAddr, "print-fair", 1, "")
	want = "seatbraid/v1|1|g1sp8v98h2gadm5jggtzz9w5ksexqn68ympsd68h|Printmaking||2|0|0"
	if got := SeatRow(hostAddr, "print-fair", 1); got != want {
		t.Fatalf("cleared row = %q", got)
	}
}

func TestRankRejectsStaleAndOverflow(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	create(hostAddr, "print-fair", "Print Fair", 130, roster4)
	rank(adaAddr, hostAddr, "print-fair", 0, "2")

	panicked := false
	func() {
		defer func() {
			if r := recover(); r != nil {
				if !panicContains(r, "stale revision") {
					panic(r)
				}
				panicked = true
			}
		}()
		rank(adaAddr, hostAddr, "print-fair", 0, "3")
	}()
	if !panicked {
		t.Fatal("stale rank did not panic")
	}
	if got := SeatRow(hostAddr, "print-fair", 1); !strings.Contains(got, "|2|1|0|0") {
		t.Fatalf("stale rank changed state: %q", got)
	}

	key := exchangeKey(hostAddr, "print-fair")
	ex := exchanges.Get(key).(exchange)
	ex.Seats[0].Revision = maxUint32
	exchanges.Set(key, ex)
	panicked = false
	func() {
		defer func() {
			if r := recover(); r != nil {
				if !panicContains(r, "revision exhausted") {
					panic(r)
				}
				panicked = true
			}
		}()
		rank(adaAddr, hostAddr, "print-fair", maxUint32, "2")
	}()
	if !panicked {
		t.Fatal("overflow rank did not panic")
	}
}

func TestRankRejectsNonHolderAndClosed(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	create(hostAddr, "print-fair", "Print Fair", 130, roster4)

	panicked := false
	func() {
		defer func() {
			if r := recover(); r != nil {
				if !panicContains(r, "holds no seat") {
					panic(r)
				}
				panicked = true
			}
		}()
		rank(hostAddr, hostAddr, "print-fair", 0, "2")
	}()
	if !panicked {
		t.Fatal("non-holder rank did not panic")
	}

	testing.SetHeight(130)
	panicked = false
	func() {
		defer func() {
			if r := recover(); r != nil {
				if !panicContains(r, "closed") {
					panic(r)
				}
				panicked = true
			}
		}()
		rank(adaAddr, hostAddr, "print-fair", 0, "2")
	}()
	if !panicked {
		t.Fatal("closed rank did not panic")
	}
}

func TestRankRejectsMalformedChoices(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	create(hostAddr, "print-fair", "Print Fair", 130, roster4)

	overlong := ""
	for i := 0; i < 17; i++ {
		overlong += "2,"
	}
	cases := []string{"2,2", "5", "1", "02", " 2", "2,", "2,3,4,5", overlong}
	for _, input := range cases {
		panicked := false
		func() {
			defer func() {
				if r := recover(); r != nil {
					panicked = true
				}
			}()
			rank(adaAddr, hostAddr, "print-fair", 0, input)
		}()
		if !panicked {
			t.Fatalf("malformed choices %q did not panic", input)
		}
	}
	if got := SeatRow(hostAddr, "print-fair", 1); !strings.Contains(got, "|0|0|0") {
		t.Fatalf("failed rank changed state: %q", got)
	}
}

func TestSettlePrintFair(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	create(hostAddr, "print-fair", "Print Fair", 130, roster4)
	rank(adaAddr, hostAddr, "print-fair", 0, "2,3")
	rank(boAddr, hostAddr, "print-fair", 0, "3")
	rank(cyAddr, hostAddr, "print-fair", 0, "1")
	testing.SetHeight(130)
	settle(hostAddr, "print-fair")

	want := "seatbraid/v1|g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm|print-fair|Print Fair|130|4|true|1"
	if got := Header(hostAddr, "print-fair"); got != want {
		t.Fatalf("settled header = %q", got)
	}
	rows := []string{
		"seatbraid/v1|1|g1sp8v98h2gadm5jggtzz9w5ksexqn68ympsd68h|Printmaking|2,3|1|2|1",
		"seatbraid/v1|2|g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh|Ceramics|3|1|3|1",
		"seatbraid/v1|3|g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0|Bookbinding|1|1|1|1",
		"seatbraid/v1|4|g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c|Photography||0|4|1",
	}
	for i := 0; i < 4; i++ {
		if got := SeatRow(hostAddr, "print-fair", uint8(i+1)); got != rows[i] {
			t.Fatalf("seat %d = %q", i+1, got)
		}
	}

	ex := exchanges.Get(exchangeKey(hostAddr, "print-fair")).(exchange)
	if ex.RoundCount != 1 || ex.Rounds[0].CycleCount != 2 {
		t.Fatalf("rounds = %d cycles = %d", ex.RoundCount, ex.Rounds[0].CycleCount)
	}
	first := ex.Rounds[0].Cycles[0]
	if first.Count != 3 || first.Seats[0] != 1 || first.Seats[1] != 2 || first.Seats[2] != 3 {
		t.Fatalf("first cycle = %v", first)
	}
	second := ex.Rounds[0].Cycles[1]
	if second.Count != 1 || second.Seats[0] != 4 {
		t.Fatalf("second cycle = %v", second)
	}

	page := Render(":b/" + hostAddr.String() + "/print-fair")
	if !strings.Contains(page, "3 people moved. 1 kept their seat.") {
		t.Fatalf("exchange page summary missing: %s", page)
	}
	receipt := Render(":b/" + hostAddr.String() + "/print-fair/receipt")
	if !strings.Contains(receipt, "Receipt — Print Fair") || !strings.Contains(receipt, "Round 1") {
		t.Fatalf("receipt missing round: %s", receipt)
	}
	if !strings.Contains(receipt, "#1 Printmaking → #2 Ceramics → #3 Bookbinding → #1 Printmaking") {
		t.Fatalf("receipt cycle missing: %s", receipt)
	}
	if !strings.Contains(receipt, "#4 Photography (kept)") {
		t.Fatalf("receipt kept seat missing: %s", receipt)
	}
}

func TestSettleIsIdempotent(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	create(hostAddr, "print-fair", "Print Fair", 130, roster4)
	rank(adaAddr, hostAddr, "print-fair", 0, "2,3")
	rank(boAddr, hostAddr, "print-fair", 0, "3")
	rank(cyAddr, hostAddr, "print-fair", 0, "1")
	testing.SetHeight(130)
	settle(hostAddr, "print-fair")
	before := Header(hostAddr, "print-fair")
	settle(hostAddr, "print-fair")
	after := Header(hostAddr, "print-fair")
	if before != after {
		t.Fatalf("repeat settle changed header: %q -> %q", before, after)
	}
}

func TestSettleRejectsOpen(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	create(hostAddr, "print-fair", "Print Fair", 130, roster4)
	testing.SetHeight(129)
	panicked := false
	func() {
		defer func() {
			if r := recover(); r != nil {
				if !panicContains(r, "still open") {
					panic(r)
				}
				panicked = true
			}
		}()
		settle(hostAddr, "print-fair")
	}()
	if !panicked {
		t.Fatal("early settle did not panic")
	}
	if got := Header(hostAddr, "print-fair"); !strings.Contains(got, "|false|0") {
		t.Fatalf("failed settle changed state: %q", got)
	}
}

func TestSettleAtomicOnMatcherFailure(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	create(hostAddr, "print-fair", "Print Fair", 130, roster4)
	key := exchangeKey(hostAddr, "print-fair")
	ex := exchanges.Get(key).(exchange)
	ex.Seats[0].Choices[0] = 9
	ex.Seats[0].ChoiceCount = 1
	exchanges.Set(key, ex)
	testing.SetHeight(130)
	panicked := false
	func() {
		defer func() {
			if r := recover(); r != nil {
				panicked = true
			}
		}()
		settle(hostAddr, "print-fair")
	}()
	if !panicked {
		t.Fatal("corrupt settle did not panic")
	}
	if got := Header(hostAddr, "print-fair"); !strings.Contains(got, "|false|0") {
		t.Fatalf("failed settle changed state: %q", got)
	}
}

func TestQueriesRejectUnknown(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	create(hostAddr, "print-fair", "Print Fair", 130, roster4)
	panicked := false
	func() {
		defer func() {
			if r := recover(); r != nil {
				if !panicContains(r, "not found") {
					panic(r)
				}
				panicked = true
			}
		}()
		Header(hostAddr, "missing")
	}()
	if !panicked {
		t.Fatal("unknown Header did not panic")
	}

	panicked = false
	func() {
		defer func() {
			if r := recover(); r != nil {
				if !panicContains(r, "out of range") {
					panic(r)
				}
				panicked = true
			}
		}()
		SeatRow(hostAddr, "print-fair", 5)
	}()
	if !panicked {
		t.Fatal("unknown SeatRow did not panic")
	}
}

func TestRenderRoutesAndPagination(cur realm, t *testing.T) {
	resetState()
	empty := Render("")
	if !strings.Contains(empty, "No exchanges yet") {
		t.Fatalf("empty home = %s", empty)
	}
	testing.SetHeight(100)
	create(hostAddr, "print-fair", "Print Fair", 130, roster4)

	home := Render("")
	if !strings.Contains(home, "print-fair") || !strings.Contains(home, "Print Fair") {
		t.Fatalf("home missing exchange: %s", home)
	}
	open := Render(":b/" + hostAddr.String() + "/print-fair")
	if !strings.Contains(open, "Phase: **open**") || !strings.Contains(open, "Holders may rank") {
		t.Fatalf("open page = %s", open)
	}
	if !strings.Contains(Render("b/"+hostAddr.String()+"/print-fair"), "Phase: **open**") {
		t.Fatal("gnoweb-style route without colon failed")
	}
	rank(adaAddr, hostAddr, "print-fair", 0, "2,3")
	rank(boAddr, hostAddr, "print-fair", 0, "3")
	rank(cyAddr, hostAddr, "print-fair", 0, "1")
	testing.SetHeight(130)
	ready := Render(":b/" + hostAddr.String() + "/print-fair")
	if !strings.Contains(ready, "ready to settle") {
		t.Fatalf("ready page = %s", ready)
	}
	settle(hostAddr, "print-fair")
	settled := Render(":b/" + hostAddr.String() + "/print-fair")
	if !strings.Contains(settled, "3 people moved. 1 kept their seat.") {
		t.Fatalf("settled page = %s", settled)
	}
	receipt := Render(":b/" + hostAddr.String() + "/print-fair/receipt")
	if !strings.Contains(receipt, "Door list") || !strings.Contains(receipt, "kept seat") {
		t.Fatalf("receipt = %s", receipt)
	}

	missing := Render(":b/" + hostAddr.String() + "/missing")
	if !strings.Contains(missing, "Exchange not found") {
		t.Fatalf("missing page = %s", missing)
	}
	missingReceipt := Render(":b/" + hostAddr.String() + "/missing/receipt")
	if !strings.Contains(missingReceipt, "Receipt not found") {
		t.Fatalf("missing receipt = %s", missingReceipt)
	}
	if !strings.Contains(Render(":b/not-an-address/foo"), "Malformed exchange route") {
		t.Fatal("malformed host route not rejected")
	}
	if !strings.Contains(Render(":b/"+hostAddr.String()+"/BadSlug"), "Malformed exchange route") {
		t.Fatal("malformed slug route not rejected")
	}
	if !strings.Contains(Render(":b/"+hostAddr.String()+"/print-fair/extra"), "Malformed exchange route") {
		t.Fatal("extra segment route not rejected")
	}
	if !strings.Contains(Render("nonsense"), "Unknown route") {
		t.Fatal("unknown route not rejected")
	}
	longPath := ""
	for i := 0; i < 193; i++ {
		longPath += "a"
	}
	if !strings.Contains(Render(longPath), "longer than 192") {
		t.Fatal("long path not rejected")
	}
	if !strings.Contains(Render(":"+longPath[1:]), "longer than 192") {
		t.Fatal("raw long path with colon not rejected")
	}
}

func pageSlugs(page string) []string {
	var out []string
	rest := page
	for {
		i := strings.Index(rest, "[ex-")
		if i < 0 {
			break
		}
		rest = rest[i+1:]
		j := strings.Index(rest, "]")
		if j < 0 {
			break
		}
		out = append(out, rest[:j])
		rest = rest[j+1:]
	}
	return out
}

func nextCursor(page string) string {
	marker := ":page/"
	i := strings.Index(page, marker)
	if i < 0 {
		return ""
	}
	rest := page[i+len(marker):]
	j := strings.Index(rest, ")")
	if j < 0 {
		return ""
	}
	return rest[:j]
}

func TestDirectoryPagination(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	for i := 0; i < 21; i++ {
		slug := "ex-" + ufmt.Sprintf("%d", i)
		create(hostAddr, slug, "Exchange "+ufmt.Sprintf("%d", i), 130, roster2)
	}
	if exchanges.Size() != 21 {
		t.Fatalf("directory size = %d", exchanges.Size())
	}

	seen := make(map[string]bool)
	page := Render("")
	pages := 0
	for {
		slugs := pageSlugs(page)
		if len(slugs) > 10 {
			t.Fatalf("page has %d rows", len(slugs))
		}
		for _, slug := range slugs {
			if seen[slug] {
				t.Fatalf("duplicate slug %s", slug)
			}
			seen[slug] = true
		}
		pages++
		cursor := nextCursor(page)
		if cursor == "" {
			break
		}
		if pages > 5 {
			t.Fatal("pagination did not terminate")
		}
		page = Render("page/" + cursor)
	}
	if len(seen) != 21 {
		t.Fatalf("saw %d exchanges over %d pages", len(seen), pages)
	}
	if pages != 3 {
		t.Fatalf("pages = %d", pages)
	}
}
