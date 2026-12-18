package feed

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	testutils "gno.land/p/nt/testutils/v0"
)

// The externally callable boundary accepts only the injected realm and
// primitive values. Interfaces, callbacks, realm values, and bankers cannot be
// passed through these signatures.
var (
	_ func(realm)                              = ClaimAdmin
	_ func(realm, address)                     = AddSubmitter
	_ func(realm, address)                     = RemoveSubmitter
	_ func(realm, string, int64, uint8)        = SubmitPrice
	_ func(realm, string, string)              = SubmitResult
	_ func(string) (int64, uint8, int64, bool) = GetPrice
	_ func(string) (string, int64, bool)       = GetResult
	_ func() []address                         = GetSubmitters
	_ func(string) int64                       = GetLatestHeight
	_ func(string) string                      = Render
)

const (
	testRealmPath = "gno.land/r/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/feed"
	testHeight    = int64(1000)
)

// maxInt64 pins the largest accepted observation so the even count median
// guard can be driven to its overflow branch.
const maxInt64 = int64(9223372036854775807)

var (
	adminUser = testutils.TestAddress("admin")

	// relayUsers has nine entries: eight fill the observation window and the
	// ninth drives eviction.
	relayUsers = []address{
		testutils.TestAddress("r0"),
		testutils.TestAddress("r1"),
		testutils.TestAddress("r2"),
		testutils.TestAddress("r3"),
		testutils.TestAddress("r4"),
		testutils.TestAddress("r5"),
		testutils.TestAddress("r6"),
		testutils.TestAddress("r7"),
		testutils.TestAddress("r8"),
	}
)

func resetFeedState() {
	admin = address("")
	submitters = avl.Tree{}
	prices = avl.Tree{}
	results = avl.Tree{}
}

func claimAdminAs(cur realm, claimer address) {
	testing.SetRealm(testing.NewUserRealm(claimer))
	ClaimAdmin(cross(cur))
}

func addSubmitterAs(cur realm, submitter address) {
	testing.SetRealm(testing.NewUserRealm(adminUser))
	AddSubmitter(cross(cur), submitter)
}

func removeSubmitterAs(cur realm, submitter address) {
	testing.SetRealm(testing.NewUserRealm(adminUser))
	RemoveSubmitter(cross(cur), submitter)
}

func submitPriceAs(cur realm, submitter address, height int64, symbol string, value int64, decimals uint8) {
	testing.SetHeight(height)
	testing.SetRealm(testing.NewUserRealm(submitter))
	SubmitPrice(cross(cur), symbol, value, decimals)
}

func submitResultAs(cur realm, submitter address, height int64, matchID string, outcome string) {
	testing.SetHeight(height)
	testing.SetRealm(testing.NewUserRealm(submitter))
	SubmitResult(cross(cur), matchID, outcome)
}

func assertPanic(t *testing.T, want string, fn func()) {
	t.Helper()
	if got := revive(fn); got != want {
		t.Fatalf("panic %v, want %q", got, want)
	}
}

// revive only wraps crossing calls, so panics from non-crossing helpers and
// pure reads need this plain recover.
func assertSameRealmPanic(t *testing.T, want string, fn func()) {
	t.Helper()
	defer func() {
		if got := recover(); got != want {
			t.Fatalf("panic %v, want %q", got, want)
		}
	}()
	fn()
}

func storedObservations(symbol string) []Observation {
	book, ok := prices.Get(symbol).(PriceData)
	if !ok {
		return nil
	}
	return book.Observations
}

func storedResult(matchID string) (MatchResult, bool) {
	result, ok := results.Get(matchID).(MatchResult)
	return result, ok
}

func TestClaimAdminSetsCallerOnce(cur realm, t *testing.T) {
	resetFeedState()
	claimAdminAs(cur, adminUser)
	if admin != adminUser {
		t.Fatalf("admin %v, want %v", admin, adminUser)
	}

	assertPanic(t, "admin already claimed", func() { claimAdminAs(cur, adminUser) })
	assertPanic(t, "admin already claimed", func() { claimAdminAs(cur, relayUsers[0]) })
	if admin != adminUser {
		t.Fatalf("admin after reclaims %v, want %v", admin, adminUser)
	}
}

func TestClaimAdminRequiresDirectUserCall(cur realm, t *testing.T) {
	resetFeedState()
	testing.SetRealm(testing.NewCodeRealm(testRealmPath))
	assertPanic(t, "direct user call required", func() { ClaimAdmin(cross(cur)) })
	if admin != address("") {
		t.Fatalf("admin claimed by contract call: %v", admin)
	}
}

func TestDirectUserCallGuardRejectsForgedRealm(t *testing.T) {
	caller := relayUsers[0]
	user := testing.MakeRealm(caller, "", testing.OriginRealm())
	fake := testing.MakeRealm(caller, testRealmPath, user)
	if fake.IsCurrent() || !fake.Previous().IsUserCall() {
		t.Fatal("test premise failed: forged realm must be non-current with a user caller")
	}

	assertSameRealmPanic(t, "direct user call required", func() { requireDirectUserCall(0, fake) })
}

func TestAddSubmitterRequiresAdmin(cur realm, t *testing.T) {
	resetFeedState()
	assertPanic(t, "admin only", func() { addSubmitterAs(cur, relayUsers[0]) })

	claimAdminAs(cur, adminUser)
	testing.SetRealm(testing.NewUserRealm(relayUsers[0]))
	assertPanic(t, "admin only", func() { AddSubmitter(cross(cur), relayUsers[1]) })
	if submitters.Size() != 0 {
		t.Fatalf("submitters after rejected adds %d, want 0", submitters.Size())
	}
}

func TestAddSubmitterValidatesAddressAndDuplicates(cur realm, t *testing.T) {
	resetFeedState()
	claimAdminAs(cur, adminUser)

	assertPanic(t, "invalid submitter address", func() { addSubmitterAs(cur, address("not-an-address")) })
	addSubmitterAs(cur, relayUsers[0])
	assertPanic(t, "submitter already registered", func() { addSubmitterAs(cur, relayUsers[0]) })

	list := GetSubmitters()
	if len(list) != 1 || list[0] != relayUsers[0] {
		t.Fatalf("submitters %v, want only %v", list, relayUsers[0])
	}
}

func TestRemoveSubmitter(cur realm, t *testing.T) {
	resetFeedState()
	claimAdminAs(cur, adminUser)
	assertPanic(t, "submitter not registered", func() { removeSubmitterAs(cur, relayUsers[0]) })

	addSubmitterAs(cur, relayUsers[0])
	addSubmitterAs(cur, relayUsers[1])
	removeSubmitterAs(cur, relayUsers[0])

	list := GetSubmitters()
	if len(list) != 1 || list[0] != relayUsers[1] {
		t.Fatalf("submitters after removal %v, want only %v", list, relayUsers[1])
	}
	assertPanic(t, "submitter not registered", func() { removeSubmitterAs(cur, relayUsers[0]) })
	assertPanic(t, "unregistered submitter", func() {
		submitPriceAs(cur, relayUsers[0], testHeight, "BTC", 1, 6)
	})
}

func TestSubmitPriceRequiresRegisteredSubmitter(cur realm, t *testing.T) {
	resetFeedState()
	assertPanic(t, "unregistered submitter", func() {
		submitPriceAs(cur, relayUsers[0], testHeight, "BTC", 50000, 6)
	})
	if prices.Size() != 0 {
		t.Fatalf("prices after rejected submit %d, want 0", prices.Size())
	}

	claimAdminAs(cur, adminUser)
	addSubmitterAs(cur, relayUsers[0])
	submitPriceAs(cur, relayUsers[0], testHeight, "BTC", 50000, 6)
	if prices.Size() != 1 {
		t.Fatalf("prices after accepted submit %d, want 1", prices.Size())
	}

	testing.SetRealm(testing.NewUserRealm(relayUsers[1]))
	assertPanic(t, "unregistered submitter", func() { SubmitPrice(cross(cur), "BTC", 50000, 6) })
}

func TestSubmitPriceRequiresDirectUserCall(cur realm, t *testing.T) {
	resetFeedState()
	claimAdminAs(cur, adminUser)
	addSubmitterAs(cur, relayUsers[0])
	testing.SetRealm(testing.NewCodeRealm(testRealmPath))

	assertPanic(t, "direct user call required", func() { SubmitPrice(cross(cur), "BTC", 50000, 6) })
	assertPanic(t, "direct user call required", func() { SubmitResult(cross(cur), "match-a", "home") })
	if prices.Size() != 0 || results.Size() != 0 {
		t.Fatalf("rejected cross realm calls stored state: %d %d", prices.Size(), results.Size())
	}
}

func TestSubmitPriceValidatesInputs(cur realm, t *testing.T) {
	resetFeedState()
	claimAdminAs(cur, adminUser)
	addSubmitterAs(cur, relayUsers[0])

	tests := []struct {
		name     string
		symbol   string
		value    int64
		decimals uint8
		want     string
	}{
		{"empty symbol", "", 1, 6, "invalid symbol"},
		{"lowercase symbol", "btc", 1, 6, "invalid symbol"},
		{"oversized symbol", "ABCDEFGHIJKLMNOPQ", 1, 6, "invalid symbol"},
		{"symbol with hyphen", "BTC-USD", 1, 6, "invalid symbol"},
		{"symbol with space", "BTC USD", 1, 6, "invalid symbol"},
		{"zero value", "BTC", 0, 6, "invalid value"},
		{"negative value", "BTC", -1, 6, "invalid value"},
		{"decimals above 18", "BTC", 1, 19, "invalid decimals"},
		{"largest decimals", "BTC", 1, 255, "invalid decimals"},
	}

	testing.SetHeight(testHeight)
	testing.SetRealm(testing.NewUserRealm(relayUsers[0]))
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			assertPanic(t, tt.want, func() {
				SubmitPrice(cross(cur), tt.symbol, tt.value, tt.decimals)
			})
		})
	}
	if prices.Size() != 0 {
		t.Fatalf("rejected submissions stored state: %d", prices.Size())
	}

	validSymbols := []string{"A", "0", "BTC", "BTC2", "ABCDEFGHIJKLMNOP"}
	for i, symbol := range validSymbols {
		submitPriceAs(cur, relayUsers[0], testHeight+int64(i), symbol, int64(i+1), uint8(i))
		median, decimals, height, ok := GetPrice(symbol)
		if !ok || median != int64(i+1) || decimals != uint8(i) || height != testHeight+int64(i) {
			t.Fatalf("GetPrice(%q) = %d %d %d %v, want %d %d %d true", symbol, median, decimals, height, ok, i+1, i, testHeight+int64(i))
		}
	}
	if prices.Size() != len(validSymbols) {
		t.Fatalf("prices %d, want %d", prices.Size(), len(validSymbols))
	}
}

func TestSubmitResultValidatesInputs(cur realm, t *testing.T) {
	resetFeedState()
	claimAdminAs(cur, adminUser)
	addSubmitterAs(cur, relayUsers[0])

	tests := []struct {
		name    string
		matchID string
		outcome string
		want    string
	}{
		{"short match id", "abc", "home", "invalid match id"},
		{"oversized match id", strings.Repeat("m", 65), "home", "invalid match id"},
		{"uppercase match id", "MATCH1", "home", "invalid match id"},
		{"underscore match id", "match_1", "home", "invalid match id"},
		{"match id with space", "match 1", "home", "invalid match id"},
		{"empty outcome", "match-one", "", "invalid outcome"},
		{"oversized outcome", "match-one", strings.Repeat("o", 33), "invalid outcome"},
		{"uppercase outcome", "match-one", "HOME", "invalid outcome"},
		{"digit outcome", "match-one", "home1", "invalid outcome"},
		{"underscore outcome", "match-one", "post_poned", "invalid outcome"},
	}

	testing.SetHeight(testHeight)
	testing.SetRealm(testing.NewUserRealm(relayUsers[0]))
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			assertPanic(t, tt.want, func() {
				SubmitResult(cross(cur), tt.matchID, tt.outcome)
			})
		})
	}
	if results.Size() != 0 {
		t.Fatalf("rejected submissions stored state: %d", results.Size())
	}

	validCases := []struct {
		matchID string
		outcome string
	}{
		{"abcd", "-"},
		{strings.Repeat("a", 64), strings.Repeat("b", 32)},
		{"match01", "post-poned"},
	}
	for i, tt := range validCases {
		submitResultAs(cur, relayUsers[0], testHeight+int64(i), tt.matchID, tt.outcome)
		outcome, height, ok := GetResult(tt.matchID)
		if !ok || outcome != tt.outcome || height != testHeight+int64(i) {
			t.Fatalf("GetResult(%q) = %q %d %v, want %q %d true", tt.matchID, outcome, height, ok, tt.outcome, testHeight+int64(i))
		}
	}
	if results.Size() != len(validCases) {
		t.Fatalf("results %d, want %d", results.Size(), len(validCases))
	}
}

func TestSubmitResultStoredOnce(cur realm, t *testing.T) {
	resetFeedState()
	claimAdminAs(cur, adminUser)
	addSubmitterAs(cur, relayUsers[0])
	addSubmitterAs(cur, relayUsers[1])

	submitResultAs(cur, relayUsers[0], testHeight, "match-one", "home")
	stored, ok := storedResult("match-one")
	if !ok || stored.Outcome != "home" || stored.Submitter != relayUsers[0] || stored.Height != testHeight {
		t.Fatalf("stored result %+v, %v; want home by %v at %d", stored, ok, relayUsers[0], testHeight)
	}

	testing.SetHeight(testHeight + 1)
	testing.SetRealm(testing.NewUserRealm(relayUsers[1]))
	assertPanic(t, "result already stored", func() { SubmitResult(cross(cur), "match-one", "away") })

	outcome, height, ok := GetResult("match-one")
	if !ok || outcome != "home" || height != testHeight {
		t.Fatalf("result after rejection %q %d %v, want home %d true", outcome, height, ok, testHeight)
	}
	if results.Size() != 1 {
		t.Fatalf("results %d, want 1", results.Size())
	}
}

func TestMedianAcrossSubmitters(cur realm, t *testing.T) {
	t.Run("odd count", func(t *testing.T) {
		resetFeedState()
		claimAdminAs(cur, adminUser)
		for i := 0; i < 3; i++ {
			addSubmitterAs(cur, relayUsers[i])
		}
		submitPriceAs(cur, relayUsers[0], testHeight, "BTC", 100, 6)
		submitPriceAs(cur, relayUsers[1], testHeight+1, "BTC", 400, 6)
		submitPriceAs(cur, relayUsers[2], testHeight+2, "BTC", 200, 6)

		median, decimals, height, ok := GetPrice("BTC")
		if !ok || median != 200 || decimals != 6 || height != testHeight+2 {
			t.Fatalf("GetPrice = %d %d %d %v, want 200 6 %d true", median, decimals, height, ok, testHeight+2)
		}
		if latest := GetLatestHeight("BTC"); latest != testHeight+2 {
			t.Fatalf("latest height %d, want %d", latest, testHeight+2)
		}
	})

	t.Run("even count", func(t *testing.T) {
		resetFeedState()
		claimAdminAs(cur, adminUser)
		for i := 0; i < 2; i++ {
			addSubmitterAs(cur, relayUsers[i])
		}
		submitPriceAs(cur, relayUsers[0], testHeight, "BTC", 100, 6)
		submitPriceAs(cur, relayUsers[1], testHeight+1, "BTC", 301, 6)

		median, decimals, height, ok := GetPrice("BTC")
		if !ok || median != 200 || decimals != 6 || height != testHeight+1 {
			t.Fatalf("GetPrice = %d %d %d %v, want 200 6 %d true", median, decimals, height, ok, testHeight+1)
		}
	})

	t.Run("four submitters", func(t *testing.T) {
		resetFeedState()
		claimAdminAs(cur, adminUser)
		for i := 0; i < 4; i++ {
			addSubmitterAs(cur, relayUsers[i])
			submitPriceAs(cur, relayUsers[i], testHeight+int64(i), "ETH", int64(10*(i+1)), 6)
		}

		median, _, _, ok := GetPrice("ETH")
		if !ok || median != 25 {
			t.Fatalf("GetPrice median %d %v, want 25 true", median, ok)
		}
	})

	t.Run("median overflow guard", func(t *testing.T) {
		resetFeedState()
		claimAdminAs(cur, adminUser)
		addSubmitterAs(cur, relayUsers[0])
		addSubmitterAs(cur, relayUsers[1])
		submitPriceAs(cur, relayUsers[0], testHeight, "BTC", maxInt64, 6)
		submitPriceAs(cur, relayUsers[1], testHeight, "BTC", maxInt64, 6)

		assertSameRealmPanic(t, "median overflow", func() { GetPrice("BTC") })
		if latest := GetLatestHeight("BTC"); latest != testHeight {
			t.Fatalf("latest height %d, want %d", latest, testHeight)
		}
	})
}

func TestSubmitPriceReplacesSameSubmitterObservation(cur realm, t *testing.T) {
	resetFeedState()
	claimAdminAs(cur, adminUser)
	addSubmitterAs(cur, relayUsers[0])

	submitPriceAs(cur, relayUsers[0], testHeight, "BTC", 100, 6)
	submitPriceAs(cur, relayUsers[0], testHeight+5, "BTC", 150, 8)

	observations := storedObservations("BTC")
	if len(observations) != 1 {
		t.Fatalf("observations %d, want 1", len(observations))
	}
	observation := observations[0]
	if observation.Submitter != relayUsers[0] || observation.Value != 150 || observation.Decimals != 8 || observation.Height != testHeight+5 {
		t.Fatalf("observation %+v, want submitter %v value 150 decimals 8 height %d", observation, relayUsers[0], testHeight+5)
	}
	if latest := GetLatestHeight("BTC"); latest != testHeight+5 {
		t.Fatalf("latest height %d, want %d", latest, testHeight+5)
	}
}

func TestSubmitPriceEvictsStalestAtCapacity(cur realm, t *testing.T) {
	resetFeedState()
	claimAdminAs(cur, adminUser)
	for i := 0; i < 9; i++ {
		addSubmitterAs(cur, relayUsers[i])
		submitPriceAs(cur, relayUsers[i], testHeight+int64(i), "BTC", int64(100+i), 6)
	}

	observations := storedObservations("BTC")
	if len(observations) != 8 {
		t.Fatalf("observation window %d, want 8", len(observations))
	}
	for _, observation := range observations {
		if observation.Submitter == relayUsers[0] {
			t.Fatal("stalest observation was not evicted")
		}
	}

	median, decimals, height, ok := GetPrice("BTC")
	if !ok || median != 104 || decimals != 6 || height != testHeight+5 {
		t.Fatalf("GetPrice = %d %d %d %v, want 104 6 %d true", median, decimals, height, ok, testHeight+5)
	}
	if latest := GetLatestHeight("BTC"); latest != testHeight+8 {
		t.Fatalf("latest height %d, want %d", latest, testHeight+8)
	}

	submitPriceAs(cur, relayUsers[0], testHeight+9, "BTC", 999, 6)
	observations = storedObservations("BTC")
	if len(observations) != 8 {
		t.Fatalf("observation window after refill %d, want 8", len(observations))
	}
	for _, observation := range observations {
		if observation.Submitter == relayUsers[1] {
			t.Fatal("next stalest observation was not evicted")
		}
		if observation.Submitter == relayUsers[0] && (observation.Value != 999 || observation.Height != testHeight+9) {
			t.Fatalf("refilled observation %+v, want value 999 at height %d", observation, testHeight+9)
		}
	}
	if latest := GetLatestHeight("BTC"); latest != testHeight+9 {
		t.Fatalf("latest height after refill %d, want %d", latest, testHeight+9)
	}
}

func TestReadsReportUnknownKeys(cur realm, t *testing.T) {
	resetFeedState()

	median, decimals, height, ok := GetPrice("BTC")
	if ok || median != 0 || decimals != 0 || height != 0 {
		t.Fatalf("unknown symbol price %d %d %d %v", median, decimals, height, ok)
	}
	if latest := GetLatestHeight("BTC"); latest != 0 {
		t.Fatalf("unknown symbol latest height %d, want 0", latest)
	}
	outcome, height, ok := GetResult("no-such-match")
	if ok || outcome != "" || height != 0 {
		t.Fatalf("unknown match result %q %d %v", outcome, height, ok)
	}
	if list := GetSubmitters(); len(list) != 0 {
		t.Fatalf("submitters %v, want empty", list)
	}
}

func TestGetSubmittersReturnsSortedList(cur realm, t *testing.T) {
	resetFeedState()
	claimAdminAs(cur, adminUser)
	addSubmitterAs(cur, relayUsers[2])
	addSubmitterAs(cur, relayUsers[0])
	addSubmitterAs(cur, relayUsers[1])
	removeSubmitterAs(cur, relayUsers[1])

	list := GetSubmitters()
	if len(list) != 2 {
		t.Fatalf("submitters %v, want two entries", list)
	}
	for i := 1; i < len(list); i++ {
		if list[i-1] >= list[i] {
			t.Fatalf("submitters not sorted: %v", list)
		}
	}
	found := 0
	for _, want := range []address{relayUsers[0], relayUsers[2]} {
		for _, got := range list {
			if got == want {
				found++
				break
			}
		}
	}
	if found != 2 {
		t.Fatalf("submitters %v, want %v and %v", list, relayUsers[0], relayUsers[2])
	}
}

func TestRenderListsPricesAndResults(cur realm, t *testing.T) {
	resetFeedState()
	if view := Render(""); !strings.Contains(view, "No symbols yet") {
		t.Fatalf("empty feed render %q", view)
	}

	claimAdminAs(cur, adminUser)
	addSubmitterAs(cur, relayUsers[0])
	addSubmitterAs(cur, relayUsers[1])
	submitPriceAs(cur, relayUsers[0], testHeight, "BTC", 50000, 6)
	submitPriceAs(cur, relayUsers[1], testHeight+1, "BTC", 60000, 6)
	submitPriceAs(cur, relayUsers[0], testHeight+2, "ETH", 3000, 6)
	submitResultAs(cur, relayUsers[0], testHeight+3, "match-one", "home")

	view := Render("")
	for _, want := range []string{"# Feed", "## Prices", "BTC", "ETH", "55000", "## Results", "match-one", "home"} {
		if !strings.Contains(view, want) {
			t.Fatalf("render %q missing %q", view, want)
		}
	}

	symbolView := Render("BTC")
	for _, want := range []string{"# BTC", "55000", relayUsers[0].String(), relayUsers[1].String()} {
		if !strings.Contains(symbolView, want) {
			t.Fatalf("symbol render %q missing %q", symbolView, want)
		}
	}

	if view := Render("btc"); !strings.Contains(view, "not found") {
		t.Fatalf("lowercase route render %q", view)
	}
	if view := Render("NOPE"); !strings.Contains(view, "not found") {
		t.Fatalf("unknown symbol render %q", view)
	}
}
