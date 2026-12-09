package qrcode

import (
	"encoding/base64"
	"strings"
	"testing"
)

// Golden symbols produced by libqrencode 4 (`qrencode -8 -l M -m 0 -t ASCII`),
// an independent implementation. Encode picks the same version and mask.
const goldenHello = `
#######..#.##.#######
#.....#...#...#.....#
#.###.#.####..#.###.#
#.###.#.###.#.#.###.#
#.###.#.#.#.#.#.###.#
#.....#.#..#..#.....#
#######.#.#.#.#######
........#.#..........
#.#####..#.#..#####..
.##.##.#.#.########.#
#.#.####.##.###..###.
#.#..#...#.###..###..
...#.#####..###.....#
........#.#.#...##..#
#######....#..#...##.
#.....#.#....#.#.####
#.###.#.#..#..##....#
#.###.#.##..######...
#.###.#.##..#..#..#..
#.....#..##.##..###..
#######.##.##.#.#..#.
`

const goldenEventURL = `
#######.##..##.#.#.###.#.##..#.##.#######
#.....#.#..###..#.#....#.#....#...#.....#
#.###.#..#..#...##..#...#..##.###.#.###.#
#.###.#.##.###..#..###.#..#######.#.###.#
#.###.#...#..##....#..#.#.##..##..#.###.#
#.....#..#.###..####....###.#####.#.....#
#######.#.#.#.#.#.#.#.#.#.#.#.#.#.#######
........#...#.##.#....###.##.##.#........
#.##.###..#..#...##..#....#..###..#..#.##
##.#...#....#.#.########.#..#.#######.#.#
..#...###.#.#.#..#...#.#..#..##..#....##.
#..###...####.##....#..###.#..#.#..#...#.
..#...#.....#.####..#.#####.##.#...#.###.
..#.##..#..#.##.###.##.##....####.#...###
##....#....##.##.#.#####.##...##..###..##
#..###...###.#....#..#.#..##....#.##.#..#
.#...##..##.#.##..#.##...#..#.#.#...#..#.
###..#.#####.#..#...######.##.#.##.#.#...
...#.####..##.#.#.#.#.#.#..#..#..#..##...
.###...##.#....#####.#.......###..##.##..
#####.#....##.#.#......###...#.##.###.##.
#.####.#..#...#..#.###.##.#..#.#.#####.##
....#.#.....#####.#.#.###.....#..##...##.
...#.#.#.....###..#...#..##.....####.#.#.
#..##.#.##.##.#####...#.####.#...#.#.####
##.###.##.#...###..#..#.#..#.#######.####
##....#........#.#.#..#..##.##.#####.#.##
...#.#....##.####.#####...##...##...##...
.#.#####.#...##...##########...#.#.###..#
.#...#.##..#######.###...##..##.#.....#..
#.....#.##.#.#.##..#..#......##..##.#.#..
..#.....#..#....##.#..##...###.#..#..###.
.####.########..###..#....##.##.#######.#
........#......#.#####.#.#....###...#..##
#######.#.#.#.###.#.#..#.#..#..##.#.####.
#.....#.####...###.##..##.......#...#....
#.###.#..#..##......##.##.###.#.#####.#.#
#.###.#.#.#.....#..#..#.#.##........#..#.
#.###.#.#.##.#######.##.....#......#.####
#.....#...#...#.##..#####.##....#.#.##.#.
#######.##..#..#..#.##.###.##.#####....#.
`

const eventURL = "https://onyx.testnets.gno.land/r/g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj/doorlist:event/12"

func TestGoldenAgainstLibqrencode(t *testing.T) {
	cases := []struct {
		text    string
		want    string
		version int
		mask    int
	}{
		{"hello world", goldenHello, 1, 2},
		{eventURL, goldenEventURL, 6, 3},
	}
	for _, c := range cases {
		q, err := Encode(c.text, Medium)
		if err != nil {
			t.Fatalf("%q: %v", c.text, err)
		}
		if q.Version() != c.version || q.Mask() != c.mask {
			t.Errorf("%q: version %d mask %d, want %d and %d", c.text, q.Version(), q.Mask(), c.version, c.mask)
		}
		if got := q.String(); got != strings.TrimPrefix(c.want, "\n") {
			t.Errorf("%q: symbol differs from libqrencode:\n%s", c.text, got)
		}
	}
}

func TestVersionSelection(t *testing.T) {
	// Byte-mode capacities of versions 1 and 2 at each level.
	caps := []struct {
		ecc    Ecc
		v1, v2 int
	}{
		{Low, 17, 32}, {Medium, 14, 26}, {Quartile, 11, 20}, {High, 7, 14},
	}
	for _, c := range caps {
		if v := MustEncode(strings.Repeat("a", c.v1), c.ecc).Version(); v != 1 {
			t.Errorf("%s: %d bytes should fit version 1, got %d", c.ecc, c.v1, v)
		}
		if v := MustEncode(strings.Repeat("a", c.v1+1), c.ecc).Version(); v != 2 {
			t.Errorf("%s: %d bytes should need version 2, got %d", c.ecc, c.v1+1, v)
		}
		if v := MustEncode(strings.Repeat("a", c.v2+1), c.ecc).Version(); v != 3 {
			t.Errorf("%s: %d bytes should need version 3, got %d", c.ecc, c.v2+1, v)
		}
	}
}

func TestCapacityTables(t *testing.T) {
	// Data codewords of version 40, from ISO/IEC 18004 table 7.
	want := []int{2956, 2334, 1666, 1276}
	for e := Low; e <= High; e++ {
		if got := numDataCodewords(40, e); got != want[e] {
			t.Errorf("v40-%s: %d data codewords, want %d", e, got, want[e])
		}
	}
}

func TestErrors(t *testing.T) {
	if _, err := Encode(strings.Repeat("x", 2954), High); err != ErrTooLong {
		t.Errorf("want ErrTooLong, got %v", err)
	}
	if _, err := Encode("x", Ecc(7)); err != ErrInvalidEcc {
		t.Errorf("want ErrInvalidEcc, got %v", err)
	}
	if _, err := EncodeWithMask("x", Low, 8); err != ErrInvalidMask {
		t.Errorf("want ErrInvalidMask, got %v", err)
	}
}

func TestFunctionPatterns(t *testing.T) {
	for _, mask := range []int{0, 5, 7} {
		q, _ := EncodeWithMask("gnomes", Quartile, mask)
		n := q.Size()
		// finder corners are dark, separators light
		for _, p := range [][2]int{{0, 0}, {n - 1, 0}, {0, n - 1}} {
			if !q.Module(p[0], p[1]) {
				t.Errorf("mask %d: finder corner %v should be dark", mask, p)
			}
		}
		if q.Module(7, 7) || q.Module(n-8, 7) || q.Module(7, n-8) {
			t.Errorf("mask %d: separators should be light", mask)
		}
		if !q.Module(8, n-8) {
			t.Errorf("mask %d: the dark module is missing", mask)
		}
		for i := 8; i < n-8; i++ {
			if q.Module(i, 6) != (i%2 == 0) || q.Module(6, i) != (i%2 == 0) {
				t.Fatalf("mask %d: timing pattern broken at %d", mask, i)
			}
		}
		if q.Module(-1, 0) || q.Module(0, n) {
			t.Errorf("outside the symbol must read light")
		}
	}
}

func TestSVG(t *testing.T) {
	q := MustEncode("hello world", Medium)
	svg := q.SVG(4, 10, "#1b1b1b", "")
	if !strings.HasPrefix(svg, `<svg xmlns="http://www.w3.org/2000/svg" width="290" height="290" viewBox="0 0 29 29"`) {
		t.Errorf("unexpected header: %s", svg[:120])
	}
	if !strings.Contains(svg, `stroke="#1b1b1b"`) || !strings.Contains(svg, `fill="#ffffff"`) {
		t.Errorf("colours missing")
	}
	// the first row starts with the top-left finder: seven dark modules
	if !strings.Contains(svg, `d="M4 4.5h7m`) {
		t.Errorf("finder run missing: %s", svg[150:220])
	}
	// unsafe colour strings fall back to the default
	if strings.Contains(q.SVG(0, 1, `"/><script>`, ""), "script") {
		t.Errorf("colour attribute not sanitized")
	}
	md := q.Markdown("hi")
	if !strings.HasPrefix(md, "![hi](data:image/svg+xml;base64,PHN2ZyB4bWxucz0i") {
		t.Errorf("unexpected markdown: %s", md[:40])
	}
}

func TestBase64(t *testing.T) {
	cases := map[string]string{"": "", "f": "Zg==", "fo": "Zm8=", "foo": "Zm9v", "foob": "Zm9vYg==", "fooba": "Zm9vYmE=", "foobar": "Zm9vYmFy"}
	for in, want := range cases {
		if got := string(appendBase64(nil, []byte(in))); got != want {
			t.Errorf("%q: got %q, want %q", in, got, want)
		}
	}
	all := make([]byte, 256)
	for i := range all {
		all[i] = byte(i)
	}
	if got, want := string(appendBase64(nil, all)), base64.StdEncoding.EncodeToString(all); got != want {
		t.Errorf("all bytes: mismatch")
	}
}
