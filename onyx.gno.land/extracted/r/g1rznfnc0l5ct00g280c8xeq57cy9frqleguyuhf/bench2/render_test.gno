package bench

import (
	"strconv"
	"strings"
	"testing"
)

func TestRenderBoardAndJob(cur realm, t *testing.T) {
	f := newAssigned(cur, t, 20000000, 18000000, 100, 5)

	// Rendering must escape user-controlled markdown characters.
	jobs[f.jobID].Title = "Build [X] *now*"

	board := Render("/jobs")
	if !strings.Contains(board, "# Bench") {
		t.Fatalf("board heading: %s", board)
	}
	if !strings.Contains(board, "/r/g1rznfnc0l5ct00g280c8xeq57cy9frqleguyuhf/bench:/job/1") {
		t.Fatalf("board job link must use the gnoweb colon form: %s", board)
	}
	if !strings.Contains(board, "Build \\[X\\] \\*now\\*") {
		t.Fatalf("board title escaping: %s", board)
	}
	if !strings.Contains(board, "assigned") {
		t.Fatalf("board state: %s", board)
	}
	if page := Render("/"); strings.Contains(page, "Build \\[X\\]") {
		t.Fatalf("root board must show open jobs only: %s", page)
	}

	detail := Render("/job/1")
	if !strings.Contains(detail, "20 GNOT") || !strings.Contains(detail, "18 GNOT") {
		t.Fatalf("detail amounts: %s", detail)
	}
	if !strings.Contains(detail, "Bid #1") || !strings.Contains(detail, "Freelancer") {
		t.Fatalf("detail bids: %s", detail)
	}
	if !strings.Contains(detail, "Submit work") {
		t.Fatalf("detail assigned actions: %s", detail)
	}
	if !strings.Contains(detail, "$help&func=SubmitWork") {
		t.Fatalf("detail action help link: %s", detail)
	}
	if strings.Contains(detail, "Accept this bid") {
		t.Fatalf("assigned job must not offer accept: %s", detail)
	}

	if page := Render("/job/999"); !strings.Contains(page, "Job not found") {
		t.Fatalf("missing job page: %s", page)
	}
	if page := Render("/wat"); !strings.Contains(page, "Page not found") {
		t.Fatalf("missing route page: %s", page)
	}
	if page := Render("/job/1/bids/99"); !strings.Contains(page, "No bids on this page") {
		t.Fatalf("bid offset page: %s", page)
	}
}

func TestRenderActionsByState(cur realm, t *testing.T) {
	// Open.
	benchAddr := cur.Address()
	resetState()
	client := testAddr("client")
	arbiter := testAddr("arbiter")
	testing.SetHeight(10)
	testing.IssueCoins(benchAddr, ugnot(10000000))
	testing.SetOriginSend(ugnot(10000000))
	testing.SetRealm(testing.NewUserRealm(client))
	openID := PostJob(cross(cur), "Open job", hashDesc, "development", "go", 10000000, 10, 100, 5, arbiter)
	openPage := Render("/job/" + strconv.Itoa(openID))
	if !strings.Contains(openPage, "Submit a bid") || !strings.Contains(openPage, "Cancel this job") {
		t.Fatalf("open actions: %s", openPage)
	}

	// Restore the realm context before building the next fixtures; SetRealm
	// above changed the test frame's cur to the client.
	testing.SetRealm(testing.NewCodeRealm(realmPkgPath))

	// Submitted.
	f2 := newAssigned(cur, t, 20000000, 18000000, 100, 5)
	testing.SetHeight(20)
	f2.submitWork(cur, t)
	submittedPage := Render("/job/" + strconv.Itoa(f2.jobID))
	if !strings.Contains(submittedPage, "Approve work") ||
		!strings.Contains(submittedPage, "Reject work") ||
		!strings.Contains(submittedPage, "Claim review timeout") {
		t.Fatalf("submitted actions: %s", submittedPage)
	}

	// Disputed.
	f3 := newAssigned(cur, t, 20000000, 18000000, 100, 5)
	testing.SetHeight(20)
	f3.submitWork(cur, t)
	testing.SetRealm(testing.NewUserRealm(f3.client))
	RejectWork(cross(cur), f3.jobID, hashReason)
	disputedPage := Render("/job/" + strconv.Itoa(f3.jobID))
	if !strings.Contains(disputedPage, "Resolve as arbiter") ||
		!strings.Contains(disputedPage, "Resolve the timeout") {
		t.Fatalf("disputed actions: %s", disputedPage)
	}

	// Completed.
	f4 := newAssigned(cur, t, 20000000, 18000000, 100, 5)
	testing.SetHeight(20)
	f4.submitWork(cur, t)
	testing.SetRealm(testing.NewUserRealm(f4.client))
	ApproveWork(cross(cur), f4.jobID)
	completedPage := Render("/job/" + strconv.Itoa(f4.jobID))
	if !strings.Contains(completedPage, "This job is settled") {
		t.Fatalf("completed actions: %s", completedPage)
	}
}

func TestRenderProfile(cur realm, t *testing.T) {
	f := newAssigned(cur, t, 20000000, 18000000, 100, 5)

	testing.SetHeight(20)
	f.submitWork(cur, t)
	testing.SetHeight(21)
	testing.SetRealm(testing.NewUserRealm(f.client))
	ApproveWork(cross(cur), f.jobID)

	freelancerPage := Render("/u/" + f.fa.String())
	if !strings.Contains(freelancerPage, "Settled jobs: 1") {
		t.Fatalf("profile count: %s", freelancerPage)
	}
	if !strings.Contains(freelancerPage, "Received as freelancer: 18 GNOT") {
		t.Fatalf("profile earned: %s", freelancerPage)
	}
	if !strings.Contains(freelancerPage, "Role: `freelancer`") ||
		!strings.Contains(freelancerPage, "Outcome: `completed`") ||
		!strings.Contains(freelancerPage, "Job #1") {
		t.Fatalf("profile record: %s", freelancerPage)
	}

	clientPage := Render("/u/" + f.client.String())
	if !strings.Contains(clientPage, "Paid to freelancers as client: 18 GNOT") ||
		!strings.Contains(clientPage, "Role: `client`") {
		t.Fatalf("client profile: %s", clientPage)
	}

	if page := Render("/u/not-an-address"); !strings.Contains(page, "Profile not found") {
		t.Fatalf("invalid profile address: %s", page)
	}
	if page := Render("/u/" + f.fa.String() + "/99"); !strings.Contains(page, "No work records on this page") {
		t.Fatalf("profile offset: %s", page)
	}
}

func TestRenderHelpers(cur realm, t *testing.T) {
	_ = cur
	cases := []struct {
		amount int64
		want   string
	}{
		{0, "0 GNOT"},
		{1, "0.000001 GNOT"},
		{1000000, "1 GNOT"},
		{1800000, "1.8 GNOT"},
		{1234567, "1.234567 GNOT"},
		{1000000000000000, "1000000000 GNOT"},
	}
	for _, c := range cases {
		if got := formatGnot(c.amount); got != c.want {
			t.Fatalf("formatGnot(%d) = %q, want %q", c.amount, got, c.want)
		}
	}

	if got := mdEscape("a*b_c[d]"); got != "a\\*b\\_c\\[d\\]" {
		t.Fatalf("mdEscape: %q", got)
	}
	if got := mdEscape("<b>\n"); got != "&lt;b&gt; " {
		t.Fatalf("mdEscape html/newline: %q", got)
	}

	if got := parseUint("12"); got != 12 {
		t.Fatalf("parseUint valid: %d", got)
	}
	if got := parseUint("x"); got != 0 {
		t.Fatalf("parseUint invalid: %d", got)
	}
	if got := parseUint("9999999999"); got != 0 {
		t.Fatalf("parseUint overflow: %d", got)
	}
}
