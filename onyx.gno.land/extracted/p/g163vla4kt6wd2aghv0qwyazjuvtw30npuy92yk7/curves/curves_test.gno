package curves

import (
	"encoding/base64"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestLinearSchedule(t *testing.T) {
	s := Schedule{
		Total: 1_000_000,
		Start: 1000,
		Cliff: 1000,
		End:   2000,
		Shape: ShapeLinear,
	}
	uassert.NoError(t, s.Validate())
	uassert.Equal(t, int64(0), s.VestedAt(999))
	uassert.Equal(t, int64(0), s.VestedAt(1000))
	uassert.Equal(t, int64(250_000), s.VestedAt(1250))
	uassert.Equal(t, int64(500_000), s.VestedAt(1500))
	uassert.Equal(t, int64(999_000), s.VestedAt(1999))
	uassert.Equal(t, int64(1_000_000), s.VestedAt(2000))
	uassert.Equal(t, int64(1_000_000), s.VestedAt(9999))
}

func TestCliffBehavior(t *testing.T) {
	s := Schedule{
		Total: 1_000_000,
		Start: 1000,
		Cliff: 1250, // 25% cliff
		End:   2000,
		Shape: ShapeLinear,
	}
	uassert.NoError(t, s.Validate())
	uassert.Equal(t, int64(0), s.VestedAt(1000))
	uassert.Equal(t, int64(0), s.VestedAt(1249))
	uassert.Equal(t, int64(250_000), s.VestedAt(1250))
	uassert.Equal(t, int64(500_000), s.VestedAt(1500))
	uassert.Equal(t, int64(1_000_000), s.VestedAt(2000))
}

func TestSteppedSchedule(t *testing.T) {
	s := Schedule{
		Total: 1_000_000,
		Start: 1000,
		Cliff: 1000,
		End:   1400, // 400s / 4 steps = 100s per step
		Shape: ShapeStepped,
		Steps: 4,
	}
	uassert.NoError(t, s.Validate())
	uassert.Equal(t, int64(0), s.VestedAt(1000))
	uassert.Equal(t, int64(0), s.VestedAt(1099))
	uassert.Equal(t, int64(250_000), s.VestedAt(1100))
	uassert.Equal(t, int64(250_000), s.VestedAt(1199))
	uassert.Equal(t, int64(500_000), s.VestedAt(1200))
	uassert.Equal(t, int64(750_000), s.VestedAt(1300))
	uassert.Equal(t, int64(750_000), s.VestedAt(1399))
	uassert.Equal(t, int64(1_000_000), s.VestedAt(1400))
}

func TestSteppedOddDivisionZeroDustAtEnd(t *testing.T) {
	s := Schedule{
		Total: 1_000_000, // not divisible by 3
		Start: 0,
		Cliff: 0,
		End:   300,
		Shape: ShapeStepped,
		Steps: 3,
	}
	uassert.NoError(t, s.Validate())
	uassert.Equal(t, int64(333_333), s.VestedAt(100))
	uassert.Equal(t, int64(666_666), s.VestedAt(200))
	uassert.Equal(t, int64(1_000_000), s.VestedAt(300))
}

func TestBackloadedQuadratic(t *testing.T) {
	// f(t) = t^2
	s := Schedule{
		Total: 10_000_000,
		Start: 1000,
		Cliff: 1000,
		End:   2000,
		Shape: ShapeBackloaded,
	}
	uassert.NoError(t, s.Validate())
	uassert.Equal(t, int64(0), s.VestedAt(1000))
	uassert.Equal(t, int64(625_000), s.VestedAt(1250))  // 0.25^2 = 6.25%
	uassert.Equal(t, int64(2_500_000), s.VestedAt(1500)) // 0.50^2 = 25%
	uassert.Equal(t, int64(5_625_000), s.VestedAt(1750)) // 0.75^2 = 56.25%
	uassert.Equal(t, int64(10_000_000), s.VestedAt(2000))
}

func TestFrontloadedConcave(t *testing.T) {
	// f(t) = 1 - (1-t)^2
	s := Schedule{
		Total: 10_000_000,
		Start: 1000,
		Cliff: 1000,
		End:   2000,
		Shape: ShapeFrontloaded,
	}
	uassert.NoError(t, s.Validate())
	uassert.Equal(t, int64(0), s.VestedAt(1000))
	uassert.Equal(t, int64(4_375_000), s.VestedAt(1250)) // 1 - 0.75^2 = 43.75%
	uassert.Equal(t, int64(7_500_000), s.VestedAt(1500)) // 1 - 0.50^2 = 75%
	uassert.Equal(t, int64(9_375_000), s.VestedAt(1750)) // 1 - 0.25^2 = 93.75%
	uassert.Equal(t, int64(10_000_000), s.VestedAt(2000))
}

func TestMonotonicityAllShapes(t *testing.T) {
	shapes := []Schedule{
		{Total: 999_997, Start: 100, Cliff: 120, End: 200, Shape: ShapeLinear},
		{Total: 999_997, Start: 100, Cliff: 100, End: 200, Shape: ShapeStepped, Steps: 7},
		{Total: 999_997, Start: 100, Cliff: 115, End: 200, Shape: ShapeBackloaded},
		{Total: 999_997, Start: 100, Cliff: 110, End: 200, Shape: ShapeFrontloaded},
	}

	for _, s := range shapes {
		uassert.NoError(t, s.Validate())
		prev := int64(0)
		for ts := int64(95); ts <= 205; ts++ {
			cur := s.VestedAt(ts)
			uassert.True(t, cur >= prev, "vested amount must never decrease")
			uassert.True(t, cur >= 0 && cur <= s.Total, "vested amount out of bounds")
			prev = cur
		}
		uassert.Equal(t, s.Total, s.VestedAt(200))
	}
}

func TestLargeNumbersNoOverflow(t *testing.T) {
	// Near MaxInt64 total over a 100-year schedule (~3.15e9 sec)
	const hugeTotal int64 = 9_000_000_000_000_000_000
	const start int64 = 1_700_000_000
	const dur int64 = 3_153_600_000 // 100 years (even)

	lin := Schedule{Total: hugeTotal, Start: start, End: start + dur, Shape: ShapeLinear}
	uassert.Equal(t, hugeTotal/2, lin.VestedAt(start+dur/2))
	uassert.Equal(t, hugeTotal, lin.VestedAt(start+dur))

	back := Schedule{Total: hugeTotal, Start: start, End: start + dur, Shape: ShapeBackloaded}
	uassert.Equal(t, hugeTotal/4, back.VestedAt(start+dur/2))
	uassert.Equal(t, hugeTotal, back.VestedAt(start+dur))

	front := Schedule{Total: hugeTotal, Start: start, End: start + dur, Shape: ShapeFrontloaded}
	uassert.Equal(t, (hugeTotal/4)*3, front.VestedAt(start+dur/2))
	uassert.Equal(t, hugeTotal, front.VestedAt(start+dur))

	step := Schedule{Total: hugeTotal, Start: start, End: start + dur, Shape: ShapeStepped, Steps: 100}
	uassert.Equal(t, hugeTotal/2, step.VestedAt(start+dur/2))
	uassert.Equal(t, hugeTotal, step.VestedAt(start+dur))
}

func TestValidationErrors(t *testing.T) {
	uassert.ErrorContains(t, (Schedule{Total: 0, Start: 10, End: 20, Shape: ShapeLinear}).Validate(), "positive")
	uassert.ErrorContains(t, (Schedule{Total: 100, Start: 20, End: 20, Shape: ShapeLinear}).Validate(), "greater than start")
	uassert.ErrorContains(t, (Schedule{Total: 100, Start: 10, Cliff: 25, End: 20, Shape: ShapeLinear}).Validate(), "cliff")
	uassert.ErrorContains(t, (Schedule{Total: 100, Start: 10, End: 20, Shape: "exponential"}).Validate(), "unknown curve shape")
	uassert.ErrorContains(t, (Schedule{Total: 100, Start: 10, End: 20, Shape: ShapeStepped, Steps: 1}).Validate(), "between 2 and 120")
	uassert.ErrorContains(t, (Schedule{Total: 100, Start: 10, End: 20, Shape: ShapeStepped, Steps: 121}).Validate(), "between 2 and 120")
}

func TestRenderCurveSVGAndXMLEscaping(t *testing.T) {
	s := Schedule{
		Total: 5_000_000,
		Start: 1000,
		Cliff: 1200,
		End:   2000,
		Shape: ShapeBackloaded,
	}
	mdImg := RenderCurveSVG(s, 1500, 500_000, 0, `<script>alert("xss")</script> & Grants`)
	uassert.True(t, strings.HasPrefix(mdImg, "![Hourglass Vesting Curve](data:image/svg+xml;base64,"))
	uassert.True(t, strings.HasSuffix(mdImg, ")"))

	// Decode base64 SVG and verify XML escaping + expected markers
	b64 := strings.TrimSuffix(strings.TrimPrefix(mdImg, "![Hourglass Vesting Curve](data:image/svg+xml;base64,"), ")")
	rawBytes, err := base64.StdEncoding.DecodeString(b64)
	uassert.NoError(t, err)
	rawSVG := string(rawBytes)

	uassert.True(t, strings.Contains(rawSVG, "<svg "))
	uassert.True(t, strings.Contains(rawSVG, "CLIFF"))
	uassert.True(t, strings.Contains(rawSVG, "WITHDRAWN"))
	uassert.True(t, strings.Contains(rawSVG, "25.00% VESTED"))
	uassert.False(t, strings.Contains(rawSVG, "<script>"), "raw script tag must never appear in SVG")
	uassert.True(t, strings.Contains(rawSVG, "&lt;script&gt;"))
}
