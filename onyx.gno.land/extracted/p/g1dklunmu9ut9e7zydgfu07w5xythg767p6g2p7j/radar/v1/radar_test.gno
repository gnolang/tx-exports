package radar

import (
	"strings"
	"testing"
)

func TestThresholdsFor(t *testing.T) {
	t3, ok := ThresholdsFor(3)
	if !ok {
		t.Fatal("expected checkpoint 3 to be valid")
	}
	if t3.Users != 50 || t3.DirectTxs != 500 || t3.MAU != 20 || t3.ReleasesPerMonth != 1 || t3.UpdatesPerMonth != 2 {
		t.Fatalf("unexpected month 3 thresholds: %+v", t3)
	}

	t6, ok := ThresholdsFor(6)
	if !ok {
		t.Fatal("expected checkpoint 6 to be valid")
	}
	if t6.Users != 100 || t6.DirectTxs != 1500 || t6.MAU != 50 || t6.ReleasesPerMonth != 1 || t6.UpdatesPerMonth != 2 {
		t.Fatalf("unexpected month 6 thresholds: %+v", t6)
	}

	for _, bad := range []int{-1, 0, 1, 2, 4, 5, 12} {
		if _, ok := ThresholdsFor(bad); ok {
			t.Fatalf("expected checkpoint %d to be invalid", bad)
		}
	}
}

func TestEvaluateBoundaries(t *testing.T) {
	pass3 := Metrics{
		Users:             50,
		DirectTxs:         500,
		MAU:               20,
		ReleasesThisMonth: 1,
		UpdatesThisMonth:  2,
		LiveOnMainnet:     true,
	}
	pass6 := Metrics{
		Users:             100,
		DirectTxs:         1500,
		MAU:               50,
		ReleasesThisMonth: 1,
		UpdatesThisMonth:  2,
		LiveOnMainnet:     true,
	}

	tests := []struct {
		name       string
		checkpoint int
		metrics    Metrics
		itemIdx    int
		wantItem   bool
		wantAll    bool
	}{
		// Month 3 boundaries: users 49/50/51
		{"m3 users 49", 3, Metrics{49, 500, 20, 1, 2, true}, 0, false, false},
		{"m3 users 50", 3, pass3, 0, true, true},
		{"m3 users 51", 3, Metrics{51, 500, 20, 1, 2, true}, 0, true, true},

		// Month 3 boundaries: direct txs 499/500/501
		{"m3 txs 499", 3, Metrics{50, 499, 20, 1, 2, true}, 1, false, false},
		{"m3 txs 500", 3, pass3, 1, true, true},
		{"m3 txs 501", 3, Metrics{50, 501, 20, 1, 2, true}, 1, true, true},

		// Month 3 boundaries: MAU 19/20/21
		{"m3 mau 19", 3, Metrics{50, 500, 19, 1, 2, true}, 2, false, false},
		{"m3 mau 20", 3, pass3, 2, true, true},
		{"m3 mau 21", 3, Metrics{50, 500, 21, 1, 2, true}, 2, true, true},

		// Month 3 boundaries: releases, updates, mainnet
		{"m3 releases 0", 3, Metrics{50, 500, 20, 0, 2, true}, 3, false, false},
		{"m3 updates 1", 3, Metrics{50, 500, 20, 1, 1, true}, 4, false, false},
		{"m3 not live", 3, Metrics{50, 500, 20, 1, 2, false}, 5, false, false},

		// Month 6 boundaries: users 99/100/101
		{"m6 users 99", 6, Metrics{99, 1500, 50, 1, 2, true}, 0, false, false},
		{"m6 users 100", 6, pass6, 0, true, true},
		{"m6 users 101", 6, Metrics{101, 1500, 50, 1, 2, true}, 0, true, true},

		// Month 6 boundaries: direct txs 1499/1500/1501
		{"m6 txs 1499", 6, Metrics{100, 1499, 50, 1, 2, true}, 1, false, false},
		{"m6 txs 1500", 6, pass6, 1, true, true},
		{"m6 txs 1501", 6, Metrics{100, 1501, 50, 1, 2, true}, 1, true, true},

		// Month 6 boundaries: MAU 49/50/51
		{"m6 mau 49", 6, Metrics{100, 1500, 49, 1, 2, true}, 2, false, false},
		{"m6 mau 50", 6, pass6, 2, true, true},
		{"m6 mau 51", 6, Metrics{100, 1500, 51, 1, 2, true}, 2, true, true},

		// Month 6 boundaries: releases, updates, mainnet
		{"m6 releases 0", 6, Metrics{100, 1500, 50, 0, 2, true}, 3, false, false},
		{"m6 updates 1", 6, Metrics{100, 1500, 50, 1, 1, true}, 4, false, false},
		{"m6 not live", 6, Metrics{100, 1500, 50, 1, 2, false}, 5, false, false},
	}

	for _, tc := range tests {
		res, ok := Evaluate(tc.checkpoint, tc.metrics)
		if !ok {
			t.Fatalf("%s: expected ok=true", tc.name)
		}
		if res.Checkpoint != tc.checkpoint {
			t.Fatalf("%s: got checkpoint %d, want %d", tc.name, res.Checkpoint, tc.checkpoint)
		}
		if len(res.Items) != 6 {
			t.Fatalf("%s: got %d items, want 6", tc.name, len(res.Items))
		}
		if res.Items[tc.itemIdx].Pass != tc.wantItem {
			t.Fatalf("%s: item[%d] (%s) pass=%v, want %v", tc.name, tc.itemIdx, res.Items[tc.itemIdx].Name, res.Items[tc.itemIdx].Pass, tc.wantItem)
		}
		if res.AllPass != tc.wantAll {
			t.Fatalf("%s: AllPass=%v, want %v", tc.name, res.AllPass, tc.wantAll)
		}
	}

	if _, ok := Evaluate(9, pass3); ok {
		t.Fatal("expected invalid checkpoint to return ok=false")
	}
}

func TestPercent(t *testing.T) {
	tests := []struct {
		have, need, want int
	}{
		{0, 0, 100},
		{5, 0, 100},
		{5, -10, 100},
		{0, 50, 0},
		{-3, 50, 0},
		{1, 3, 33},
		{2, 3, 66},
		{49, 50, 98},
		{50, 50, 100},
		{75, 50, 100},
	}

	for _, tc := range tests {
		got := Percent(tc.have, tc.need)
		if got != tc.want {
			t.Fatalf("Percent(%d, %d) = %d, want %d", tc.have, tc.need, got, tc.want)
		}
	}
}

func TestBar(t *testing.T) {
	tests := []struct {
		percent int
		width   int
		want    string
	}{
		{0, 10, "[░░░░░░░░░░]"},
		{1, 10, "[░░░░░░░░░░]"},
		{50, 10, "[█████░░░░░]"},
		{60, 10, "[██████░░░░]"},
		{99, 10, "[█████████░]"},
		{100, 10, "[██████████]"},
		{-5, 10, "[░░░░░░░░░░]"},
		{150, 10, "[██████████]"},
		{50, 0, "[]"},
	}

	for _, tc := range tests {
		got := Bar(tc.percent, tc.width)
		if got != tc.want {
			t.Fatalf("Bar(%d, %d) = %q, want %q", tc.percent, tc.width, got, tc.want)
		}
	}
}

func TestValidatePath(t *testing.T) {
	exact128 := "gno.land/r/" + strings.Repeat("a", MaxPathLen-len("gno.land/r/"))
	over128 := exact128 + "a"

	tests := []struct {
		name    string
		path    string
		wantErr bool
	}{
		{"valid personal realm", "gno.land/r/g1example0000000000000000000000000000/demo", false},
		{"valid nested with underscore and digits", "gno.land/r/moul/x/daily_1/v0", false},
		{"valid single segment", "gno.land/r/demo", false},
		{"valid exact 128 chars", exact128, false},
		{"invalid 129 chars", over128, true},
		{"empty", "", true},
		{"prefix only", "gno.land/r/", true},
		{"package path p/", "gno.land/p/demo/radar", true},
		{"uppercase", "gno.land/r/Demo/app", true},
		{"trailing slash", "gno.land/r/demo/app/", true},
		{"double slash", "gno.land/r/demo//app", true},
		{"unicode", "gno.land/r/demo/café", true},
		{"hyphen", "gno.land/r/demo/my-app", true},
		{"space", "gno.land/r/demo/my app", true},
	}

	for _, tc := range tests {
		err := ValidatePath(tc.path)
		if (err != nil) != tc.wantErr {
			t.Fatalf("%s (%q): err=%v, wantErr=%v", tc.name, tc.path, err, tc.wantErr)
		}
	}
}

func TestCheckInvariants(t *testing.T) {
	prev := &Snapshot{
		Path:      "gno.land/r/g1example0000000000000000000000000000/demo",
		Day:       20800,
		Users:     10,
		DirectTxs: 25,
		MAU:       8,
		PrevHash:  GenesisHash,
	}

	tests := []struct {
		name    string
		prev    *Snapshot
		next    Snapshot
		wantErr bool
	}{
		{"valid genesis zero snapshot", nil, Snapshot{Day: 20800, Users: 0, DirectTxs: 0, MAU: 0}, false},
		{"valid genesis nonzero", nil, Snapshot{Day: 20800, Users: 3, DirectTxs: 7, MAU: 2}, false},
		{"valid next day equal counts", prev, Snapshot{Day: 20801, Users: 10, DirectTxs: 25, MAU: 8}, false},
		{"valid next day MAU decreased", prev, Snapshot{Day: 20801, Users: 10, DirectTxs: 25, MAU: 3}, false},
		{"negative users", nil, Snapshot{Day: 20800, Users: -1, DirectTxs: 0, MAU: 0}, true},
		{"negative txs", nil, Snapshot{Day: 20800, Users: 0, DirectTxs: -1, MAU: 0}, true},
		{"negative mau", nil, Snapshot{Day: 20800, Users: 0, DirectTxs: 0, MAU: -1}, true},
		{"users exceed direct txs", nil, Snapshot{Day: 20800, Users: 12, DirectTxs: 9, MAU: 5}, true},
		{"mau exceeds users", nil, Snapshot{Day: 20800, Users: 5, DirectTxs: 10, MAU: 6}, true},
		{"same day as prev", prev, Snapshot{Day: 20800, Users: 10, DirectTxs: 25, MAU: 8}, true},
		{"earlier day than prev", prev, Snapshot{Day: 20799, Users: 10, DirectTxs: 25, MAU: 8}, true},
		{"users decreased", prev, Snapshot{Day: 20801, Users: 9, DirectTxs: 25, MAU: 8}, true},
		{"direct txs decreased", prev, Snapshot{Day: 20801, Users: 10, DirectTxs: 24, MAU: 8}, true},
	}

	for _, tc := range tests {
		err := CheckInvariants(tc.prev, tc.next)
		if (err != nil) != tc.wantErr {
			t.Fatalf("%s: err=%v, wantErr=%v", tc.name, err, tc.wantErr)
		}
	}
}

func TestGoldenHashVectors(t *testing.T) {
	s1 := Snapshot{
		Path:      "gno.land/r/g1example0000000000000000000000000000/demo",
		Day:       20800,
		Users:     3,
		DirectTxs: 7,
		MAU:       2,
		PrevHash:  GenesisHash,
	}
	wantCanon1 := "radar/v1|gno.land/r/g1example0000000000000000000000000000/demo|20800|3|7|2|0000000000000000000000000000000000000000000000000000000000000000"
	wantHash1 := "6003f5ea5fbc24b0719bf6540b2de03245f812b5866f1d6d5a7e702b9afe6247"

	if got := Canonical(s1); got != wantCanon1 {
		t.Fatalf("vector1 canonical:\n got: %s\nwant: %s", got, wantCanon1)
	}
	gotHash1 := Hash(s1)
	if gotHash1 != wantHash1 {
		t.Fatalf("vector1 hash:\n got: %s\nwant: %s", gotHash1, wantHash1)
	}

	s2 := Snapshot{
		Path:      "gno.land/r/g1example0000000000000000000000000000/demo",
		Day:       20801,
		Users:     5,
		DirectTxs: 12,
		MAU:       4,
		PrevHash:  gotHash1,
	}
	wantCanon2 := "radar/v1|gno.land/r/g1example0000000000000000000000000000/demo|20801|5|12|4|6003f5ea5fbc24b0719bf6540b2de03245f812b5866f1d6d5a7e702b9afe6247"
	wantHash2 := "991a58f9caec7c0bd7a0fe9f12dce82cdcc6e31916d68328a4a5be1bbbf855a0"

	if got := Canonical(s2); got != wantCanon2 {
		t.Fatalf("vector2 canonical:\n got: %s\nwant: %s", got, wantCanon2)
	}
	gotHash2 := Hash(s2)
	if gotHash2 != wantHash2 {
		t.Fatalf("vector2 hash:\n got: %s\nwant: %s", gotHash2, wantHash2)
	}
}
