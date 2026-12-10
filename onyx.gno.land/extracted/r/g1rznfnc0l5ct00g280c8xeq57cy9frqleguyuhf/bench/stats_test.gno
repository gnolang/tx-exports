package bench

import (
	"strings"
	"testing"
)

// TestStatsAcrossLifecycle drives one job through each settlement path and
// checks that the lifetime counters and per-address aggregates match the work
// records exactly.
func TestStatsAcrossLifecycle(cur realm, t *testing.T) {
	benchAddr := cur.Address()
	resetState()
	testing.SetHeight(10)

	client := testAddr("client")
	fa := testAddr("freelancer-a")
	arbiter := testAddr("arbiter")
	const budget int64 = 10000000
	const amount int64 = 8000000
	bond := bondFor(amount)
	testing.IssueCoins(benchAddr, ugnot(4*budget+4*bond))

	testing.SetRealm(testing.NewUserRealm(client))
	var posted []int
	for _, title := range []string{"Cancel me", "Approve me", "Abandon me", "Dispute me"} {
		testing.SetOriginSend(ugnot(budget))
		posted = append(posted, PostJob(cross(cur), title, hashDesc, "development", "go", budget, 10, 100, 5, arbiter))
	}
	jobCancel, jobApprove, jobAbandon, jobDispute := posted[0], posted[1], posted[2], posted[3]

	testing.SetRealm(testing.NewUserRealm(fa))
	var placed []int
	for _, jobID := range posted {
		testing.SetOriginSend(ugnot(bond))
		placed = append(placed, SubmitBid(cross(cur), jobID, amount, hashPlanA))
	}
	bidApprove, bidAbandon, bidDispute := placed[1], placed[2], placed[3]

	testing.SetRealm(testing.NewUserRealm(client))
	AcceptBid(cross(cur), jobApprove, bidApprove)
	AcceptBid(cross(cur), jobAbandon, bidAbandon)
	AcceptBid(cross(cur), jobDispute, bidDispute)

	testing.SetHeight(12)
	testing.SetRealm(testing.NewUserRealm(client))
	CancelJob(cross(cur), jobCancel)

	testing.SetRealm(testing.NewUserRealm(fa))
	SubmitWork(cross(cur), jobApprove, hashWork)
	testing.SetRealm(testing.NewUserRealm(client))
	ApproveWork(cross(cur), jobApprove)

	testing.SetHeight(13)
	testing.SetRealm(testing.NewUserRealm(fa))
	SubmitWork(cross(cur), jobDispute, hashWork)
	testing.SetRealm(testing.NewUserRealm(client))
	RejectWork(cross(cur), jobDispute, hashReason)
	testing.SetHeight(14)
	testing.SetRealm(testing.NewUserRealm(arbiter))
	ResolveDispute(cross(cur), jobDispute, 6000, false)

	testing.SetHeight(111)
	testing.SetRealm(testing.NewUserRealm(client))
	ClaimAbandonment(cross(cur), jobAbandon)

	if got := stats.JobsPosted; got != 4 {
		t.Fatalf("jobsPosted %d != 4", got)
	}
	if got := stats.JobsCancelled; got != 1 {
		t.Fatalf("jobsCancelled %d != 1", got)
	}
	if got := stats.JobsDisputed; got != 1 {
		t.Fatalf("jobsDisputed %d != 1", got)
	}
	if got := stats.JobsAbandoned; got != 1 {
		t.Fatalf("jobsAbandoned %d != 1", got)
	}
	if got := stats.JobsCompleted; got != 2 {
		t.Fatalf("jobsCompleted %d != 2", got)
	}
	// 8 GNOT approved plus the freelancer's 40 percent of the disputed escrow.
	if got := stats.TotalPaid; got != amount+4000000 {
		t.Fatalf("totalPaid %d != %d", got, amount+4000000)
	}
	if got := stats.TotalBondForfeited; got != bond {
		t.Fatalf("totalBondForfeited %d != %d", got, bond)
	}
	// Four posted, one cancelled and three accepted means no job is open.
	if got := stats.OpenJobs; got != 0 {
		t.Fatalf("openJobs %d != 0", got)
	}

	freelancer := profiles[fa]
	if freelancer == nil {
		t.Fatal("freelancer aggregate missing")
	}
	if freelancer.FreelancerJobs != 2 || freelancer.FreelancerEarned != amount+4000000 {
		t.Fatalf("freelancer aggregate %#v", freelancer)
	}
	if freelancer.Disputes != 1 {
		t.Fatalf("freelancer disputes %d != 1", freelancer.Disputes)
	}
	clientAgg := profiles[client]
	if clientAgg == nil {
		t.Fatal("client aggregate missing")
	}
	if clientAgg.ClientJobs != 4 || clientAgg.ClientPaid != amount+4000000 {
		t.Fatalf("client aggregate %#v", clientAgg)
	}
	if clientAgg.Disputes != 1 {
		t.Fatalf("client disputes %d != 1", clientAgg.Disputes)
	}

	// The aggregates must agree with the records they summarize.
	var recordTotal int64
	for _, rec := range workRecords {
		recordTotal += rec.Amount
	}
	if recordTotal != stats.TotalPaid {
		t.Fatalf("record sum %d != totalPaid %d", recordTotal, stats.TotalPaid)
	}
	if len(workIDsByAddress[fa]) != 3 || len(workIDsByAddress[client]) != 3 {
		t.Fatalf(
			"work index sizes %d/%d != 3/3",
			len(workIDsByAddress[fa]),
			len(workIDsByAddress[client]),
		)
	}

	statsJSON := StatsJSON()
	for _, want := range []string{
		"\"jobsPosted\":4",
		"\"jobsCompleted\":2",
		"\"jobsDisputed\":1",
		"\"jobsAbandoned\":1",
		"\"jobsCancelled\":1",
		"\"openJobs\":0",
		"\"totalPaid\":12000000",
	} {
		if !strings.Contains(statsJSON, want) {
			t.Fatalf("StatsJSON missing %s: %s", want, statsJSON)
		}
	}

	profileJSON := ProfileJSON(fa, 0, 10)
	for _, want := range []string{
		"\"freelancerJobs\":2",
		"\"freelancerEarned\":12000000",
		"\"disputes\":1",
		"\"total\":3",
	} {
		if !strings.Contains(profileJSON, want) {
			t.Fatalf("ProfileJSON missing %s: %s", want, profileJSON)
		}
	}

	reputation := ReputationJSON(fa)
	for _, want := range []string{
		"\"jobs\":2",
		"\"earned\":12000000",
		"\"disputes\":1",
	} {
		if !strings.Contains(reputation, want) {
			t.Fatalf("ReputationJSON missing %s: %s", want, reputation)
		}
	}
	if got := ReputationJSON(testAddr("nobody")); !strings.Contains(got, "\"jobs\":0") {
		t.Fatalf("empty ReputationJSON: %s", got)
	}

	// An address with no activity still renders bounded zero counters.
	empty := ProfileJSON(testAddr("nobody"), 0, 10)
	if !strings.Contains(empty, "\"total\":0") ||
		!strings.Contains(empty, "\"freelancerEarned\":0") {
		t.Fatalf("empty profile: %s", empty)
	}

	assertAccounting(t, cur, benchAddr)
}
