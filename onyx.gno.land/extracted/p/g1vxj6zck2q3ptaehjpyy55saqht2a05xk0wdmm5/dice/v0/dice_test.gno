package dice

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

func TestParse(t *testing.T) {
	cases := []struct {
		in   string
		want Spec
		err  error
	}{
		{"2d6", Spec{2, 6, 0}, nil},
		{"d20", Spec{1, 20, 0}, nil},
		{"3d8+2", Spec{3, 8, 2}, nil},
		{"1d4-1", Spec{1, 4, -1}, nil},
		{" 2D6 ", Spec{2, 6, 0}, nil},
		{"", Spec{}, ErrEmptyNotation},
		{"6", Spec{}, ErrBadNotation},
		{"xd6", Spec{}, ErrBadNotation},
		{"2d", Spec{}, ErrBadNotation},
		{"2d6+", Spec{}, ErrBadNotation},
		{"0d6", Spec{0, 6, 0}, ErrBadCount},
		{"21d6", Spec{21, 6, 0}, ErrBadCount},
		{"2d1", Spec{2, 1, 0}, ErrBadSides},
		{"2d101", Spec{2, 101, 0}, ErrBadSides},
		{"2d6+101", Spec{2, 6, 101}, ErrBadModifier},
	}
	for _, c := range cases {
		got, err := Parse(c.in)
		if c.err != nil {
			uassert.ErrorIs(t, err, c.err, c.in)
			continue
		}
		urequire.NoError(t, err, c.in)
		{
			uassert.Equal(t, c.want.String(), got.String(), c.in)
		}
	}
}

func TestSpecString(t *testing.T) {
	uassert.Equal(t, "2d6", Spec{2, 6, 0}.String())
	uassert.Equal(t, "1d20+3", Spec{1, 20, 3}.String())
	uassert.Equal(t, "3d4-2", Spec{3, 4, -2}.String())
}

func TestRollIsDeterministic(t *testing.T) {
	seed := Seed("orgen", "run:1", "round:7")
	a, err := Roll(seed, "3d6+1")
	urequire.NoError(t, err)
	b, err := Roll(seed, "3d6+1")
	urequire.NoError(t, err)
	uassert.Equal(t, a.String(), b.String())

	sum := 1
	for _, f := range a.Faces {
		uassert.True(t, f >= 1 && f <= 6, "face out of range")
		sum += f
	}
	uassert.Equal(t, sum, a.Total)
}

func TestDifferentSeedsDiffer(t *testing.T) {
	same := 0
	for i := 0; i < 50; i++ {
		a := Die(Seed("a", string(rune('A'+i%26)), Hex([]byte{byte(i)})), 0, 1000)
		b := Die(Seed("b", string(rune('A'+i%26)), Hex([]byte{byte(i)})), 0, 1000)
		if a == b {
			same++
		}
	}
	uassert.True(t, same < 3, "seeds should give independent dice")
}

func TestDieRangeAndSpread(t *testing.T) {
	seed := Seed("spread")
	counts := make([]int, 7)
	for i := 0; i < 600; i++ {
		f := Die(seed, i, 6)
		urequire.True(t, f >= 1 && f <= 6, "face out of range")
		counts[f]++
	}
	for f := 1; f <= 6; f++ {
		// 100 expected per face; a fair die stays well inside 50..150.
		uassert.True(t, counts[f] > 50 && counts[f] < 150, "face "+Hex([]byte{byte(f)})+" looks biased")
	}
	uassert.Equal(t, 0, Die(seed, 0, 0))
	uassert.Equal(t, 1, Die(seed, 0, 1))
}

// The known-answer test pins the algorithm, so the README's Python
// one-liner and this package can never drift apart.
func TestKnownAnswer(t *testing.T) {
	seed := []byte("orgen")
	// python3 -c 'import hashlib;print(int.from_bytes(hashlib.sha256(b"orgen:0:0").digest()[:8],"big")%6+1)'
	uassert.Equal(t, knownOrgenD6, Die(seed, 0, 6))
}

func TestRollErrors(t *testing.T) {
	_, err := Roll(nil, "2d6")
	uassert.ErrorIs(t, err, ErrEmptySeed)
	_, err = Roll([]byte("s"), "nope")
	uassert.ErrorIs(t, err, ErrBadNotation)
	_, err = RollSpec([]byte("s"), Spec{Count: 1, Sides: 6, Modifier: 500})
	uassert.ErrorIs(t, err, ErrBadModifier)
}

func TestSubAndHex(t *testing.T) {
	p := Seed("x")
	uassert.Equal(t, 32, len(p))
	uassert.NotEqual(t, Hex(Sub(p, "tie")), Hex(Sub(p, "check")))
	uassert.Equal(t, "00ff10", Hex([]byte{0, 255, 16}))
}

func TestResultString(t *testing.T) {
	r := Result{Spec: Spec{2, 6, 1}, Faces: []int{3, 5}, Total: 9}
	uassert.Equal(t, "2d6+1 → [3 5] +1 = 9", r.String())
	r = Result{Spec: Spec{1, 20, -2}, Faces: []int{4}, Total: 2}
	uassert.Equal(t, "1d20-2 → [4] -2 = 2", r.String())
}

const knownOrgenD6 = 1
