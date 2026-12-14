package realmsafetychecker

import "testing"

func TestRecordAndLatest(cur realm, t *testing.T) {
	id := RecordCheck(cross(cur), "gno.land/r/demo/counter", 88, "SAFE", "no coin handling; one public function")
	if id != 1 {
		t.Fatalf("expected id 1, got %d", id)
	}
	if TotalChecks() != 1 {
		t.Fatalf("expected 1 check, got %d", TotalChecks())
	}
	if len(LatestFor("gno.land/r/demo/counter")) < 20 {
		t.Fatal("latest check too short")
	}
	if LatestFor("gno.land/r/demo/unknown") != "no check pinned for gno.land/r/demo/unknown" {
		t.Fatal("unknown path should report no check")
	}
}
