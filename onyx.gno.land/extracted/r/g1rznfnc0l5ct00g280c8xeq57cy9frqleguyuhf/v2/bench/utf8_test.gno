package bench

import (
	"strings"
	"testing"
)

// TestUTF8Validation checks that malformed UTF-8 cannot enter stored user text
// (one bad job would otherwise break every JSON view) while valid multibyte
// text is accepted.
func TestUTF8Validation(cur realm, t *testing.T) {
	benchAddr := cur.Address()
	resetState()
	testing.SetHeight(10)

	client := testAddr("client")
	arbiter := testAddr("arbiter")
	invalid := "\xff\xfe"
	testing.IssueCoins(benchAddr, ugnot(10000000))

	testing.SetOriginSend(ugnot(10000000))
	testing.SetRealm(testing.NewUserRealm(client))
	expectPanic(t, "invalid utf8 title", func() {
		PostJob(cross(cur), invalid, hashDesc, "development", "go", 10000000, 10, 100, 5, arbiter)
	})
	expectPanic(t, "invalid utf8 skills", func() {
		PostJob(cross(cur), "Valid", hashDesc, "development", invalid, 10000000, 10, 100, 5, arbiter)
	})
	expectPanic(t, "truncated utf8 sequence", func() {
		PostJob(cross(cur), "Caf\xc3", hashDesc, "development", "go", 10000000, 10, 100, 5, arbiter)
	})

	jobID := PostJob(cross(cur), "Café ☕", hashDesc, "design", "gno, diseño", 10000000, 10, 100, 5, arbiter)
	if jobs[jobID].Title != "Café ☕" {
		t.Fatalf("multibyte title %q", jobs[jobID].Title)
	}
	if !strings.Contains(JobJSON(jobID), "Café ☕") {
		t.Fatalf("JobJSON lost the multibyte title: %s", JobJSON(jobID))
	}

	testing.SetRealm(testing.NewUserRealm(client))
	expectPanic(t, "invalid utf8 profile name", func() {
		SetProfile(cross(cur), invalid, "", "", 0, true)
	})
	expectPanic(t, "invalid utf8 profile bio", func() {
		SetProfile(cross(cur), "Ada", invalid, "", 0, true)
	})
	expectPanic(t, "invalid utf8 profile skills", func() {
		SetProfile(cross(cur), "Ada", "", invalid, 0, true)
	})

	SetProfile(cross(cur), "Ada ☕", "Realm engineer, ñ", "gno", 0, true)
	profile := ProfileOfJSON(client)
	if !strings.Contains(profile, "Ada ☕") || !strings.Contains(profile, "ñ") {
		t.Fatalf("ProfileOfJSON lost multibyte text: %s", profile)
	}
	if userProfiles[client] == nil {
		t.Fatal("valid profile was not stored")
	}
}
