package ledger

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/testutils/v0"
)

var (
	alice    = testutils.TestAddress("alice")
	bob      = testutils.TestAddress("bob")
	gateway  = testutils.TestAddress("gateway")
	stranger = testutils.TestAddress("stranger")
)

const validSHA256 = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

func resetState() {
	nextDeviceID = seqid.ID(0)
	activitySeq = seqid.ID(0)
	devicesByID = avl.NewTree()
	ownerDevices = avl.NewTree()
	ownerCounts = avl.NewTree()
	recentActivity = avl.NewTree()
	totalReadings = 0
	totalAnomalies = 0
}

// Note: testing.SetRealm mutates the caller frame's realm context, so after
// testing.SkipHeights(...) each test calls testing.SetRealm directly.

func expectPanicContains(t *testing.T, substr string, fn func()) {
	t.Helper()
	rec := revive(fn)
	if rec == nil {
		t.Fatalf("expected panic containing %q, but did not panic", substr)
	}
	msg := ""
	switch v := rec.(type) {
	case string:
		msg = v
	case error:
		msg = v.Error()
	default:
		msg = "non-string panic"
	}
	if !strings.Contains(msg, substr) {
		t.Fatalf("panic %q does not contain %q", msg, substr)
	}
}

func TestRegisterDeviceUniqueIDsAndCap(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))

	seen := map[string]bool{}
	for i := 0; i < MaxDevicesPerOwner; i++ {
		id := RegisterDevice(cross(cur), "Sensor", "°C", "Lab", 15000, 30000)
		if !strings.HasPrefix(id, "dev-") {
			t.Fatalf("unexpected device id format: %q", id)
		}
		if seen[id] {
			t.Fatalf("duplicate device id generated: %q", id)
		}
		seen[id] = true
	}

	if DeviceCount() != MaxDevicesPerOwner {
		t.Fatalf("DeviceCount() = %d, want %d", DeviceCount(), MaxDevicesPerOwner)
	}
	if OwnerDeviceCount(alice) != MaxDevicesPerOwner {
		t.Fatalf("OwnerDeviceCount(alice) = %d, want %d", OwnerDeviceCount(alice), MaxDevicesPerOwner)
	}
	if ids := OwnerDeviceIDs(alice); len(ids) != MaxDevicesPerOwner {
		t.Fatalf("len(OwnerDeviceIDs(alice)) = %d, want %d", len(ids), MaxDevicesPerOwner)
	}

	// 21st device for alice must fail.
	expectPanicContains(t, "device limit reached", func() {
		RegisterDevice(cross(cur), "Overflow", "°C", "Lab", 0, 1000)
	})

	// Bob still has his own independent quota.
	testing.SetRealm(testing.NewUserRealm(bob))
	bobID := RegisterDevice(cross(cur), "Bob Sensor", "%RH", "Greenhouse", 30000, 70000)
	if !DeviceExists(bobID) {
		t.Fatalf("DeviceExists(%q) = false", bobID)
	}
	if OwnerDeviceCount(bob) != 1 {
		t.Fatalf("OwnerDeviceCount(bob) = %d, want 1", OwnerDeviceCount(bob))
	}
}

func TestInputValidation(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))

	expectPanicContains(t, "name is required", func() {
		RegisterDevice(cross(cur), "   ", "°C", "Lab", 0, 100)
	})
	expectPanicContains(t, "name exceeds maximum length", func() {
		RegisterDevice(cross(cur), strings.Repeat("a", MaxNameLen+1), "°C", "Lab", 0, 100)
	})
	expectPanicContains(t, "forbidden control characters", func() {
		RegisterDevice(cross(cur), "Bad\nName", "°C", "Lab", 0, 100)
	})
	expectPanicContains(t, "unit is required", func() {
		RegisterDevice(cross(cur), "Temp", "", "Lab", 0, 100)
	})
	expectPanicContains(t, "unit exceeds maximum length", func() {
		RegisterDevice(cross(cur), "Temp", strings.Repeat("u", MaxUnitLen+1), "Lab", 0, 100)
	})
	expectPanicContains(t, "location exceeds maximum length", func() {
		RegisterDevice(cross(cur), "Temp", "°C", strings.Repeat("l", MaxLocationLen+1), 0, 100)
	})
	expectPanicContains(t, "minMilli cannot exceed maxMilli", func() {
		RegisterDevice(cross(cur), "Temp", "°C", "Lab", 30000, 10000)
	})

	id := RegisterDevice(cross(cur), "Valid Temp", "°C", "", 10000, 30000)

	expectPanicContains(t, "invalid reporter address", func() {
		SetReporter(cross(cur), id, address("not-a-valid-address"))
	})
	expectPanicContains(t, "minMilli cannot exceed maxMilli", func() {
		SetThresholds(cross(cur), id, 50000, 40000)
	})
	expectPanicContains(t, "payloadHash must be empty or 16..64", func() {
		Submit(cross(cur), id, 20000, "abcd")
	})
	expectPanicContains(t, "hexadecimal", func() {
		Submit(cross(cur), id, 20000, "zzzzzzzzzzzzzzzzzzzz")
	})
	expectPanicContains(t, "device not found", func() {
		Submit(cross(cur), "dev-doesnotexist", 20000, "")
	})
}

func TestAuthorization(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterDevice(cross(cur), "Cold Storage", "°C", "Vault 1", -25000, -15000)

	// Stranger cannot mutate or submit.
	testing.SetRealm(testing.NewUserRealm(stranger))
	expectPanicContains(t, "owner only", func() {
		SetReporter(cross(cur), id, gateway)
	})
	expectPanicContains(t, "owner only", func() {
		SetThresholds(cross(cur), id, -30000, -10000)
	})
	expectPanicContains(t, "owner only", func() {
		RenameDevice(cross(cur), id, "Hijacked")
	})
	expectPanicContains(t, "owner only", func() {
		DeactivateDevice(cross(cur), id)
	})
	expectPanicContains(t, "unauthorized", func() {
		Submit(cross(cur), id, -20000, validSHA256)
	})
	expectPanicContains(t, "unauthorized", func() {
		SubmitBatch(cross(cur), id, "-20000,-19500")
	})

	// Owner assigns gateway reporter.
	testing.SetRealm(testing.NewUserRealm(alice))
	SetReporter(cross(cur), id, gateway)

	// Gateway can submit, but still cannot modify owner-only settings.
	testing.SetRealm(testing.NewUserRealm(gateway))
	Submit(cross(cur), id, -20500, strings.ToUpper(validSHA256))
	expectPanicContains(t, "owner only", func() {
		RenameDevice(cross(cur), id, "Gateway Rename")
	})

	// Owner can also submit directly on the next block.
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), id, -19800, "")

	// Owner revokes reporter; gateway can no longer submit.
	SetReporter(cross(cur), id, "")
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(gateway))
	expectPanicContains(t, "unauthorized", func() {
		Submit(cross(cur), id, -19000, "")
	})

	// Owner renames, updates thresholds, deactivates, and reactivates.
	testing.SetRealm(testing.NewUserRealm(alice))
	RenameDevice(cross(cur), id, "Cryo Vault 1")
	SetThresholds(cross(cur), id, -22000, -18000)
	DeactivateDevice(cross(cur), id)

	expectPanicContains(t, "already deactivated", func() {
		DeactivateDevice(cross(cur), id)
	})
	expectPanicContains(t, "device is deactivated", func() {
		Submit(cross(cur), id, -20000, "")
	})

	ReactivateDevice(cross(cur), id)
	expectPanicContains(t, "already active", func() {
		ReactivateDevice(cross(cur), id)
	})
	Submit(cross(cur), id, -20100, validSHA256)
}

func TestRateLimiting(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterDevice(cross(cur), "Boiler", "°C", "Plant", 60000, 90000)

	// First reading always succeeds.
	Submit(cross(cur), id, 72000, "")

	// Immediate second reading in the same block must panic.
	expectPanicContains(t, "wait at least 1 block", func() {
		Submit(cross(cur), id, 73000, "")
	})

	// Advance height by 1 but time by only 2 seconds (< MinSubmitIntervalSec = 5).
	ctx := testing.GetContext()
	ctx.Height++
	ctx.Time = ctx.Time.Add(2 * time.Second)
	ctx.CurrentRealm = testing.NewUserRealm(alice)
	ctx.OriginCaller = alice
	testing.SetContext(ctx)

	expectPanicContains(t, "minimum interval", func() {
		Submit(cross(cur), id, 73000, "")
	})

	// Advance another 4 seconds (total +6s) and 1 block -> succeeds.
	ctx = testing.GetContext()
	ctx.Height++
	ctx.Time = ctx.Time.Add(4 * time.Second)
	ctx.CurrentRealm = testing.NewUserRealm(alice)
	ctx.OriginCaller = alice
	testing.SetContext(ctx)

	Submit(cross(cur), id, 73500, "")
	if TotalReadings() != 2 {
		t.Fatalf("TotalReadings() = %d, want 2", TotalReadings())
	}
}

func TestThresholdsAndBoundedAnomalyLog(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterDevice(cross(cur), "Server Rack", "°C", "DC-1", 18000, 27000)

	// Normal reading -> OK, 0 anomalies.
	Submit(cross(cur), id, 22500, validSHA256)
	d := getDeviceOrPanic(id)
	if d.status() != StatusOK || d.totalAnomalies != 0 {
		t.Fatalf("status=%s anomalies=%d, want OK, 0", d.status(), d.totalAnomalies)
	}

	// Below min -> ALERT + BELOW_MIN.
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), id, 15000, "")
	if d.status() != StatusAlert || len(d.anomalies) != 1 || d.anomalies[0].Kind != AnomalyBelowMin {
		t.Fatalf("expected BELOW_MIN alert, got status=%s anomalies=%+v", d.status(), d.anomalies)
	}

	// Push 55 ABOVE_MAX readings to verify bounded anomaly log (cap = 50).
	for i := 0; i < 55; i++ {
		testing.SkipHeights(1)
		testing.SetRealm(testing.NewUserRealm(alice))
		Submit(cross(cur), id, 30000+int64(i*100), "")
	}
	if len(d.anomalies) != MaxAnomaliesPerDevice {
		t.Fatalf("len(d.anomalies) = %d, want bounded %d", len(d.anomalies), MaxAnomaliesPerDevice)
	}
	if d.totalAnomalies != 56 || TotalAnomalies() != 56 {
		t.Fatalf("totalAnomalies device=%d global=%d, want 56", d.totalAnomalies, TotalAnomalies())
	}
	if d.anomalies[len(d.anomalies)-1].Kind != AnomalyAboveMax {
		t.Fatalf("latest anomaly kind = %q, want %q", d.anomalies[len(d.anomalies)-1].Kind, AnomalyAboveMax)
	}
}

func TestSubmitBatch(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterDevice(cross(cur), "Freezer", "°C", "Room B", -20000, -10000)

	expectPanicContains(t, "cannot be empty", func() {
		SubmitBatch(cross(cur), id, "   ")
	})
	expectPanicContains(t, "invalid integer", func() {
		SubmitBatch(cross(cur), id, "-15000,notanint")
	})

	tooMany := strings.TrimSuffix(strings.Repeat("-15000,", MaxBatchSize+1), ",")
	expectPanicContains(t, "exceeds max size", func() {
		SubmitBatch(cross(cur), id, tooMany)
	})

	n := SubmitBatch(cross(cur), id, "-15000, -12000, -5000, -25000")
	if n != 4 {
		t.Fatalf("SubmitBatch returned %d, want 4", n)
	}
	if TotalReadings() != 4 || TotalAnomalies() != 2 {
		t.Fatalf("TotalReadings=%d TotalAnomalies=%d, want 4, 2", TotalReadings(), TotalAnomalies())
	}

	// Rate limit still applies to subsequent batch.
	expectPanicContains(t, "wait at least 1 block", func() {
		SubmitBatch(cross(cur), id, "-14000")
	})
}

func TestJSONGetters(cur realm, t *testing.T) {
	resetState()
	if got := LatestJSON("dev-missing"); got != `{"error":"device not found"}` {
		t.Fatalf("LatestJSON(missing) = %q", got)
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterDevice(cross(cur), `Sensor "Alpha"\1`, "°C", "Bay 2", 10000, 30000)

	idleJSON := LatestJSON(id)
	if !strings.Contains(idleJSON, `"status":"IDLE"`) || !strings.Contains(idleJSON, `"latest_milli":null`) {
		t.Fatalf("unexpected idle LatestJSON: %s", idleJSON)
	}
	if !strings.Contains(idleJSON, `Sensor \"Alpha\"\\1`) {
		t.Fatalf("name not properly JSON-escaped: %s", idleJSON)
	}

	Submit(cross(cur), id, 24500, validSHA256)
	okJSON := LatestJSON(id)
	for _, want := range []string{
		`"status":"OK"`,
		`"latest_milli":24500`,
		`"latest_formatted":"24.500 °C"`,
		`"payload_hash":"` + validSHA256 + `"`,
		`"ewma_milli":24500`,
	} {
		if !strings.Contains(okJSON, want) {
			t.Fatalf("LatestJSON missing %q:\n%s", want, okJSON)
		}
	}

	summary := SummaryJSON()
	for _, want := range []string{`"devices":1`, `"active_devices":1`, `"active_alerts":0`, `"total_readings":1`} {
		if !strings.Contains(summary, want) {
			t.Fatalf("SummaryJSON missing %q: %s", want, summary)
		}
	}
}

func TestRenderRoutesAndMarkdownSanitization(cur realm, t *testing.T) {
	resetState()

	// Empty state home page.
	emptyHome := Render("")
	if !strings.Contains(emptyHome, "# DeviceLedger") || !strings.Contains(emptyHome, "No Devices Registered Yet") {
		t.Fatalf("unexpected empty home render:\n%s", emptyHome)
	}

	// Register a normal device and an adversarial Markdown-injection device.
	testing.SetRealm(testing.NewUserRealm(alice))
	id1 := RegisterDevice(cross(cur), "Greenhouse Temp", "°C", "Bay 1", 18000, 26000)
	SetReporter(cross(cur), id1, gateway)

	testing.SetRealm(testing.NewUserRealm(gateway))
	Submit(cross(cur), id1, 21000, validSHA256)
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(gateway))
	Submit(cross(cur), id1, 23500, validSHA256)
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(gateway))
	Submit(cross(cur), id1, 31200, validSHA256) // triggers ABOVE_MAX alert

	testing.SetRealm(testing.NewUserRealm(bob))
	evilName := "[pwn](javascript:alert(1)) | evil"
	id2 := RegisterDevice(cross(cur), evilName, "ppm", "Roof | East", 0, 1000000)
	Submit(cross(cur), id2, 420000, "")

	// Home page checks.
	home := Render("")
	for _, want := range []string{
		"# DeviceLedger",
		"Greenhouse Temp",
		":device/" + id1,
		":owner/" + alice.String(),
		":how",
		"**ALERT**",
		"31.200 °C",
		"Active Threshold Alerts",
	} {
		if !strings.Contains(home, want) {
			t.Errorf("home Render missing %q:\n%s", want, home)
		}
	}
	if strings.Contains(home, "[pwn](javascript:") {
		t.Fatalf("home Render failed to sanitize markdown link injection:\n%s", home)
	}

	// Device detail page checks.
	detail := Render("device/" + id1)
	for _, want := range []string{
		"# Greenhouse Temp",
		"Threshold Breach",
		"Statistics & Trend (Last 48)",
		"Recent Readings (Last 20)",
		"Anomaly Log",
		"ABOVE_MAX",
		alice.String(),
		gateway.String(),
		"0123456789...abcdef",
	} {
		if !strings.Contains(detail, want) {
			t.Errorf("device Render missing %q:\n%s", want, detail)
		}
	}

	// Evil device detail sanitizes heading.
	evilDetail := Render("device/" + id2)
	if strings.Contains(evilDetail, "[pwn](javascript:") {
		t.Fatalf("device Render failed to sanitize heading injection:\n%s", evilDetail)
	}
	if want := sanitize.InlineText(evilName); !strings.Contains(evilDetail, want) {
		t.Errorf("device Render missing sanitized name %q:\n%s", want, evilDetail)
	}

	// Owner page checks.
	ownerPage := Render("owner/" + alice.String())
	for _, want := range []string{
		"# Owner Portfolio",
		alice.String(),
		"1 / 20",
		"Greenhouse Temp",
		":device/" + id1,
	} {
		if !strings.Contains(ownerPage, want) {
			t.Errorf("owner Render missing %q:\n%s", want, ownerPage)
		}
	}

	// Invalid owner address page.
	badOwner := Render("owner/notvalid")
	if !strings.Contains(badOwner, "Invalid Owner Address") {
		t.Errorf("invalid owner Render unexpected:\n%s", badOwner)
	}

	// How-to page.
	howPage := Render("how")
	for _, want := range []string{
		"# How to Connect a Device",
		"RegisterDevice",
		"SetReporter",
		"esp32_deviceledger.ino",
		"gateway/gateway.py",
		"LatestJSON",
	} {
		if !strings.Contains(howPage, want) {
			t.Errorf("how Render missing %q:\n%s", want, howPage)
		}
	}

	// Unknown device & unknown route 404.
	if out := Render("device/dev-nope"); !strings.Contains(out, "Device Not Found") {
		t.Errorf("missing device Render unexpected:\n%s", out)
	}
	if out := Render("unknown/path`tick`"); !strings.Contains(out, "Page Not Found") {
		t.Errorf("404 Render unexpected:\n%s", out)
	}
}
