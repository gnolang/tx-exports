package questboard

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
