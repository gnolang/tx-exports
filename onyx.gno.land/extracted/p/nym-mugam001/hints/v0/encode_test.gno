// Does not cover the panic rules of New (validate_test.gno) or how a client reads the JSON.

package hints

import (
	"strconv"
	"strings"
	"testing"
	"unicode/utf8"
)

// quoted runs one string through the encoder alone.
func quoted(s string) string {
	e := &encoder{}
	e.str(s)
	return string(e.buf)
}

// hex4 spells r as four lower case hex digits, independently of the encoder.
func hex4(r rune) string {
	s := strconv.FormatInt(int64(r), 16)
	for len(s) < 4 {
		s = "0" + s
	}
	return s
}

// checkQuoted asserts the encoding of in, and that a strict reader decodes it
// back to decoded.
func checkQuoted(t *testing.T, in, want, decoded string) {
	t.Helper()
	got := quoted(in)
	if got != want {
		t.Errorf("quoted(%q) = %q, want %q", in, got, want)
		return
	}
	v, err := decodeJSON(got)
	if err != "" {
		t.Errorf("quoted(%q) is not valid JSON: %s", in, err)
		return
	}
	if s, ok := v.(string); !ok || s != decoded {
		t.Errorf("quoted(%q) decodes to %q, want %q", in, s, decoded)
	}
}

func TestEscapeEveryControlByte(t *testing.T) {
	short := map[byte]string{'\n': `\n`, '\r': `\r`, '\t': `\t`}
	for b := 0; b <= 0x7f; b++ {
		if b > 0x1f && b < 0x7f {
			continue
		}
		in := string([]byte{byte(b)})
		want, ok := short[byte(b)]
		if !ok {
			want = uesc(hex4(rune(b)))
		}
		checkQuoted(t, in, `"`+want+`"`, in)
	}
}

func TestEscapeC1Controls(t *testing.T) {
	for r := rune(0x80); r <= 0x9f; r++ {
		checkQuoted(t, string(r), `"`+uesc(hex4(r))+`"`, string(r))
	}
}

func TestEscapeQuoteAndBackslash(t *testing.T) {
	checkQuoted(t, `"`, `"\""`, `"`)
	checkQuoted(t, `\`, `"\\"`, `\`)
	checkQuoted(t, `say "hi" \ bye`, `"say \"hi\" \\ bye"`, `say "hi" \ bye`)
	checkQuoted(t, `\"`, `"\\\""`, `\"`)
}

func TestEscapeLineSeparators(t *testing.T) {
	checkQuoted(t, "\U00002028", `"`+uesc("2028")+`"`, "\U00002028")
	checkQuoted(t, "\U00002029", `"`+uesc("2029")+`"`, "\U00002029")
	checkQuoted(t, "a\U00002028b\U00002029c", `"a`+uesc("2028")+`b`+uesc("2029")+`c"`, "a\U00002028b\U00002029c")
}

func TestEmojiAndPrintableTextPassThrough(t *testing.T) {
	for _, s := range []string{
		"\U0001F600",
		"\U0001F469\U0000200d\U0001F4BB",
		"\U0001F1EF\U0001F1F5",
		"\U0000202e\U0000feff\U0000fffd",
		"\U000000e9\U00004e2d\U0001D11E",
		"<script>&'/{}[],:",
	} {
		checkQuoted(t, s, `"`+s+`"`, s)
	}
	var ascii []byte
	for b := byte(0x20); b < 0x7f; b++ {
		if b != '"' && b != '\\' {
			ascii = append(ascii, b)
		}
	}
	checkQuoted(t, string(ascii), `"`+string(ascii)+`"`, string(ascii))
}

func TestInvalidUTF8BecomesReplacement(t *testing.T) {
	bad := uesc("fffd")
	cases := []struct{ in, want, decoded string }{
		{"\xff", bad, "\U0000fffd"},
		{"a\xc3", "a" + bad, "a\U0000fffd"},
		{"\xc0\x80", bad + bad, "\U0000fffd\U0000fffd"},
		{"\xed\xa0\x80", bad + bad + bad, "\U0000fffd\U0000fffd\U0000fffd"},
		{"\xf0\x9f\x98", bad + bad + bad, "\U0000fffd\U0000fffd\U0000fffd"},
		{"\xf4\x90\x80\x80", bad + bad + bad + bad, "\U0000fffd\U0000fffd\U0000fffd\U0000fffd"},
		{"ok\xfe\U0001F600", "ok" + bad + "\U0001F600", "ok\U0000fffd\U0001F600"},
	}
	for _, c := range cases {
		checkQuoted(t, c.in, `"`+c.want+`"`, c.decoded)
	}
}

const readmeGolden = `{"version":1,"funcs":[{"name":"Sign","label":"Sign the guestbook","send":{"display":"GNOT","base":"ugnot","decimals":6},"params":[{"name":"message","label":"Message","example":"gm from Mugam","maxLen":280}]}]}`

func TestJSONReadmeExample(t *testing.T) {
	h := New(
		Func{
			Name:  "Sign",
			Label: "Sign the guestbook",
			Send:  GNOT(),
			Params: []Param{
				{Name: "message", Label: "Message", Example: "gm from Mugam", MaxLen: 280},
			},
		},
	)
	if got := h.JSON(); got != readmeGolden {
		t.Errorf("got  %s\nwant %s", got, readmeGolden)
	}
}

// maximalFuncs sets every field at least once, and every optional field of
// one parameter at the same time, so the golden pins the full key order.
func maximalFuncs() []Func {
	return []Func{
		{
			Name:        "Tip",
			Label:       "Send a tip",
			Description: `Pays the owner. Says "thanks" back.`,
			Send:        GNOT(),
			Params: []Param{
				{
					Name:        "amount",
					Label:       "Amount",
					Description: `How much to tip, in GNOT. A \ is fine.`,
					Example:     "1.5",
					Unit:        GNOT(),
					Choices:     []Choice{{Value: "1000000", Label: "1 GNOT"}, {Value: "5000000"}},
					Min:         "1",
					Max:         "1000000000",
					MaxLen:      20,
				},
				{Name: "note"},
			},
		},
		{Name: "Withdraw"},
		{
			Name: "Vote",
			Params: []Param{
				{Name: "weight", Unit: &Unit{Display: "votes", Base: "votes", Decimals: 0}, Min: "-100", Max: "0"},
			},
		},
	}
}

const maximalGolden = `{"version":1,"funcs":[` +
	`{"name":"Tip","label":"Send a tip","description":"Pays the owner. Says \"thanks\" back.",` +
	`"send":{"display":"GNOT","base":"ugnot","decimals":6},"params":[` +
	`{"name":"amount","label":"Amount","description":"How much to tip, in GNOT. A \\ is fine.","example":"1.5",` +
	`"unit":{"display":"GNOT","base":"ugnot","decimals":6},` +
	`"choices":[{"value":"1000000","label":"1 GNOT"},{"value":"5000000"}],` +
	`"min":"1","max":"1000000000","maxLen":20},` +
	`{"name":"note"}]},` +
	`{"name":"Withdraw"},` +
	`{"name":"Vote","params":[{"name":"weight","unit":{"display":"votes","base":"votes","decimals":0},"min":"-100","max":"0"}]}` +
	`]}`

func TestJSONMaximalExample(t *testing.T) {
	got := New(maximalFuncs()...).JSON()
	if got != maximalGolden {
		t.Errorf("got  %s\nwant %s", got, maximalGolden)
	}
	if again := New(maximalFuncs()...).JSON(); again != got {
		t.Error("the same input gave different JSON")
	}
}

func TestJSONEmptyAndZeroValue(t *testing.T) {
	const empty = `{"version":1,"funcs":[]}`
	var zero Hints
	var none *Hints
	for name, got := range map[string]string{
		"New()":      New().JSON(),
		"zero Hints": zero.JSON(),
		"nil *Hints": none.JSON(),
	} {
		if got != empty {
			t.Errorf("%s: got %s, want %s", name, got, empty)
		}
	}
}

func TestJSONEscapesThroughNew(t *testing.T) {
	h := New(Func{
		Name:  "Say",
		Label: "a \"b\" \\ c\U00002028d\U00002029e \U0001F600 \xff",
		Params: []Param{
			{Name: "line", Example: "</script>", Choices: []Choice{{Value: "\U00002029", Label: "\xc0"}}},
		},
	})
	want := `{"version":1,"funcs":[{"name":"Say","label":"a \"b\" \\ c` + uesc("2028") + `d` + uesc("2029") +
		"e \U0001F600 " + uesc("fffd") + `","params":[{"name":"line","example":"</script>","choices":[{"value":"` +
		uesc("2029") + `","label":"` + uesc("fffd") + `"}]}]}]}`
	if got := h.JSON(); got != want {
		t.Errorf("got  %s\nwant %s", got, want)
	}
}

func TestNewCopiesInputs(t *testing.T) {
	funcs := []Func{validFunc()}
	h := New(funcs...)
	before := h.JSON()

	funcs[0].Name = "Changed"
	funcs[0].Label = "changed"
	funcs[0].Send.Decimals = 0
	funcs[0].Params[0].Label = "changed"
	funcs[0].Params[0].Unit.Base = "changed"
	funcs[0].Params[1].Choices[0].Value = "changed"
	funcs[0].Params = append(funcs[0].Params, Param{Name: "extra"})

	if after := h.JSON(); after != before {
		t.Errorf("hints changed after the caller edited its inputs:\nbefore %s\nafter  %s", before, after)
	}
}

// xorshift is a fixed-seed generator, so a failure always reproduces.
type xorshift struct{ state uint32 }

func (x *xorshift) intn(n int) int {
	x.state ^= x.state << 13
	x.state ^= x.state >> 17
	x.state ^= x.state << 5
	return int(x.state % uint32(n))
}

// Each piece is at most 3 runes and none is a control character, so New
// accepts any join of them within the rune budgets below.
func textPieces() []string {
	return []string{
		"a", "Z", " ", "\"", "\\", "/", "<", ">", "&", "'", "{", "}", "[", "]", ",", ":", "0", "-",
		"\U00002028", "\U00002029", "\U0001F600", "\U0001F469\U0000200d\U0001F4BB", "\U0000202e", "\U0000feff",
		"\U0000fffd", "\U000000e9", "\U00004e2d", "\\" + "u", "\xff", "\xc3", "\xed\xa0\x80", "\xf0\x9f",
	}
}

func validPieces() []string {
	var out []string
	for _, p := range textPieces() {
		if utf8.ValidString(p) {
			out = append(out, p)
		}
	}
	return out
}

func randomText(x *xorshift, pieces []string, most int) string {
	var b strings.Builder
	for n := x.intn(most + 1); n > 0; n-- {
		b.WriteString(pieces[x.intn(len(pieces))])
	}
	return b.String()
}

func randomUnit(x *xorshift, pieces []string) *Unit {
	if x.intn(2) == 0 {
		return nil
	}
	return &Unit{Display: "d" + randomText(x, pieces, 5), Base: "b" + randomText(x, pieces, 5), Decimals: x.intn(19)}
}

func randomFuncs(x *xorshift) []Func {
	text, valid := textPieces(), validPieces()
	funcs := make([]Func, 1+x.intn(3))
	for i := range funcs {
		f := Func{
			Name:        []string{"F", "\U000000d1"}[x.intn(2)] + strconv.Itoa(i),
			Label:       randomText(x, text, 26),
			Description: randomText(x, text, 30),
			Send:        randomUnit(x, text),
		}
		for j := x.intn(4); j > 0; j-- {
			p := Param{
				Name:        []string{"p", "\U000065e5"}[x.intn(2)] + strconv.Itoa(j),
				Label:       randomText(x, text, 26),
				Description: randomText(x, text, 30),
				Example:     randomText(x, text, 20),
				Unit:        randomUnit(x, text),
				MaxLen:      x.intn(65537),
			}
			for k := x.intn(4); k > 0; k-- {
				p.Choices = append(p.Choices, Choice{
					Value: randomText(x, valid, 20) + "#" + strconv.Itoa(k),
					Label: randomText(x, text, 20),
				})
			}
			if x.intn(2) == 0 {
				lo := x.intn(2001) - 1000
				p.Min, p.Max = strconv.Itoa(lo), strconv.Itoa(lo+x.intn(1000))
			}
			f.Params = append(f.Params, p)
		}
		funcs[i] = f
	}
	return funcs
}

// The expected document, built from the inputs with the version 1 rules
// rather than from the encoder's bytes.
func wantDoc(funcs []Func) *jsonObject {
	list := []any{}
	for _, f := range funcs {
		o := newObject("name", f.Name)
		setText(o, "label", f.Label)
		setText(o, "description", f.Description)
		if f.Send != nil {
			o.set("send", wantUnit(*f.Send))
		}
		if len(f.Params) > 0 {
			params := []any{}
			for _, p := range f.Params {
				params = append(params, wantParam(p))
			}
			o.set("params", params)
		}
		list = append(list, o)
	}
	o := newObject("version", jsonNumber("1"))
	o.set("funcs", list)
	return o
}

func wantParam(p Param) *jsonObject {
	o := newObject("name", p.Name)
	setText(o, "label", p.Label)
	setText(o, "description", p.Description)
	setText(o, "example", p.Example)
	if p.Unit != nil {
		o.set("unit", wantUnit(*p.Unit))
	}
	if len(p.Choices) > 0 {
		choices := []any{}
		for _, c := range p.Choices {
			co := newObject("value", c.Value)
			setText(co, "label", c.Label)
			choices = append(choices, co)
		}
		o.set("choices", choices)
	}
	setText(o, "min", p.Min)
	setText(o, "max", p.Max)
	if p.MaxLen > 0 {
		o.set("maxLen", jsonNumber(strconv.Itoa(p.MaxLen)))
	}
	return o
}

func wantUnit(u Unit) *jsonObject {
	o := newObject("display", asRead(u.Display))
	o.set("base", asRead(u.Base))
	o.set("decimals", jsonNumber(strconv.Itoa(u.Decimals)))
	return o
}

func newObject(k string, v any) *jsonObject {
	o := &jsonObject{vals: map[string]any{}}
	o.set(k, v)
	return o
}

func setText(o *jsonObject, k, v string) {
	if v != "" {
		o.set(k, asRead(v))
	}
}

// asRead is text as a JSON reader should see it: one U+FFFD per invalid
// byte, which is what ranging over a string yields.
func asRead(s string) string {
	var b []byte
	for _, r := range s {
		b = append(b, string(r)...)
	}
	return string(b)
}

func TestJSONIsValidForAcceptedInputs(t *testing.T) {
	x := &xorshift{state: 2463534242}
	for i := 0; i < 60; i++ {
		funcs := randomFuncs(x)
		got := New(funcs...).JSON()
		v, err := decodeJSON(got)
		if err != "" {
			t.Fatalf("case %d: not valid JSON (%s): %s", i, err, got)
		}
		if !sameJSON(v, wantDoc(funcs)) {
			t.Fatalf("case %d: decoded document differs from the inputs: %s", i, got)
		}
		if strings.Contains(got, "\U00002028") || strings.Contains(got, "\U00002029") {
			t.Fatalf("case %d: raw U+2028 or U+2029 in output: %s", i, got)
		}
	}
}
