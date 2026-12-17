package stoptagapp

import (
	"chain"
	"strconv"
	"strings"
	"testing"
)

const (
	testAdmin      = "g145f7amr4ekzzc7d4wmncxscnaqpzf8usct8x77"
	testDesk       = "g1lme3l869974txn3p6hx50k5vkd0daeu7knnygm"
	testMaintainer = "g1hy0feffpkdzhy5ck4659lezv8yycrsm52dxf5e"
	testInspector  = "g1r3s5suwkmst6zfca6s6uemm0t2t9qfm8dykzg2"
	testBorrower   = "g1zv3k0dt6jntqs74ezxj4rvhvh5qgu4w8urw43s"
	testAsset      = "av-tripod-01"
	realmPath      = "gno.land/r/g145f7amr4ekzzc7d4wmncxscnaqpzf8usct8x77/stoptag"
)

func resetTestState() {
	admin = ""
	desk = ""
	maintainer = ""
	inspector = ""
	deployedPath = ""
	assets = nil
}

func initializeTest() {
	initializeCore(address(testAdmin), address(testDesk), address(testMaintainer), address(testInspector), realmPath)
}

func configureRolesAs(caller, deskAddr, maintainerAddr, inspectorAddr string) {
	configureRolesCore(address(caller), address(deskAddr), address(maintainerAddr), address(inspectorAddr))
}

func registerTestAsset() {
	registerAssetAs(testAdmin, testAsset)
}

func registerAssetAs(caller, assetID string) {
	registerAssetCore(address(caller), assetID)
}

func issueTestAsset(revision int) {
	issueAssetAs(testDesk, testAsset, testBorrower, revision)
}

func issueAssetAs(caller, assetID, borrower string, revision int) {
	issueAssetCore(address(caller), assetID, address(borrower), revision)
}

func returnAssetAs(caller, assetID string, revision int, faultCode int) {
	returnAssetCore(address(caller), assetID, revision, faultCode)
}

func faultReturnTestAsset(revision int) {
	returnAssetAs(testBorrower, testAsset, revision, 7)
}

func reportFaultAs(caller, assetID string, revision int, faultCode int) {
	reportFaultCore(address(caller), assetID, revision, faultCode)
}

func repairTestAsset(revision int) {
	recordRepairAs(testMaintainer, testAsset, revision, 11)
}

func recordRepairAs(caller, assetID string, revision int, repairCode int) {
	recordRepairCore(address(caller), assetID, revision, repairCode)
}

func clearRepairAs(caller, assetID string, repairRevision int) {
	clearRepairCore(address(caller), assetID, repairRevision)
}

func setupHeldAsset() {
	resetTestState()
	initializeTest()
	registerTestAsset()
	issueTestAsset(1)
	faultReturnTestAsset(2)
}

func setupRepairRecordedAsset() {
	setupHeldAsset()
	repairTestAsset(3)
}

func assetForTest(t *testing.T, assetID string) Asset {
	a := findAsset(assetID)
	if a == nil {
		t.Fatalf("asset %s not registered", assetID)
	}
	return *a
}

func expectPanic(t *testing.T, fn func()) {
	panicked := false
	func() {
		defer func() {
			if recover() != nil {
				panicked = true
			}
		}()
		fn()
	}()
	if !panicked {
		t.Fatalf("expected panic")
	}
}

func TestScenario01NormalIssueReturn(t *testing.T) {
	resetTestState()
	initializeTest()
	registerTestAsset()
	issueTestAsset(1)

	a := assetForTest(t, testAsset)
	if a.Status != statusCheckedOut || a.Revision != 2 || a.Borrower != address(testBorrower) {
		t.Fatalf("unexpected checkout state: status=%d revision=%d borrower=%s", a.Status, a.Revision, a.Borrower.String())
	}

	returnAssetAs(testBorrower, testAsset, 2, 0)

	a = assetForTest(t, testAsset)
	if a.Status != statusAvailable || a.Revision != 3 || a.Borrower != "" {
		t.Fatalf("unexpected return state: status=%d revision=%d borrower=%s", a.Status, a.Revision, a.Borrower.String())
	}
}

func TestScenario02FaultReturnHoldsAndBlocksIssue(t *testing.T) {
	setupHeldAsset()

	a := assetForTest(t, testAsset)
	if a.Status != statusHeld || a.Revision != 3 || a.FaultCode != 7 {
		t.Fatalf("unexpected held state: status=%d revision=%d fault=%d", a.Status, a.Revision, a.FaultCode)
	}

	expectPanic(t, func() {
		issueAssetAs(testDesk, testAsset, testBorrower, 3)
	})

	a = assetForTest(t, testAsset)
	if a.Status != statusHeld || a.Revision != 3 {
		t.Fatalf("blocked issue changed state: status=%d revision=%d", a.Status, a.Revision)
	}
}

func TestScenario03RepairRecordedBlocksIssue(t *testing.T) {
	setupRepairRecordedAsset()

	a := assetForTest(t, testAsset)
	if a.Status != statusRepairRecorded || a.Revision != 4 || a.RepairRevision != 4 || a.Repairer != address(testMaintainer) {
		t.Fatalf("unexpected repair state: status=%d revision=%d repairRevision=%d repairer=%s", a.Status, a.Revision, a.RepairRevision, a.Repairer.String())
	}

	expectPanic(t, func() {
		issueAssetAs(testDesk, testAsset, testBorrower, 4)
	})

	a = assetForTest(t, testAsset)
	if a.Status != statusRepairRecorded || a.Revision != 4 {
		t.Fatalf("blocked issue changed state: status=%d revision=%d", a.Status, a.Revision)
	}
}

func TestScenario04NonBorrowerReturnRejected(t *testing.T) {
	resetTestState()
	initializeTest()
	registerTestAsset()
	issueTestAsset(1)

	expectPanic(t, func() {
		returnAssetAs(testInspector, testAsset, 2, 0)
	})
	expectPanic(t, func() {
		returnAssetAs(testBorrower, testAsset, 2, 100)
	})

	a := assetForTest(t, testAsset)
	if a.Status != statusCheckedOut || a.Revision != 2 || a.Borrower != address(testBorrower) {
		t.Fatalf("rejected return changed state: status=%d revision=%d borrower=%s", a.Status, a.Revision, a.Borrower.String())
	}
}

func TestScenario05UnauthorizedRepairRejected(t *testing.T) {
	setupHeldAsset()

	expectPanic(t, func() {
		recordRepairAs(testDesk, testAsset, 3, 11)
	})

	a := assetForTest(t, testAsset)
	if a.Status != statusHeld || a.Revision != 3 || a.RepairRevision != 0 {
		t.Fatalf("unauthorized repair changed state: status=%d revision=%d repairRevision=%d", a.Status, a.Revision, a.RepairRevision)
	}
}

func TestScenario06UnauthorizedClearanceRejected(t *testing.T) {
	setupRepairRecordedAsset()

	expectPanic(t, func() {
		clearRepairAs(testDesk, testAsset, 4)
	})

	a := assetForTest(t, testAsset)
	if a.Status != statusRepairRecorded || a.Revision != 4 || a.ClearedRevision != 0 {
		t.Fatalf("unauthorized clearance changed state: status=%d revision=%d cleared=%d", a.Status, a.Revision, a.ClearedRevision)
	}
}

func TestScenario07SameSignerClearanceRejected(t *testing.T) {
	setupRepairRecordedAsset()
	configureRolesAs(testAdmin, testDesk, testMaintainer, testMaintainer)

	expectPanic(t, func() {
		clearRepairAs(testMaintainer, testAsset, 4)
	})

	a := assetForTest(t, testAsset)
	if a.Status != statusRepairRecorded || a.Revision != 4 || a.ClearedRevision != 0 {
		t.Fatalf("self-clearance changed state: status=%d revision=%d cleared=%d", a.Status, a.Revision, a.ClearedRevision)
	}
}

func TestScenario08StaleIssueRejected(t *testing.T) {
	resetTestState()
	initializeTest()
	registerTestAsset()

	expectPanic(t, func() {
		issueAssetAs(testDesk, testAsset, testBorrower, 0)
	})

	a := assetForTest(t, testAsset)
	if a.Status != statusAvailable || a.Revision != 1 {
		t.Fatalf("stale issue changed state: status=%d revision=%d", a.Status, a.Revision)
	}

	expectPanic(t, func() {
		issueAssetAs(testDesk, testAsset, strings.ToUpper(testBorrower), 1)
	})
}

func TestScenario09SecondFaultInvalidatesPendingClearance(t *testing.T) {
	setupRepairRecordedAsset()
	reportFaultAs(testDesk, testAsset, 4, 9)

	a := assetForTest(t, testAsset)
	if a.Status != statusHeld || a.Revision != 5 || a.FaultCode != 9 || a.RepairRevision != 0 || a.Repairer != "" {
		t.Fatalf("second fault did not invalidate repair: status=%d revision=%d fault=%d repairRevision=%d repairer=%s", a.Status, a.Revision, a.FaultCode, a.RepairRevision, a.Repairer.String())
	}

	expectPanic(t, func() {
		clearRepairAs(testInspector, testAsset, 4)
	})

	a = assetForTest(t, testAsset)
	if a.Status != statusHeld || a.Revision != 5 {
		t.Fatalf("stale clearance changed state: status=%d revision=%d", a.Status, a.Revision)
	}
}

func TestScenario10DoubleIssueRejected(t *testing.T) {
	resetTestState()
	initializeTest()
	registerTestAsset()
	issueTestAsset(1)

	expectPanic(t, func() {
		issueAssetAs(testDesk, testAsset, testBorrower, 2)
	})

	a := assetForTest(t, testAsset)
	if a.Status != statusCheckedOut || a.Revision != 2 || a.Borrower != address(testBorrower) {
		t.Fatalf("double issue changed state: status=%d revision=%d borrower=%s", a.Status, a.Revision, a.Borrower.String())
	}
}

func TestScenario11BoundedHistoryAndAssetCap(t *testing.T) {
	resetTestState()
	initializeTest()
	registerTestAsset()

	revision := 1
	for cycle := 0; cycle < 5; cycle++ {
		issueTestAsset(revision)
		revision++
		returnAssetAs(testBorrower, testAsset, revision, 0)
		revision++
	}

	a := assetForTest(t, testAsset)
	if len(a.History) != maxHistory {
		t.Fatalf("history length %d != cap %d", len(a.History), maxHistory)
	}
	if a.History[0].Revision != revision-maxHistory+1 || a.History[len(a.History)-1].Revision != revision {
		t.Fatalf("history window mismatch: first=%d last=%d revision=%d", a.History[0].Revision, a.History[len(a.History)-1].Revision, revision)
	}

	for i := 1; i < maxAssets; i++ {
		registerAssetAs(testAdmin, "cap-"+strconv.Itoa(i))
	}
	if len(assets) != maxAssets {
		t.Fatalf("asset count %d != cap %d", len(assets), maxAssets)
	}
	expectPanic(t, func() {
		registerAssetAs(testAdmin, "cap-overflow")
	})
	if len(assets) != maxAssets {
		t.Fatalf("overflow registration changed asset count to %d", len(assets))
	}
}

func TestScenario12RenderReflectsClearedFlowAndDirectCallerRequired(t *testing.T) {
	setupRepairRecordedAsset()
	clearRepairAs(testInspector, testAsset, 4)
	issueTestAsset(5)

	a := assetForTest(t, testAsset)
	if a.Status != statusCheckedOut || a.Revision != 6 || a.ClearedRevision != 4 || a.ClearedBy != address(testInspector) {
		t.Fatalf("unexpected cleared flow state: status=%d revision=%d cleared=%d by=%s", a.Status, a.Revision, a.ClearedRevision, a.ClearedBy.String())
	}

	index := Render("")
	if !strings.Contains(index, "](/r/g145f7amr4ekzzc7d4wmncxscnaqpzf8usct8x77/stoptag:asset/"+testAsset+")") {
		t.Fatalf("index missing gnoweb asset link:\n%s", index)
	}

	page := Render("asset/" + testAsset)
	for _, want := range []string{"CHECKED_OUT", "repair-cleared", testInspector, "Updated:", "Recent transitions"} {
		if !strings.Contains(page, want) {
			t.Fatalf("render missing %q:\n%s", want, page)
		}
	}

	evilPath := "gno.land/r/evil/wrapper"
	evil := testing.MakeRealm(chain.PackageAddress(evilPath), evilPath, testing.OriginRealm())
	evilCur := testing.MakeRealm(chain.PackageAddress(realmPath), realmPath, evil)
	expectPanic(t, func() {
		directUser(0, evilCur)
	})
}
