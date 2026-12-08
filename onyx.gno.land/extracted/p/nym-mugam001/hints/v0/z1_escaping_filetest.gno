// This filetest does not cover validation; its golden output is also parsed by a JSON reader outside Gno as a second check.

package main

import "gno.land/p/nym-mugam001/hints/v0"

var h = hints.New(
	hints.Func{
		Name:        "Say",
		Label:       "quote \" backslash \\ slash / end",
		Description: "separators \U00002028 and \U00002029, emoji \U0001F600 \U0001F469\U0000200d\U0001F4BB, bidi \U0000202e, invalid \xff\xc0 bytes",
		Send:        &hints.Unit{Display: "\U0001FA99", Base: "u\U000000b5", Decimals: 18},
		Params: []hints.Param{
			{
				Name:        "\U000065e5\U0000672c",
				Label:       "</script><b>",
				Description: "\\" + "u0000 is text, not an escape",
				Example:     "\xed\xa0\x80",
				Unit:        hints.GNOT(),
				Choices: []hints.Choice{
					{Value: "\U00002028", Label: "line separator"},
					{Value: "{\"a\":1}", Label: "zero\U0000200bwidth"},
				},
				Min:    "-18446744073709551616",
				Max:    "18446744073709551616",
				MaxLen: 65536,
			},
		},
	},
)

func main() {
	println(h.JSON())
}

// Output:
// {"version":1,"funcs":[{"name":"Say","label":"quote \" backslash \\ slash / end","description":"separators \u2028 and \u2029, emoji 😀 👩‍💻, bidi ‮, invalid \ufffd\ufffd bytes","send":{"display":"🪙","base":"uµ","decimals":18},"params":[{"name":"日本","label":"</script><b>","description":"\\u0000 is text, not an escape","example":"\ufffd\ufffd\ufffd","unit":{"display":"GNOT","base":"ugnot","decimals":6},"choices":[{"value":"\u2028","label":"line separator"},{"value":"{\"a\":1}","label":"zero​width"}],"min":"-18446744073709551616","max":"18446744073709551616","maxLen":65536}]}]}
