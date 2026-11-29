package lineage

import (
	"strings"
	"testing"
)

const addr = "g1gmh3z93ctrrvvmx5p33y6laaqd0fk9mz5ypyt8"

func TestNamespaceOf(t *testing.T) {
	cases := []struct{ in, want string }{
		{"gno.land/r/" + addr + "/demo", addr},
		{"gno.land/p/" + addr + "/lineage/v1", addr},
		{"gno.land/r/demo/counter", ""},
		{"gno.land/r/g1short/x", ""},
		{"gno.land/e/" + addr + "/run", ""},
		{"", ""},
		{"gno.land/r/" + addr, ""},
	}
	for _, c := range cases {
		got := NamespaceOf(c.in)
		if got != c.want {
			t.Fatalf("NamespaceOf(%q) = %q, want %q", c.in, got, c.want)
		}
	}
}

func TestValidRealmPath(t *testing.T) {
	good := []string{
		"gno.land/r/" + addr + "/palimpsest/v1",
		"gno.land/r/" + addr + "/forked",
	}
	bad := []string{
		"gno.land/p/" + addr + "/lineage/v1",
		"gno.land/r/demo/counter",
		"gno.land/r/" + addr,
		"gno.land/r/" + addr + "/has space",
		"gno.land/r/" + addr + "/../escape",
		"gno.land/r/" + addr + "/trailing/",
		"",
	}
	for _, p := range good {
		if !ValidRealmPath(p) {
			t.Fatalf("expected valid path %q", p)
		}
	}
	for _, p := range bad {
		if ValidRealmPath(p) {
			t.Fatalf("expected invalid path %q", p)
		}
	}
}

func TestValidHash(t *testing.T) {
	valid := strings.Repeat("a", 64)
	if !ValidHash(valid) {
		t.Fatal("64 lowercase hex must be valid")
	}
	bad := []string{
		"",
		strings.Repeat("a", 63),
		strings.Repeat("A", 64),
		strings.Repeat("z", 64),
		valid + "a",
	}
	for _, h := range bad {
		if ValidHash(h) {
			t.Fatalf("expected invalid hash %q", h)
		}
	}
}

func TestShort(t *testing.T) {
	if got := Short(addr); got != "g1gmh3z93c…pyt8" {
		t.Fatalf("Short(addr) = %q", got)
	}
	if Short("abc") != "abc" {
		t.Fatal("short input must be unchanged")
	}
}

func TestAttributionBadgeSVG(t *testing.T) {
	svg := AttributionBadgeSVG("A & B", "gno.land/r/"+addr+"/parent", addr, "7")
	if !strings.HasPrefix(svg, "<svg ") || !strings.Contains(svg, "</svg>") {
		t.Fatal("badge must be a complete SVG")
	}
	if !strings.Contains(svg, "A &amp; B") {
		t.Fatal("title must be XML-escaped")
	}
	if !strings.Contains(svg, "FORK № 7") {
		t.Fatal("fork id must appear")
	}
	if strings.Contains(svg, "<script") {
		t.Fatal("badge must not contain scripts")
	}
}
