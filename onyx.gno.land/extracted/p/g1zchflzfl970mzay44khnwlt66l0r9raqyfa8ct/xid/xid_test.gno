package xid

import "testing"

const (
	pubA = "eae1c8793b5597c4b3f490e76ac31172c439690f8ee14142bb851a61f9a49f0e"
	pubB = "627f17d893e5697a4ba2208bc80b0292e7f58d8120eb353c1b55429db9c6b196"
	msg  = "callsign/v1|resolve|chain=dev|realm=gno.land/r/test/callsign|uid=1519409240217198592|handle=_gnoland|iat=1796832000"
	sigA = "8c68784d70a0d7eeed9a10b6e6d3c883eccb87906e3e75763b4e4b6001dee8eaec16a207b2d4d457647e6d88f787c713875da6a12e96d30cb0557909d0c93d00"
	sigB = "d9a5064e788caec1e457e413c1ca04aa7e750030af176ad078221d0426128b01623b06f0980560b06af04d6b4ce43304014e70b51727d416f43b9d3132ad0703"
	// sigA over a different message
	sigAOther = "75a9f5c555cd8c81334a3d2dc34cf7276027910b9349e61ff8921d95d6a02b9b43171f3425783c462ff5c8940fe19f51e6c397852abfa6e099204bb1d6f1af0a"
)

func TestSnowflakeTimes(t *testing.T) {
	// @_gnoland's user id; its profile says "Joined April 2022".
	if got := CreatedAt(1519409240217198592); got != 1651090366 {
		t.Fatalf("user id time: got %d", got)
	}
	// A tweet posted 2026-12-07T11:06:47Z.
	if got := CreatedAt(2129895391328170241); got != 1796641607 {
		t.Fatalf("tweet id time: got %d", got)
	}
	if !IsLegacy(783214) || CreatedAtMs(783214) != TwitterEpochMs {
		t.Fatal("legacy ids must map to the epoch")
	}
	if d := AgeDays(1519409240217198592, 1651090366+10*86400+5); d != 10 {
		t.Fatalf("age days: got %d", d)
	}
	if d := AgeDays(1519409240217198592, 0); d != 0 {
		t.Fatalf("negative age must clamp to 0, got %d", d)
	}
}

func TestParseID(t *testing.T) {
	good := []string{"1", "783214", "18446744073709551615"}
	for _, s := range good {
		if _, err := ParseID(s); err != nil {
			t.Errorf("ParseID(%q): %v", s, err)
		}
	}
	bad := []string{"", "0", "-1", "12a", " 1", "18446744073709551616", "123456789012345678901"}
	for _, s := range bad {
		if _, err := ParseID(s); err == nil {
			t.Errorf("ParseID(%q) should fail", s)
		}
	}
}

func TestNormalizeHandle(t *testing.T) {
	cases := map[string]string{
		"@Alice":          "alice",
		"  _GNOLAND ":     "_gnoland",
		"ThePythonBoy352": "thepythonboy352",
	}
	for in, want := range cases {
		got, err := NormalizeHandle(in)
		if err != nil || got != want {
			t.Errorf("NormalizeHandle(%q) = %q, %v; want %q", in, got, err, want)
		}
	}
	for _, in := range []string{"", "@", "a-b", "sixteen_chars_xx", "émile", "a b"} {
		if _, err := NormalizeHandle(in); err == nil {
			t.Errorf("NormalizeHandle(%q) should fail", in)
		}
	}
	if Name("alice") != "alice@x" {
		t.Fatal("Name")
	}
}

func trustAll(string) bool { return true }

func TestVerifyQuorum(t *testing.T) {
	signers, err := VerifyQuorum(msg, pubA+":"+sigA, 1, trustAll)
	if err != nil || len(signers) != 1 || signers[0] != pubA {
		t.Fatalf("single signer: %v %v", signers, err)
	}
	// 2-of-2
	if _, err := VerifyQuorum(msg, pubA+":"+sigA+","+pubB+":"+sigB, 2, trustAll); err != nil {
		t.Fatalf("2-of-2: %v", err)
	}
	// Only A trusted: B's valid signature must not count.
	onlyA := func(p string) bool { return p == pubA }
	if _, err := VerifyQuorum(msg, pubA+":"+sigA+","+pubB+":"+sigB, 2, onlyA); err != ErrQuorumNotMet {
		t.Fatalf("untrusted signer counted: %v", err)
	}
	// Signature over another message.
	if _, err := VerifyQuorum(msg, pubA+":"+sigAOther, 1, trustAll); err != ErrQuorumNotMet {
		t.Fatalf("wrong-message signature accepted: %v", err)
	}
	// Same attestor twice cannot fake a quorum.
	if _, err := VerifyQuorum(msg, pubA+":"+sigA+","+pubA+":"+sigA, 2, trustAll); err != ErrDuplicateSign {
		t.Fatalf("duplicate signer: %v", err)
	}
	for _, spec := range []string{"", "nope", pubA + ":zz", pubA + sigA, "00:" + sigA} {
		if _, err := VerifyQuorum(msg, spec, 1, trustAll); err != ErrBadSigFormat {
			t.Errorf("spec %q: got %v", spec, err)
		}
	}
}

func TestMessagesAreStable(t *testing.T) {
	got := ResolveMessage("dev", "gno.land/r/test/callsign", "1519409240217198592", "_gnoland", 1796832000)
	if got != msg {
		t.Fatalf("resolve message changed:\n%s", got)
	}
	l := LinkMessage("onyx-1", "r", "1", "a", "g1x", "2", true, 5)
	if l != "callsign/v1|link|chain=onyx-1|realm=r|uid=1|handle=a|addr=g1x|tweet=2|blue=1|iat=5" {
		t.Fatalf("link message changed:\n%s", l)
	}
}
