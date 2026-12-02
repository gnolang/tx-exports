package signdoc

import "testing"

func TestQuote(t *testing.T) {
	cases := []struct{ in, want string }{
		{"", `""`},
		{"plain", `"plain"`},
		{`say "hi" \ bye`, `"say \"hi\" \\ bye"`},
		{"<b>&</b>", `"\u003cb\u003e\u0026\u003c/b\u003e"`},
		{"\b\f\n\r\t", `"\b\f\n\r\t"`},
		{"\x00\x01\x1f\x7f", `"\u0000\u0001\u001f` + "\x7f" + `"`},
		{"a\u2028b\u2029c", `"a\u2028b\u2029c"`},
		{"café 日本 😀", `"café 日本 😀"`},
		{"bad\xffbyte", `"bad\ufffdbyte"`},
	}
	for _, c := range cases {
		if got := Quote(c.in); got != c.want {
			t.Errorf("Quote(%q) = %s, want %s", c.in, got, c.want)
		}
	}
}

func TestObjectKeysSorted(t *testing.T) {
	got := JSON(Obj{"b": Str("1"), "a": List{}, "@type": Str("x"), "A": Obj{}})
	want := `{"@type":"x","A":{},"a":[],"b":"1"}`
	if got != want {
		t.Errorf("got %s, want %s", got, want)
	}
}

func TestCallArgs(t *testing.T) {
	none := JSON(Call("g1x", "", "", "gno.land/r/a/b", "F", nil))
	empty := JSON(Call("g1x", "", "", "gno.land/r/a/b", "F", []string{""}))
	if none == empty {
		t.Fatalf("no args and one empty argument must render differently, both gave %s", none)
	}
	want := `{"@type":"/vm.m_call","caller":"g1x","func":"F","max_deposit":"","pkg_path":"gno.land/r/a/b","send":""}`
	if none != want {
		t.Errorf("got %s, want %s", none, want)
	}
}
