package feed

import (
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
)

var reporter = testutils.TestAddress("reporter")

// at moves the chain clock to unix time t. The caller must be set in the test body
// itself: testing.SetOriginCaller only affects the frame it is called from.
func at(t int64) {
	ctx := testing.GetContext()
	ctx.Time = time.Unix(t, 0)
	testing.SetContext(ctx)
}

func entry(id string, price, conf, pub int64, src int) string {
	return id + "|" + strconv.FormatInt(price, 10) + "|" + strconv.FormatInt(conf, 10) + "|" + strconv.FormatInt(pub, 10) + "|" + strconv.Itoa(src)
}

func TestPostChecks(cur realm, t *testing.T) {
	at(1_800_000_000)
	testing.SetOriginCaller(Admin)
	AddAsset(cross(cur), "BTC", "Bitcoin", 2000)
	testing.SetOriginCaller(Admin)
	AddAsset(cross(cur), "SOL", "Solana", 2000)
	testing.SetOriginCaller(Admin)
	SetReporter(cross(cur), reporter, true)
	now := int64(1_800_000_100)
	at(now)
	testing.SetOriginCaller(reporter)
	out := Post(cross(cur), strings.Join([]string{
		entry("BTC", 9_000_000_000_000, 1_000_000_000, now-5, 1),     // fine
		entry("SOL", 14_000_000_000, 1_000_000, now-61, 1),           // too old
		entry("SOL", 14_000_000_000, 1_000_000_000, now-2, 1),        // band 7% too wide
		entry("XYZ", 1, 0, now, 1),                                   // not listed
		entry("BTC", 9_000_100_000_000, 1_000_000_000, now-5, 3),     // not newer
		entry("BTC", 9_000_100_000_000, 1_000_000_000, now+31, 3),    // from the future
	}, ";"))
	if !strings.HasPrefix(out, "kept 1;") {
		t.Fatalf("reply: %s", out)
	}
	for _, want := range []string{"61s old", "band", "not listed", "not newer", "future"} {
		if !strings.Contains(out, want) {
			t.Errorf("reply %q should mention %q", out, want)
		}
	}
	s, ok := Latest("BTC")
	if !ok || s.PriceE8 != 9_000_000_000_000 || s.Source != 1 || s.ConfPpm != 111 {
		t.Errorf("latest BTC %+v", s)
	}
}

func TestOnlyReportersPost(cur realm, t *testing.T) {
	at(1_800_000_000)
	testing.SetOriginCaller(Admin)
	AddAsset(cross(cur), "BTC", "Bitcoin", 2000)
	testing.SetOriginCaller(Admin)
	AddAsset(cross(cur), "SOL", "Solana", 2000)
	testing.SetOriginCaller(Admin)
	SetReporter(cross(cur), reporter, true)
	at(1_800_000_200)
	testing.SetOriginCaller(testutils.TestAddress("someone"))
	abort := revive(func() {
		Post(cross(cur), entry("BTC", 1, 0, 1_800_000_200, 1))
	})
	if abort == nil {
		t.Errorf("a stranger could post")
	}
}

func TestSamplesAcrossHours(cur realm, t *testing.T) {
	at(1_800_000_000)
	testing.SetOriginCaller(Admin)
	AddAsset(cross(cur), "BTC", "Bitcoin", 2000)
	testing.SetOriginCaller(Admin)
	AddAsset(cross(cur), "SOL", "Solana", 2000)
	testing.SetOriginCaller(Admin)
	SetReporter(cross(cur), reporter, true)
	start := int64(1_800_003_500) // 100 s before an hour boundary
	for i := int64(0); i < 12; i++ {
		ts := start + i*20
		at(ts+3)
	testing.SetOriginCaller(reporter)
		Post(cross(cur), entry("SOL", 14_000_000_000+i, 0, ts, 4))
	}
	got := Samples("SOL", start+20, start+200)
	if len(got) != 10 {
		t.Fatalf("want 10 prices, got %d", len(got))
	}
	for i, s := range got {
		if s.PublishTime != start+20+int64(i)*20 || s.PriceE8 != 14_000_000_001+int64(i) {
			t.Errorf("price %d: %+v", i, s)
		}
	}
	if len(Samples("SOL", start+1000, start+2000)) != 0 {
		t.Errorf("an empty range should have no prices")
	}
}

func TestFormat(t *testing.T) {
	cases := map[int64]string{
		9_012_345_678_901: "90123.46",
		14_052_000_000:    "140.52",
		108_456_789:       "1.084568",
		1_234_567:         "0.0123457",
	}
	for v, want := range cases {
		if got := FormatE8(v); got != want {
			t.Errorf("FormatE8(%d) = %s, want %s", v, got, want)
		}
	}
}
