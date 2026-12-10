package mini

import (
	"strings"
	"testing"
)

func TestMini(cur realm, t *testing.T) {
	out := Preview(cross(cur))
	println(out)
	if !strings.Contains(out, "r06nilmap:panic") || !strings.Contains(out, "untouched=true") {
		t.Fatal("bad")
	}
	println(Apply(cross(cur)))
	if snapshot().Total() != 90 {
		t.Fatal("total")
	}
}
