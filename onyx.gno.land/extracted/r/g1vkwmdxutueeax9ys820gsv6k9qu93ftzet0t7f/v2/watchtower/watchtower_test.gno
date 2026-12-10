package watchtower

import (
	"strings"
	"testing"
	"time"
)

// Realm tests follow the v1.8 style: crossing functions are exercised by
// forwarding the test's own realm value with cross(cur); the caller seen
// by the realm is cur.Previous().Address(), consistent within a test.
//
// Fase 1 coverage: every public function of the realm —
// RegisterService, Heartbeat, ReportIncident, ResolveIncident,
// SetMaintenance, GetStatus, Render — plus the automatic status
// derivation (operational/degraded/down) and the maintenance override.
//
// Known harness limits (v1.8): the test VM cannot recover() from realm
// panics and cannot spoof a second caller, so panic paths (duplicate
// registration, unknown service, non-owner calls) cannot be asserted
// here; ownership is exercised on the happy path through mustOwn.

func resetState() {
	services = nil
	order = nil
}

func TestRegisterAndHeartbeat(cur realm, t *testing.T) {
	resetState()

	RegisterService(cross(cur), "demo", "gno.land/r/demo", 300)
	if got := GetStatus("demo"); got != "unknown" {
		t.Fatalf("fresh service should be unknown, got %s", got)
	}
	Heartbeat(cross(cur), "demo")
	if got := GetStatus("demo"); got != "operational" {
		t.Fatalf("after heartbeat should be operational, got %s", got)
	}
}

func TestRegisterDefaults(cur realm, t *testing.T) {
	resetState()

	// intervalSec <= 0 falls back to the 300s default.
	RegisterService(cross(cur), "demo", "gno.land/r/demo", 0)
	s := services["demo"]
	if s == nil {
		t.Fatalf("service not stored")
	}
	if s.IntervalSec != 300 {
		t.Fatalf("default interval should be 300, got %d", s.IntervalSec)
	}
	if s.Name != "demo" || s.RealmPath != "gno.land/r/demo" {
		t.Fatalf("stored fields mismatch: %+v", s)
	}
	if len(order) != 1 || order[0] != "demo" {
		t.Fatalf("registration order not tracked: %v", order)
	}
}

func TestStatusFromHeartbeatAge(cur realm, t *testing.T) {
	resetState()

	// Wide margins around the thresholds (interval 1000s) so the test
	// is not sensitive to the few seconds the VM needs to run.
	RegisterService(cross(cur), "demo", "gno.land/r/demo", 1000)
	s := services["demo"]
	now := time.Now().Unix()

	s.LastBeatUnix = now - 500 // age < interval
	if got := GetStatus("demo"); got != "operational" {
		t.Fatalf("fresh heartbeat should be operational, got %s", got)
	}
	s.LastBeatUnix = now - 2000 // interval < age <= 3*interval
	if got := GetStatus("demo"); got != "degraded" {
		t.Fatalf("stale heartbeat should be degraded, got %s", got)
	}
	s.LastBeatUnix = now - 4000 // age > 3*interval
	if got := GetStatus("demo"); got != "down" {
		t.Fatalf("silent service should be down, got %s", got)
	}
}

func TestMaintenanceOverride(cur realm, t *testing.T) {
	resetState()

	RegisterService(cross(cur), "demo", "gno.land/r/demo", 300)
	Heartbeat(cross(cur), "demo")
	if got := GetStatus("demo"); got != "operational" {
		t.Fatalf("precondition: expected operational, got %s", got)
	}

	SetMaintenance(cross(cur), "demo", "maintenance")
	if got := GetStatus("demo"); got != "maintenance" {
		t.Fatalf("manual maintenance should win, got %s", got)
	}

	SetMaintenance(cross(cur), "demo", "down")
	if got := GetStatus("demo"); got != "down" {
		t.Fatalf("manual down should win, got %s", got)
	}

	// Clearing the override returns to heartbeat-derived status.
	SetMaintenance(cross(cur), "demo", "")
	if got := GetStatus("demo"); got != "operational" {
		t.Fatalf("cleared override should restore operational, got %s", got)
	}

	// The override also wins over a heartbeat that has gone silent.
	services["demo"].LastBeatUnix = time.Now().Unix() - 100000
	SetMaintenance(cross(cur), "demo", "maintenance")
	if got := GetStatus("demo"); got != "maintenance" {
		t.Fatalf("maintenance should win over stale heartbeat, got %s", got)
	}
}

func TestGetStatusUnknownService(cur realm, t *testing.T) {
	resetState()

	if got := GetStatus("ghost"); got != "unknown" {
		t.Fatalf("unregistered service should be unknown, got %s", got)
	}
}

func TestIncidentLifecycle(cur realm, t *testing.T) {
	resetState()

	RegisterService(cross(cur), "demo", "gno.land/r/demo", 300)
	ReportIncident(cross(cur), "demo", "RPC slow", "p95 latency spiking")
	s := services["demo"]
	if len(s.Incidents) != 1 || s.Incidents[0].ClosedAt != 0 {
		t.Fatalf("expected 1 open incident")
	}
	ResolveIncident(cross(cur), "demo", s.Incidents[0].ID)
	if s.Incidents[0].ClosedAt == 0 {
		t.Fatalf("incident should be closed")
	}
}

func TestIncidentIDsIncrement(cur realm, t *testing.T) {
	resetState()

	RegisterService(cross(cur), "demo", "gno.land/r/demo", 300)
	ReportIncident(cross(cur), "demo", "First", "one")
	ReportIncident(cross(cur), "demo", "Second", "two")
	s := services["demo"]
	if len(s.Incidents) != 2 {
		t.Fatalf("expected 2 incidents, got %d", len(s.Incidents))
	}
	if s.Incidents[0].ID != 1 || s.Incidents[1].ID != 2 {
		t.Fatalf("incident IDs should increment from 1, got %d and %d",
			s.Incidents[0].ID, s.Incidents[1].ID)
	}
	// Resolving the first leaves the second open.
	ResolveIncident(cross(cur), "demo", 1)
	if s.Incidents[0].ClosedAt == 0 || s.Incidents[1].ClosedAt != 0 {
		t.Fatalf("resolve should close only the targeted incident")
	}
}

func TestRenderBoard(cur realm, t *testing.T) {
	resetState()

	out := Render("")
	if out == "" {
		t.Fatalf("empty board should still render")
	}
	if !strings.Contains(out, "No services registered yet") {
		t.Fatalf("empty board should say so, got: %s", out)
	}
	RegisterService(cross(cur), "demo", "gno.land/r/demo", 300)
	if got := Render("/demo"); got == "" {
		t.Fatalf("service page should render")
	}
}

func TestRenderContent(cur realm, t *testing.T) {
	resetState()

	RegisterService(cross(cur), "demo", "gno.land/r/demo", 300)
	Heartbeat(cross(cur), "demo")
	ReportIncident(cross(cur), "demo", "RPC slow", "p95 latency spiking")

	board := Render("")
	if !strings.Contains(board, "demo") || !strings.Contains(board, "[OK]") {
		t.Fatalf("board should list demo as [OK], got: %s", board)
	}
	// Fase 3 board: summary line + markdown table with an incidents column.
	if !strings.Contains(board, "1 of 1 services operational") {
		t.Fatalf("board should summarise up-count, got: %s", board)
	}
	if !strings.Contains(board, "| Service | Status | Last heartbeat | Open incidents |") {
		t.Fatalf("board should render a status table, got: %s", board)
	}
	if !strings.Contains(board, "| demo | [OK] operational |") {
		t.Fatalf("board table should carry demo's row, got: %s", board)
	}

	page := Render("/demo")
	if !strings.Contains(page, "RPC slow") {
		t.Fatalf("service page should list the incident, got: %s", page)
	}
	if !strings.Contains(page, "Open incidents: 1") {
		t.Fatalf("service page should count 1 open incident, got: %s", page)
	}
	if !strings.Contains(page, "still open") {
		t.Fatalf("service page should mark the incident open, got: %s", page)
	}

	unknown := Render("/ghost")
	if !strings.Contains(unknown, "Unknown service: ghost") {
		t.Fatalf("unknown slug should be reported, got: %s", unknown)
	}
}
