package counter

import "testing"

func TestInc(cur realm, t *testing.T) {
	count = 0
	val := Inc(cross(cur))
	if val != 1 {
		t.Fatalf("Inc() returned %d, want 1", val)
	}
	if GetCount() != 1 {
		t.Fatalf("GetCount() = %d, want 1", GetCount())
	}
	Inc(cross(cur))
	if GetCount() != 2 {
		t.Fatalf("GetCount() = %d, want 2", GetCount())
	}
}

func TestRender(t *testing.T) {
	count = 7
	res := Render("")
	if res != "# Counter\n\nCount: 7\n" {
		t.Fatalf("Render() = %q", res)
	}
}
