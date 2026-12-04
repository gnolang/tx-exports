package prooftrail

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

const h1 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const h2 = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const url = "https://github.com/example/repo/pull/1"

func reset() {
	communities, tasks, submissions, audit = nil, nil, nil, nil
}

func mustPanic(t *testing.T, what string, f func()) {
t.Helper()
if r := revive(f); r == nil {
t.Fatalf("expected abort: %s", what)
}
}

// setup: alice = admin+reviewer, bob = builder, carol = outsider
func setup(cur realm) {
	reset()
	CreateCommunity(cross(cur), "Gno Guild", "Test community")
	CreateTask(cross(cur), 1, "Write docs", "Document the realm", "Link to a PR")
}

func TestCommunityAndTask(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	setup(cur)
	if len(communities) != 1 || len(tasks) != 1 {
		t.Fatal("expected 1 community and 1 task")
	}
	if communities[0].admin != testutils.TestAddress("alice") {
		t.Fatal("alice should be admin")
	}
	if !strings.Contains(Render("api/tasks"), "Write docs") {
		t.Fatal("task missing from api")
	}
}

func TestOnlyAdminCreatesTasks(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	mustPanic(t, "non-admin CreateTask", func() { CreateTask(cross(cur), 1, "Sneaky", "", "") })
	mustPanic(t, "non-admin AddReviewer", func() { AddReviewer(cross(cur), 1, testutils.TestAddress("bob")) })
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	mustPanic(t, "bad title", func() { CreateTask(cross(cur), 1, "x", "", "") })
}

func TestSubmitAndAccept(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	id := SubmitContribution(cross(cur), 1, url, h1, "done")
	if submissions[id-1].status != StatusPending {
		t.Fatal("should be pending")
	}
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	AcceptSubmission(cross(cur), id, "looks good")
	s := submissions[id-1]
	if s.status != StatusAccepted || s.reviewer != testutils.TestAddress("alice") {
		t.Fatal("not accepted by alice")
	}
	api := Render("api/submissions/contributor/" + testutils.TestAddress("bob").String())
	if !strings.Contains(api, "accepted") {
		t.Fatal("history missing accepted record")
	}
	if !strings.Contains(Render("api/submissions/accepted"), h1) {
		t.Fatal("public history missing record")
	}
}

func TestNoDoubleApproval(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	id := SubmitContribution(cross(cur), 1, url, h1, "")
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	AcceptSubmission(cross(cur), id, "ok")
	mustPanic(t, "accept twice", func() { AcceptSubmission(cross(cur), id, "again") })
	mustPanic(t, "reject after accept", func() { RejectSubmission(cross(cur), id, "changed my mind") })
}

func TestRejectKeepsAuditAndAllowsResubmit(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	id := SubmitContribution(cross(cur), 1, url, h1, "")
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	mustPanic(t, "reject without reason", func() { RejectSubmission(cross(cur), id, "") })
	RejectSubmission(cross(cur), id, "evidence is not a PR")
	if submissions[id-1].reviewReason != "evidence is not a PR" {
		t.Fatal("reason lost")
	}
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	id2 := SubmitContribution(cross(cur), 1, url, h2, "retry")
	if id2 != 2 || len(submissions) != 2 {
		t.Fatal("rejected record must stay and resubmission must create a new one")
	}
	if !strings.Contains(Render("api/audit"), "review_rejected") {
		t.Fatal("audit missing rejection")
	}
}

func TestReviewerAuthorization(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	id := SubmitContribution(cross(cur), 1, url, h1, "")
	mustPanic(t, "builder self-approves", func() { AcceptSubmission(cross(cur), id, "me") })
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("carol")))
	mustPanic(t, "outsider approves", func() { AcceptSubmission(cross(cur), id, "x") })
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	AddReviewer(cross(cur), 1, testutils.TestAddress("carol"))
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("carol")))
	AcceptSubmission(cross(cur), id, "reviewed by carol")
	if submissions[id-1].status != StatusAccepted {
		t.Fatal("carol should be able to review after authorization")
	}
}

func TestNoSelfReview(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice"))) // admin and reviewer
	id := SubmitContribution(cross(cur), 1, url, h1, "")
	mustPanic(t, "self review", func() { AcceptSubmission(cross(cur), id, "mine") })
}

func TestDuplicatesAndValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	SubmitContribution(cross(cur), 1, url, h1, "")
	mustPanic(t, "same builder twice", func() { SubmitContribution(cross(cur), 1, url, h2, "") })
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("carol")))
	mustPanic(t, "same evidence hash", func() { SubmitContribution(cross(cur), 1, url, h1, "") })
	mustPanic(t, "http url", func() { SubmitContribution(cross(cur), 1, "http://x.example.com/a", h2, "") })
	mustPanic(t, "javascript url", func() { SubmitContribution(cross(cur), 1, "javascript:alert(1)//////", h2, "") })
	mustPanic(t, "bad hash", func() { SubmitContribution(cross(cur), 1, url, "xyz", "") })
	mustPanic(t, "unknown task", func() { SubmitContribution(cross(cur), 99, url, h2, "") })
}

func TestClosedTaskAndEditRules(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	setup(cur)
	UpdateTask(cross(cur), 1, "new desc", "new req") // allowed: no submissions yet
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	SubmitContribution(cross(cur), 1, url, h1, "")
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	mustPanic(t, "edit after submission", func() { UpdateTask(cross(cur), 1, "rewrite", "rules") })
	CloseTask(cross(cur), 1)
	mustPanic(t, "close twice", func() { CloseTask(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("carol")))
	mustPanic(t, "submit to closed task", func() { SubmitContribution(cross(cur), 1, url, h2, "") })
}
