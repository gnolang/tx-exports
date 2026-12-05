package feed

import (
	"strings"
	"testing"

	"gno.land/p/nt/urequire/v0"
)

func TestAddSinceEncode(t *testing.T) {
	f := New()
	urequire.Equal(t, "", f.Encode(0, 10))
	a := f.Add("  First bell  ", "rung at dawn")
	b := f.Add("Second", "tab\there\nand a newline")
	urequire.Equal(t, 1, a.ID)
	urequire.Equal(t, 2, b.ID)
	urequire.Equal(t, "First bell", a.Title)
	urequire.Equal(t, 2, f.Len())

	lines := strings.Split(strings.TrimSuffix(f.Encode(0, 10), "\n"), "\n")
	urequire.Equal(t, 2, len(lines))
	parts := strings.Split(lines[1], "\t")
	urequire.Equal(t, 4, len(parts))
	urequire.Equal(t, "2", parts[0])
	urequire.Equal(t, `"Second"`, parts[2])
	urequire.Equal(t, `"tab\there\nand a newline"`, parts[3])

	urequire.Equal(t, 1, len(f.Since(1, 10)))
	urequire.Equal(t, 0, len(f.Since(2, 10)))
	urequire.Equal(t, 0, len(f.Since(5, 10)))
	urequire.Equal(t, 1, len(f.Since(0, 1)))
	urequire.Equal(t, 2, len(f.Since(-3, 10)))
	urequire.Equal(t, 0, len(f.Since(0, 0)))
}

func TestAddRejects(t *testing.T) {
	f := New()
	mustPanic(t, "feed: title is empty", func() { f.Add("   ", "x") })
	mustPanic(t, "feed: title is longer than 80 bytes", func() { f.Add(strings.Repeat("a", 81), "") })
	mustPanic(t, "feed: body is longer than 280 bytes", func() { f.Add("ok", strings.Repeat("b", 281)) })
	urequire.Equal(t, 0, f.Len())
}

func TestRender(t *testing.T) {
	f := New()
	urequire.Equal(t, "_Nothing published yet._\n", f.Render(5))
	f.Add("One", "")
	f.Add("Two", "body")
	f.Add("Three", "")
	out := f.Render(2)
	urequire.Equal(t, "- **#3 Three**\n- **#2 Two**: body\n", out)
}

func mustPanic(t *testing.T, want string, fn func()) {
	t.Helper()
	defer func() {
		r := recover()
		if r == nil {
			t.Fatalf("expected panic %q", want)
		}
		if got, _ := r.(string); got != want {
			t.Fatalf("panic = %v, want %q", r, want)
		}
	}()
	fn()
}
