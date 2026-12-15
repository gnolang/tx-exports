package wire

import (
	"chain"
	"testing"
)

const testAlice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")

func assertEq(t *testing.T, got, want string) {
	t.Helper()
	if got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

func assertAttrEq(t *testing.T, got, want Attr) {
	t.Helper()
	if got.Key != want.Key || got.Value != want.Value {
		t.Fatalf("got %+v, want %+v", got, want)
	}
}

func assertPanicsWith(t *testing.T, wantMsg string, fn func()) {
	t.Helper()
	defer func() {
		r := recover()
		if r == nil {
			t.Fatalf("expected panic %q, did not panic", wantMsg)
		}
		if r != wantMsg {
			t.Fatalf("panic = %v, want %q", r, wantMsg)
		}
	}()
	fn()
}

func TestAttrConstructors(t *testing.T) {
	c := chain.NewCoin("ugnot", 1500)
	cs := chain.NewCoins(c, chain.NewCoin("uatom", 42))

	assertAttrEq(t, Str("k", "v"), Attr{Key: "k", Value: "v"})
	assertAttrEq(t, Int("n", -7), Attr{Key: "n", Value: "-7"})
	assertAttrEq(t, Int64("i64", -9000000000), Attr{Key: "i64", Value: "-9000000000"})
	assertAttrEq(t, Uint64("u64", 18000000000), Attr{Key: "u64", Value: "18000000000"})
	assertAttrEq(t, Bool("ok", true), Attr{Key: "ok", Value: "true"})
	assertAttrEq(t, Addr("who", testAlice), Attr{Key: "who", Value: testAlice.String()})
	assertAttrEq(t, Coin("fee", c), Attr{Key: "fee", Value: "1500ugnot"})
	assertAttrEq(t, Coins("bal", cs), Attr{Key: "bal", Value: cs.String()})
}

func TestEmitValidAndPanics(t *testing.T) {
	Emit(
		"BidPlaced",
		Addr("bidder", testAlice),
		Uint64("amount", 5000000),
		Bool("autoExtend", false),
	)

	assertPanicsWith(t, "wire: eventType cannot be empty", func() {
		Emit("", Str("a", "b"))
	})

	assertPanicsWith(t, "wire: attribute key cannot be empty", func() {
		Emit("BadAttr", Str("", "b"))
	})
}

func TestSchemaJSON(t *testing.T) {
	got := SchemaJSON(
		"1.2.0",
		Event("RealmRegistered", Field("pkgPath", "string"), Field("owner", "address")),
		Event("BidPlaced", Field("amount", "uint64")),
	)
	want := `{"wireVersion":"0.1.0","realmVersion":"1.2.0","events":[{"name":"RealmRegistered","fields":[{"name":"pkgPath","type":"string"},{"name":"owner","type":"address"}]},{"name":"BidPlaced","fields":[{"name":"amount","type":"uint64"}]}]}`
	assertEq(t, got, want)

	// Verify escaping of quotes, backslashes, and newlines.
	escaped := SchemaJSON(`1.0"`, Event("Ev\n1", Field(`a\b`, "string")))
	wantEscaped := `{"wireVersion":"0.1.0","realmVersion":"1.0\"","events":[{"name":"Ev\n1","fields":[{"name":"a\\b","type":"string"}]}]}`
	assertEq(t, escaped, wantEscaped)
}
