package medrelay

import (
	"crypto/bech32"
	"strings"
	"testing"
	"time"
)

func testAddress(name string) address {
	addr := []byte("____________________")
	copy(addr[:], name)
	converted, err := bech32.ConvertBits(addr, 8, 5, true)
	if err != nil {
		panic(err)
	}
	encoded, err := bech32.Encode("g", converted)
	if err != nil {
		panic(err)
	}
	return address(encoded)
}

// todayUTC is the current UTC calendar date at midnight.
func todayUTC() time.Time {
	year, month, day := time.Now().UTC().Date()
	return time.Date(year, month, day, 0, 0, 0, 0, time.UTC)
}

// day returns the UTC calendar date offset days from today.
func day(offset int) time.Time {
	return todayUTC().Add(time.Duration(offset) * 24 * time.Hour)
}

// dateStr returns the YYYY-MM-DD form of the UTC calendar date offset days from
// today, the representation RegisterBatch accepts.
func dateStr(offset int) string {
	return day(offset).Format(calendarDateLayout)
}

func resetState(reg address) {
	regulator = reg
	organizations = make(map[string]Organization)
	walletToID = make(map[address]string)
	organizationIDs = make([]string, 0)
	products = make(map[string]Product)
	productIDByCode = make(map[string]string)
	productsByManufacturer = make(map[string][]string)
	batches = make(map[string]Batch)
	batchesByProduct = make(map[string][]string)
	batchLotKeys = make(map[string]bool)
	inventory = make(map[string]map[string]InventoryPosition)
	inventoryOrder = make(map[string][]string)
	transfers = make(map[string]Transfer)
	transfersBySender = make(map[string][]string)
	transfersByRecipient = make(map[string][]string)
	recalls = make(map[string]Recall)
	recallsByBatch = make(map[string][]string)
	activeRecallByBatch = make(map[string]string)
	recallAcks = make(map[string][]RecallAcknowledgement)
	recallResponses = make(map[string][]RecallResponse)
	auditLog = make([]AuditRecord, 0)
}

func actAs(cur realm, caller address, fn func(cur realm)) {
	testing.SetRealm(testing.NewUserRealm(caller))
	func(cur realm) { fn(cur) }(cross(cur))
}

func register(cur realm, caller address, id, name string, orgType OrganizationType, wallet address) {
	actAs(cur, caller, func(cur realm) {
		RegisterOrganization(cur, id, name, orgType, wallet)
	})
}

func approve(cur realm, caller address, id string) {
	actAs(cur, caller, func(cur realm) { ApproveOrganization(cur, id) })
}

func suspend(cur realm, caller address, id string) {
	actAs(cur, caller, func(cur realm) { SuspendOrganization(cur, id) })
}

func reactivate(cur realm, caller address, id string) {
	actAs(cur, caller, func(cur realm) { ReactivateOrganization(cur, id) })
}

func expectAbort(t *testing.T, want string, fn func()) {
	t.Helper()
	got := revive(fn)
	if got == nil {
		t.Errorf("expected abort %q, none occurred", want)
		return
	}
	text, ok := got.(string)
	if !ok || text != want {
		t.Errorf("expected abort %q, got %v", want, got)
	}
}

func TestRegisterOrganization(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	wallet := testAddress("wallet1")
	resetState(reg)

	register(cur, reg, "org-1", " Acme Pharma ", Manufacturer, wallet)

	org, exists := GetOrganization("org-1")
	if !exists {
		t.Fatal("registered organization not found")
	}
	if org.ID != "org-1" || org.Name != "Acme Pharma" || org.Type != Manufacturer || org.Wallet != wallet {
		t.Fatalf("unexpected organization data: %+v", org)
	}
	if org.Status != Pending {
		t.Errorf("expected Pending, got %s", org.Status)
	}
	if org.RegisteredBy != reg {
		t.Errorf("expected registration by regulator, got %s", org.RegisteredBy)
	}
	if IsActiveOrganization("org-1") {
		t.Error("pending organization reported as active")
	}
	if IsActiveOrganization("missing") {
		t.Error("unknown organization reported as active")
	}

	listed := ListOrganizations()
	if len(listed) != 1 || listed[0].ID != "org-1" || listed[0].Name != "Acme Pharma" {
		t.Fatalf("unexpected organization list: %+v", listed)
	}

	org.Name = "tampered"
	listed[0].Status = Active
	stored, _ := GetOrganization("org-1")
	if stored.Name != "Acme Pharma" || stored.Status != Pending {
		t.Error("caller modified internal organization state through a returned value")
	}
}

func TestApproveOrganization(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	wallet := testAddress("wallet1")
	resetState(reg)
	register(cur, reg, "org-1", "Acme Pharma", Distributor, wallet)

	approve(cur, reg, "org-1")

	org, _ := GetOrganization("org-1")
	if org.Status != Active {
		t.Errorf("expected Active, got %s", org.Status)
	}
	if !IsActiveOrganization("org-1") {
		t.Error("approved organization not reported active")
	}
}

func TestSuspendAndReactivate(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	wallet := testAddress("wallet1")
	resetState(reg)
	register(cur, reg, "org-1", "Acme Pharma", Hospital, wallet)
	approve(cur, reg, "org-1")

	suspend(cur, reg, "org-1")
	org, _ := GetOrganization("org-1")
	if org.Status != Suspended {
		t.Errorf("expected Suspended, got %s", org.Status)
	}
	if IsActiveOrganization("org-1") {
		t.Error("suspended organization reported as active")
	}

	reactivate(cur, reg, "org-1")
	org, _ = GetOrganization("org-1")
	if org.Status != Active {
		t.Errorf("expected Active after reactivation, got %s", org.Status)
	}
	if !IsActiveOrganization("org-1") {
		t.Error("reactivated organization not reported active")
	}
}

func TestUnauthorizedOperations(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	intruder := testAddress("intruder")
	wallet := testAddress("wallet1")
	resetState(reg)
	register(cur, reg, "org-1", "Acme Pharma", Pharmacy, wallet)

	expectAbort(t, "unauthorized: regulator only", func() {
		register(cur, intruder, "org-2", "Other", Manufacturer, testAddress("wallet2"))
	})
	expectAbort(t, "unauthorized: regulator only", func() {
		approve(cur, intruder, "org-1")
	})
	expectAbort(t, "unauthorized: regulator only", func() {
		suspend(cur, intruder, "org-1")
	})
	expectAbort(t, "unauthorized: regulator only", func() {
		reactivate(cur, intruder, "org-1")
	})

	org, _ := GetOrganization("org-1")
	if org.Status != Pending {
		t.Error("unauthorized call changed organization state")
	}
	if _, exists := GetOrganization("org-2"); exists {
		t.Error("unauthorized caller registered an organization")
	}

	expectAbort(t, "invalid realm handle", func() {
		actAs(cur, reg, func(cur realm) {
			assertRegulator(0, testing.MakeRealm(reg, "", testing.OriginRealm()))
		})
	})
}

func TestDuplicateIDsAndWallets(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	wallet1 := testAddress("wallet1")
	wallet2 := testAddress("wallet2")
	resetState(reg)

	register(cur, reg, "org-1", "Acme Pharma", Manufacturer, wallet1)
	expectAbort(t, "duplicate organization ID", func() {
		register(cur, reg, "org-1", "Other Pharma", Hospital, wallet2)
	})
	expectAbort(t, "duplicate wallet address", func() {
		register(cur, reg, "org-2", "Other Pharma", Hospital, wallet1)
	})

	if len(ListOrganizations()) != 1 {
		t.Error("rejected registration changed organization count")
	}
	if _, exists := GetOrganization("org-2"); exists {
		t.Error("organization with duplicate wallet was stored")
	}
}

func TestInvalidStatusTransitions(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	wallet := testAddress("wallet1")
	resetState(reg)
	register(cur, reg, "org-1", "Acme Pharma", Manufacturer, wallet)

	expectAbort(t, "organization not found", func() { approve(cur, reg, "missing") })
	expectAbort(t, "organization is not active", func() { suspend(cur, reg, "org-1") })
	expectAbort(t, "organization is not suspended", func() { reactivate(cur, reg, "org-1") })

	approve(cur, reg, "org-1")
	expectAbort(t, "organization is not pending", func() { approve(cur, reg, "org-1") })

	suspend(cur, reg, "org-1")
	expectAbort(t, "organization is not active", func() { suspend(cur, reg, "org-1") })
	expectAbort(t, "organization is not pending", func() { approve(cur, reg, "org-1") })

	reactivate(cur, reg, "org-1")
	expectAbort(t, "organization is not suspended", func() { reactivate(cur, reg, "org-1") })
}

func TestInvalidOrganizationData(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	wallet := testAddress("wallet1")
	resetState(reg)

	cases := []struct {
		name    string
		id      string
		orgName string
		orgType OrganizationType
		wallet  address
		want    string
	}{
		{"empty ID", "", "Acme", Manufacturer, wallet, "invalid organization ID"},
		{"blank ID", "   ", "Acme", Manufacturer, wallet, "invalid organization ID"},
		{"ID with punctuation", "org/1", "Acme", Manufacturer, wallet, "invalid organization ID"},
		{"ID with space", "org 1", "Acme", Manufacturer, wallet, "invalid organization ID"},
		{"overlong ID", strings.Repeat("a", maxIDLength+1), "Acme", Manufacturer, wallet, "invalid organization ID"},
		{"empty name", "org-1", "", Manufacturer, wallet, "invalid organization name"},
		{"blank name", "org-1", "   ", Manufacturer, wallet, "invalid organization name"},
		{"overlong name", "org-1", strings.Repeat("n", maxNameLength+1), Manufacturer, wallet, "invalid organization name"},
		{"unknown type", "org-1", "Acme", OrganizationType("Clinic"), wallet, "invalid organization type"},
		{"invalid wallet", "org-1", "Acme", Manufacturer, address(""), "invalid wallet address"},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			expectAbort(t, tc.want, func() {
				register(cur, reg, tc.id, tc.orgName, tc.orgType, tc.wallet)
			})
		})
	}
	if len(ListOrganizations()) != 0 {
		t.Error("invalid registration changed organization count")
	}
}

func mustActiveManufacturer(cur realm, t *testing.T, reg address, id string, wallet address) {
	t.Helper()
	mustActiveNamedOrg(cur, t, reg, id, "Manufacturer "+id, Manufacturer, wallet)
}

func mustActiveOrg(cur realm, t *testing.T, reg address, id string, orgType OrganizationType, wallet address) {
	t.Helper()
	mustActiveNamedOrg(cur, t, reg, id, "Organization "+id, orgType, wallet)
}

func mustActiveNamedOrg(cur realm, t *testing.T, reg address, id, name string, orgType OrganizationType, wallet address) {
	t.Helper()
	register(cur, reg, id, name, orgType, wallet)
	approve(cur, reg, id)
}

func initiateTransfer(cur realm, caller address, id, batchID, senderID, recipientID string, quantity int64) {
	actAs(cur, caller, func(cur realm) {
		InitiateTransfer(cur, id, batchID, senderID, recipientID, quantity)
	})
}

func acceptTransfer(cur realm, caller address, id string) {
	actAs(cur, caller, func(cur realm) { AcceptTransfer(cur, id) })
}

func rejectTransfer(cur realm, caller address, id string) {
	actAs(cur, caller, func(cur realm) { RejectTransfer(cur, id) })
}

func cancelTransfer(cur realm, caller address, id string) {
	actAs(cur, caller, func(cur realm) { CancelTransfer(cur, id) })
}

func issueRecall(cur realm, caller address, id, batchID, reason string, severity RecallSeverity) {
	actAs(cur, caller, func(cur realm) { IssueRecall(cur, id, batchID, reason, severity) })
}

func clearRecall(cur realm, caller address, id string) {
	actAs(cur, caller, func(cur realm) { ClearRecall(cur, id) })
}

func resolveRecalledTransfer(cur realm, caller address, id string) {
	actAs(cur, caller, func(cur realm) { ResolveRecalledTransfer(cur, id) })
}

func acknowledgeRecall(cur realm, caller address, id string) {
	actAs(cur, caller, func(cur realm) { AcknowledgeRecall(cur, id) })
}

func submitRecallResponse(cur realm, caller address, id string, quarantined, dispensedBeforeRecall, damaged, returned int64) {
	actAs(cur, caller, func(cur realm) {
		SubmitRecallResponse(cur, id, quarantined, dispensedBeforeRecall, damaged, returned)
	})
}

// The detailed recall reports are regulator-only crossing functions, so tests
// reach them the same way any caller would.
func recallAcksAs(cur realm, caller address, recallID string) []RecallAcknowledgement {
	var listed []RecallAcknowledgement
	actAs(cur, caller, func(cur realm) { listed = ListRecallAcknowledgements(cur, recallID) })
	return listed
}

func recallResponsesAs(cur realm, caller address, recallID string) []RecallResponse {
	var listed []RecallResponse
	actAs(cur, caller, func(cur realm) { listed = ListRecallResponses(cur, recallID) })
	return listed
}

func recallAuditAs(cur realm, caller address, recallID string) []AuditRecord {
	var listed []AuditRecord
	actAs(cur, caller, func(cur realm) { listed = ListRecallAudit(cur, recallID) })
	return listed
}

func registerProduct(cur realm, caller address, id, name, code, description, manufacturerID string) {
	actAs(cur, caller, func(cur realm) {
		RegisterProduct(cur, id, name, code, description, manufacturerID)
	})
}

func registerBatch(cur realm, caller address, id, productID, lotNumber, manufactureDate, expiryDate string, quantity int64) {
	actAs(cur, caller, func(cur realm) {
		RegisterBatch(cur, id, productID, lotNumber, manufactureDate, expiryDate, quantity)
	})
}

func TestRegisterProduct(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("manufacturer1")
	resetState(reg)
	mustActiveManufacturer(cur, t, reg, "mfr-1", mfr)

	registerProduct(cur, mfr, "prod-1", " Amoxicillin 500mg ", "GTIN-1001", " Oral capsules ", "mfr-1")

	product, exists := GetProduct("prod-1")
	if !exists {
		t.Fatal("registered product not found")
	}
	if product.ID != "prod-1" || product.Name != "Amoxicillin 500mg" || product.Code != "GTIN-1001" ||
		product.Description != "Oral capsules" {
		t.Fatalf("unexpected product data: %+v", product)
	}
	if product.ManufacturerID != "mfr-1" {
		t.Errorf("expected manufacturer mfr-1, got %s", product.ManufacturerID)
	}
	if product.Status != ProductRegistered {
		t.Errorf("expected status %s, got %s", ProductRegistered, product.Status)
	}
	if product.RegisteredBy != mfr {
		t.Errorf("expected registration by manufacturer wallet, got %s", product.RegisteredBy)
	}
	if product.RegisteredAt.IsZero() {
		t.Error("registration timestamp not set")
	}

	listed := ListProductsByManufacturer("mfr-1")
	if len(listed) != 1 || listed[0].ID != "prod-1" {
		t.Fatalf("unexpected product list: %+v", listed)
	}

	product.Name = "tampered"
	product.Status = ProductStatus("Withdrawn")
	listed[0].ManufacturerID = "mfr-2"
	stored, _ := GetProduct("prod-1")
	if stored.Name != "Amoxicillin 500mg" || stored.ManufacturerID != "mfr-1" ||
		stored.Status != ProductRegistered {
		t.Error("caller modified internal product state through a returned value")
	}
}

func TestRegisterBatch(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("manufacturer1")
	resetState(reg)
	mustActiveManufacturer(cur, t, reg, "mfr-1", mfr)
	registerProduct(cur, mfr, "prod-1", "Amoxicillin 500mg", "GTIN-1001", "Capsules", "mfr-1")

	registerBatch(cur, mfr, "batch-1", "prod-1", " LOT-A1 ", dateStr(-30), dateStr(365), 1000)

	batch, exists := GetBatch("batch-1")
	if !exists {
		t.Fatal("registered batch not found")
	}
	if batch.ID != "batch-1" || batch.ProductID != "prod-1" || batch.ManufacturerID != "mfr-1" {
		t.Fatalf("unexpected batch identity: %+v", batch)
	}
	if batch.LotNumber != "LOT-A1" {
		t.Errorf("expected trimmed lot number, got %q", batch.LotNumber)
	}
	if batch.InitialQuantity != 1000 {
		t.Errorf("expected quantity 1000, got %d", batch.InitialQuantity)
	}
	if !batch.ManufactureDate.Equal(day(-30)) || !batch.ExpiryDate.Equal(day(365)) {
		t.Errorf("unexpected dates: %+v", batch)
	}
	if batch.Recalled {
		t.Error("new batch reported as recalled")
	}
	if batch.RegisteredBy != mfr {
		t.Errorf("expected registration by manufacturer wallet, got %s", batch.RegisteredBy)
	}
	if batch.RegisteredAt.IsZero() {
		t.Error("registration timestamp not set")
	}

	listed := ListBatchesByProduct("prod-1")
	if len(listed) != 1 || listed[0].ID != "batch-1" {
		t.Fatalf("unexpected batch list: %+v", listed)
	}

	summary, exists := GetBatchVerification("batch-1")
	if !exists {
		t.Fatal("batch verification summary not found")
	}
	if summary.BatchID != "batch-1" || summary.ProductID != "prod-1" ||
		summary.ProductName != "Amoxicillin 500mg" || summary.ManufacturerID != "mfr-1" ||
		summary.ManufacturerName != "Manufacturer mfr-1" || summary.LotNumber != "LOT-A1" {
		t.Fatalf("unexpected verification summary: %+v", summary)
	}
	if summary.InitialQuantity != 1000 || summary.Recalled || summary.Expired {
		t.Errorf("unexpected verification flags: %+v", summary)
	}

	batch.LotNumber = "tampered"
	listed[0].InitialQuantity = 1
	summary.Recalled = true
	stored, _ := GetBatch("batch-1")
	if stored.LotNumber != "LOT-A1" || stored.InitialQuantity != 1000 || stored.Recalled {
		t.Error("caller modified internal batch state through a returned value")
	}
}

// TestRegisterBatchDateStrings covers the string interface itself: the accepted
// form, the stored representation, inventory seeding, and the fact that a
// rejected date leaves no trace.
//
// Calendar-specific forms (leap days, impossible dates) are checked against
// parseCalendarDate directly: the test clock starts at the epoch, so a fixed
// date such as 2024-02-29 would read as a future manufacture date and never
// reach the parser through registration.
func TestRegisterBatchDateStrings(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("manufacturer1")
	resetState(reg)
	mustActiveManufacturer(cur, t, reg, "mfr-1", mfr)
	registerProduct(cur, mfr, "prod-1", "Amoxicillin 500mg", "GTIN-1001", "", "mfr-1")

	registerBatch(cur, mfr, "batch-dates", "prod-1", "LOT-STR", dateStr(-10), dateStr(400), 500)

	batch, exists := GetBatch("batch-dates")
	if !exists {
		t.Fatal("batch registered from date strings not found")
	}
	if !batch.ManufactureDate.Equal(day(-10)) {
		t.Errorf("expected manufacture date %s, got %s", day(-10), batch.ManufactureDate)
	}
	if !batch.ExpiryDate.Equal(day(400)) {
		t.Errorf("expected expiry date %s, got %s", day(400), batch.ExpiryDate)
	}

	// Stored dates must be UTC calendar midnight: no time of day, zero offset.
	for _, stored := range []time.Time{batch.ManufactureDate, batch.ExpiryDate} {
		hour, minute, second := stored.Clock()
		if hour != 0 || minute != 0 || second != 0 || stored.Nanosecond() != 0 {
			t.Errorf("stored date carries a time of day: %s", stored)
		}
		if _, offset := stored.Zone(); offset != 0 {
			t.Errorf("stored date is not in UTC: %s (offset %d)", stored, offset)
		}
		if stored.IsZero() {
			t.Errorf("stored date is the zero time: %s", stored)
		}
	}

	summary, exists := GetBatchVerification("batch-dates")
	if !exists {
		t.Fatal("verification summary missing for batch registered from strings")
	}
	if summary.Expired {
		t.Error("batch with a future expiry date reported as expired")
	}

	position, exists := GetInventory("mfr-1", "batch-dates")
	if !exists {
		t.Fatal("manufacturer inventory was not seeded for batch-dates")
	}
	if position.Available != 500 || position.Reserved != 0 {
		t.Errorf("expected 500 available / 0 reserved, got %d / %d", position.Available, position.Reserved)
	}

	leap, ok := parseCalendarDate("2024-02-29")
	if !ok || !leap.Equal(time.Date(2024, time.February, 29, 0, 0, 0, 0, time.UTC)) {
		t.Errorf("leap day rejected or misparsed: ok=%v parsed=%s", ok, leap)
	}

	malformed := []string{
		"2025-02-29", // not a leap year
		"2024-02-30",
		"2024-02-31",
		"2024-04-31",
		"2024-01-00",
		"2024-00-10",
		"2024-13-01",
		"0000-00-00",
		"2024-01-01T00:00:00Z",
		"2024-01-01 00:00",
		"2024-01-01+05:00",
		"2024-01-01 ",
		" 2024-01-01",
		"2024-1-01",
		"01-01-2024",
		"20240101",
		"",
	}
	for _, value := range malformed {
		if parsed, ok := parseCalendarDate(value); ok {
			t.Errorf("parser accepted %q as %s", value, parsed)
		}
	}

	cases := []struct {
		name            string
		manufactureDate string
		expiryDate      string
		want            string
	}{
		{"future manufacture date", dateStr(2), dateStr(10), "invalid manufacture date"},
		{"manufacture date tomorrow", dateStr(1), dateStr(2), "invalid manufacture date"},
		{"expiry equal to manufacture", dateStr(-10), dateStr(-10), "invalid expiry date"},
		{"expiry before manufacture", dateStr(-10), dateStr(-11), "invalid expiry date"},
		{"impossible manufacture date", "2024-02-30", dateStr(10), "invalid manufacture date"},
		{"impossible expiry date", dateStr(-10), "2024-02-30", "invalid expiry date"},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			expectAbort(t, tc.want, func() {
				registerBatch(cur, mfr, "batch-bad", "prod-1", "LOT-BAD", tc.manufactureDate, tc.expiryDate, 10)
			})
			if _, exists := GetBatch("batch-bad"); exists {
				t.Error("rejected date still stored a batch")
			}
			if _, exists := GetInventory("mfr-1", "batch-bad"); exists {
				t.Error("rejected date still created an inventory position")
			}
		})
	}

	if len(ListBatchesByProduct("prod-1")) != 1 {
		t.Errorf("rejected dates changed the batch list: %+v", ListBatchesByProduct("prod-1"))
	}
	if len(ListProductsByManufacturer("mfr-1")) != 1 {
		t.Error("rejected dates changed the product list")
	}
}

func TestBatchCalendarDates(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("manufacturer1")
	resetState(reg)
	mustActiveManufacturer(cur, t, reg, "mfr-1", mfr)
	registerProduct(cur, mfr, "prod-1", "Amoxicillin 500mg", "GTIN-1001", "", "mfr-1")

	registerBatch(cur, mfr, "batch-today", "prod-1", "LOT-TODAY", dateStr(-30), dateStr(0), 50)
	registerBatch(cur, mfr, "batch-tomorrow", "prod-1", "LOT-TOMORROW", dateStr(-30), dateStr(1), 50)
	registerBatch(cur, mfr, "batch-yesterday", "prod-1", "LOT-PAST", dateStr(-30), dateStr(-1), 50)

	expiresToday, _ := GetBatchVerification("batch-today")
	if expiresToday.Expired {
		t.Error("batch reported expired on its expiry date; it stays valid through that whole date")
	}
	if !expiresToday.ExpiryDate.Equal(day(0)) {
		t.Errorf("expected expiry date %s, got %s", day(0), expiresToday.ExpiryDate)
	}

	expiresTomorrow, _ := GetBatchVerification("batch-tomorrow")
	if expiresTomorrow.Expired {
		t.Error("batch reported expired before its expiry date")
	}

	expiredYesterday, _ := GetBatchVerification("batch-yesterday")
	if !expiredYesterday.Expired {
		t.Error("batch reported unexpired the day after its expiry date")
	}
}

func TestManufacturerOwnershipEnforced(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr1 := testAddress("manufacturer1")
	mfr2 := testAddress("manufacturer2")
	resetState(reg)
	mustActiveManufacturer(cur, t, reg, "mfr-1", mfr1)
	mustActiveManufacturer(cur, t, reg, "mfr-2", mfr2)
	registerProduct(cur, mfr1, "prod-1", "Amoxicillin 500mg", "GTIN-1001", "", "mfr-1")

	expectAbort(t, "unauthorized: manufacturer only", func() {
		registerBatch(cur, mfr2, "batch-1", "prod-1", "LOT-A1", dateStr(-1), dateStr(1), 10)
	})

	// A manufacturer cannot register a product under another manufacturer's ID.
	expectAbort(t, "unauthorized: manufacturer only", func() {
		registerProduct(cur, mfr2, "prod-2", "Other Product", "GTIN-2002", "", "mfr-1")
	})

	if _, exists := GetBatch("batch-1"); exists {
		t.Error("batch registered by a non-owning manufacturer")
	}
	if _, exists := GetProduct("prod-2"); exists {
		t.Error("product registered under another manufacturer's ID")
	}
	if len(ListBatchesByProduct("prod-1")) != 0 {
		t.Error("rejected batch registration changed the batch list")
	}
}

func TestUnauthorizedProductAndBatchRegistration(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("manufacturer1")
	intruder := testAddress("intruder")
	resetState(reg)
	mustActiveManufacturer(cur, t, reg, "mfr-1", mfr)
	registerProduct(cur, mfr, "prod-1", "Amoxicillin 500mg", "GTIN-1001", "", "mfr-1")

	expectAbort(t, "unauthorized: manufacturer only", func() {
		registerProduct(cur, intruder, "prod-9", "Fake Product", "GTIN-9999", "", "mfr-1")
	})
	expectAbort(t, "organization not found", func() {
		registerProduct(cur, intruder, "prod-9", "Fake Product", "GTIN-9999", "", "missing")
	})
	expectAbort(t, "unauthorized: manufacturer only", func() {
		registerBatch(cur, intruder, "batch-9", "prod-1", "LOT-9", dateStr(-1), dateStr(1), 10)
	})

	if _, exists := GetProduct("prod-9"); exists {
		t.Error("unauthorized caller registered a product")
	}
	if _, exists := GetBatch("batch-9"); exists {
		t.Error("unauthorized caller registered a batch")
	}
	if len(ListProductsByManufacturer("mfr-1")) != 1 {
		t.Error("rejected registration changed the product list")
	}
}

func TestInactiveManufacturerRejection(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	pendingWallet := testAddress("pending-manufacturer")
	suspendedWallet := testAddress("suspended-manufacturer")
	resetState(reg)

	register(cur, reg, "mfr-pending", "Pending Pharma", Manufacturer, pendingWallet)
	expectAbort(t, "organization is not active", func() {
		registerProduct(cur, pendingWallet, "prod-p", "Pending Product", "GTIN-P", "", "mfr-pending")
	})

	mustActiveManufacturer(cur, t, reg, "mfr-suspended", suspendedWallet)
	registerProduct(cur, suspendedWallet, "prod-s", "Suspended Product", "GTIN-S", "", "mfr-suspended")
	suspend(cur, reg, "mfr-suspended")

	expectAbort(t, "organization is not active", func() {
		registerProduct(cur, suspendedWallet, "prod-s2", "Another Product", "GTIN-S2", "", "mfr-suspended")
	})
	expectAbort(t, "organization is not active", func() {
		registerBatch(cur, suspendedWallet, "batch-s", "prod-s", "LOT-S", dateStr(-1), dateStr(1), 10)
	})

	if _, exists := GetProduct("prod-p"); exists {
		t.Error("pending manufacturer registered a product")
	}
	if _, exists := GetProduct("prod-s2"); exists {
		t.Error("suspended manufacturer registered a product")
	}
	if _, exists := GetBatch("batch-s"); exists {
		t.Error("suspended manufacturer registered a batch")
	}

	// Reactivation restores the ability to register batches against the existing product.
	reactivate(cur, reg, "mfr-suspended")
	registerBatch(cur, suspendedWallet, "batch-s", "prod-s", "LOT-S", dateStr(-1), dateStr(1), 10)
	if _, exists := GetBatch("batch-s"); !exists {
		t.Error("reactivated manufacturer could not register a batch")
	}
}

func TestNonManufacturerCannotRegister(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	distributor := testAddress("distributor1")
	resetState(reg)
	register(cur, reg, "dist-1", "Acme Distribution", Distributor, distributor)
	approve(cur, reg, "dist-1")

	expectAbort(t, "organization is not a manufacturer", func() {
		registerProduct(cur, distributor, "prod-1", "Amoxicillin 500mg", "GTIN-1001", "", "dist-1")
	})
	if _, exists := GetProduct("prod-1"); exists {
		t.Error("distributor registered a product")
	}
}

func TestUnknownProductRejection(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("manufacturer1")
	resetState(reg)
	mustActiveManufacturer(cur, t, reg, "mfr-1", mfr)

	expectAbort(t, "product not found", func() {
		registerBatch(cur, mfr, "batch-1", "missing", "LOT-A1", dateStr(-1), dateStr(1), 10)
	})
	if _, exists := GetBatch("batch-1"); exists {
		t.Error("batch registered against an unknown product")
	}
}

func TestDuplicateProducts(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("manufacturer1")
	resetState(reg)
	mustActiveManufacturer(cur, t, reg, "mfr-1", mfr)
	registerProduct(cur, mfr, "prod-1", "Amoxicillin 500mg", "GTIN-1001", "", "mfr-1")

	expectAbort(t, "duplicate product ID", func() {
		registerProduct(cur, mfr, "prod-1", "Other Product", "GTIN-2002", "", "mfr-1")
	})
	expectAbort(t, "duplicate product code", func() {
		registerProduct(cur, mfr, "prod-2", "Other Product", "GTIN-1001", "", "mfr-1")
	})

	if len(ListProductsByManufacturer("mfr-1")) != 1 {
		t.Error("rejected registration changed the product list")
	}
	if _, exists := GetProduct("prod-2"); exists {
		t.Error("product with duplicate code was stored")
	}
}

func TestDuplicateBatches(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("manufacturer1")
	resetState(reg)
	mustActiveManufacturer(cur, t, reg, "mfr-1", mfr)
	registerProduct(cur, mfr, "prod-1", "Amoxicillin 500mg", "GTIN-1001", "", "mfr-1")
	registerProduct(cur, mfr, "prod-2", "Ibuprofen 200mg", "GTIN-2002", "", "mfr-1")

	manufactureDate := dateStr(-1)
	expiryDate := dateStr(1)
	registerBatch(cur, mfr, "batch-1", "prod-1", "LOT-A1", manufactureDate, expiryDate, 10)

	expectAbort(t, "duplicate batch ID", func() {
		registerBatch(cur, mfr, "batch-1", "prod-1", "LOT-A2", manufactureDate, expiryDate, 10)
	})
	expectAbort(t, "duplicate lot number", func() {
		registerBatch(cur, mfr, "batch-2", "prod-1", "LOT-A1", manufactureDate, expiryDate, 10)
	})

	if len(ListBatchesByProduct("prod-1")) != 1 {
		t.Error("rejected registration changed the batch list")
	}

	// Lot numbers are unique per product, not globally.
	registerBatch(cur, mfr, "batch-3", "prod-2", "LOT-A1", manufactureDate, expiryDate, 10)
	if _, exists := GetBatch("batch-3"); !exists {
		t.Error("lot number reuse across products was rejected")
	}
}

func TestInvalidProductData(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("manufacturer1")
	resetState(reg)
	mustActiveManufacturer(cur, t, reg, "mfr-1", mfr)

	cases := []struct {
		name        string
		id          string
		productName string
		code        string
		description string
		want        string
	}{
		{"empty ID", "", "Acme", "GTIN-1", "", "invalid product ID"},
		{"blank ID", "   ", "Acme", "GTIN-1", "", "invalid product ID"},
		{"ID with punctuation", "prod/1", "Acme", "GTIN-1", "", "invalid product ID"},
		{"overlong ID", strings.Repeat("p", maxIDLength+1), "Acme", "GTIN-1", "", "invalid product ID"},
		{"empty name", "prod-1", "", "GTIN-1", "", "invalid product name"},
		{"blank name", "prod-1", "   ", "GTIN-1", "", "invalid product name"},
		{"overlong name", "prod-1", strings.Repeat("n", maxNameLength+1), "GTIN-1", "", "invalid product name"},
		{"empty code", "prod-1", "Acme", "", "", "invalid product code"},
		{"code with space", "prod-1", "Acme", "GTIN 1", "", "invalid product code"},
		{"overlong code", "prod-1", "Acme", strings.Repeat("c", maxCodeLength+1), "", "invalid product code"},
		{"overlong description", "prod-1", "Acme", "GTIN-1", strings.Repeat("d", maxDescriptionLength+1), "invalid product description"},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			expectAbort(t, tc.want, func() {
				registerProduct(cur, mfr, tc.id, tc.productName, tc.code, tc.description, "mfr-1")
			})
		})
	}
	if len(ListProductsByManufacturer("mfr-1")) != 0 {
		t.Error("invalid registration changed the product list")
	}
}

func TestInvalidBatchData(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("manufacturer1")
	resetState(reg)
	mustActiveManufacturer(cur, t, reg, "mfr-1", mfr)
	registerProduct(cur, mfr, "prod-1", "Amoxicillin 500mg", "GTIN-1001", "", "mfr-1")

	validMfg := dateStr(-1)
	validExp := dateStr(1)

	cases := []struct {
		name            string
		id              string
		productID       string
		lot             string
		manufactureDate string
		expiryDate      string
		quantity        int64
		want            string
	}{
		{"empty batch ID", "", "prod-1", "LOT-1", validMfg, validExp, 10, "invalid batch ID"},
		{"batch ID with space", "batch 1", "prod-1", "LOT-1", validMfg, validExp, 10, "invalid batch ID"},
		{"overlong batch ID", strings.Repeat("b", maxIDLength+1), "prod-1", "LOT-1", validMfg, validExp, 10, "invalid batch ID"},
		{"empty lot number", "batch-1", "prod-1", "", validMfg, validExp, 10, "invalid lot number"},
		{"lot number with colon", "batch-1", "prod-1", "LOT:1", validMfg, validExp, 10, "invalid lot number"},
		{"lot number with space", "batch-1", "prod-1", "LOT 1", validMfg, validExp, 10, "invalid lot number"},
		{"overlong lot number", "batch-1", "prod-1", strings.Repeat("l", maxLotNumberLength+1), validMfg, validExp, 10, "invalid lot number"},
		{"zero quantity", "batch-1", "prod-1", "LOT-1", validMfg, validExp, 0, "invalid batch quantity"},
		{"negative quantity", "batch-1", "prod-1", "LOT-1", validMfg, validExp, -5, "invalid batch quantity"},
		{"empty manufacture date", "batch-1", "prod-1", "LOT-1", "", validExp, 10, "invalid manufacture date"},
		{"future manufacture date", "batch-1", "prod-1", "LOT-1", dateStr(3), dateStr(4), 10, "invalid manufacture date"},
		{"manufacture date tomorrow", "batch-1", "prod-1", "LOT-1", dateStr(1), dateStr(2), 10, "invalid manufacture date"},
		{"expiry equal to manufacture", "batch-1", "prod-1", "LOT-1", validMfg, validMfg, 10, "invalid expiry date"},
		{"expiry before manufacture", "batch-1", "prod-1", "LOT-1", dateStr(-1), dateStr(-2), 10, "invalid expiry date"},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			expectAbort(t, tc.want, func() {
				registerBatch(cur, mfr, tc.id, tc.productID, tc.lot, tc.manufactureDate, tc.expiryDate, tc.quantity)
			})
		})
	}
	if len(ListBatchesByProduct("prod-1")) != 0 {
		t.Error("invalid registration changed the batch list")
	}
}

// TestInvalidDateRepresentations covers values the entry point must reject
// before any state changes: anything that is not a strict YYYY-MM-DD calendar
// date, including strings carrying a time, a zone or stray characters.
func TestInvalidDateRepresentations(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("manufacturer1")
	resetState(reg)
	mustActiveManufacturer(cur, t, reg, "mfr-1", mfr)
	registerProduct(cur, mfr, "prod-1", "Amoxicillin 500mg", "GTIN-1001", "", "mfr-1")

	mfg := dateStr(-10)
	exp := dateStr(10)

	cases := []struct {
		name            string
		manufactureDate string
		expiryDate      string
		want            string
	}{
		{"manufacture with time component", "2024-01-01T00:00:00Z", exp, "invalid manufacture date"},
		{"manufacture with zone offset", "2024-01-01+05:00", exp, "invalid manufacture date"},
		{"manufacture with trailing space", "2024-01-01 ", exp, "invalid manufacture date"},
		{"manufacture with leading space", " 2024-01-01", exp, "invalid manufacture date"},
		{"manufacture without separators", "20240101", exp, "invalid manufacture date"},
		{"manufacture with single-digit month", "2024-1-01", exp, "invalid manufacture date"},
		{"manufacture in day-month-year order", "01-01-2024", exp, "invalid manufacture date"},
		{"manufacture as a timestamp", "1704067200", exp, "invalid manufacture date"},
		{"expiry with time component", mfg, "2030-01-01T12:00:00Z", "invalid expiry date"},
		{"expiry with zone offset", mfg, "2030-01-01-05:00", "invalid expiry date"},
		{"expiry with trailing space", mfg, "2030-01-01 ", "invalid expiry date"},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			expectAbort(t, tc.want, func() {
				registerBatch(cur, mfr, "batch-1", "prod-1", "LOT-1", tc.manufactureDate, tc.expiryDate, 10)
			})
		})
	}
	if len(ListBatchesByProduct("prod-1")) != 0 {
		t.Error("invalid date representation changed the batch list")
	}
	if _, exists := GetInventory("mfr-1", "batch-1"); exists {
		t.Error("invalid registration created an inventory position")
	}
}

// TestCalendarDateZoneOffsetRetained keeps the underlying calendar-date check
// covered directly: the entry point now takes strings, so a time.Time carrying a
// non-UTC offset can no longer reach registration through a transaction — but the
// rule must still hold for anything that calls the validators.
func TestCalendarDateZoneOffsetRetained(t *testing.T) {
	manYear, manMonth, manDay := day(-10).Date()
	expYear, expMonth, expDay := day(10).Date()
	cet := time.FixedZone("CET", 3600)
	est := time.FixedZone("EST", -5*3600)

	if validManufactureDate(todayUTC().Add(12 * time.Hour)) {
		t.Error("manufacture date with a time of day was accepted")
	}
	if validManufactureDate(day(-1).Add(30 * time.Second)) {
		t.Error("manufacture date with seconds was accepted")
	}
	if validManufactureDate(day(-1).Add(time.Nanosecond)) {
		t.Error("manufacture date with nanoseconds was accepted")
	}
	if validManufactureDate(time.Date(manYear, manMonth, manDay, 0, 0, 0, 0, cet)) {
		t.Error("manufacture date in a non-UTC zone was accepted")
	}
	// Midnight at UTC-05:00 is 05:00 UTC on the same calendar date, so a calendar
	// comparison alone would accept it; only the explicit offset check rejects it.
	if validManufactureDate(time.Date(manYear, manMonth, manDay, 0, 0, 0, 0, est)) {
		t.Error("manufacture midnight at UTC-05:00 was accepted")
	}
	if validExpiryDate(todayUTC().Add(12*time.Hour), day(-10)) {
		t.Error("expiry date with a time of day was accepted")
	}
	if validExpiryDate(day(10).Add(30*time.Second), day(-10)) {
		t.Error("expiry date with seconds was accepted")
	}
	if validExpiryDate(time.Date(expYear, expMonth, expDay, 0, 0, 0, 0, cet), day(-10)) {
		t.Error("expiry date in a non-UTC zone was accepted")
	}
	if validExpiryDate(time.Date(expYear, expMonth, expDay, 0, 0, 0, 0, est), day(-10)) {
		t.Error("expiry midnight at UTC-05:00 was accepted")
	}
}

func TestPublicReads(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("manufacturer1")
	resetState(reg)
	mustActiveManufacturer(cur, t, reg, "mfr-1", mfr)
	registerProduct(cur, mfr, "prod-1", "Amoxicillin 500mg", "GTIN-1001", "", "mfr-1")
	registerBatch(cur, mfr, "batch-1", "prod-1", "LOT-A1", dateStr(-1), dateStr(1), 10)

	if _, exists := GetProduct("missing"); exists {
		t.Error("unknown product reported as existing")
	}
	if _, exists := GetBatch("missing"); exists {
		t.Error("unknown batch reported as existing")
	}
	if _, exists := GetBatchVerification("missing"); exists {
		t.Error("unknown batch reported a verification summary")
	}
	if len(ListProductsByManufacturer("missing")) != 0 {
		t.Error("unknown manufacturer returned products")
	}
	if len(ListBatchesByProduct("missing")) != 0 {
		t.Error("unknown product returned batches")
	}

	// Reads need no authenticated wallet and no crossing.
	if _, exists := GetProduct("prod-1"); !exists {
		t.Error("public product read failed")
	}
	if _, exists := GetBatch("batch-1"); !exists {
		t.Error("public batch read failed")
	}
	if summary, exists := GetBatchVerification("batch-1"); !exists || summary.ProductName != "Amoxicillin 500mg" {
		t.Errorf("public verification summary failed: %+v", summary)
	}
}

// seedManufacturerBatch registers an active manufacturer holding one batch.
func seedManufacturerBatch(cur realm, t *testing.T, reg, wallet address, batchID string, quantity int64) {
	t.Helper()
	mustActiveManufacturer(cur, t, reg, "mfr-1", wallet)
	registerProduct(cur, wallet, "prod-1", "Amoxicillin 500mg", "GTIN-1001", "", "mfr-1")
	registerBatch(cur, wallet, batchID, "prod-1", "LOT-"+batchID, dateStr(-10), dateStr(100), quantity)
}

func TestInitialInventoryOnBatchRegistration(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	resetState(reg)
	mustActiveManufacturer(cur, t, reg, "mfr-1", mfr)
	registerProduct(cur, mfr, "prod-1", "Amoxicillin 500mg", "GTIN-1001", "", "mfr-1")

	if _, exists := GetInventory("mfr-1", "batch-1"); exists {
		t.Error("inventory position existed before any batch was registered")
	}

	registerBatch(cur, mfr, "batch-1", "prod-1", "LOT-1", dateStr(-10), dateStr(100), 1000)

	position, exists := GetInventory("mfr-1", "batch-1")
	if !exists {
		t.Fatal("manufacturer inventory was not created with the batch")
	}
	if position.OrganizationID != "mfr-1" || position.BatchID != "batch-1" {
		t.Fatalf("unexpected inventory position: %+v", position)
	}
	if position.Available != 1000 || position.Reserved != 0 {
		t.Errorf("expected 1000 available / 0 reserved, got %d / %d", position.Available, position.Reserved)
	}

	// A rejected duplicate batch must not credit the position a second time.
	expectAbort(t, "duplicate batch ID", func() {
		registerBatch(cur, mfr, "batch-1", "prod-1", "LOT-2", dateStr(-10), dateStr(100), 500)
	})
	after, _ := GetInventory("mfr-1", "batch-1")
	if after.Available != 1000 || after.Reserved != 0 {
		t.Error("duplicate batch registration credited initial inventory again")
	}

	// A second batch on the same product gets its own position.
	registerBatch(cur, mfr, "batch-2", "prod-1", "LOT-2", dateStr(-10), dateStr(100), 250)
	listed := ListInventoryByOrganization("mfr-1")
	if len(listed) != 2 {
		t.Fatalf("expected two inventory positions, got %+v", listed)
	}
	if listed[0].BatchID != "batch-1" || listed[0].Available != 1000 {
		t.Errorf("unexpected first position: %+v", listed[0])
	}
	if listed[1].BatchID != "batch-2" || listed[1].Available != 250 {
		t.Errorf("unexpected second position: %+v", listed[1])
	}
	if len(ListInventoryByOrganization("dist-1")) != 0 {
		t.Error("organization without a batch reported inventory")
	}
}

func TestTransferInitiationAndAcceptance(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)

	initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)

	transfer, exists := GetTransfer("tr-1")
	if !exists {
		t.Fatal("initiated transfer not found")
	}
	if transfer.Status != TransferPending {
		t.Errorf("expected Pending, got %s", transfer.Status)
	}
	if transfer.BatchID != "batch-1" || transfer.SenderID != "mfr-1" || transfer.RecipientID != "dist-1" {
		t.Fatalf("unexpected transfer parties: %+v", transfer)
	}
	if transfer.Quantity != 400 {
		t.Errorf("expected quantity 400, got %d", transfer.Quantity)
	}
	if transfer.InitiatedBy != mfr {
		t.Errorf("expected initiator %s, got %s", mfr, transfer.InitiatedBy)
	}
	if transfer.InitiatedAt.IsZero() {
		t.Error("initiation timestamp not set")
	}
	if !transfer.AcceptedAt.IsZero() || transfer.AcceptedBy != address("") {
		t.Error("pending transfer carries acceptance data")
	}

	senderPosition, _ := GetInventory("mfr-1", "batch-1")
	if senderPosition.Available != 600 || senderPosition.Reserved != 400 {
		t.Errorf("expected sender 600/400, got %d/%d", senderPosition.Available, senderPosition.Reserved)
	}
	if _, exists := GetInventory("dist-1", "batch-1"); exists {
		t.Error("recipient was credited before acceptance")
	}

	acceptTransfer(cur, dist, "tr-1")

	accepted, _ := GetTransfer("tr-1")
	if accepted.Status != TransferAccepted {
		t.Errorf("expected Accepted, got %s", accepted.Status)
	}
	if accepted.AcceptedBy != dist || accepted.AcceptedAt.IsZero() {
		t.Errorf("acceptance not recorded: %+v", accepted)
	}
	senderPosition, _ = GetInventory("mfr-1", "batch-1")
	if senderPosition.Available != 600 || senderPosition.Reserved != 0 {
		t.Errorf("expected sender 600/0 after acceptance, got %d/%d", senderPosition.Available, senderPosition.Reserved)
	}
	recipientPosition, exists := GetInventory("dist-1", "batch-1")
	if !exists || recipientPosition.Available != 400 || recipientPosition.Reserved != 0 {
		t.Errorf("unexpected recipient position: %+v", recipientPosition)
	}

	audit := ListTransferAudit("tr-1")
	if len(audit) != 2 {
		t.Fatalf("expected two audit records, got %+v", audit)
	}
	if audit[0].Action != AuditTransferInitiated || audit[0].OrganizationID != "mfr-1" || audit[0].Wallet != mfr {
		t.Errorf("unexpected initiation audit record: %+v", audit[0])
	}
	if audit[1].Action != AuditTransferAccepted || audit[1].OrganizationID != "dist-1" || audit[1].Wallet != dist {
		t.Errorf("unexpected acceptance audit record: %+v", audit[1])
	}
	for _, record := range audit {
		if record.Timestamp.IsZero() {
			t.Errorf("audit record lacks a timestamp: %+v", record)
		}
	}

	if len(ListTransfersByOrganization("mfr-1")) != 1 || len(ListTransfersByOrganization("dist-1")) != 1 {
		t.Error("transfer not indexed for both parties")
	}
}

func TestTransferRejection(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)

	initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)
	rejectTransfer(cur, dist, "tr-1")

	transfer, _ := GetTransfer("tr-1")
	if transfer.Status != TransferRejected {
		t.Errorf("expected Rejected, got %s", transfer.Status)
	}
	if transfer.RejectedBy != dist || transfer.RejectedAt.IsZero() {
		t.Errorf("rejection not recorded: %+v", transfer)
	}
	if !transfer.AcceptedAt.IsZero() || !transfer.CancelledAt.IsZero() {
		t.Error("rejected transfer carries acceptance or cancellation data")
	}

	senderPosition, _ := GetInventory("mfr-1", "batch-1")
	if senderPosition.Available != 1000 || senderPosition.Reserved != 0 {
		t.Errorf("rejection did not restore sender inventory: %d/%d", senderPosition.Available, senderPosition.Reserved)
	}
	if _, exists := GetInventory("dist-1", "batch-1"); exists {
		t.Error("rejected transfer credited the recipient")
	}

	audit := ListTransferAudit("tr-1")
	if len(audit) != 2 || audit[1].Action != AuditTransferRejected ||
		audit[1].OrganizationID != "dist-1" || audit[1].Wallet != dist {
		t.Errorf("unexpected audit trail: %+v", audit)
	}
}

func TestTransferCancellation(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)

	initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)
	cancelTransfer(cur, mfr, "tr-1")

	transfer, _ := GetTransfer("tr-1")
	if transfer.Status != TransferCancelled {
		t.Errorf("expected Cancelled, got %s", transfer.Status)
	}
	if transfer.CancelledBy != mfr || transfer.CancelledAt.IsZero() {
		t.Errorf("cancellation not recorded: %+v", transfer)
	}

	senderPosition, _ := GetInventory("mfr-1", "batch-1")
	if senderPosition.Available != 1000 || senderPosition.Reserved != 0 {
		t.Errorf("cancellation did not restore sender inventory: %d/%d", senderPosition.Available, senderPosition.Reserved)
	}
	if _, exists := GetInventory("dist-1", "batch-1"); exists {
		t.Error("cancelled transfer credited the recipient")
	}

	audit := ListTransferAudit("tr-1")
	if len(audit) != 2 || audit[1].Action != AuditTransferCancelled ||
		audit[1].OrganizationID != "mfr-1" || audit[1].Wallet != mfr {
		t.Errorf("unexpected audit trail: %+v", audit)
	}
}

func TestTransferAuthorization(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	intruder := testAddress("intruder")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)

	expectAbort(t, "unauthorized: organization wallet only", func() {
		initiateTransfer(cur, intruder, "tr-1", "batch-1", "mfr-1", "dist-1", 400)
	})
	if len(ListTransfersByOrganization("mfr-1")) != 0 {
		t.Fatal("unauthorized caller initiated a transfer")
	}

	initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)

	expectAbort(t, "unauthorized: organization wallet only", func() { acceptTransfer(cur, intruder, "tr-1") })
	expectAbort(t, "unauthorized: organization wallet only", func() { rejectTransfer(cur, intruder, "tr-1") })
	expectAbort(t, "unauthorized: organization wallet only", func() { cancelTransfer(cur, intruder, "tr-1") })
	// The sender is not the recipient and cannot accept its own transfer.
	expectAbort(t, "unauthorized: organization wallet only", func() { acceptTransfer(cur, mfr, "tr-1") })
	// The recipient cannot cancel the sender's transfer.
	expectAbort(t, "unauthorized: organization wallet only", func() { cancelTransfer(cur, dist, "tr-1") })
	// The sender cannot reject on the recipient's behalf.
	expectAbort(t, "unauthorized: organization wallet only", func() { rejectTransfer(cur, mfr, "tr-1") })

	transfer, _ := GetTransfer("tr-1")
	if transfer.Status != TransferPending {
		t.Errorf("unauthorized calls changed transfer status to %s", transfer.Status)
	}
	senderPosition, _ := GetInventory("mfr-1", "batch-1")
	if senderPosition.Available != 600 || senderPosition.Reserved != 400 {
		t.Errorf("unauthorized calls changed sender inventory: %d/%d", senderPosition.Available, senderPosition.Reserved)
	}
	if _, exists := GetInventory("dist-1", "batch-1"); exists {
		t.Error("unauthorized calls credited the recipient")
	}
	if len(ListTransferAudit("tr-1")) != 1 {
		t.Error("unauthorized calls appended audit records")
	}

	// The legitimate recipient still owns the transfer.
	acceptTransfer(cur, dist, "tr-1")
	if transfer, _ := GetTransfer("tr-1"); transfer.Status != TransferAccepted {
		t.Error("legitimate recipient could not accept after rejected attempts")
	}
}

func TestInactiveOrganizationTransfers(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	pendingRecipient := testAddress("pending-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)
	register(cur, reg, "pend-1", "Pending Pharmacy", Pharmacy, pendingRecipient)

	suspend(cur, reg, "dist-1")
	expectAbort(t, "recipient is not active", func() {
		initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)
	})
	expectAbort(t, "recipient is not active", func() {
		initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "pend-1", 400)
	})
	reactivate(cur, reg, "dist-1")

	suspend(cur, reg, "mfr-1")
	expectAbort(t, "organization is not active", func() {
		initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)
	})
	reactivate(cur, reg, "mfr-1")

	initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)

	suspend(cur, reg, "dist-1")
	expectAbort(t, "organization is not active", func() { acceptTransfer(cur, dist, "tr-1") })
	expectAbort(t, "organization is not active", func() { rejectTransfer(cur, dist, "tr-1") })
	reactivate(cur, reg, "dist-1")

	suspend(cur, reg, "mfr-1")
	expectAbort(t, "organization is not active", func() { cancelTransfer(cur, mfr, "tr-1") })
	reactivate(cur, reg, "mfr-1")

	transfer, _ := GetTransfer("tr-1")
	if transfer.Status != TransferPending {
		t.Errorf("rejected attempts changed transfer status to %s", transfer.Status)
	}
	senderPosition, _ := GetInventory("mfr-1", "batch-1")
	if senderPosition.Available != 600 || senderPosition.Reserved != 400 {
		t.Errorf("rejected attempts changed sender inventory: %d/%d", senderPosition.Available, senderPosition.Reserved)
	}

	acceptTransfer(cur, dist, "tr-1")
	if transfer, _ := GetTransfer("tr-1"); transfer.Status != TransferAccepted {
		t.Error("reactivated recipient could not accept")
	}
}

func TestSelfTransferRejected(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)

	expectAbort(t, "sender and recipient must differ", func() {
		initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "mfr-1", 100)
	})
	if _, exists := GetTransfer("tr-1"); exists {
		t.Error("self transfer was stored")
	}
	position, _ := GetInventory("mfr-1", "batch-1")
	if position.Available != 1000 || position.Reserved != 0 {
		t.Errorf("self transfer changed inventory: %d/%d", position.Available, position.Reserved)
	}
}

func TestTransferValidation(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)

	cases := []struct {
		name       string
		transferID string
		batchID    string
		recipient  string
		quantity   int64
		want       string
	}{
		{"empty transfer ID", "", "batch-1", "dist-1", 10, "invalid transfer ID"},
		{"transfer ID with space", "tr 1", "batch-1", "dist-1", 10, "invalid transfer ID"},
		{"overlong transfer ID", strings.Repeat("t", maxIDLength+1), "batch-1", "dist-1", 10, "invalid transfer ID"},
		{"zero quantity", "tr-1", "batch-1", "dist-1", 0, "invalid transfer quantity"},
		{"negative quantity", "tr-1", "batch-1", "dist-1", -10, "invalid transfer quantity"},
		{"unknown recipient", "tr-1", "batch-1", "missing", 10, "organization not found"},
		{"unknown batch", "tr-1", "missing", "dist-1", 10, "insufficient available quantity"},
		{"insufficient available", "tr-1", "batch-1", "dist-1", 1001, "insufficient available quantity"},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			expectAbort(t, tc.want, func() {
				initiateTransfer(cur, mfr, tc.transferID, tc.batchID, "mfr-1", tc.recipient, tc.quantity)
			})
		})
	}
	position, _ := GetInventory("mfr-1", "batch-1")
	if position.Available != 1000 || position.Reserved != 0 {
		t.Errorf("rejected transfers changed inventory: %d/%d", position.Available, position.Reserved)
	}

	initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)
	expectAbort(t, "duplicate transfer ID", func() {
		initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 100)
	})

	position, _ = GetInventory("mfr-1", "batch-1")
	if position.Available != 600 || position.Reserved != 400 {
		t.Errorf("duplicate transfer changed inventory: %d/%d", position.Available, position.Reserved)
	}
	if len(ListTransfersByOrganization("mfr-1")) != 1 {
		t.Error("duplicate transfer was stored")
	}
}

func TestTransferStateTransitions(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)

	initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)
	initiateTransfer(cur, mfr, "tr-2", "batch-1", "mfr-1", "dist-1", 100)
	initiateTransfer(cur, mfr, "tr-3", "batch-1", "mfr-1", "dist-1", 100)
	acceptTransfer(cur, dist, "tr-1")
	rejectTransfer(cur, dist, "tr-2")
	cancelTransfer(cur, mfr, "tr-3")

	expectAbort(t, "transfer is not pending", func() { acceptTransfer(cur, dist, "tr-1") })
	expectAbort(t, "transfer is not pending", func() { acceptTransfer(cur, dist, "tr-2") })
	expectAbort(t, "transfer is not pending", func() { acceptTransfer(cur, dist, "tr-3") })
	expectAbort(t, "transfer is not pending", func() { rejectTransfer(cur, dist, "tr-1") })
	expectAbort(t, "transfer is not pending", func() { rejectTransfer(cur, dist, "tr-2") })
	expectAbort(t, "transfer is not pending", func() { rejectTransfer(cur, dist, "tr-3") })
	expectAbort(t, "transfer is not pending", func() { cancelTransfer(cur, mfr, "tr-1") })
	expectAbort(t, "transfer is not pending", func() { cancelTransfer(cur, mfr, "tr-2") })
	expectAbort(t, "transfer is not pending", func() { cancelTransfer(cur, mfr, "tr-3") })

	expectAbort(t, "transfer not found", func() { acceptTransfer(cur, dist, "missing") })
	expectAbort(t, "transfer not found", func() { rejectTransfer(cur, dist, "missing") })
	expectAbort(t, "transfer not found", func() { cancelTransfer(cur, mfr, "missing") })

	// Finished transfers are immutable and their audit trails are complete.
	if transfer, _ := GetTransfer("tr-2"); transfer.Status != TransferRejected || !transfer.AcceptedAt.IsZero() {
		t.Errorf("rejected transfer was modified: %+v", transfer)
	}
	if transfer, _ := GetTransfer("tr-3"); transfer.Status != TransferCancelled {
		t.Errorf("cancelled transfer was modified: %+v", transfer)
	}
	if len(ListTransferAudit("tr-1")) != 2 || len(ListTransferAudit("tr-2")) != 2 || len(ListTransferAudit("tr-3")) != 2 {
		t.Error("rejected state transitions appended audit records")
	}

	senderPosition, _ := GetInventory("mfr-1", "batch-1")
	if senderPosition.Available != 600 || senderPosition.Reserved != 0 {
		t.Errorf("expected sender 600/0, got %d/%d", senderPosition.Available, senderPosition.Reserved)
	}
	recipientPosition, _ := GetInventory("dist-1", "batch-1")
	if recipientPosition.Available != 400 {
		t.Errorf("expected recipient 400 available, got %d", recipientPosition.Available)
	}
}

func TestInventoryReadsAreCopies(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)
	initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)

	position, _ := GetInventory("mfr-1", "batch-1")
	position.Available = 999999
	position.Reserved = 0
	position.OrganizationID = "dist-1"
	listed := ListInventoryByOrganization("mfr-1")
	listed[0].Available = 999999
	stored, _ := GetInventory("mfr-1", "batch-1")
	if stored.Available != 600 || stored.Reserved != 400 || stored.OrganizationID != "mfr-1" {
		t.Error("caller modified inventory through a returned value")
	}
	if again := ListInventoryByOrganization("mfr-1"); again[0].Available != 600 {
		t.Error("inventory slice aliases stored state")
	}

	transfer, _ := GetTransfer("tr-1")
	transfer.Status = TransferAccepted
	transfer.Quantity = 1
	transferList := ListTransfersByOrganization("mfr-1")
	transferList[0].Status = TransferAccepted
	storedTransfer, _ := GetTransfer("tr-1")
	if storedTransfer.Status != TransferPending || storedTransfer.Quantity != 400 {
		t.Error("caller modified a transfer through a returned value")
	}
	if again := ListTransfersByOrganization("mfr-1"); again[0].Status != TransferPending {
		t.Error("transfer slice aliases stored state")
	}

	audit := ListTransferAudit("tr-1")
	audit[0].Action = AuditTransferAccepted
	audit[0].OrganizationID = "dist-1"
	if again := ListTransferAudit("tr-1"); again[0].Action != AuditTransferInitiated ||
		again[0].OrganizationID != "mfr-1" {
		t.Error("caller modified the audit trail through a returned value")
	}

	if _, exists := GetInventory("missing", "batch-1"); exists {
		t.Error("unknown organization reported inventory")
	}
	if _, exists := GetTransfer("missing"); exists {
		t.Error("unknown transfer reported as existing")
	}
	if len(ListTransfersByOrganization("missing")) != 0 {
		t.Error("unknown organization reported transfers")
	}
	if len(ListTransferAudit("missing")) != 0 {
		t.Error("unknown transfer reported audit records")
	}
}

func TestInventoryConservationAcrossTransfers(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	pharmacy := testAddress("pharmacy-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)
	mustActiveOrg(cur, t, reg, "pharm-1", Pharmacy, pharmacy)

	// Manufacturer to distributor, accepted.
	initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)
	acceptTransfer(cur, dist, "tr-1")
	// Distributor to pharmacy, accepted.
	initiateTransfer(cur, dist, "tr-2", "batch-1", "dist-1", "pharm-1", 250)
	acceptTransfer(cur, pharmacy, "tr-2")
	// Pharmacy back to distributor, left pending.
	initiateTransfer(cur, pharmacy, "tr-3", "batch-1", "pharm-1", "dist-1", 100)

	expected := map[string][2]int64{
		"mfr-1":   {600, 0},
		"dist-1":  {150, 0},
		"pharm-1": {150, 100},
	}
	var totalAvailable, totalReserved int64
	for orgID, want := range expected {
		position, exists := GetInventory(orgID, "batch-1")
		if !exists {
			t.Fatalf("missing inventory for %s", orgID)
		}
		if position.Available != want[0] || position.Reserved != want[1] {
			t.Errorf("%s: expected %d/%d, got %d/%d", orgID, want[0], want[1], position.Available, position.Reserved)
		}
		totalAvailable += position.Available
		totalReserved += position.Reserved
	}
	if totalAvailable+totalReserved != 1000 {
		t.Errorf("inventory not conserved: %d available + %d reserved", totalAvailable, totalReserved)
	}

	// Completing the pending transfer keeps the total unchanged.
	acceptTransfer(cur, dist, "tr-3")
	finalDist, _ := GetInventory("dist-1", "batch-1")
	finalPharmacy, _ := GetInventory("pharm-1", "batch-1")
	if finalDist.Available != 250 || finalDist.Reserved != 0 {
		t.Errorf("expected distributor 250/0, got %d/%d", finalDist.Available, finalDist.Reserved)
	}
	if finalPharmacy.Available != 150 || finalPharmacy.Reserved != 0 {
		t.Errorf("expected pharmacy 150/0, got %d/%d", finalPharmacy.Available, finalPharmacy.Reserved)
	}
	if sum := finalDist.Available + finalPharmacy.Available + 600; sum != 1000 {
		t.Errorf("inventory not conserved after completion: %d", sum)
	}
}

func TestIssueRecall(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	registerBatch(cur, mfr, "batch-2", "prod-1", "LOT-2", dateStr(-10), dateStr(100), 500)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)

	issueRecall(cur, reg, "recall-1", "batch-1", " Contamination detected ", RecallSeverityHigh)

	recall, exists := GetRecall("recall-1")
	if !exists {
		t.Fatal("issued recall not found")
	}
	if recall.BatchID != "batch-1" || recall.Reason != "Contamination detected" {
		t.Fatalf("unexpected recall data: %+v", recall)
	}
	if recall.Severity != RecallSeverityHigh || recall.Status != RecallActive {
		t.Errorf("unexpected status or severity: %+v", recall)
	}
	if recall.IssuedBy != reg || recall.IssuedAt.IsZero() {
		t.Errorf("issuance not recorded: %+v", recall)
	}
	if !recall.ClearedAt.IsZero() || recall.ClearedBy != address("") {
		t.Error("active recall carries clearance data")
	}

	if active, exists := ActiveRecallForBatch("batch-1"); !exists || active.ID != "recall-1" {
		t.Error("active recall not indexed for the batch")
	}
	if batch, _ := GetBatch("batch-1"); !batch.Recalled {
		t.Error("batch recall flag not set on issuance")
	}
	if len(ListRecallsByBatch("batch-1")) != 1 {
		t.Error("recall not recorded in batch history")
	}

	expectAbort(t, "unauthorized: regulator only", func() {
		issueRecall(cur, mfr, "recall-2", "batch-1", "Vendor recall", RecallSeverityLow)
	})
	expectAbort(t, "unauthorized: regulator only", func() {
		issueRecall(cur, dist, "recall-2", "batch-2", "Vendor recall", RecallSeverityLow)
	})
	expectAbort(t, "batch not found", func() {
		issueRecall(cur, reg, "recall-2", "missing-batch", "Vendor recall", RecallSeverityLow)
	})
	expectAbort(t, "invalid recall ID", func() {
		issueRecall(cur, reg, "", "batch-2", "Vendor recall", RecallSeverityLow)
	})
	expectAbort(t, "invalid recall reason", func() {
		issueRecall(cur, reg, "recall-2", "batch-2", "   ", RecallSeverityLow)
	})
	expectAbort(t, "invalid recall severity", func() {
		issueRecall(cur, reg, "recall-2", "batch-2", "Vendor recall", RecallSeverity("Catastrophic"))
	})
	expectAbort(t, "duplicate recall ID", func() {
		issueRecall(cur, reg, "recall-1", "batch-2", "Vendor recall", RecallSeverityLow)
	})

	if _, exists := GetRecall("recall-2"); exists {
		t.Error("rejected recall issuance was stored")
	}
	if len(ListRecallsByBatch("batch-2")) != 0 {
		t.Error("rejected recall issuance was recorded in history")
	}

	audit := recallAuditAs(cur, reg, "recall-1")
	if len(audit) != 1 || audit[0].Action != AuditRecallIssued ||
		audit[0].OrganizationID != "" || audit[0].Wallet != reg || audit[0].Timestamp.IsZero() {
		t.Errorf("unexpected recall audit trail: %+v", audit)
	}
}

func TestDuplicateActiveRecallPrevented(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	registerBatch(cur, mfr, "batch-2", "prod-1", "LOT-2", dateStr(-10), dateStr(100), 500)

	issueRecall(cur, reg, "recall-1", "batch-1", "Subpotent lots", RecallSeverityMedium)
	expectAbort(t, "batch already has an active recall", func() {
		issueRecall(cur, reg, "recall-2", "batch-1", "Second reason", RecallSeverityCritical)
	})

	// A different batch may carry its own active recall.
	issueRecall(cur, reg, "recall-2", "batch-2", "Labelling error", RecallSeverityLow)
	if active, exists := ActiveRecallForBatch("batch-2"); !exists || active.ID != "recall-2" {
		t.Error("second batch did not get its own active recall")
	}

	// Once cleared, the same batch may be recalled again.
	clearRecall(cur, reg, "recall-1")
	issueRecall(cur, reg, "recall-3", "batch-1", "Repeat finding", RecallSeverityHigh)

	history := ListRecallsByBatch("batch-1")
	if len(history) != 2 {
		t.Fatalf("expected two historical recalls, got %+v", history)
	}
	if history[0].ID != "recall-1" || history[0].Status != RecallCleared {
		t.Errorf("unexpected first recall: %+v", history[0])
	}
	if history[1].ID != "recall-3" || history[1].Status != RecallActive {
		t.Errorf("unexpected second recall: %+v", history[1])
	}
}

func TestRecallBlocksNewTransfers(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)

	issueRecall(cur, reg, "recall-1", "batch-1", "Contamination", RecallSeverityCritical)

	expectAbort(t, "batch is under recall", func() {
		initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)
	})
	if _, exists := GetTransfer("tr-1"); exists {
		t.Error("blocked transfer was stored")
	}
	position, _ := GetInventory("mfr-1", "batch-1")
	if position.Available != 1000 || position.Reserved != 0 {
		t.Errorf("blocked transfer changed inventory: %d/%d", position.Available, position.Reserved)
	}

	clearRecall(cur, reg, "recall-1")
	initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)
	if _, exists := GetTransfer("tr-1"); !exists {
		t.Error("transfer still blocked after the recall was cleared")
	}
}

func TestRecallBlocksPendingTransferAcceptance(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)

	initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)
	issueRecall(cur, reg, "recall-1", "batch-1", "Contamination", RecallSeverityCritical)

	expectAbort(t, "batch is under recall", func() { acceptTransfer(cur, dist, "tr-1") })

	transfer, _ := GetTransfer("tr-1")
	if transfer.Status != TransferPending {
		t.Errorf("recall silently changed transfer status to %s", transfer.Status)
	}
	position, _ := GetInventory("mfr-1", "batch-1")
	if position.Available != 600 || position.Reserved != 400 {
		t.Errorf("blocked acceptance changed inventory: %d/%d", position.Available, position.Reserved)
	}
	if _, exists := GetInventory("dist-1", "batch-1"); exists {
		t.Error("blocked acceptance credited the recipient")
	}

	// Ordinary unwinding still works for an active sender.
	cancelTransfer(cur, mfr, "tr-1")
	position, _ = GetInventory("mfr-1", "batch-1")
	if position.Available != 1000 || position.Reserved != 0 {
		t.Errorf("cancellation under recall did not restore inventory: %d/%d", position.Available, position.Reserved)
	}
}

func TestResolveRecalledTransfer(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)

	initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)
	issueRecall(cur, reg, "recall-1", "batch-1", "Contamination", RecallSeverityCritical)

	expectAbort(t, "unauthorized: regulator only", func() { resolveRecalledTransfer(cur, mfr, "tr-1") })
	expectAbort(t, "unauthorized: regulator only", func() { resolveRecalledTransfer(cur, dist, "tr-1") })
	expectAbort(t, "transfer not found", func() { resolveRecalledTransfer(cur, reg, "missing") })

	resolveRecalledTransfer(cur, reg, "tr-1")

	transfer, _ := GetTransfer("tr-1")
	if transfer.Status != TransferCancelled {
		t.Errorf("expected Cancelled, got %s", transfer.Status)
	}
	if transfer.CancelledBy != reg || transfer.CancelledAt.IsZero() {
		t.Errorf("regulator resolution not recorded: %+v", transfer)
	}
	position, _ := GetInventory("mfr-1", "batch-1")
	if position.Available != 1000 || position.Reserved != 0 {
		t.Errorf("resolution did not restore sender inventory: %d/%d", position.Available, position.Reserved)
	}
	if _, exists := GetInventory("dist-1", "batch-1"); exists {
		t.Error("resolution credited the recipient")
	}

	audit := ListTransferAudit("tr-1")
	if len(audit) != 2 || audit[1].Action != AuditTransferRecallResolved ||
		audit[1].OrganizationID != "" || audit[1].Wallet != reg {
		t.Errorf("unexpected audit trail: %+v", audit)
	}

	expectAbort(t, "transfer is not pending", func() { resolveRecalledTransfer(cur, reg, "tr-1") })

	// Outside an active recall the override refuses to act.
	clearRecall(cur, reg, "recall-1")
	initiateTransfer(cur, mfr, "tr-2", "batch-1", "mfr-1", "dist-1", 400)
	expectAbort(t, "batch is not under recall", func() { resolveRecalledTransfer(cur, reg, "tr-2") })
}

func TestRecallResolutionWithSuspendedSender(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)

	initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)
	issueRecall(cur, reg, "recall-1", "batch-1", "Contamination", RecallSeverityCritical)
	suspend(cur, reg, "mfr-1")

	// The suspended sender cannot perform ordinary organization actions...
	expectAbort(t, "organization is not active", func() { cancelTransfer(cur, mfr, "tr-1") })
	// ...and the recipient cannot take custody of a recalled batch.
	expectAbort(t, "batch is under recall", func() { acceptTransfer(cur, dist, "tr-1") })

	// The regulator override unwinds it anyway.
	resolveRecalledTransfer(cur, reg, "tr-1")
	position, _ := GetInventory("mfr-1", "batch-1")
	if position.Available != 1000 || position.Reserved != 0 {
		t.Errorf("suspended sender inventory not restored: %d/%d", position.Available, position.Reserved)
	}
	if _, exists := GetInventory("dist-1", "batch-1"); exists {
		t.Error("resolution credited the recipient")
	}
	if sum := position.Available + position.Reserved; sum != 1000 {
		t.Errorf("inventory not conserved: %d", sum)
	}
}

func TestRecallAcknowledgementAuthorization(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	pharmacy := testAddress("pharmacy-wallet")
	stranger := testAddress("stranger-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)
	mustActiveOrg(cur, t, reg, "pharm-1", Pharmacy, pharmacy)
	issueRecall(cur, reg, "recall-1", "batch-1", "Contamination", RecallSeverityHigh)

	acknowledgeRecall(cur, mfr, "recall-1")

	acks := recallAcksAs(cur, reg, "recall-1")
	if len(acks) != 1 {
		t.Fatalf("expected one acknowledgement, got %+v", acks)
	}
	if acks[0].OrganizationID != "mfr-1" || acks[0].Wallet != mfr || acks[0].AcknowledgedAt.IsZero() {
		t.Errorf("unexpected acknowledgement: %+v", acks[0])
	}

	expectAbort(t, "recall already acknowledged", func() { acknowledgeRecall(cur, mfr, "recall-1") })
	expectAbort(t, "organization is not affected by this recall", func() { acknowledgeRecall(cur, pharmacy, "recall-1") })
	expectAbort(t, "unauthorized: registered organization only", func() { acknowledgeRecall(cur, stranger, "recall-1") })
	expectAbort(t, "recall not found", func() { acknowledgeRecall(cur, dist, "missing") })

	clearRecall(cur, reg, "recall-1")
	expectAbort(t, "recall is not active", func() { acknowledgeRecall(cur, dist, "recall-1") })

	if len(recallAuditAs(cur, reg, "recall-1")) != 3 {
		t.Errorf("expected issued, acknowledged and cleared audit records, got %+v", recallAuditAs(cur, reg, "recall-1"))
	}
}

func TestRecallResponseReconciliation(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	pharmacy := testAddress("pharmacy-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)
	mustActiveOrg(cur, t, reg, "pharm-1", Pharmacy, pharmacy)

	initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)
	acceptTransfer(cur, dist, "tr-1")
	issueRecall(cur, reg, "recall-1", "batch-1", "Contamination", RecallSeverityCritical)

	// Manufacturer holds 600 and accounts for 595 of them.
	submitRecallResponse(cur, mfr, "recall-1", 500, 20, 50, 25)
	responses := recallResponsesAs(cur, reg, "recall-1")
	if len(responses) != 1 {
		t.Fatalf("expected one response, got %+v", responses)
	}
	first := responses[0]
	if first.OrganizationID != "mfr-1" || first.Wallet != mfr || first.SubmittedAt.IsZero() {
		t.Errorf("unexpected response identity: %+v", first)
	}
	if first.LedgerHolding != 600 {
		t.Errorf("expected ledger holding 600, got %d", first.LedgerHolding)
	}
	if first.Quarantined != 500 || first.DispensedBeforeRecall != 20 || first.Damaged != 50 || first.Returned != 25 {
		t.Errorf("reported quantities not preserved: %+v", first)
	}
	if first.Unreconciled != 5 {
		t.Errorf("expected unreconciled 5, got %d", first.Unreconciled)
	}

	expectAbort(t, "recall response already submitted", func() {
		submitRecallResponse(cur, mfr, "recall-1", 600, 0, 0, 0)
	})
	expectAbort(t, "invalid response quantity", func() {
		submitRecallResponse(cur, dist, "recall-1", -1, 0, 0, 0)
	})
	expectAbort(t, "invalid response quantity", func() {
		submitRecallResponse(cur, dist, "recall-1", 0, -5, 0, 0)
	})
	expectAbort(t, "organization is not affected by this recall", func() {
		submitRecallResponse(cur, pharmacy, "recall-1", 0, 0, 0, 0)
	})

	// A suspended holder can still report; the claim is recorded, not verified.
	suspend(cur, reg, "dist-1")
	submitRecallResponse(cur, dist, "recall-1", 450, 0, 0, 0)

	responses = recallResponsesAs(cur, reg, "recall-1")
	if len(responses) != 2 {
		t.Fatalf("expected two responses, got %+v", responses)
	}
	over := responses[1]
	if over.LedgerHolding != 400 {
		t.Errorf("expected distributor ledger holding 400, got %d", over.LedgerHolding)
	}
	if over.Unreconciled != -50 {
		t.Errorf("expected negative unreconciled -50 for an over-report, got %d", over.Unreconciled)
	}

	audit := recallAuditAs(cur, reg, "recall-1")
	var responseAudits int
	for _, record := range audit {
		if record.Action == AuditRecallResponseSubmitted {
			responseAudits++
		}
	}
	if responseAudits != 2 {
		t.Errorf("expected two response audit records, got %d", responseAudits)
	}
}

func TestClearRecallAuthorizationAndHistory(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	issueRecall(cur, reg, "recall-1", "batch-1", "Contamination", RecallSeverityHigh)

	expectAbort(t, "unauthorized: regulator only", func() { clearRecall(cur, mfr, "recall-1") })
	expectAbort(t, "recall not found", func() { clearRecall(cur, reg, "missing") })

	clearRecall(cur, reg, "recall-1")

	recall, exists := GetRecall("recall-1")
	if !exists {
		t.Fatal("cleared recall record was erased")
	}
	if recall.Status != RecallCleared {
		t.Errorf("expected Cleared, got %s", recall.Status)
	}
	if recall.ClearedBy != reg || recall.ClearedAt.IsZero() {
		t.Errorf("clearance not recorded: %+v", recall)
	}
	if recall.Reason != "Contamination" || recall.Severity != RecallSeverityHigh || recall.IssuedBy != reg {
		t.Errorf("clearance altered the original recall record: %+v", recall)
	}

	expectAbort(t, "recall is not active", func() { clearRecall(cur, reg, "recall-1") })

	if _, exists := ActiveRecallForBatch("batch-1"); exists {
		t.Error("cleared recall still reported as active")
	}
	if batch, _ := GetBatch("batch-1"); batch.Recalled {
		t.Error("batch recall flag not cleared")
	}
	history := ListRecallsByBatch("batch-1")
	if len(history) != 1 || history[0].Status != RecallCleared {
		t.Errorf("cleared recall missing from history: %+v", history)
	}

	audit := recallAuditAs(cur, reg, "recall-1")
	if len(audit) != 2 || audit[0].Action != AuditRecallIssued || audit[1].Action != AuditRecallCleared {
		t.Errorf("unexpected recall audit trail: %+v", audit)
	}
	if audit[1].Wallet != reg {
		t.Errorf("clearance audit lacks the regulator wallet: %+v", audit[1])
	}
}

func TestPublicVerificationWithRecall(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)

	before, _ := GetBatchVerification("batch-1")
	if before.Recalled || before.ActiveRecallID != "" || len(before.RecallHistory) != 0 {
		t.Errorf("unexpected recall data before issuance: %+v", before)
	}

	issueRecall(cur, reg, "recall-1", "batch-1", "Contamination detected", RecallSeverityCritical)

	active, exists := GetBatchVerification("batch-1")
	if !exists {
		t.Fatal("public verification unavailable")
	}
	if !active.Recalled {
		t.Error("active recall not reflected in public verification")
	}
	if active.ActiveRecallID != "recall-1" || active.RecallReason != "Contamination detected" ||
		active.RecallSeverity != RecallSeverityCritical || active.RecallIssuedBy != reg {
		t.Errorf("unexpected active recall detail: %+v", active)
	}
	if active.RecallIssuedAt.IsZero() {
		t.Error("active recall issuance timestamp not exposed")
	}
	if len(active.RecallHistory) != 1 || active.RecallHistory[0].Status != RecallActive {
		t.Errorf("unexpected recall history: %+v", active.RecallHistory)
	}

	clearRecall(cur, reg, "recall-1")

	cleared, _ := GetBatchVerification("batch-1")
	if cleared.Recalled || cleared.ActiveRecallID != "" || cleared.RecallReason != "" {
		t.Errorf("cleared recall still reported as active: %+v", cleared)
	}
	if cleared.RecallSeverity != RecallSeverity("") {
		t.Errorf("cleared verification kept an active severity: %+v", cleared)
	}
	if len(cleared.RecallHistory) != 1 {
		t.Fatalf("cleared recall missing from public history: %+v", cleared.RecallHistory)
	}
	if cleared.RecallHistory[0].Status != RecallCleared || cleared.RecallHistory[0].ClearedBy != reg {
		t.Errorf("unexpected cleared history entry: %+v", cleared.RecallHistory[0])
	}
	if cleared.RecallHistory[0].Reason != "Contamination detected" {
		t.Error("public history lost the original recall reason")
	}
	if cleared.Expired {
		t.Error("in-date batch reported as expired")
	}
}

func TestRecallReadsAreCopies(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	issueRecall(cur, reg, "recall-1", "batch-1", "Contamination", RecallSeverityHigh)
	acknowledgeRecall(cur, mfr, "recall-1")
	submitRecallResponse(cur, mfr, "recall-1", 900, 50, 25, 25)

	recall, _ := GetRecall("recall-1")
	recall.Status = RecallCleared
	recall.Reason = "tampered"
	history := ListRecallsByBatch("batch-1")
	history[0].Severity = RecallSeverityLow
	stored, _ := GetRecall("recall-1")
	if stored.Status != RecallActive || stored.Reason != "Contamination" || stored.Severity != RecallSeverityHigh {
		t.Error("caller modified a recall through a returned value")
	}

	acks := recallAcksAs(cur, reg, "recall-1")
	acks[0].OrganizationID = "dist-1"
	acks[0].Wallet = address("")
	freshAcks := recallAcksAs(cur, reg, "recall-1")
	if freshAcks[0].OrganizationID != "mfr-1" || freshAcks[0].Wallet != mfr {
		t.Error("caller modified an acknowledgement through a returned value")
	}

	responses := recallResponsesAs(cur, reg, "recall-1")
	responses[0].Quarantined = 0
	responses[0].Unreconciled = 0
	freshResponses := recallResponsesAs(cur, reg, "recall-1")
	if freshResponses[0].Quarantined != 900 || freshResponses[0].Unreconciled != 0 {
		t.Errorf("caller modified a response through a returned value: %+v", freshResponses[0])
	}

	verification, _ := GetBatchVerification("batch-1")
	verification.RecallHistory[0].Status = RecallCleared
	verification.Recalled = false
	freshVerification, _ := GetBatchVerification("batch-1")
	if freshVerification.RecallHistory[0].Status != RecallActive || !freshVerification.Recalled {
		t.Error("caller modified public verification state through a returned value")
	}

	if _, exists := GetRecall("missing"); exists {
		t.Error("unknown recall reported as existing")
	}
	if len(ListRecallsByBatch("missing")) != 0 {
		t.Error("unknown batch reported recalls")
	}
	if len(recallAcksAs(cur, reg, "missing")) != 0 || len(recallResponsesAs(cur, reg, "missing")) != 0 {
		t.Error("unknown recall reported accountability records")
	}
	if _, exists := ActiveRecallForBatch("missing"); exists {
		t.Error("unknown batch reported an active recall")
	}
}

func TestInventoryConservationWithRecall(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	pharmacy := testAddress("pharmacy-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)
	mustActiveOrg(cur, t, reg, "pharm-1", Pharmacy, pharmacy)

	initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)
	acceptTransfer(cur, dist, "tr-1")
	initiateTransfer(cur, dist, "tr-2", "batch-1", "dist-1", "pharm-1", 250)
	acceptTransfer(cur, pharmacy, "tr-2")
	initiateTransfer(cur, pharmacy, "tr-3", "batch-1", "pharm-1", "dist-1", 100)

	issueRecall(cur, reg, "recall-1", "batch-1", "Contamination", RecallSeverityCritical)

	// New transfers and the pending one are blocked; the pending one is unwound.
	expectAbort(t, "batch is under recall", func() {
		initiateTransfer(cur, pharmacy, "tr-4", "batch-1", "pharm-1", "dist-1", 10)
	})
	resolveRecalledTransfer(cur, reg, "tr-3")

	expected := map[string][2]int64{
		"mfr-1":   {600, 0},
		"dist-1":  {150, 0},
		"pharm-1": {250, 0},
	}
	var total int64
	for orgID, want := range expected {
		position, exists := GetInventory(orgID, "batch-1")
		if !exists {
			t.Fatalf("missing inventory for %s", orgID)
		}
		if position.Available != want[0] || position.Reserved != want[1] {
			t.Errorf("%s: expected %d/%d, got %d/%d", orgID, want[0], want[1], position.Available, position.Reserved)
		}
		total += position.Available + position.Reserved
	}
	if total != 1000 {
		t.Errorf("inventory not conserved during recall: %d", total)
	}

	// After clearance commerce resumes and conservation still holds.
	clearRecall(cur, reg, "recall-1")
	initiateTransfer(cur, pharmacy, "tr-4", "batch-1", "pharm-1", "dist-1", 100)
	total = 0
	for _, orgID := range []string{"mfr-1", "dist-1", "pharm-1"} {
		position, _ := GetInventory(orgID, "batch-1")
		total += position.Available + position.Reserved
	}
	if total != 1000 {
		t.Errorf("inventory not conserved after clearance: %d", total)
	}
}

func TestRecallResponseReconciliationFormula(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 100)
	for _, batchID := range []string{"batch-2", "batch-3", "batch-4"} {
		registerBatch(cur, mfr, batchID, "prod-1", "LOT-"+batchID, dateStr(-10), dateStr(100), 100)
	}
	for _, recall := range []struct{ id, batchID string }{
		{"recall-1", "batch-1"},
		{"recall-2", "batch-2"},
		{"recall-3", "batch-3"},
		{"recall-4", "batch-4"},
	} {
		issueRecall(cur, reg, recall.id, recall.batchID, "Contamination", RecallSeverityHigh)
	}

	// Dispensed units count as accounted for: 80 + 20 reconciles 100 exactly.
	submitRecallResponse(cur, mfr, "recall-1", 80, 20, 0, 0)
	exact := recallResponsesAs(cur, reg, "recall-1")[0]
	if exact.LedgerHolding != 100 {
		t.Errorf("expected ledger holding 100, got %d", exact.LedgerHolding)
	}
	if exact.DispensedBeforeRecall != 20 {
		t.Errorf("expected dispensed 20, got %d", exact.DispensedBeforeRecall)
	}
	if exact.Unreconciled != 0 {
		t.Errorf("expected unreconciled 0, got %d", exact.Unreconciled)
	}

	// Accounting for more than the ledger records is a negative discrepancy.
	submitRecallResponse(cur, mfr, "recall-2", 90, 20, 0, 0)
	over := recallResponsesAs(cur, reg, "recall-2")[0]
	if over.Unreconciled != -10 {
		t.Errorf("expected unreconciled -10, got %d", over.Unreconciled)
	}

	// Accounting for less is a positive discrepancy.
	submitRecallResponse(cur, mfr, "recall-3", 70, 10, 0, 0)
	under := recallResponsesAs(cur, reg, "recall-3")[0]
	if under.Unreconciled != 20 {
		t.Errorf("expected unreconciled 20, got %d", under.Unreconciled)
	}

	// A total that cannot be represented is rejected, not wrapped.
	expectAbort(t, "response quantity overflow", func() {
		submitRecallResponse(cur, mfr, "recall-4", maxQuantity, 1, 0, 0)
	})
	if len(recallResponsesAs(cur, reg, "recall-4")) != 0 {
		t.Error("overflowing response was stored")
	}
	if len(recallAuditAs(cur, reg, "recall-4")) != 1 {
		t.Error("overflowing response was audited")
	}

	// Boundary values that do represent exactly are accepted.
	submitRecallResponse(cur, mfr, "recall-4", maxQuantity, 0, 0, 0)
	boundary := recallResponsesAs(cur, reg, "recall-4")[0]
	if boundary.Quarantined != maxQuantity || boundary.Unreconciled != 100-maxQuantity {
		t.Errorf("unexpected boundary response: %+v", boundary)
	}
}

func TestRegulatorAuditAttribution(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)

	initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)
	issueRecall(cur, reg, "recall-1", "batch-1", "Contamination", RecallSeverityCritical)
	resolveRecalledTransfer(cur, reg, "tr-1")
	acknowledgeRecall(cur, mfr, "recall-1")
	submitRecallResponse(cur, mfr, "recall-1", 600, 0, 0, 0)
	clearRecall(cur, reg, "recall-1")

	audit := recallAuditAs(cur, reg, "recall-1")
	if len(audit) != 4 {
		t.Fatalf("expected four recall audit records, got %+v", audit)
	}
	byAction := make(map[AuditAction]AuditRecord, len(audit))
	for _, record := range audit {
		byAction[record.Action] = record
	}

	// Regulator issuance: no organization attribution, regulator wallet.
	issued, ok := byAction[AuditRecallIssued]
	if !ok {
		t.Fatal("missing issuance audit record")
	}
	if issued.OrganizationID != "" || issued.Wallet != reg {
		t.Errorf("issuance attributed to the wrong actor: %+v", issued)
	}
	if issued.RecallID != "recall-1" || issued.TransferID != "" || issued.Timestamp.IsZero() {
		t.Errorf("issuance record has the wrong subject: %+v", issued)
	}

	// Regulator clearance: likewise.
	cleared, ok := byAction[AuditRecallCleared]
	if !ok {
		t.Fatal("missing clearance audit record")
	}
	if cleared.OrganizationID != "" || cleared.Wallet != reg {
		t.Errorf("clearance attributed to the wrong actor: %+v", cleared)
	}
	if cleared.RecallID != "recall-1" || cleared.Timestamp.IsZero() {
		t.Errorf("clearance record has the wrong subject: %+v", cleared)
	}

	// Regulator resolution of the pending transfer: no sender attribution.
	resolution := ListTransferAudit("tr-1")[1]
	if resolution.Action != AuditTransferRecallResolved {
		t.Fatalf("unexpected second transfer audit record: %+v", resolution)
	}
	if resolution.OrganizationID != "" || resolution.Wallet != reg {
		t.Errorf("resolution attributed to the wrong actor: %+v", resolution)
	}
	if resolution.TransferID != "tr-1" || resolution.Timestamp.IsZero() {
		t.Errorf("resolution record has the wrong subject: %+v", resolution)
	}

	// Organization actions keep their own attribution.
	acknowledgement, ok := byAction[AuditRecallAcknowledged]
	if !ok {
		t.Fatal("missing acknowledgement audit record")
	}
	if acknowledgement.OrganizationID != "mfr-1" || acknowledgement.Wallet != mfr {
		t.Errorf("acknowledgement lost its organization attribution: %+v", acknowledgement)
	}
	response, ok := byAction[AuditRecallResponseSubmitted]
	if !ok {
		t.Fatal("missing response audit record")
	}
	if response.OrganizationID != "mfr-1" || response.Wallet != mfr {
		t.Errorf("response lost its organization attribution: %+v", response)
	}

	// The transfer initiation record still names the sender organization.
	initiated := ListTransferAudit("tr-1")[0]
	if initiated.OrganizationID != "mfr-1" || initiated.Wallet != mfr {
		t.Errorf("initiation lost its organization attribution: %+v", initiated)
	}

	// No regulator action names any organization.
	for _, record := range audit {
		if record.Action == AuditRecallIssued || record.Action == AuditRecallCleared {
			if record.OrganizationID != "" {
				t.Errorf("regulator action attributed to an organization: %+v", record)
			}
		}
	}
}

func TestDetailedRecallReadsAreRegulatorOnly(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	stranger := testAddress("stranger-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)
	issueRecall(cur, reg, "recall-1", "batch-1", "Contamination", RecallSeverityHigh)
	acknowledgeRecall(cur, mfr, "recall-1")
	submitRecallResponse(cur, mfr, "recall-1", 900, 100, 0, 0)

	// The regulator can read all three detailed reports.
	if len(recallAcksAs(cur, reg, "recall-1")) != 1 {
		t.Error("regulator could not read acknowledgements")
	}
	if len(recallResponsesAs(cur, reg, "recall-1")) != 1 {
		t.Error("regulator could not read responses")
	}
	if len(recallAuditAs(cur, reg, "recall-1")) != 3 {
		t.Error("regulator could not read the recall audit trail")
	}

	// An affected, properly authorized organization still cannot.
	expectAbort(t, "unauthorized: regulator only", func() { recallAcksAs(cur, mfr, "recall-1") })
	expectAbort(t, "unauthorized: regulator only", func() { recallResponsesAs(cur, mfr, "recall-1") })
	expectAbort(t, "unauthorized: regulator only", func() { recallAuditAs(cur, mfr, "recall-1") })

	// Neither can an unrelated wallet.
	expectAbort(t, "unauthorized: regulator only", func() { recallAcksAs(cur, stranger, "recall-1") })
	expectAbort(t, "unauthorized: regulator only", func() { recallResponsesAs(cur, stranger, "recall-1") })
	expectAbort(t, "unauthorized: regulator only", func() { recallAuditAs(cur, stranger, "recall-1") })

	// Public recall facts stay open and need no wallet. BatchVerification has no
	// acknowledgement or response fields, so it still excludes organizational
	// reporting detail, while GetRecallOversight exposes that detail publicly.
	recall, exists := GetRecall("recall-1")
	if !exists || recall.Status != RecallActive || recall.Reason != "Contamination" {
		t.Errorf("public recall lookup failed: %+v", recall)
	}
	if len(ListRecallsByBatch("batch-1")) != 1 {
		t.Error("public recall history unavailable")
	}
	if active, exists := ActiveRecallForBatch("batch-1"); !exists || active.ID != "recall-1" {
		t.Error("public active-recall lookup failed")
	}
	verification, exists := GetBatchVerification("batch-1")
	if !exists {
		t.Fatal("public batch verification unavailable")
	}
	if !verification.Recalled || verification.ActiveRecallID != "recall-1" ||
		verification.RecallReason != "Contamination" {
		t.Errorf("verification did not report the active recall: %+v", verification)
	}
	if len(verification.RecallHistory) != 1 || verification.RecallHistory[0].Status != RecallActive {
		t.Errorf("verification did not report recall history: %+v", verification.RecallHistory)
	}
}

func TestGetRegulator(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	other := testAddress("other-regulator")
	resetState(reg)
	if got := GetRegulator(); got != reg {
		t.Errorf("GetRegulator() = %v, want %v", got, reg)
	}

	// The read does not depend on the caller.
	stranger := testAddress("stranger-wallet")
	testing.SetRealm(testing.NewUserRealm(stranger))
	if got := GetRegulator(); got != reg {
		t.Errorf("GetRegulator() as stranger = %v, want %v", got, reg)
	}

	// A regulator write does not change it.
	mfr := testAddress("mfr-wallet")
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 100)
	issueRecall(cur, reg, "recall-1", "batch-1", "Contamination", RecallSeverityHigh)
	if got := GetRegulator(); got != reg {
		t.Errorf("GetRegulator() after write = %v, want %v", got, reg)
	}

	// It follows state rather than a hardcoded value.
	resetState(other)
	if got := GetRegulator(); got != other {
		t.Errorf("GetRegulator() after reset = %v, want %v", got, other)
	}
}

func TestGetRecallOversight(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	dist := testAddress("dist-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	mustActiveOrg(cur, t, reg, "dist-1", Distributor, dist)
	initiateTransfer(cur, mfr, "tr-1", "batch-1", "mfr-1", "dist-1", 400)
	issueRecall(cur, reg, "recall-1", "batch-1", "Contamination", RecallSeverityHigh)
	acknowledgeRecall(cur, mfr, "recall-1")
	submitRecallResponse(cur, mfr, "recall-1", 900, 50, 25, 25)

	// Public read: no actAs wrapper and no realm handle.
	oversight, ok := GetRecallOversight("recall-1")
	if !ok {
		t.Fatal("GetRecallOversight reported a known recall as missing")
	}
	if oversight.Recall.ID != "recall-1" || oversight.Recall.BatchID != "batch-1" ||
		oversight.Recall.Status != RecallActive || oversight.Recall.Reason != "Contamination" {
		t.Errorf("unexpected recall: %+v", oversight.Recall)
	}
	if len(oversight.Acknowledgements) != 1 {
		t.Fatalf("expected one acknowledgement, got %d", len(oversight.Acknowledgements))
	}
	ack := oversight.Acknowledgements[0]
	if ack.RecallID != "recall-1" || ack.OrganizationID != "mfr-1" || ack.Wallet != mfr || ack.AcknowledgedAt.IsZero() {
		t.Errorf("unexpected acknowledgement: %+v", ack)
	}
	if len(oversight.Responses) != 1 {
		t.Fatalf("expected one response, got %d", len(oversight.Responses))
	}
	response := oversight.Responses[0]
	if response.OrganizationID != "mfr-1" || response.Wallet != mfr || response.LedgerHolding != 1000 ||
		response.Quarantined != 900 || response.DispensedBeforeRecall != 50 || response.Damaged != 25 ||
		response.Returned != 25 || response.Unreconciled != 0 || response.SubmittedAt.IsZero() {
		t.Errorf("unexpected response: %+v", response)
	}

	// Only recall audit entries are returned; the transfer audit entry is excluded.
	if len(oversight.Audit) != 3 {
		t.Fatalf("expected three recall audit entries, got %d: %+v", len(oversight.Audit), oversight.Audit)
	}
	wantActions := []AuditAction{AuditRecallIssued, AuditRecallAcknowledged, AuditRecallResponseSubmitted}
	for i, want := range wantActions {
		if oversight.Audit[i].Action != want || oversight.Audit[i].RecallID != "recall-1" {
			t.Errorf("audit[%d] = %+v, want action %s", i, oversight.Audit[i], want)
		}
	}
	if oversight.Audit[0].OrganizationID != "" || oversight.Audit[0].Wallet != reg {
		t.Errorf("issue audit entry lost regulator attribution: %+v", oversight.Audit[0])
	}
	if oversight.Audit[1].OrganizationID != "mfr-1" || oversight.Audit[1].Wallet != mfr {
		t.Errorf("acknowledgement audit entry lost organization attribution: %+v", oversight.Audit[1])
	}

	// Whitespace around the ID is trimmed.
	trimmed, ok := GetRecallOversight(" recall-1 ")
	if !ok || trimmed.Recall.ID != "recall-1" {
		t.Errorf("trimmed lookup failed: %+v, %v", trimmed.Recall, ok)
	}

	// Unknown and blank IDs are reported as missing.
	if _, ok := GetRecallOversight("missing"); ok {
		t.Error("unknown recall reported as existing")
	}
	if _, ok := GetRecallOversight("   "); ok {
		t.Error("blank recall ID reported as existing")
	}

	// Mutating returned values must not change realm state.
	oversight.Acknowledgements[0].OrganizationID = "dist-1"
	oversight.Responses[0].Quarantined = 0
	oversight.Audit[0].Action = AuditRecallCleared
	fresh, _ := GetRecallOversight("recall-1")
	if fresh.Acknowledgements[0].OrganizationID != "mfr-1" {
		t.Error("caller modified an acknowledgement through the oversight read")
	}
	if fresh.Responses[0].Quarantined != 900 {
		t.Error("caller modified a response through the oversight read")
	}
	if fresh.Audit[0].Action != AuditRecallIssued {
		t.Error("caller modified an audit entry through the oversight read")
	}
}

func TestGetRecallOversightAfterClear(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	issueRecall(cur, reg, "recall-1", "batch-1", "Contamination", RecallSeverityHigh)
	acknowledgeRecall(cur, mfr, "recall-1")
	clearRecall(cur, reg, "recall-1")

	oversight, ok := GetRecallOversight("recall-1")
	if !ok {
		t.Fatal("cleared recall reported as missing")
	}
	if oversight.Recall.Status != RecallCleared {
		t.Errorf("expected cleared status, got %s", oversight.Recall.Status)
	}
	if oversight.Recall.ClearedAt.IsZero() || oversight.Recall.ClearedBy != reg {
		t.Errorf("clearance fields not set: %+v", oversight.Recall)
	}
	if len(oversight.Acknowledgements) != 1 || oversight.Acknowledgements[0].OrganizationID != "mfr-1" {
		t.Errorf("acknowledgement lost after clearance: %+v", oversight.Acknowledgements)
	}
	if len(oversight.Audit) != 3 {
		t.Fatalf("expected issue, acknowledgement, and clear audit entries, got %d", len(oversight.Audit))
	}
	if oversight.Audit[2].Action != AuditRecallCleared || oversight.Audit[2].RecallID != "recall-1" {
		t.Errorf("clearance audit entry missing: %+v", oversight.Audit[2])
	}
}

func TestGetRecallOversightEmpty(cur realm, t *testing.T) {
	reg := testAddress("regulator")
	mfr := testAddress("mfr-wallet")
	resetState(reg)
	seedManufacturerBatch(cur, t, reg, mfr, "batch-1", 1000)
	issueRecall(cur, reg, "recall-1", "batch-1", "Contamination", RecallSeverityHigh)

	oversight, ok := GetRecallOversight("recall-1")
	if !ok {
		t.Fatal("known recall reported as missing")
	}
	if oversight.Acknowledgements == nil || len(oversight.Acknowledgements) != 0 {
		t.Errorf("expected non-nil empty acknowledgements, got %#v", oversight.Acknowledgements)
	}
	if oversight.Responses == nil || len(oversight.Responses) != 0 {
		t.Errorf("expected non-nil empty responses, got %#v", oversight.Responses)
	}
	if oversight.Audit == nil || len(oversight.Audit) != 1 {
		t.Fatalf("expected exactly the issue audit entry, got %#v", oversight.Audit)
	}
	if oversight.Audit[0].Action != AuditRecallIssued || oversight.Audit[0].RecallID != "recall-1" {
		t.Errorf("unexpected audit entry: %+v", oversight.Audit[0])
	}
}
