package reproproof

import (
	"strings"
	"testing"
)

var (
	george = address("g18ydjcvppa0ntlmwkkvn4wsteh6y5qeut0c54ng")
	owner  = address("g104qetzj6e6290p9gn4ym0k2ux7m7ydq6exwkvy")
	peer   = address("g1nsyqngl57uu9kfahcklxq5cg5lvexxay04r5z0")
)

func reset() { testers, programs, reports = nil, nil, nil }

func panics(t *testing.T, label string, fn func()) {
	t.Helper()
	if revive(fn) == nil {
		t.Fatalf("%s: expected a panic", label)
	}
}

const (
	salt    = "correct horse"
	title   = "Retry sends the payment twice"
	summary = "The retry wrapper replays a send that already landed, so one tap can pay twice."
)

// The whole point in one test: commit sealed, a peer reproduces it, the
// owner triages, and only the exact original words can be revealed.
func TestFullLifecycle(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(george))
	RegisterTester(cross(cur), "gagbe88", "Android, low end device, flaky network")
	testing.SetRealm(testing.NewUserRealm(peer))
	RegisterTester(cross(cur), "peer", "Android emulator")
	testing.SetRealm(testing.NewUserRealm(owner))
	pid := OpenProgram(cross(cur), "Demo wallet", "send flow and retries")

	testing.SetRealm(testing.NewUserRealm(george))
	id := CommitReport(cross(cur), pid, "wallet/send/retry", CommitmentFor(salt, title, summary), "high")
	if strings.Contains(Render(""), title) {
		t.Fatalf("sealed report leaked its title")
	}
	// No reveal before triage, even by the reporter with the right words.
	testing.SetRealm(testing.NewUserRealm(george))
	panics(t, "early reveal", func() { Reveal(cross(cur), id, salt, title, summary) })

	testing.SetRealm(testing.NewUserRealm(peer))
	Attest(cross(cur), id, "reproduced", "Pixel emulator, build 12")

	testing.SetRealm(testing.NewUserRealm(owner))
	Triage(cross(cur), id, "fixed", "high")

	// One changed word must fail.
	testing.SetRealm(testing.NewUserRealm(george))
	panics(t, "tampered reveal", func() { Reveal(cross(cur), id, salt, title, summary+" Really.") })
	testing.SetRealm(testing.NewUserRealm(george))
	Reveal(cross(cur), id, salt, title, summary)

	if !strings.Contains(Render("report/1"), title) {
		t.Fatalf("revealed title missing")
	}
	if Score(george) != 60 { // high 50 plus fixed 10
		t.Fatalf("reporter score %d, want 60", Score(george))
	}
	if Score(peer) != 5 {
		t.Fatalf("reproducer score %d, want 5", Score(peer))
	}
}

func TestDuplicateLinkedToFirst(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(george))
	RegisterTester(cross(cur), "gagbe88", "Android")
	testing.SetRealm(testing.NewUserRealm(peer))
	RegisterTester(cross(cur), "peer", "Android")
	testing.SetRealm(testing.NewUserRealm(owner))
	OpenProgram(cross(cur), "Demo", "all")
	testing.SetRealm(testing.NewUserRealm(george))
	first := CommitReport(cross(cur), 1, "Wallet/Send/Retry", CommitmentFor("a", "one", "one"), "medium")
	testing.SetRealm(testing.NewUserRealm(peer))
	second := CommitReport(cross(cur), 1, "wallet/send/retry", CommitmentFor("b", "two", "two"), "critical")
	if reports[second-1].duplicateOf != first {
		t.Fatalf("duplicate not linked to first report")
	}
	// The identical commitment can never be filed twice.
	testing.SetRealm(testing.NewUserRealm(peer))
	panics(t, "same commitment", func() {
		CommitReport(cross(cur), 1, "other", CommitmentFor("a", "one", "one"), "low")
	})
}

func TestGuards(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(george))
	RegisterTester(cross(cur), "gagbe88", "Android")
	testing.SetRealm(testing.NewUserRealm(peer))
	panics(t, "handle theft", func() { RegisterTester(cross(cur), "GAGBE88", "x") })
	testing.SetRealm(testing.NewUserRealm(peer))
	RegisterTester(cross(cur), "peer", "Android")
	testing.SetRealm(testing.NewUserRealm(owner))
	OpenProgram(cross(cur), "Demo", "all")
	testing.SetRealm(testing.NewUserRealm(george))
	panics(t, "bad hash", func() { CommitReport(cross(cur), 1, "x", "notahash", "low") })
	testing.SetRealm(testing.NewUserRealm(george))
	panics(t, "bad severity", func() { CommitReport(cross(cur), 1, "x", CommitmentFor("s", "t", "u"), "spicy") })
	testing.SetRealm(testing.NewUserRealm(george))
	id := CommitReport(cross(cur), 1, "x", CommitmentFor("s", "t", "u"), "low")
	testing.SetRealm(testing.NewUserRealm(george))
	panics(t, "self attest", func() { Attest(cross(cur), id, "reproduced", "mine") })
	testing.SetRealm(testing.NewUserRealm(peer))
	Attest(cross(cur), id, "couldnot", "emulator")
	testing.SetRealm(testing.NewUserRealm(peer))
	panics(t, "double attest", func() { Attest(cross(cur), id, "reproduced", "again") })
	testing.SetRealm(testing.NewUserRealm(peer))
	panics(t, "stranger triage", func() { Triage(cross(cur), id, "accepted", "critical") })
	testing.SetRealm(testing.NewUserRealm(owner))
	Triage(cross(cur), id, "rejected", "")
	if Score(george) != -5 || Score(peer) != 5 {
		t.Fatalf("rejection scoring wrong: %d %d", Score(george), Score(peer))
	}
}

func TestRenderEscapesAndBounds(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))
	OpenProgram(cross(cur), "Evil | name <script>", "scope\n# fake heading")
	out := Render("")
	if strings.Contains(out, "<script>") || strings.Contains(out, "\n# fake") {
		t.Fatalf("user text was not neutralised:\n%s", out)
	}
	if !strings.Contains(Render("report/99"), "No such") {
		t.Fatalf("missing report should render cleanly")
	}
	if Stats() != "testers=0 programs=1 reports=0 confirmed=0 duplicates=0" {
		t.Fatalf("stats: %s", Stats())
	}
}
