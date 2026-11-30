package lineagefork

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/urequire/v0"
)

const testAddr = "g1gmh3z93ctrrvvmx5p33y6laaqd0fk9mz5ypyt8"

func resetState() {
	works = map[int64]*Work{}
	workIDs = map[string]int64{}
	forks = map[int64]*Fork{}
	forkIDs = map[string]int64{}
	children = map[int64][]int64{}
	nextWork = 1
	nextFork = 1
}

func TestRegisterWork(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	owner := address(testAddr)
	testing.SetOriginCaller(owner)
	path := "gno.land/r/" + testAddr + "/parent/v1"
	id := RegisterWork(cross(cur), path, "A parent realm", "Gno realm", "parent.gno")
	if id != 1 {
		t.Fatalf("expected id 1, got %d", id)
	}
	w := works[1]
	if w.Path != path || w.Owner != testAddr || w.Title != "A parent realm" || w.Fee != 0 {
		t.Fatalf("unexpected work: %#v", w)
	}
	if w.Height < 0 {
		t.Fatal("height must be recorded")
	}
	if workIDs[path] != 1 {
		t.Fatal("path index missing")
	}
}

func TestRegisterWorkRejectsNonOwner(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	testing.SetOriginCaller(testutils.TestAddress("someone-else"))
	path := "gno.land/r/" + testAddr + "/parent/v1"
	urequire.AbortsWithMessage(t, cur, "palimpsest: work path is not in your namespace", func() {
		RegisterWork(cross(cur), path, "Stolen", "Gno realm", "")
	})
}

func TestRegisterWorkRejectsNamedNamespace(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	testing.SetOriginCaller(address(testAddr))
	urequire.AbortsWithMessage(t, cur, "palimpsest: work path must be an address-namespaced realm path", func() {
		RegisterWork(cross(cur), "gno.land/r/famous/parent", "Named", "", "")
	})
}

func TestRegisterWorkRejectsDuplicate(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	testing.SetOriginCaller(address(testAddr))
	path := "gno.land/r/" + testAddr + "/parent/v1"
	RegisterWork(cross(cur), path, "First", "", "")
	urequire.AbortsWithMessage(t, cur, "palimpsest: work already registered", func() {
		RegisterWork(cross(cur), path, "Second", "", "")
	})
}

func TestRegisterWorkRejectsEmptyTitle(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	testing.SetOriginCaller(address(testAddr))
	urequire.AbortsWithMessage(t, cur, "palimpsest: invalid title, medium or file manifest length", func() {
		RegisterWork(cross(cur), "gno.land/r/"+testAddr+"/x", "", "", "")
	})
}

func TestSetTerms(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	path := "gno.land/r/" + testAddr + "/parent/v1"
	testing.SetOriginCaller(address(testAddr))
	RegisterWork(cross(cur), path, "Parent", "Gno realm", "")
	SetTerms(cross(cur), path, 250)
	if FeeOf(path) != 250 {
		t.Fatalf("expected fee 250, got %d", FeeOf(path))
	}
	SetTerms(cross(cur), path, 0)
	if FeeOf(path) != 0 {
		t.Fatal("fee must be resettable to zero")
	}
}

func TestSetTermsRejectsStranger(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	path := "gno.land/r/" + testAddr + "/parent/v1"
	testing.SetOriginCaller(address(testAddr))
	RegisterWork(cross(cur), path, "Parent", "", "")
	testing.SetOriginCaller(testutils.TestAddress("stranger"))
	urequire.AbortsWithMessage(t, cur, "palimpsest: only the work owner may set terms", func() {
		SetTerms(cross(cur), path, 999)
	})
}

func TestSetTermsRejectsNegative(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	path := "gno.land/r/" + testAddr + "/parent/v1"
	testing.SetOriginCaller(address(testAddr))
	RegisterWork(cross(cur), path, "Parent", "", "")
	urequire.AbortsWithMessage(t, cur, "palimpsest: fee cannot be negative", func() {
		SetTerms(cross(cur), path, -1)
	})
}

func TestSetTermsRejectsUnknownWork(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	testing.SetOriginCaller(address(testAddr))
	urequire.AbortsWithMessage(t, cur, "palimpsest: unknown work", func() {
		SetTerms(cross(cur), "gno.land/r/"+testAddr+"/missing", 10)
	})
}

const realmPkg = "gno.land/r/g1gmh3z93ctrrvvmx5p33y6laaqd0fk9mz5ypyt8/palimpsest/v1"
const hashA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

func fundRealm() {
	testing.IssueCoins(chain.PackageAddress(realmPkg), chain.Coins{{"ugnot", 1_000_000}})
}

func TestRegisterForkPaysAuthor(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	fundRealm()
	owner := address(testAddr)
	forker := testutils.TestAddress("forker")
	parent := "gno.land/r/" + testAddr + "/parent/v1"
	child := "gno.land/r/" + forker.String() + "/remix/v1"
	testing.SetOriginCaller(owner)
	RegisterWork(cross(cur), parent, "Parent", "Gno realm", "")
	SetTerms(cross(cur), parent, 250)
	before := banker.NewReadonlyBanker().GetCoins(owner).AmountOf("ugnot")
	testing.SetRealm(testing.NewUserRealm(forker))
	testing.SetOriginCaller(forker)
	testing.SetOriginSend(chain.Coins{{"ugnot", 250}})
	id := RegisterFork(cross(cur), parent, child, hashA)
	if id != 1 {
		t.Fatalf("expected fork id 1, got %d", id)
	}
	f := ForkOf(id)
	if f.ParentPath != parent || f.ChildPath != child || f.Forker != forker.String() || f.FeePaid != 250 {
		t.Fatalf("unexpected fork: %#v", f)
	}
	after := banker.NewReadonlyBanker().GetCoins(owner).AmountOf("ugnot")
	if after-before != 250 {
		t.Fatalf("author received %d, want 250", after-before)
	}
	if len(children[1]) != 1 || children[1][0] != 1 {
		t.Fatal("child index missing")
	}
}

func TestRegisterForkRejectsOverpay(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	fundRealm()
	owner := address(testAddr)
	forker := testutils.TestAddress("forker2")
	parent := "gno.land/r/" + testAddr + "/parent/v1"
	child := "gno.land/r/" + forker.String() + "/remix/v1"
	testing.SetOriginCaller(owner)
	RegisterWork(cross(cur), parent, "Parent", "", "")
	SetTerms(cross(cur), parent, 100)
	testing.SetRealm(testing.NewUserRealm(forker))
	testing.SetOriginCaller(forker)
	testing.SetOriginSend(chain.Coins{{"ugnot", 101}})
	urequire.AbortsWithMessage(t, cur, "palimpsest: attached fee does not match work terms", func() {
		RegisterFork(cross(cur), parent, child, hashA)
	})
}

func TestRegisterForkRejectsUnderpay(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	fundRealm()
	owner := address(testAddr)
	forker := testutils.TestAddress("forker3")
	parent := "gno.land/r/" + testAddr + "/parent/v1"
	child := "gno.land/r/" + forker.String() + "/remix/v1"
	testing.SetOriginCaller(owner)
	RegisterWork(cross(cur), parent, "Parent", "", "")
	SetTerms(cross(cur), parent, 100)
	testing.SetRealm(testing.NewUserRealm(forker))
	testing.SetOriginCaller(forker)
	testing.SetOriginSend(chain.Coins{{"ugnot", 99}})
	urequire.AbortsWithMessage(t, cur, "palimpsest: attached fee does not match work terms", func() {
		RegisterFork(cross(cur), parent, child, hashA)
	})
}

func TestRegisterForkAllowsFreeRegistration(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	owner := address(testAddr)
	forker := testutils.TestAddress("forker4")
	parent := "gno.land/r/" + testAddr + "/parent/v1"
	child := "gno.land/r/" + forker.String() + "/remix/v1"
	testing.SetOriginCaller(owner)
	RegisterWork(cross(cur), parent, "Parent", "", "")
	testing.SetRealm(testing.NewUserRealm(forker))
	testing.SetOriginCaller(forker)
	testing.SetOriginSend(chain.Coins{})
	id := RegisterFork(cross(cur), parent, child, hashA)
	if ForkOf(id).FeePaid != 0 {
		t.Fatal("free fork must record zero fee")
	}
}

func TestRegisterForkRejectsDuplicateChild(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	owner := address(testAddr)
	forker := testutils.TestAddress("forker5")
	parent := "gno.land/r/" + testAddr + "/parent/v1"
	child := "gno.land/r/" + forker.String() + "/remix/v1"
	testing.SetOriginCaller(owner)
	RegisterWork(cross(cur), parent, "Parent", "", "")
	testing.SetRealm(testing.NewUserRealm(forker))
	testing.SetOriginCaller(forker)
	testing.SetOriginSend(chain.Coins{})
	RegisterFork(cross(cur), parent, child, hashA)
	urequire.AbortsWithMessage(t, cur, "palimpsest: child already registered", func() {
		RegisterFork(cross(cur), parent, child, hashA)
	})
}

func TestRegisterForkRejectsBadHash(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	owner := address(testAddr)
	forker := testutils.TestAddress("forker6")
	parent := "gno.land/r/" + testAddr + "/parent/v1"
	testing.SetOriginCaller(owner)
	RegisterWork(cross(cur), parent, "Parent", "", "")
	testing.SetRealm(testing.NewUserRealm(forker))
	testing.SetOriginCaller(forker)
	testing.SetOriginSend(chain.Coins{})
	urequire.AbortsWithMessage(t, cur, "palimpsest: source hash must be 64 lowercase hex characters", func() {
		RegisterFork(cross(cur), parent, "gno.land/r/"+forker.String()+"/remix/v1", strings.Repeat("A", 64))
	})
}

func TestRegisterForkRejectsForeignChildNamespace(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	owner := address(testAddr)
	forker := testutils.TestAddress("forker7")
	parent := "gno.land/r/" + testAddr + "/parent/v1"
	testing.SetOriginCaller(owner)
	RegisterWork(cross(cur), parent, "Parent", "", "")
	testing.SetRealm(testing.NewUserRealm(forker))
	testing.SetOriginCaller(forker)
	testing.SetOriginSend(chain.Coins{})
	urequire.AbortsWithMessage(t, cur, "palimpsest: child path is not in your namespace", func() {
		RegisterFork(cross(cur), parent, "gno.land/r/"+testAddr+"/not-yours", hashA)
	})
}

func TestRegisterForkRejectsUnknownParent(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	forker := testutils.TestAddress("forker8")
	testing.SetRealm(testing.NewUserRealm(forker))
	testing.SetOriginCaller(forker)
	testing.SetOriginSend(chain.Coins{})
	urequire.AbortsWithMessage(t, cur, "palimpsest: unknown parent work", func() {
		RegisterFork(cross(cur), "gno.land/r/"+testAddr+"/missing", "gno.land/r/"+forker.String()+"/remix/v1", hashA)
	})
}

func setupRegisteredFork(cur realm) (string, string) {
	resetState()
	owner := address(testAddr)
	forker := testutils.TestAddress("jsonforker")
	parent := "gno.land/r/" + testAddr + "/parent/v1"
	child := "gno.land/r/" + forker.String() + "/remix/v1"
	testing.SetOriginCaller(owner)
	RegisterWork(cross(cur), parent, "JSON \"Parent\"", "Gno realm", "parent.gno,second.gno")
	SetTerms(cross(cur), parent, 7)
	testing.SetRealm(testing.NewUserRealm(forker))
	testing.SetOriginCaller(forker)
	testing.SetOriginSend(chain.Coins{{"ugnot", 7}})
	fundRealm()
	RegisterFork(cross(cur), parent, child, hashA)
	return parent, child
}

func TestJSONReads(cur realm, t *testing.T) {
	defer resetState()
	parent, child := setupRegisteredFork(cur)
	wj := WorkJSON(1)
	if !strings.Contains(wj, "\"title\":\"JSON \\\"Parent\\\"\"") || !strings.Contains(wj, "\"fee\":7") {
		t.Fatalf("unexpected work JSON: %s", wj)
	}
	fj := ForkJSON(1)
	if !strings.Contains(fj, "\"child\":") || !strings.Contains(fj, "\"hash\":\"") || !strings.Contains(fj, "\"fee\":7") {
		t.Fatalf("unexpected fork JSON: %s", fj)
	}
	cj := CatalogJSON()
	if !strings.HasPrefix(cj, "[{") || !strings.Contains(cj, "\"forks\":1") {
		t.Fatalf("unexpected catalog JSON: %s", cj)
	}
	ch := ChildrenJSON(1)
	if !strings.Contains(ch, "\"id\":1") || !strings.Contains(ch, child) {
		t.Fatalf("unexpected children JSON: %s", ch)
	}
	lj := LineageJSON(child)
	if !strings.Contains(lj, "\"fork\":") || !strings.Contains(lj, "\"work\":") || !strings.Contains(lj, parent) {
		t.Fatalf("unexpected lineage JSON: %s", lj)
	}
	if FilesOf(parent) != "parent.gno,second.gno" {
		t.Fatal("file manifest must round-trip")
	}
}

func TestJSONUnknowns(cur realm, t *testing.T) {
	defer resetState()
	resetState()
	if WorkJSON(999) != "" || ForkJSON(999) != "" || LineageJSON("gno.land/r/x/y") != "" {
		t.Fatal("unknown records must return empty strings")
	}
	if CatalogJSON() != "[]" || ChildrenJSON(999) != "[]" || FilesOf("gno.land/r/x/y") != "" {
		t.Fatal("empty catalog/children/files must be well-formed")
	}
}
