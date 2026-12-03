package handle

import "testing"

func TestParseValid(t *testing.T) {
	cases := []struct{ in, want string }{
		{"alice@github", "alice@github"},
		{"  @Alice@GitHub ", "alice@github"},
		{"a-b-c@github", "a-b-c@github"},
		{"x1@github", "x1@github"},
		{"jack_dev@x", "jack_dev@x"},
		{"Some.User_1@discord", "some.user_1@discord"},
		{"abcdefghijklmnopqrstuvwxyz0123456789abc@github", "abcdefghijklmnopqrstuvwxyz0123456789abc@github"},
	}
	for _, c := range cases {
		h, err := Parse(c.in)
		if err != nil {
			t.Fatalf("Parse(%q): unexpected error %v", c.in, err)
		}
		if h.String() != c.want {
			t.Fatalf("Parse(%q) = %q, want %q", c.in, h.String(), c.want)
		}
	}
}

func TestParseInvalid(t *testing.T) {
	cases := []struct {
		in  string
		err error
	}{
		{"", ErrFormat},
		{"alice", ErrFormat},
		{"@github", ErrFormat},
		{"alice@", ErrFormat},
		{"alice@myspace", ErrUnknownProvider},
		{"-alice@github", ErrInvalidName},
		{"alice-@github", ErrInvalidName},
		{"al--ice@github", ErrInvalidName},
		{"al_ice@github", ErrInvalidName},
		{"abcdefghijklmnopqrstuvwxyz0123456789abcd@github", ErrInvalidName},
		{"way_too_long_name@x", ErrInvalidName},
		{"a-b@x", ErrInvalidName},
		{"a@discord", ErrInvalidName},
		{"a..b@discord", ErrInvalidName},
		{"ali ce@github", ErrInvalidName},
	}
	for _, c := range cases {
		_, err := Parse(c.in)
		if err != c.err {
			t.Fatalf("Parse(%q) error = %v, want %v", c.in, err, c.err)
		}
	}
}

func TestNormalizeIdempotent(t *testing.T) {
	for _, in := range []string{"Alice@GitHub", "jack_dev@X", "Some.User@Discord"} {
		h1 := MustParse(in)
		h2 := MustParse(h1.String())
		if h1 != h2 {
			t.Fatalf("not idempotent: %v vs %v", h1, h2)
		}
	}
}

func TestKey(t *testing.T) {
	h := MustParse("alice@github")
	if h.Key() != "github/alice" {
		t.Fatalf("Key() = %q", h.Key())
	}
}

func TestProviders(t *testing.T) {
	for _, p := range Providers() {
		if !IsProvider(p) {
			t.Fatalf("%q listed but not accepted", p)
		}
	}
	if IsProvider("GitHub") {
		t.Fatal("IsProvider must expect lowercase")
	}
}
