package molt

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestBatchRoundTrip(t *testing.T) {
	in := []record{
		{"", ""},
		{"a", "1"},
		{"12:34", "5:x"},
		{"jar/g1abc", "100:7:a note: with colons\nand a newline"},
		{"ключ", "значение"},
	}
	var b strings.Builder
	for _, r := range in {
		writeRecord(&b, r.key, r.value)
	}
	out := decode(b.String())
	uassert.Equal(t, len(in), len(out))
	for i := range in {
		uassert.Equal(t, in[i].key, out[i].key)
		uassert.Equal(t, in[i].value, out[i].value)
	}
	uassert.Equal(t, 0, len(decode("")))
}

func TestBatchRejectsMalformed(t *testing.T) {
	for _, bad := range []string{
		"x",              // no length
		"1:a",            // key without value
		"3:ab1:c",        // key length past the value's prefix
		"1:a9:short",     // value longer than the batch
		"-1:a1:b",        // sign
		"+1:a1:b",        // sign
		"1a1:b",          // no colon
		"1234567890:a0:", // length too long to parse
	} {
		uassert.PanicsWithMessage(t, nil, ErrBadBatch.Error(), func() { decode(bad) }, bad)
	}

	var b strings.Builder
	for i := 0; i <= MaxBatch; i++ {
		writeRecord(&b, "k", "v")
	}
	uassert.PanicsWithMessage(t, nil, ErrBadBatch.Error(), func() { decode(b.String()) }, "too many records")
}

func TestDigestBindsFieldsAndPaths(t *testing.T) {
	d := seed("gno.land/r/a/v0", "gno.land/r/a/v1")
	uassert.NotEqual(t, fold(d, "ab", "c"), fold(d, "a", "bc"))
	uassert.NotEqual(t, fold(d, "", "abc"), fold(d, "abc", ""))
	uassert.NotEqual(t, d, seed("gno.land/r/a/v0", "gno.land/r/a/v2"))
	uassert.NotEqual(t, d, seed("gno.land/r/a/v1", "gno.land/r/a/v0"))
	uassert.Equal(t, 64, len(hexOf(d)))
}
