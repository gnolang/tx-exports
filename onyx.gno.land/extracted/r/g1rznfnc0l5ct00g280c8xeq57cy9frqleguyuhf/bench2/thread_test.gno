package bench

import (
	"strconv"
	"strings"
	"testing"
)

// threadHead returns a unique 64-char lowercase hex string for n.
func threadHead(n int) string {
	s := strconv.Itoa(n)
	return strings.Repeat("0", 64-len(s)) + s
}

func TestThreadAnchorAuthorization(cur realm, t *testing.T) {
	benchAddr := cur.Address()
	resetState()
	testing.SetHeight(10)

	client := testAddr("client")
	fa := testAddr("freelancer-a")
	arbiter := testAddr("arbiter")
	stranger := testAddr("stranger")
	testing.IssueCoins(benchAddr, ugnot(25000000))

	testing.SetOriginSend(ugnot(20000000))
	testing.SetRealm(testing.NewUserRealm(client))
	jobID := PostJob(cross(cur), "Build X", hashDesc, "development", "go", 20000000, 10, 100, 5, arbiter)

	head1 := threadHead(1)
	head2 := threadHead(2)

	// A stranger cannot anchor.
	testing.SetRealm(testing.NewUserRealm(stranger))
	expectPanic(t, "stranger anchor", func() {
		AnchorThread(cross(cur), jobID, head1)
	})

	// A bidder has no thread rights before being accepted.
	testing.SetOriginSend(ugnot(1800000))
	testing.SetRealm(testing.NewUserRealm(fa))
	bidA := SubmitBid(cross(cur), jobID, 18000000, hashPlanA)
	expectPanic(t, "bidder anchor before accept", func() {
		AnchorThread(cross(cur), jobID, head1)
	})

	// Head validation.
	testing.SetRealm(testing.NewUserRealm(client))
	expectPanic(t, "short head", func() {
		AnchorThread(cross(cur), jobID, "abc")
	})
	expectPanic(t, "uppercase head", func() {
		AnchorThread(cross(cur), jobID, strings.Repeat("A", 64))
	})
	expectPanic(t, "missing job", func() {
		AnchorThread(cross(cur), 999, head1)
	})

	// The client anchors the first head.
	testing.SetHeight(12)
	AnchorThread(cross(cur), jobID, head1)
	if got := len(threadAnchors[jobID]); got != 1 {
		t.Fatalf("anchors %d != 1", got)
	}
	if a := threadAnchors[jobID][0]; a.By != client || a.Height != 12 || a.Head != head1 {
		t.Fatalf("unexpected anchor %s by %s at %d", a.Head, a.By, a.Height)
	}

	// The same head cannot be anchored twice.
	expectPanic(t, "repeated head", func() {
		AnchorThread(cross(cur), jobID, head1)
	})

	// After acceptance the freelancer also has thread rights.
	testing.SetHeight(20)
	AcceptBid(cross(cur), jobID, bidA)
	testing.SetRealm(testing.NewUserRealm(fa))
	AnchorThread(cross(cur), jobID, head2)

	// The arbiter is a party to the thread at every state.
	testing.SetRealm(testing.NewUserRealm(arbiter))
	AnchorThread(cross(cur), jobID, threadHead(3))

	if got := len(threadAnchors[jobID]); got != 3 {
		t.Fatalf("anchors %d != 3", got)
	}
}

func TestThreadAnchorCap(cur realm, t *testing.T) {
	benchAddr := cur.Address()
	resetState()
	testing.SetHeight(10)

	client := testAddr("client")
	arbiter := testAddr("arbiter")
	testing.IssueCoins(benchAddr, ugnot(25000000))

	testing.SetOriginSend(ugnot(20000000))
	testing.SetRealm(testing.NewUserRealm(client))
	jobID := PostJob(cross(cur), "Build X", hashDesc, "development", "go", 20000000, 10, 100, 5, arbiter)

	for i := 0; i < MaxThreadAnchors; i++ {
		AnchorThread(cross(cur), jobID, threadHead(100+i))
	}
	if got := len(threadAnchors[jobID]); got != MaxThreadAnchors {
		t.Fatalf("anchors %d != %d", got, MaxThreadAnchors)
	}
	expectPanic(t, "anchor over cap", func() {
		AnchorThread(cross(cur), jobID, threadHead(999))
	})
}

func TestThreadJSONAndRender(cur realm, t *testing.T) {
	benchAddr := cur.Address()
	resetState()
	testing.SetHeight(10)

	client := testAddr("client")
	arbiter := testAddr("arbiter")
	testing.IssueCoins(benchAddr, ugnot(25000000))

	testing.SetOriginSend(ugnot(20000000))
	testing.SetRealm(testing.NewUserRealm(client))
	jobID := PostJob(cross(cur), "Build X", hashDesc, "development", "go", 20000000, 10, 100, 5, arbiter)

	if out := ThreadJSON(jobID); !strings.Contains(out, "\"total\":0") {
		t.Fatalf("empty thread JSON: %s", out)
	}

	AnchorThread(cross(cur), jobID, threadHead(1))
	testing.SetHeight(11)
	AnchorThread(cross(cur), jobID, threadHead(2))

	out := ThreadJSON(jobID)
	if !strings.Contains(out, "\"total\":2") {
		t.Fatalf("thread JSON total: %s", out)
	}
	if !strings.Contains(out, threadHead(1)) || !strings.Contains(out, threadHead(2)) {
		t.Fatalf("thread JSON heads: %s", out)
	}
	if strings.Index(out, threadHead(1)) > strings.Index(out, threadHead(2)) {
		t.Fatalf("anchors not in recording order: %s", out)
	}

	page := renderJob(jobID, 0)
	if !strings.Contains(page, "## Thread") || !strings.Contains(page, threadHead(2)) {
		t.Fatalf("render missing thread: %s", page)
	}
}
