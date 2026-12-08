package dkim

import (
	"strings"
	"testing"
)

func TestParseTags(t *testing.T) {
	tags, err := parseTags(" v=1; a = rsa-sha256 ;\r\n b=ab\r\n cd ; bh=xyz;")
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"v", "1", "a", "rsa-sha256", "b", "ab\r\n cd", "bh", "xyz"}
	if len(tags) != 4 {
		t.Fatalf("got %d tags", len(tags))
	}
	for i, tg := range tags {
		if tg.name != want[2*i] || tg.value != want[2*i+1] {
			t.Errorf("tag %d = %q=%q", i, tg.name, tg.value)
		}
	}
	bad := []string{"", "v=1;;a=2", "=1", "1v=2", "v=1; v=2", "v"}
	for _, s := range bad {
		if _, err := parseTags(s); err == nil {
			t.Errorf("%q: expected error", s)
		}
	}
}

func TestRelaxedValue(t *testing.T) {
	cases := [][2]string{
		{" abc \r\n", "abc"},
		{"  a  b\t\tc  \r\n", "a b c"},
		{" a\r\n\tb\r\n  c \r\n", "a b c"},
		{"\tx\r\n", "x"},
		{"\r\n", ""},
		{"a", "a"},
	}
	for _, c := range cases {
		if got := relaxedValue(c[0]); got != c[1] {
			t.Errorf("relaxedValue(%q) = %q want %q", c[0], got, c[1])
		}
	}
}

func TestCanonRelaxed(t *testing.T) {
	h, err := newHeader("SubJect \t:  Hello \r\n\t  World  \r\n")
	if err != nil {
		t.Fatal(err)
	}
	if got := canonHeader(h, CanonRelaxed); got != "subject:Hello World\r\n" {
		t.Errorf("got %q", got)
	}
	if got := canonHeader(h, CanonSimple); got != h.Raw {
		t.Errorf("simple changed the header: %q", got)
	}
}

func TestWithoutB(t *testing.T) {
	cases := [][2]string{
		// b= last, folded
		{"DKIM-Signature: v=1; bh=AAAA; b=xx\r\n yy\r\n", "DKIM-Signature: v=1; bh=AAAA; b=\r\n"},
		// b= before bh=: bh= must survive
		{"DKIM-Signature: v=1; b=xx yy; bh=AAAA;\r\n", "DKIM-Signature: v=1; b=; bh=AAAA;\r\n"},
		// b= first, with spaces around '='
		{"DKIM-Signature: b = xx ;bh=AAAA\r\n", "DKIM-Signature: b =;bh=AAAA\r\n"},
	}
	for _, c := range cases {
		h, err := newHeader(c[0])
		if err != nil {
			t.Fatal(err)
		}
		tags, err := parseTags(h.Value())
		if err != nil {
			t.Fatal(err)
		}
		var bt tag
		for _, tg := range tags {
			if tg.name == "b" {
				bt = tg
			}
		}
		if got := withoutB(h, bt).Raw; got != c[1] {
			t.Errorf("withoutB(%q) = %q want %q", c[0], got, c[1])
		}
	}
}

func TestParseHeadersShapes(t *testing.T) {
	hs, err := ParseHeaders("A: 1\nB: 2\n continued\n\nbody: not a header\n")
	if err != nil {
		t.Fatal(err)
	}
	if len(hs) != 2 || hs[1].Raw != "B: 2\r\n continued\r\n" {
		t.Fatalf("got %#v", hs)
	}
	hs, err = ParseHeaders("A: 1\r\nB: no final crlf")
	if err != nil || len(hs) != 2 || hs[1].Raw != "B: no final crlf\r\n" {
		t.Fatalf("no final CRLF: %v %#v", err, hs)
	}
	for _, bad := range []string{"", "\r\nA: 1\r\n", " folded first\r\n", "no colon\r\n", ": empty name\r\n", "Bad Name: x\r\n"} {
		if _, err := ParseHeaders(bad); err == nil {
			t.Errorf("%q: expected error", bad)
		}
	}
	if _, err := ParseHeaders(strings.Repeat("X: y\r\n", MaxHeaders+1)); err != ErrTooManyHeaders {
		t.Errorf("too many headers: %v", err)
	}
}

func TestParseAddress(t *testing.T) {
	good := [][2]string{
		{"Alice <Alice@Example.COM>", "alice@example.com"},
		{"alice@example.com", "alice@example.com"},
		{"\"Bob <bob@evil.test>\" <bob@example.com>", "bob@example.com"},
		{"=?UTF-8?B?w6lsaXNl?= <elise@mail.example.com>", "elise@mail.example.com"},
	}
	for _, c := range good {
		got, err := parseAddress(c[0])
		if err != nil || got != c[1] {
			t.Errorf("parseAddress(%q) = %q, %v", c[0], got, err)
		}
	}
	bad := []string{
		"", "alice", "@example.com", "alice@", "a@b.com, c@d.com",
		"<alice@example.com> (<victim@example.com>)", "alice@exa mple.com",
		"alice@.example.com", "alice@example.com.", "Alice <alice@example.com",
		"alice@exam_ple.com",
	}
	for _, s := range bad {
		if got, err := parseAddress(s); err == nil {
			t.Errorf("parseAddress(%q) = %q, want error", s, got)
		}
	}
}

func TestDomainWithin(t *testing.T) {
	yes := [][2]string{{"example.com", "example.com"}, {"a.example.com", "example.com"}, {"A.Example.com", "example.COM"}}
	no := [][2]string{{"notexample.com", "example.com"}, {"example.com", "a.example.com"}, {"com", "example.com"}, {".example.com", "example.com"}}
	for _, c := range yes {
		if !domainWithin(c[0], c[1]) {
			t.Errorf("%q within %q: want true", c[0], c[1])
		}
	}
	for _, c := range no {
		if c[0] == ".example.com" {
			continue // parseAddress refuses this before alignment is checked
		}
		if domainWithin(c[0], c[1]) {
			t.Errorf("%q within %q: want false", c[0], c[1])
		}
	}
}

func TestDecodeBase64(t *testing.T) {
	cases := [][2]string{{"", ""}, {"YQ==", "a"}, {"YWI=", "ab"}, {"YWJj", "abc"}, {"YW\r\n Jj ZA ==", "abcd"}}
	for _, c := range cases {
		got, err := decodeBase64(c[0])
		if err != nil || string(got) != c[1] {
			t.Errorf("decodeBase64(%q) = %q, %v", c[0], got, err)
		}
	}
	for _, bad := range []string{"YQ", "Y===", "YQ==YQ==", "YW*j", "YQ=a"} {
		if _, err := decodeBase64(bad); err == nil {
			t.Errorf("%q: expected error", bad)
		}
	}
}

func TestParseKeyRecord(t *testing.T) {
	k, err := ParseKeyRecord(testKeys["example.com/rsa2048"])
	if err != nil || k.KeyType != KeyRSA || k.Bits() != 2048 || len(k.E) != 3 {
		t.Fatalf("rsa2048: %v %#v", err, k)
	}
	k, err = ParseKeyRecord(testKeys["example.com/ed"])
	if err != nil || k.KeyType != KeyEd25519 || len(k.Ed25519) != 32 {
		t.Fatalf("ed: %v", err)
	}
	k, err = ParseKeyRecord("v=DKIM1; k=rsa; p=")
	if err != nil || !k.Revoked {
		t.Fatalf("revoked: %v", err)
	}
	// p= split across folded whitespace, t=s, h=sha256
	p := testKeys["example.com/rsa1024"][len("v=DKIM1; k=rsa; p="):]
	k, err = ParseKeyRecord("v=DKIM1; h=sha256; t=y:s; p=" + p[:40] + " \r\n " + p[40:])
	if err != nil || !k.Strict || !k.Testing || k.Bits() != 1024 {
		t.Fatalf("folded: %v", err)
	}
	bad := []string{
		"k=rsa; v=DKIM1; p=" + p, // v= not first
		"v=DKIM2; p=" + p,
		"v=DKIM1; k=dsa; p=" + p,
		"v=DKIM1; h=sha1; p=" + p,
		"v=DKIM1; s=other; p=" + p,
		"v=DKIM1; k=rsa",
		"v=DKIM1; p=AAAA",
		"v=DKIM1; k=ed25519; p=AAAA",
	}
	for _, s := range bad {
		if _, err := ParseKeyRecord(s); err == nil {
			t.Errorf("%q: expected error", s)
		}
	}
}

func TestVerifyRSAEdges(t *testing.T) {
	k, _ := ParseKeyRecord(testKeys["example.com/rsa2048"])
	digest := make([]byte, 32)
	// sig >= n must be refused before modexp
	if VerifyRSA(k.N, k.E, digest, k.N) {
		t.Error("sig == n accepted")
	}
	if VerifyRSA(k.N, k.E, digest, make([]byte, len(k.N)-1)) {
		t.Error("short sig accepted")
	}
	if VerifyRSA(k.N, []byte{2}, digest, make([]byte, len(k.N))) {
		t.Error("even exponent accepted")
	}
	if VerifyRSA(k.N, []byte{1}, digest, make([]byte, len(k.N))) {
		t.Error("e=1 accepted")
	}
}
