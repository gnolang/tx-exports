// Does not cover inputs New accepts or the JSON it produces: see hints_test.gno and encode_test.gno.

package hints

import (
	"strconv"
	"strings"
	"testing"
)

// panicMessage runs f and returns the text it panicked with, or "" when it
// returned normally.
func panicMessage(f func()) (msg string) {
	defer func() {
		if r := recover(); r != nil {
			s, ok := r.(string)
			if !ok {
				s = "panicked with a value that is not a string"
			}
			msg = s
		}
	}()
	f()
	return ""
}

func validFunc() Func {
	return Func{
		Name:        "Tip",
		Label:       "Send a tip",
		Description: "Pays the owner of this realm.",
		Send:        GNOT(),
		Params: []Param{
			{Name: "amount", Label: "Amount", Unit: GNOT(), Min: "1", Max: "1000000"},
			{Name: "mood", Choices: []Choice{{Value: "happy", Label: "Happy"}, {Value: "calm"}}},
		},
	}
}

func oneFunc(edit func(f *Func)) []Func {
	f := validFunc()
	edit(&f)
	return []Func{f}
}

func manyFuncs(n int) []Func {
	funcs := make([]Func, n)
	for i := range funcs {
		funcs[i] = Func{Name: "F" + strconv.Itoa(i)}
	}
	return funcs
}

func manyParams(n int) []Param {
	params := make([]Param, n)
	for i := range params {
		params[i] = Param{Name: "p" + strconv.Itoa(i)}
	}
	return params
}

func manyChoices(n int) []Choice {
	choices := make([]Choice, n)
	for i := range choices {
		choices[i] = Choice{Value: "c" + strconv.Itoa(i)}
	}
	return choices
}

// runes returns n two-byte runes, so a limit counted in bytes would fail.
func runes(n int) string {
	return strings.Repeat("\U000000e9", n)
}

type panicCase struct {
	name  string
	funcs []Func
	want  string
}

func TestNewPanics(t *testing.T) {
	const fn = `hints: funcs[0] "Tip": `
	const amount = fn + `params[0] "amount": `
	const mood = fn + `params[1] "mood": `
	cases := []panicCase{
		{"too_many_funcs", manyFuncs(65), `hints: 65 funcs, limit 64`},

		{"func_name_empty", oneFunc(func(f *Func) { f.Name = "" }),
			`hints: funcs[0] "": name must be an exported Go identifier`},
		{"func_name_lower_case", oneFunc(func(f *Func) { f.Name = "tip" }),
			`hints: funcs[0] "tip": name must be an exported Go identifier`},
		{"func_name_starts_with_digit", oneFunc(func(f *Func) { f.Name = "9Tip" }),
			`hints: funcs[0] "9Tip": name must be an exported Go identifier`},
		{"func_name_starts_with_underscore", oneFunc(func(f *Func) { f.Name = "_Tip" }),
			`hints: funcs[0] "_Tip": name must be an exported Go identifier`},
		{"func_name_has_hyphen", oneFunc(func(f *Func) { f.Name = "Tip-Now" }),
			`hints: funcs[0] "Tip-Now": name must be an exported Go identifier`},
		{"func_name_title_case_letter", oneFunc(func(f *Func) { f.Name = "\U000001c5x" }),
			"hints: funcs[0] \"\U000001c5x\": name must be an exported Go identifier"},
		{"func_name_invalid_utf8", oneFunc(func(f *Func) { f.Name = "T\xffip" }),
			`hints: funcs[0] "T\xffip": name must be an exported Go identifier`},
		{"func_name_duplicate", []Func{validFunc(), validFunc()},
			`hints: funcs[1] "Tip": name is a duplicate of funcs[0]`},
		{"func_label_too_long", oneFunc(func(f *Func) { f.Label = runes(81) }),
			fn + `label is 81 runes, limit 80`},
		{"func_label_control", oneFunc(func(f *Func) { f.Label = "line\nbreak" }),
			fn + `label contains control character '\n'`},
		{"func_description_too_long", oneFunc(func(f *Func) { f.Description = runes(281) }),
			fn + `description is 281 runes, limit 280`},
		{"func_description_control", oneFunc(func(f *Func) { f.Description = "del\x7f" }),
			fn + `description contains control character '\x7f'`},

		{"send_display_empty", oneFunc(func(f *Func) { f.Send = &Unit{Base: "ugnot", Decimals: 6} }),
			fn + `send: display is empty`},
		{"send_display_too_long", oneFunc(func(f *Func) { f.Send.Display = runes(17) }),
			fn + `send: display is 17 runes, limit 16`},
		{"send_display_control", oneFunc(func(f *Func) { f.Send.Display = "G\tNOT" }),
			fn + `send: display contains control character '\t'`},
		{"send_base_empty", oneFunc(func(f *Func) { f.Send = &Unit{Display: "GNOT", Decimals: 6} }),
			fn + `send: base is empty`},
		{"send_base_too_long", oneFunc(func(f *Func) { f.Send.Base = runes(17) }),
			fn + `send: base is 17 runes, limit 16`},
		{"send_base_control", oneFunc(func(f *Func) { f.Send.Base = "u\u0085" }),
			fn + `send: base contains control character '\u0085'`},
		{"send_decimals_negative", oneFunc(func(f *Func) { f.Send.Decimals = -1 }),
			fn + `send: decimals is -1, must be 0 to 18`},
		{"send_decimals_above_18", oneFunc(func(f *Func) { f.Send.Decimals = 19 }),
			fn + `send: decimals is 19, must be 0 to 18`},

		{"too_many_params", oneFunc(func(f *Func) { f.Params = manyParams(33) }),
			fn + `33 params, limit 32`},
		{"param_name_empty", oneFunc(func(f *Func) { f.Params[0].Name = "" }),
			fn + `params[0] "": name must be a Go identifier`},
		{"param_name_starts_with_digit", oneFunc(func(f *Func) { f.Params[0].Name = "1st" }),
			fn + `params[0] "1st": name must be a Go identifier`},
		{"param_name_has_space", oneFunc(func(f *Func) { f.Params[0].Name = "my amount" }),
			fn + `params[0] "my amount": name must be a Go identifier`},
		{"param_name_invalid_utf8", oneFunc(func(f *Func) { f.Params[0].Name = "a\xff" }),
			fn + `params[0] "a\xff": name must be a Go identifier`},
		{"param_name_blank", oneFunc(func(f *Func) { f.Params[0].Name = "_" }),
			fn + `params[0] "_": name is the blank identifier, which no hint can be matched to`},
		{"param_name_keyword", oneFunc(func(f *Func) { f.Params[0].Name = "type" }),
			fn + `params[0] "type": name is a Go keyword`},
		{"param_name_duplicate", oneFunc(func(f *Func) { f.Params[1].Name = "amount" }),
			fn + `params[1] "amount": name is a duplicate of params[0]`},
		{"param_label_too_long", oneFunc(func(f *Func) { f.Params[0].Label = runes(81) }),
			amount + `label is 81 runes, limit 80`},
		{"param_label_control", oneFunc(func(f *Func) { f.Params[0].Label = "nul\x00" }),
			amount + `label contains control character '\x00'`},
		{"param_description_too_long", oneFunc(func(f *Func) { f.Params[0].Description = runes(281) }),
			amount + `description is 281 runes, limit 280`},
		{"param_description_control", oneFunc(func(f *Func) { f.Params[0].Description = "a\rb" }),
			amount + `description contains control character '\r'`},
		{"param_example_too_long", oneFunc(func(f *Func) { f.Params[0].Example = runes(121) }),
			amount + `example is 121 runes, limit 120`},
		{"param_example_control", oneFunc(func(f *Func) { f.Params[0].Example = "\x1b[31m" }),
			amount + `example contains control character '\x1b'`},
		{"param_unit_invalid", oneFunc(func(f *Func) { f.Params[0].Unit = &Unit{Display: "GNOT", Base: "ugnot", Decimals: 19} }),
			amount + `unit: decimals is 19, must be 0 to 18`},

		{"too_many_choices", oneFunc(func(f *Func) { f.Params[1].Choices = manyChoices(33) }),
			mood + `33 choices, limit 32`},
		{"choice_value_empty", oneFunc(func(f *Func) { f.Params[1].Choices[1].Value = "" }),
			mood + `choices[1] "": value is empty`},
		{"choice_value_too_long", oneFunc(func(f *Func) { f.Params[1].Choices[1].Value = runes(121) }),
			mood + `choices[1] "` + runes(121) + `": value is 121 runes, limit 120`},
		{"choice_value_control", oneFunc(func(f *Func) { f.Params[1].Choices[1].Value = "a\nb" }),
			mood + `choices[1] "a\nb": value contains control character '\n'`},
		{"choice_value_invalid_utf8", oneFunc(func(f *Func) { f.Params[1].Choices[1].Value = "\xff" }),
			mood + `choices[1] "\xff": value is not valid UTF-8`},
		{"choice_value_duplicate", oneFunc(func(f *Func) { f.Params[1].Choices[1].Value = "happy" }),
			mood + `choices[1] "happy": value is a duplicate of choices[0]`},
		{"choice_label_too_long", oneFunc(func(f *Func) { f.Params[1].Choices[0].Label = runes(81) }),
			mood + `choices[0] "happy": label is 81 runes, limit 80`},
		{"choice_label_control", oneFunc(func(f *Func) { f.Params[1].Choices[0].Label = "bell\x07" }),
			mood + `choices[0] "happy": label contains control character '\a'`},

		{"maxlen_negative", oneFunc(func(f *Func) { f.Params[0].MaxLen = -1 }),
			amount + `maxLen is -1, must be 0 to 65536`},
		{"maxlen_above_65536", oneFunc(func(f *Func) { f.Params[0].MaxLen = 65537 }),
			amount + `maxLen is 65537, must be 0 to 65536`},
	}

	// Every value below is printable, so the panic quotes it as-is.
	for _, c := range []struct{ name, value string }{
		{"plus_sign", "+5"}, {"leading_zero", "05"}, {"minus_zero", "-0"}, {"double_zero", "00"},
		{"negative_leading_zero", "-05"}, {"fraction", "1.5"}, {"exponent", "1e3"},
		{"leading_space", " 5"}, {"trailing_space", "5 "}, {"lone_minus", "-"}, {"double_minus", "--5"},
		{"hex", "0x10"}, {"underscore", "1_000"}, {"fullwidth_digit", "\U0000ff15"}, {"arabic_indic_digit", "\U00000661"},
	} {
		value := c.value
		cases = append(cases, panicCase{"min_not_canonical_" + c.name,
			oneFunc(func(f *Func) { f.Params[0].Min = value }),
			amount + `min "` + value + `" is not a canonical decimal integer`})
	}
	for _, c := range []struct{ name, value string }{
		{"plus_sign", "+5"}, {"leading_zeros", "007"}, {"minus_zero", "-0"}, {"fraction", "1.0"},
		{"lone_minus", "-"}, {"comma", "1,000"},
	} {
		value := c.value
		cases = append(cases, panicCase{"max_not_canonical_" + c.name,
			oneFunc(func(f *Func) { f.Params[0].Max = value }),
			amount + `max "` + value + `" is not a canonical decimal integer`})
	}
	for _, pair := range [][2]string{
		{"10", "9"}, {"13", "12"}, {"1", "-1"}, {"0", "-1"}, {"-1", "-2"}, {"-9", "-10"},
		{"100000000000000000000000000001", "100000000000000000000000000000"},
	} {
		lo, hi := pair[0], pair[1]
		cases = append(cases, panicCase{"min_above_max_" + lo + "_" + hi,
			oneFunc(func(f *Func) { f.Params[0].Min, f.Params[0].Max = lo, hi }),
			amount + `min ` + lo + ` is above max ` + hi})
	}

	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got := panicMessage(func() { New(c.funcs...) })
			if got != c.want {
				t.Errorf("got  %s\nwant %s", got, c.want)
			}
		})
	}
}
