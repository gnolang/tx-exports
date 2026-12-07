package prism

// Prism — one price per feed, as the median of the reporters who are still live.
//
// An on-chain oracle that averages its reporters is easy to move: one reporter
// with an extreme value drags the average by an arbitrary amount. A median is
// bounded — a single reporter can only shift it by one rank — but only if four
// things are true, and each of them is a place where oracle contracts are
// routinely wrong:
//
//   * one address is one vote. If a reporter may append, it can vote twice and a
//     median of five samples is decided by whoever submits most often.
//   * a sample expires. A feed that keeps a year-old value in the median is
//     quoting a price nobody is standing behind; the freshness window must be
//     applied at read time, not at write time.
//   * the middle of an even number of samples is a pair, and the pair must be
//     the middle one — off by one index and the median is pulled upward.
//   * the midpoint of two large values must not be computed as (a+b)/2, which
//     wraps int64 for values above half the maximum.
//
// Each has a test that fails when the choice is reversed, and each was injected
// as a defect to prove the test fails.

import (
	"chain/runtime"
	"strconv"
)

// MaxReporters bounds a feed so that a read stays cheap and the render fits.
const MaxReporters = 32

// Feed holds one sample per reporter. Val/H/H live are parallel; a retraction
// keeps the row (so the reporter can report again) and flips Live.
type Feed struct {
	Name   string
	Window int64
	Who    []string
	Val    []int64
	H      []int64
	Live   []bool
}

var feeds []Feed

func mustFeed(f int) {
	if f < 0 || f >= len(feeds) {
		panic("prism: no such feed: " + strconv.Itoa(f))
	}
}

// New opens a feed with a freshness window in blocks.
func New(cur realm, name string, window int64) int {
	if name == "" {
		panic("prism: empty feed name")
	}
	if window <= 0 {
		panic("prism: the window must be positive")
	}
	feeds = append(feeds, Feed{Name: name, Window: window})
	return len(feeds) - 1
}

func indexOf(f int, who string) int {
	for i := 0; i < len(feeds[f].Who); i++ {
		if feeds[f].Who[i] == who {
			return i
		}
	}
	return -1
}

// Report sets this reporter's sample. Re-reporting replaces: one address is one
// vote no matter how many times it speaks.
func Report(cur realm, f int, value int64) {
	mustFeed(f)
	who := cur.Previous().Address().String()
	i := indexOf(f, who)
	if i >= 0 {
		feeds[f].Val[i] = value
		feeds[f].H[i] = runtime.ChainHeight()
		feeds[f].Live[i] = true
		return
	}
	if len(feeds[f].Who) >= MaxReporters {
		panic("prism: feed is full")
	}
	feeds[f].Who = append(feeds[f].Who, who)
	feeds[f].Val = append(feeds[f].Val, value)
	feeds[f].H = append(feeds[f].H, runtime.ChainHeight())
	feeds[f].Live = append(feeds[f].Live, true)
}

// Retract withdraws this reporter's sample. The row stays so that a later Report
// replaces it instead of adding a second vote for the same address.
func Retract(cur realm, f int) {
	mustFeed(f)
	i := indexOf(f, cur.Previous().Address().String())
	if i < 0 || !feeds[f].Live[i] {
		panic("prism: nothing to retract")
	}
	feeds[f].Live[i] = false
}

// live returns the values that count right now: live, and inside the window.
func liveValues(f int) []int64 {
	now := runtime.ChainHeight()
	out := []int64{}
	for i := 0; i < len(feeds[f].Who); i++ {
		if !feeds[f].Live[i] {
			continue
		}
		if now-feeds[f].H[i] > feeds[f].Window {
			continue
		}
		out = append(out, feeds[f].Val[i])
	}
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && out[j] < out[j-1]; j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

// SampleCount is how many samples the price is computed from right now.
func SampleCount(f int) int {
	if f < 0 || f >= len(feeds) {
		return 0
	}
	return len(liveValues(f))
}

// Price is the median of the live window, or -1 when there is no sample.
//
// An odd count takes the middle sample. An even count takes the midpoint of the
// two middle samples, computed as a + (b-a)/2 so that two values near the int64
// maximum do not wrap.
func Price(f int) int64 {
	if f < 0 || f >= len(feeds) {
		return -1
	}
	v := liveValues(f)
	n := len(v)
	if n == 0 {
		return -1
	}
	if n%2 == 1 {
		return v[n/2]
	}
	a, b := v[n/2-1], v[n/2]
	return a + (b-a)/2
}

// ---- reads ----------------------------------------------------------------

func FeedCount() int { return len(feeds) }

func NameOf(f int) string {
	if f < 0 || f >= len(feeds) {
		return ""
	}
	return feeds[f].Name
}

func WindowOf(f int) int64 {
	if f < 0 || f >= len(feeds) {
		return 0
	}
	return feeds[f].Window
}

func HeightOf(f int, who string) int64 {
	if f < 0 || f >= len(feeds) {
		return -1
	}
	i := indexOf(f, who)
	if i < 0 {
		return -1
	}
	return feeds[f].H[i]
}

// Mean is quoted next to Price only to show what the median is protecting
// against: the mean is not the price.
func Mean(f int) int64 {
	if f < 0 || f >= len(feeds) {
		return -1
	}
	v := liveValues(f)
	if len(v) == 0 {
		return -1
	}
	var s int64
	for _, x := range v {
		s += x
	}
	return s / int64(len(v))
}

func Render(path string) string {
	s := "# Prism\n\nOne price per feed: the median of the reporters who are still live.\n\n"
	if len(feeds) == 0 {
		return s + "No feeds yet.\n"
	}
	s += "| feed | window | samples | median | mean |\n|---|---|---|---|---|\n"
	for f := 0; f < len(feeds); f++ {
		s += "| " + feeds[f].Name + " | " + strconv.FormatInt(feeds[f].Window, 10) +
			" | " + strconv.Itoa(SampleCount(f)) + " | " + strconv.FormatInt(Price(f), 10) +
			" | " + strconv.FormatInt(Mean(f), 10) + " |\n"
	}
	return s
}
