package questboardv2

import (
	"strings"
	"testing"
)

var (
	poster = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	hunter = address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
	other  = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
)

func mustPanic(cur realm, t *testing.T, msg string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Errorf("expected abort %q, got none", msg)
		return
	}
	got, ok := r.(string)
	if !ok {
		if err, isErr := r.(error); isErr {
			got = err.Error()
			ok = true
		}
	}
	if !ok || got != msg {
		t.Errorf("expected abort %q, got %v", msg, r)
	}
}

func TestHappyPath(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(poster))
	id := PostQuest(cross(cur), "Write docs", "README for QuestBoard", 5000)
	if id <= 0 {
		t.Fatalf("bad id %d", id)
	}
	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "ipfs://proof-hash")
	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveQuest(cross(cur), id)
	if rep[hunter] != 1 {
		t.Errorf("rep = %d, want 1", rep[hunter])
	}
	if earned[hunter] != 5000 {
		t.Errorf("earned = %d, want 5000", earned[hunter])
	}
	out := Render("")
	if !strings.Contains(out, "Write docs") || !strings.Contains(out, "approved") {
		t.Errorf("render missing quest:\n%s", out)
	}
}

func TestGuards(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(poster))
	mustPanic(cur, t, "title required", func() { PostQuest(cross(cur), "  ", "x", 1) })
	mustPanic(cur, t, "reward must be >= 0", func() { PostQuest(cross(cur), "t", "x", -1) })
	id := PostQuest(cross(cur), "Guard quest", "details", 100)
	mustPanic(cur, t, "poster cannot claim own quest", func() { ClaimQuest(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), id)
	mustPanic(cur, t, "quest not open", func() { ClaimQuest(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(other))
	mustPanic(cur, t, "only hunter can submit proof", func() { SubmitProof(cross(cur), id, "proof") })
	testing.SetRealm(testing.NewUserRealm(hunter))
	mustPanic(cur, t, "proof required", func() { SubmitProof(cross(cur), id, " ") })
	SubmitProof(cross(cur), id, "proof1")
	testing.SetRealm(testing.NewUserRealm(other))
	mustPanic(cur, t, "only poster can approve", func() { ApproveQuest(cross(cur), id) })
	mustPanic(cur, t, "quest not found", func() { ClaimQuest(cross(cur), 999999) })
}

func TestRejectAndCancel(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(poster))
	id := PostQuest(cross(cur), "Retry quest", "details", 250)
	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "bad proof")
	testing.SetRealm(testing.NewUserRealm(poster))
	RejectQuest(cross(cur), id)
	q := find(id)
	if q.Status != "claimed" || q.Proof != "" {
		t.Errorf("after reject: status=%s proof=%q", q.Status, q.Proof)
	}
	testing.SetRealm(testing.NewUserRealm(hunter))
	SubmitProof(cross(cur), id, "good proof")
	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveQuest(cross(cur), id)

	id2 := PostQuest(cross(cur), "Cancel me", "details", 10)
	CancelQuest(cross(cur), id2)
	if find(id2).Status != "cancelled" {
		t.Errorf("cancel failed")
	}
	testing.SetRealm(testing.NewUserRealm(hunter))
	mustPanic(cur, t, "quest not open", func() { ClaimQuest(cross(cur), id2) })
}

func TestLeaderboardFilterAndEvents(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(poster))
	id := PostQuest(cross(cur), "Filter quest", "details", 700)
	if out := Render("open"); !strings.Contains(out, "Filter quest") {
		t.Errorf("open filter missing quest:\n%s", out)
	}
	if out := Render("approved"); strings.Contains(out, "Filter quest") {
		t.Errorf("approved filter should not list open quest:\n%s", out)
	}
	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "proof-x")
	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveQuest(cross(cur), id)

	board := Render("")
	for _, want := range []string{"Stats:", "Hunter leaderboard", "Activity log", "1. `"} {
		if !strings.Contains(board, want) {
			t.Errorf("board missing %q:\n%s", want, board)
		}
	}
	if out := Render("leaderboard"); !strings.Contains(out, string(hunter)) {
		t.Errorf("leaderboard missing hunter:\n%s", out)
	}
	if out := Render("events"); !strings.Contains(out, "approved") || !strings.Contains(out, "posted") {
		t.Errorf("events missing entries:\n%s", out)
	}
	if out := Render("hunter/" + string(hunter)); !strings.Contains(out, "Filter quest") || !strings.Contains(out, "Approved:") {
		t.Errorf("hunter profile wrong:\n%s", out)
	}
	if len(events) == 0 || events[len(events)-1].Kind != "approved" {
		t.Errorf("last event not approved: %+v", events)
	}
	hs := rankedHunters()
	for i := 1; i < len(hs); i++ {
		if rep[hs[i]] > rep[hs[i-1]] {
			t.Errorf("leaderboard not sorted by rep")
		}
	}
}
