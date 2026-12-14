package codec

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestIDKey(t *testing.T) {
	uassert.Equal(t, "00000000000000000000", IDKey(0))
	uassert.Equal(t, "00000000000000000042", IDKey(42))
	uassert.Equal(t, "18446744073709551615", IDKey(1<<64-1))
	uassert.Equal(t, IDKeyWidth, len(IDKey(7)))
	uassert.True(t, IDKey(9) < IDKey(10), "the keys sort like the ids")
}

func TestPad(cur realm, t *testing.T) {
	uassert.Equal(t, "0042", Pad(42, 4))
	uassert.Equal(t, "9999", Pad(9999, 4))
	uassert.Equal(t, "000", Pad(0, 3))
	uassert.Equal(t, "09223372036854775807", Pad(1<<63-1, IDKeyWidth))
	uassert.PanicsWithMessage(t, cur, "codec: a number too large to store", func() { Pad(10_000, 4) })
	uassert.PanicsWithMessage(t, cur, "codec: a number too large to store", func() { Pad(1, IDKeyWidth+1) })
	uassert.PanicsWithMessage(t, cur, "codec: a negative number where none can be", func() { Pad(-1, 4) })
}

func TestAtou(t *testing.T) {
	uassert.Equal(t, uint64(0), Atou(""))
	uassert.Equal(t, uint64(42), Atou("0042"))
	uassert.Equal(t, uint64(1<<64-1), Atou(IDKey(1<<64-1)))
}

func TestParseInt(t *testing.T) {
	good := []struct {
		in   string
		want int64
	}{
		{"0", 0}, {"7", 7}, {"-1", -1}, {"0012", 12}, {"999999999999999999", 999_999_999_999_999_999}, {"-999999999999999999", -999_999_999_999_999_999},
	}
	for _, testCase := range good {
		parsed, ok := ParseInt(testCase.in)
		uassert.True(t, ok, testCase.in)
		uassert.Equal(t, testCase.want, parsed, testCase.in)
	}
	for _, in := range []string{"", "-", "+1", "1-", "1 ", " 1", "1.5", "x", "--1", "1000000000000000000"} {
		_, ok := ParseInt(in)
		uassert.False(t, ok, in)
	}
}

func TestIsID(t *testing.T) {
	uassert.True(t, IsID("lava-crystal"))
	uassert.True(t, IsID("a"))
	uassert.True(t, IsID(strings.Repeat("z", MaxIDLen)))
	for _, id := range []string{"", strings.Repeat("z", MaxIDLen+1), "Lava", "lava crystal", "lava_crystal", `lava"`, "é"} {
		uassert.False(t, IsID(id), id)
	}
}

func TestJSON(t *testing.T) {
	uassert.Equal(t, `"plain"`, Str("plain"))
	uassert.Equal(t, `"a\"b\\c\u000a\u001f"`, Str("a\"b\\c\n\x1f"))
	uassert.Equal(t, `"é"`, Str("é"))
	uassert.Equal(t, "\"a\xffb\\\"\"", Str("a\xffb\""), "the bytes of a text that is not UTF-8 are kept")
	// A text cannot close its string and add a member.
	uassert.Equal(t, `{"name":"x\",\"admin\":true"}`, Obj(Field("name", Str(`x","admin":true`))))
	uassert.Equal(t, `{"k":[1,-2,true,false]}`, Obj(Field("k", Arr([]string{Uint(1), Int(-2), Bool(true), Bool(false)}))))
	uassert.Equal(t, `{}`, Obj())
	uassert.Equal(t, `[]`, Arr(nil))
}
