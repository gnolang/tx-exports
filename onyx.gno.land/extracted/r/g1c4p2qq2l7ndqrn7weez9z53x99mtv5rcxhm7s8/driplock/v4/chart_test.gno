package driplock

import (
	"encoding/base64"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/uassert/v0"
	schedule "gno.land/p/g1c4p2qq2l7ndqrn7weez9z53x99mtv5rcxhm7s8/driplock/schedule/v2"
)

// chartOf returns the SVG behind the image with the given alt text on a page.
func chartOf(t *testing.T, page, alt string) string {
	marker := "![" + alt + "](data:image/svg+xml;base64,"
	i := strings.Index(page, marker)
	if i < 0 {
		t.Fatalf("no chart %q on the page", alt)
	}
	rest := page[i+len(marker):]
	raw, err := base64.StdEncoding.DecodeString(rest[:strings.Index(rest, ")")])
	uassert.NoError(t, err)
	return string(raw)
}

// curveOf returns the points of the solid unlock curve (the 2.5px polyline).
func curveOf(svg string) []string {
	i := strings.Index(svg, `<polyline points="`)
	for i >= 0 {
		rest := svg[i+len(`<polyline points="`):]
		end := strings.Index(rest, `"`)
		tag := rest[end:strings.Index(rest, "/>")]
		if strings.Contains(tag, `stroke-width="2.5"`) {
			return strings.Fields(rest[:end])
		}
		next := strings.Index(rest, `<polyline points="`)
		if next < 0 {
			return nil
		}
		i += len(`<polyline points="`) + next
	}
	return nil
}

func TestCurveTimes(t *testing.T) {
	s, err := schedule.New(1000, 100, 100, 400)
	uassert.NoError(t, err)
	uassert.Equal(t, "100,400", joinInts(curveTimes(s)))

	s, _ = schedule.New(1000, 100, 200, 400)
	uassert.Equal(t, "100,199,200,400", joinInts(curveTimes(s)))

	s, _ = schedule.NewStepped(1200, 0, 0, 300, 100)
	uassert.Equal(t, "0,99,100,199,200,300", joinInts(curveTimes(s)))

	// A step that falls before the cliff folds into the cliff's jump.
	s, _ = schedule.NewStepped(1200, 0, 150, 300, 100)
	uassert.Equal(t, "0,149,150,199,200,300", joinInts(curveTimes(s)))

	// An extra instant (a cancel) adds a bend; instants outside the schedule are ignored.
	s, _ = schedule.New(1000, 100, 100, 400)
	uassert.Equal(t, "100,249,250,400", joinInts(curveTimes(s, 250, 9999, 0)))

	// Too many steps to draw one by one: sampled instead, and bounded.
	s, _ = schedule.NewStepped(1_000_000, 0, 0, 365*86400, 1)
	n := len(curveTimes(s))
	uassert.True(t, n > 10 && n <= curveSamples+2, "sampled count")
}

func joinInts(v []int64) string {
	parts := make([]string, len(v))
	for i, x := range v {
		parts[i] = itoa64(x)
	}
	return strings.Join(parts, ",")
}

func itoa64(x int64) string {
	if x == 0 {
		return "0"
	}
	neg := x < 0
	if neg {
		x = -x
	}
	var b []byte
	for x > 0 {
		b = append([]byte{byte('0' + x%10)}, b...)
		x /= 10
	}
	if neg {
		b = append([]byte{'-'}, b...)
	}
	return string(b)
}

func TestStreamPageDrawsItsSchedule(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(12_000_000)
	// 12 GNOT over 12 months, monthly steps, 3-month cliff, cancelable until the cliff.
	id := CreateCoinStreamFor(cross(cur), bob, 90*day, 360*day, 30*day, 90*day)
	testing.SetOriginSend(nil)

	svg := chartOf(t, Render("1"), "unlock schedule")
	uassert.Equal(t, uint64(1), id)
	uassert.True(t, strings.HasPrefix(svg, "<svg"), "is an svg")
	uassert.True(t, strings.Contains(svg, "sender can cancel"), "cancel window labeled")
	uassert.True(t, strings.Contains(svg, "cliff "), "cliff labeled")
	uassert.False(t, strings.Contains(svg, ">now<"), "no now marker at the very start")

	// 9 steps after the cliff, two points each, plus the corners.
	pts := curveOf(svg)
	uassert.True(t, len(pts) >= 20 && len(pts) <= 26, "stepped curve is drawn step by step")
	// The last point is the full amount at the right edge.
	uassert.True(t, strings.HasSuffix(pts[len(pts)-1], ","+itoa64(int64(chartT))), "ends at 100%")
	uassert.True(t, strings.HasPrefix(pts[0], "56,"), "starts at the left edge")
}

func TestStreamChartTracksTimeAndWithdrawals(cur realm, t *testing.T) {
	reset()
	id := newCoinStream(cur, 1000, 0, 1000*day, false)
	sec(500 * day)
	testing.SetRealm(testing.NewUserRealm(bob))
	Withdraw(cross(cur), id)

	svg := chartOf(t, Render("1"), "unlock schedule")
	uassert.True(t, strings.Contains(svg, ">now<"), "now marker")
	uassert.True(t, strings.Contains(svg, "withdrawn"), "withdrawn level")
	uassert.True(t, strings.Contains(svg, "<polygon"), "vested area")
	uassert.False(t, strings.Contains(svg, "sender can cancel"), "never cancelable: no window")
}

func TestCanceledStreamShowsWhereItStopped(cur realm, t *testing.T) {
	reset()
	id := newCoinStream(cur, 1000, 0, 1000*day, true)
	sec(300 * day)
	testing.SetRealm(testing.NewUserRealm(alice))
	Cancel(cross(cur), id)
	sec(200 * day)

	svg := chartOf(t, Render("1"), "unlock schedule")
	uassert.True(t, strings.Contains(svg, "canceled"), "cancel marker")
	uassert.True(t, strings.Contains(svg, "stroke-dasharray:4 4"), "the original schedule is dashed")
	uassert.False(t, strings.Contains(svg, ">now<"), "a canceled stream has no moving now")
	// The solid curve is flat after the cancel: its last two points share a height.
	pts := curveOf(svg)
	uassert.True(t, len(pts) >= 3, "has a bend at the cancel")
	a, b := pts[len(pts)-2], pts[len(pts)-1]
	uassert.Equal(t, a[strings.Index(a, ",")+1:], b[strings.Index(b, ",")+1:])
}

func TestChartsSurviveExtremeStreams(cur realm, t *testing.T) {
	reset()
	now := time.Now().Unix()
	for _, c := range []struct {
		name                   string
		total                  int64
		start, cliff, end, per int64
	}{
		{"huge total", maxInt64 / 2, now, now, now + 365*86400, 0},
		{"cliff at the end", 1000, now, now + 100, now + 100, 0},
		{"one-second steps for a year", 1_000_000, now, now, now + 365*86400, 1},
		{"one second long", 5, now, now, now + 1, 0},
		{"fifty years", 123456789, now, now + 86400, now + 50*365*86400, 30 * 86400},
	} {
		sc, err := schedule.NewStepped(c.total, c.start, c.cliff, c.end, c.per)
		uassert.NoError(t, err, c.name)
		s := &stream{id: 1, sender: alice, recipient: bob, kind: kindCoin, asset: "ugnot", sched: sc, cancelUntil: c.end}
		for _, at := range []int64{c.start - 5, c.start, c.start + 1, c.end - 1, c.end, c.end + 1000} {
			out := vestingChart(s, at).String()
			uassert.True(t, strings.HasPrefix(out, "<svg") && strings.HasSuffix(out, "</svg>"), c.name)
			uassert.False(t, strings.Contains(out, "NaN"), c.name)
		}
	}
}

func TestProofOfLockDrawsTheCalendar(cur realm, t *testing.T) {
	reset()
	newCoinStream(cur, 12_000_000, 0, 360*day, false)
	svg := chartOf(t, Render("lock/coin:ugnot"), "unlocks per 30-day window")
	uassert.True(t, strings.Contains(svg, "Tallest window: "), "peak label")
	uassert.True(t, strings.Contains(svg, "months from now"), "axis label")
	// One bar per month for a stream that unlocks all year, plus the card.
	uassert.Equal(t, 13, strings.Count(svg, "<rect"))
}

func TestCalendarChartWithNothingToShow(t *testing.T) {
	svg := calendarChart(make([]int64, calendarBuckets), func(v int64) string { return "x" }).String()
	uassert.True(t, strings.Contains(svg, "Nothing unlocks in the next 12 months."), "empty message")
	uassert.Equal(t, 1, strings.Count(svg, "<rect"))
}
