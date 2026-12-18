package crumb

import (
	"strings"
	"testing"
)

func TestClean(t *testing.T) {
	cases := []struct {
		in   string
		max  int
		want string
		ok   bool
	}{
		{"  hello  ", 10, "hello", true},
		{"", 10, "", false},
		{"   ", 10, "", false},
		{"12345", 5, "12345", true},
		{"123456", 5, "", false},
		{"ééééé", 5, "ééééé", true},
		{"one\ntwo", 10, "", false},
		{"nul\x00", 10, "", false},
		{"\xff", 10, "", false},
		{strings.Repeat("a", 5000), 5, "", false},
	}
	for _, c := range cases {
		got, err := Clean(c.in, c.max)
		if got != c.want || (err == nil) != c.ok {
			t.Errorf("Clean(%q, %d) = %q, %v", c.in, c.max, got, err)
		}
	}
}

func TestPages(t *testing.T) {
	for _, c := range [][3]int{{0, 10, 1}, {1, 10, 1}, {10, 10, 1}, {11, 10, 2}, {5, 0, 1}} {
		if got := Pages(c[0], c[1]); got != c[2] {
			t.Errorf("Pages(%d, %d) = %d, want %d", c[0], c[1], got, c[2])
		}
	}
}

func TestPageOf(t *testing.T) {
	cases := map[string]int{"": 1, "page/2": 2, "page/99": 3, "page/0": 1, "page/-1": 1, "page/x": 1, "other": 1}
	for path, want := range cases {
		if got := PageOf(path, "page/", 3); got != want {
			t.Errorf("PageOf(%q) = %d, want %d", path, got, want)
		}
	}
}

func TestJSON(t *testing.T) {
	if got := JSON("a\"b\\c\n"); got != `"a\"b\\c\u000a"` {
		t.Errorf("got %s", got)
	}
}

func TestShort(t *testing.T) {
	if got := Short("g1c4vr436thqf0rz0m6fakgv5u8l7djyal29qszf"); got != "g1jg8mtu...sqf5" {
		t.Errorf("got %s", got)
	}
	if got := Short("abc"); got != "abc" {
		t.Errorf("got %s", got)
	}
}
