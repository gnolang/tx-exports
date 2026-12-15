package buildsignoff

import (
	"strings"
	"testing"
)

const (
	ownerAddr      = address("g1tgrvjgkuxlhp73ca9rre54lweu07k0mn4k2f52")
	architectAddr  = address("g1g374cr4apc3k8pc5szduxwvzhxzew44wkwk8r4")
	contractorAddr = address("g1qjjr434uy6pa76xsmrewdwt3tgjl9lacs8t2kd")
	strangerAddr   = address("g1qglhdzln0adn63e95gga9rntefhd6s6uw9e2zz")
)

func reset() {
	projects = nil
	milestones = nil
}

// asUser makes the next crossing call see `a` as its immediate user caller.
func asUser(cur realm, a address) {
	testing.SetRealm(testing.NewUserRealm(a))
}

// mustPanic fails unless fn aborts. Crossing-call panics are transaction
// aborts in Gno; revive() is the test-side way to observe them.
func mustPanic(cur realm, t *testing.T, label string, fn func(realm)) {
	t.Helper()
	r := revive(func() { fn(cross(cur)) })
	if r == nil {
		t.Fatalf("%s: expected abort, call succeeded", label)
	}
	if msg, ok := r.(string); ok && !strings.HasPrefix(msg, "buildsignoff: ") {
		t.Fatalf("%s: abort message %q lacks buildsignoff prefix", label, msg)
	}
}

// seedProject creates project 0 with milestones 0 (foundation, 4000 bps) and
// 1 (structure, 6000 bps), called as the architect.
func seedProject(cur realm) {
	asUser(cur, architectAddr)
	CreateProject(cross(cur), "Klinik Sehat House", "Semarang, Central Java", ownerAddr, architectAddr, contractorAddr)
	AddMilestone(cross(cur), 0, "Foundation & footings", "Pile caps, tie beams, waterproofing membrane", 4000)
	AddMilestone(cross(cur), 0, "Structure & roof", "Columns, ring beams, roof frame and tiles", 6000)
}

func TestCreateProjectRoles(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	if ProjectCount() != 1 || MilestoneCount() != 2 {
		t.Fatalf("counts: projects=%d milestones=%d", ProjectCount(), MilestoneCount())
	}
	if ProgressBps(0) != 0 {
		t.Fatalf("progress should start at 0, got %d", ProgressBps(0))
	}
}

func TestCreateProjectRejectsBadParties(cur realm, t *testing.T) {
	reset()
	asUser(cur, architectAddr)
	mustPanic(cur, t, "duplicate parties", func(cur realm) {
		CreateProject(cross(cur), "Dup House", "X", ownerAddr, ownerAddr, contractorAddr)
	})
	mustPanic(cur, t, "empty party", func(cur realm) {
		CreateProject(cross(cur), "Empty House", "X", ownerAddr, architectAddr, address(""))
	})
	asUser(cur, strangerAddr)
	mustPanic(cur, t, "stranger creator", func(cur realm) {
		CreateProject(cross(cur), "Stranger House", "X", ownerAddr, architectAddr, contractorAddr)
	})
}

func TestAddMilestoneGuards(cur realm, t *testing.T) {
	reset()
	seedProject(cur) // weights already sum to 10000
	asUser(cur, architectAddr)
	mustPanic(cur, t, "weight overflow", func(cur realm) {
		AddMilestone(cross(cur), 0, "Extra", "", 1)
	})
	asUser(cur, contractorAddr)
	mustPanic(cur, t, "contractor adds scope", func(cur realm) {
		AddMilestone(cross(cur), 0, "Extra", "", 100)
	})
	asUser(cur, strangerAddr)
	mustPanic(cur, t, "stranger adds scope", func(cur realm) {
		AddMilestone(cross(cur), 0, "Extra", "", 100)
	})
	mustPanic(cur, t, "unknown project", func(cur realm) {
		asUser(cur, architectAddr)
		AddMilestone(cross(cur), 99, "Extra", "", 100)
	})
}

func TestTwoKeySignOff(cur realm, t *testing.T) {
	reset()
	seedProject(cur)

	asUser(cur, contractorAddr)
	rev := SubmitEvidence(cross(cur), 0, "sha256:foundation-evidence-v1", "https://example.com/foundation-v1", "photos + cube test")
	if rev != 1 || MilestoneStatus(0) != StatusSubmitted {
		t.Fatalf("after submit: rev=%d status=%s", rev, MilestoneStatus(0))
	}

	// Architect alone is not enough.
	asUser(cur, architectAddr)
	if got := Approve(cross(cur), 0, "drawings match"); got != StatusSubmitted {
		t.Fatalf("one sign-off must stay in review, got %s", got)
	}
	if ProgressBps(0) != 0 {
		t.Fatalf("progress must not move on one sign-off, got %d", ProgressBps(0))
	}
	mustPanic(cur, t, "double architect approval", func(cur realm) {
		Approve(cross(cur), 0, "again")
	})

	// Contractor and strangers cannot approve their own work.
	asUser(cur, contractorAddr)
	mustPanic(cur, t, "contractor self-approve", func(cur realm) { Approve(cross(cur), 0, "trust me") })
	asUser(cur, strangerAddr)
	mustPanic(cur, t, "stranger approve", func(cur realm) { Approve(cross(cur), 0, "hi") })

	// Owner completes the two-key sign-off.
	asUser(cur, ownerAddr)
	if got := Approve(cross(cur), 0, "site visit ok"); got != StatusApproved {
		t.Fatalf("two sign-offs must approve, got %s", got)
	}
	if ProgressBps(0) != 4000 {
		t.Fatalf("progress after foundation: want 4000, got %d", ProgressBps(0))
	}
	mustPanic(cur, t, "approve after approved", func(cur realm) { Approve(cross(cur), 0, "late") })
}

func TestRejectAndResubmitChainsRevision(cur realm, t *testing.T) {
	reset()
	seedProject(cur)

	asUser(cur, contractorAddr)
	SubmitEvidence(cross(cur), 1, "sha256:structure-evidence-v1", "https://example.com/structure-v1", "")
	asUser(cur, architectAddr)
	Approve(cross(cur), 1, "looks fine")
	asUser(cur, ownerAddr)
	if got := Reject(cross(cur), 1, "roof tiles cracked on north slope"); got != StatusRejected {
		t.Fatalf("reject: got %s", got)
	}
	// Approval from the rejected revision must not carry over.
	asUser(cur, contractorAddr)
	rev := SubmitEvidence(cross(cur), 1, "sha256:structure-evidence-v2", "https://example.com/structure-v2", "tiles replaced")
	if rev != 2 {
		t.Fatalf("resubmission revision: want 2, got %d", rev)
	}
	m := milestones[1]
	if m.PrevHash != "sha256:structure-evidence-v1" {
		t.Fatalf("revision chain prev hash: got %q", m.PrevHash)
	}
	if m.ArchitectOK || m.OwnerOK {
		t.Fatalf("sign-offs must reset on a new revision")
	}
	if m.Rejections != 1 {
		t.Fatalf("rejection count: want 1, got %d", m.Rejections)
	}

	asUser(cur, ownerAddr)
	Approve(cross(cur), 1, "fixed")
	asUser(cur, architectAddr)
	if got := Approve(cross(cur), 1, "certified"); got != StatusApproved {
		t.Fatalf("approve rev2: got %s", got)
	}
	if ProgressBps(0) != 6000 {
		t.Fatalf("progress: want 6000, got %d", ProgressBps(0))
	}
}

func TestSubmitEvidenceGuards(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	asUser(cur, ownerAddr)
	mustPanic(cur, t, "owner submits evidence", func(cur realm) {
		SubmitEvidence(cross(cur), 0, "sha256:evidence-hash-0001", "https://example.com/e", "")
	})
	asUser(cur, contractorAddr)
	mustPanic(cur, t, "short hash", func(cur realm) {
		SubmitEvidence(cross(cur), 0, "abc", "https://example.com/e", "")
	})
	mustPanic(cur, t, "non-http url", func(cur realm) {
		SubmitEvidence(cross(cur), 0, "sha256:evidence-hash-0001", "ftp://example.com/e", "")
	})
	SubmitEvidence(cross(cur), 0, "sha256:evidence-hash-0001", "https://example.com/e", "")
	mustPanic(cur, t, "resubmit while in review", func(cur realm) {
		SubmitEvidence(cross(cur), 0, "sha256:evidence-hash-0002", "https://example.com/e2", "")
	})
}

func TestFullCompletionAndRender(cur realm, t *testing.T) {
	reset()
	seedProject(cur)
	for _, id := range []int{0, 1} {
		asUser(cur, contractorAddr)
		SubmitEvidence(cross(cur), id, "sha256:evidence-for-milestone", "https://example.com/m", "")
		asUser(cur, architectAddr)
		Approve(cross(cur), id, "")
		asUser(cur, ownerAddr)
		Approve(cross(cur), id, "")
	}
	if ProgressBps(0) != 10000 {
		t.Fatalf("full progress: want 10000, got %d", ProgressBps(0))
	}
	board := Render("")
	if !strings.Contains(board, "Klinik Sehat House") || !strings.Contains(board, "100.0%") {
		t.Fatalf("board render missing project/progress:\n%s", board)
	}
	page := Render("project/0")
	for _, want := range []string{"Foundation & footings", "Certified complete", "Architect sign-off", "Owner sign-off"} {
		if !strings.Contains(page, want) {
			t.Fatalf("project render missing %q:\n%s", want, page)
		}
	}
	if got := Render("project/99"); !strings.Contains(got, "not found") {
		t.Fatalf("unknown project render: %s", got)
	}
}

func TestRenderEscapesUserText(cur realm, t *testing.T) {
	reset()
	asUser(cur, architectAddr)
	CreateProject(cross(cur), "House | <script>", "A|B", ownerAddr, architectAddr, contractorAddr)
	board := Render("")
	if strings.Contains(board, "<script>") {
		t.Fatalf("render must escape angle brackets:\n%s", board)
	}
	if !strings.Contains(board, "\\|") {
		t.Fatalf("render must escape pipes:\n%s", board)
	}
}
