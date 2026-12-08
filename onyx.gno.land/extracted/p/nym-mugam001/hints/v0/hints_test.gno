// Does not cover each panic message (validate_test.gno) or string escaping byte by byte (encode_test.gno).

package hints

import (
	"testing"
)

func TestGNOT(t *testing.T) {
	u := GNOT()
	if u.Display != "GNOT" || u.Base != "ugnot" || u.Decimals != 6 {
		t.Fatalf("GNOT() = %+v", *u)
	}
	u.Decimals = 0
	again := GNOT()
	if again == u || again.Decimals != 6 {
		t.Fatal("GNOT() must return a new Unit on every call")
	}
}

func accepts(t *testing.T, name string, funcs ...Func) {
	t.Helper()
	if msg := panicMessage(func() { New(funcs...) }); msg != "" {
		t.Errorf("%s: New panicked: %s", name, msg)
	}
}

func TestNewAcceptsNoFuncs(t *testing.T) {
	accepts(t, "no funcs")
}

func TestNewAcceptsEveryLimit(t *testing.T) {
	accepts(t, "64 funcs", manyFuncs(64)...)
	accepts(t, "32 params", Func{Name: "F", Params: manyParams(32)})
	accepts(t, "32 choices", Func{Name: "F", Params: []Param{{Name: "p", Choices: manyChoices(32)}}})
	accepts(t, "longest text", Func{
		Name:        "F",
		Label:       runes(80),
		Description: runes(280),
		Send:        &Unit{Display: runes(16), Base: runes(16), Decimals: 18},
		Params: []Param{{
			Name:        "p",
			Label:       runes(80),
			Description: runes(280),
			Example:     runes(120),
			Unit:        &Unit{Display: "x", Base: "y", Decimals: 0},
			Choices:     []Choice{{Value: runes(120), Label: runes(80)}},
			MaxLen:      65536,
		}},
	})
	accepts(t, "maxLen zero", Func{Name: "F", Params: []Param{{Name: "p", MaxLen: 0}}})
}

func TestNewAcceptsBounds(t *testing.T) {
	pairs := [][2]string{
		{"-5", "3"}, {"-2", "-1"}, {"-10", "-9"}, {"9", "10"}, {"12", "13"}, {"5", "5"}, {"0", "0"},
		{"-1000000000000000000000000000000", "1000000000000000000000000000000"},
		{"18446744073709551615", "18446744073709551616"},
		{"7", ""}, {"", "-7"}, {"", ""},
	}
	for _, p := range pairs {
		accepts(t, "min "+p[0]+" max "+p[1], Func{Name: "F", Params: []Param{{Name: "p", Min: p[0], Max: p[1]}}})
	}
}

// Text that is not a control character is display text, whatever script or
// symbol it uses; only names and choice values have stricter rules.
func TestNewAcceptsUnusualText(t *testing.T) {
	accepts(t, "unusual text", Func{
		Name:        "\U000000d1and\U000000fa",
		Label:       "quote \" backslash \\ separators \U00002028\U00002029 emoji \U0001F600",
		Description: "zero width joiner \U0001F469\U0000200d\U0001F4BB bidi \U0000202e byte order mark \U0000feff",
		Send:        &Unit{Display: "\U0001FA99", Base: "u\U000000b5", Decimals: 3},
		Params: []Param{
			{Name: "gr\U000000f6\U000000dfe", Example: "invalid \xff\xfe utf-8"},
			{Name: "_x"},
			{Name: "x_1"},
			{Name: "types"},
			{Name: "Type"},
			{Name: "\U000065e5\U0000672c"},
			{Name: "kind", Choices: []Choice{{Value: "\U0001F600"}, {Value: "\U00002028"}, {Value: "\U0000fffd"}}},
		},
	})
}
