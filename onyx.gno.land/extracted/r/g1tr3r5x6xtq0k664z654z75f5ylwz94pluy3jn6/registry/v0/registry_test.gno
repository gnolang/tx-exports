package registry

import (
	"strconv"
	"strings"
	"testing"
)

const (
	owner           = "g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6"
	other           = "g15ygc93p8uhne9nm2cj2l276rzfl0e00ryy65dv"
	missingEnvelope = "{\"v\":1,\"data\":null,\"next\":null}"
)

func TestOwnerPublishAndUpdate(cur realm, t *testing.T) {
	path := realmPrefix + owner + "/owner-flow/v0"
	testing.SetRealm(testing.NewUserRealm(address(other)))
	assertRejected(t, path, "caller does not own address namespace", func() {
		Publish(cross(cur), path, "Other manifest", "", "", "", "", "")
	})

	testing.SetRealm(testing.NewUserRealm(address(owner)))
	assertRejected(t, path, "manifest is missing", func() {
		Update(cross(cur), path, "Update before publish", "", "", "", "", "")
	})
	Publish(cross(cur), path, "First version", "GetTab.Amount=ugnot", "experimental", "GetTab.tabID=number", "", "")
	before := Lookup(path)
	if !strings.Contains(before, "\"publisher\":\""+owner+"\"") ||
		!strings.Contains(before, "\"description\":\"First version\"") {
		t.Fatalf("published manifest has wrong publisher or description: %s", before)
	}
	assertRejected(t, path, "manifest already published", func() {
		Publish(cross(cur), path, "Duplicate publication", "", "", "", "", "")
	})

	testing.SetRealm(testing.NewUserRealm(address(other)))
	assertRejected(t, path, "caller does not own address namespace", func() {
		Publish(cross(cur), path, "Wrong account", "", "", "", "", "")
	})
	assertRejected(t, path, "caller does not own address namespace", func() {
		Update(cross(cur), path, "Wrong account", "", "", "", "", "")
	})
	if got := Lookup(path); got != before {
		t.Fatalf("rejected writes changed the manifest: %s", got)
	}

	testing.SetRealm(testing.NewUserRealm(address(owner)))
	Update(cross(cur), path, "Second version", "", "", "", "", "")
	if got := Lookup(path); !strings.Contains(got, "\"publisher\":\""+owner+"\"") ||
		!strings.Contains(got, "\"description\":\"Second version\"") ||
		!strings.Contains(got, "\"units\":[],\"riskFlags\":[],\"suggestedWidgets\":[]") {
		t.Fatalf("update should replace metadata and keep the same publisher: %s", got)
	}
}

func TestRejectIntermediary(cur realm, t *testing.T) {
	path := realmPrefix + owner + "/direct-user"
	testing.SetRealm(testing.NewUserRealm(address(owner)))
	Publish(cross(cur), path, "Original", "", "", "", "", "")

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/example/intermediary"))
	assertRejected(t, path, "direct user call required", func() {
		Update(cross(cur), path, "Via a realm", "", "", "", "", "")
	})
	unpublished := realmPrefix + owner + "/unpublished"
	assertRejected(t, unpublished, "direct user call required", func() {
		Publish(cross(cur), unpublished, "Via a realm", "", "", "", "", "")
	})
}

func TestMalformedRealmPaths(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(address(owner)))
	for _, path := range []string{
		"",
		"gno.land/p/" + owner + "/sample",
		"gno.land/r/example/sample",
		realmPrefix + owner,
		realmPrefix + owner + "/",
		realmPrefix + owner + "-suffix/sample",
		realmPrefix + strings.ToUpper(owner) + "/sample",
		realmPrefix + owner + "/bad//path",
		realmPrefix + owner + "/bad/../path",
		realmPrefix + owner + "/bad%2fpath",
		realmPrefix + owner + "/sample?path=x",
		realmPrefix + owner + "/sample_test",
		realmPrefix + owner + "/sample_filetest",
		realmPrefix + owner + "/bad--path",
		realmPrefix + owner + "/" + strings.Repeat("a", maxRealmPath),
	} {
		assertRejected(t, path, "invalid address-based realm path", func() {
			Publish(cross(cur), path, "Description", "", "", "", "", "")
		})
		assertRejected(t, path, "invalid address-based realm path", func() {
			Lookup(path)
		})
	}
}

func TestInvalidAndOversizedMetadata(cur realm, t *testing.T) {
	path := realmPrefix + owner + "/bounded"
	testing.SetRealm(testing.NewUserRealm(address(owner)))
	Publish(cross(cur), path, "Original", "", "", "", "", "")
	cases := []struct {
		description, units, risks, widgets, want string
	}{
		{description: " \t\n", want: "invalid manifest description"},
		{description: "a\x00b", want: "invalid manifest description"},
		{description: "\xff", want: "invalid manifest description"},
		{description: strings.Repeat("x", maxDescription+1), want: "invalid manifest description"},
		{description: "Valid", units: "GetTab.Amount=<b>", want: "invalid unit hint"},
		{description: "Valid", units: "GetTab..Amount=ugnot", want: "invalid unit hint"},
		{description: "Valid", units: "GetTab.Amount=ugnot,GetTab.Amount=GNOT", want: "duplicate unit target"},
		{description: "Valid", risks: "surprise", want: "invalid risk flag"},
		{description: "Valid", risks: "payable,payable", want: "duplicate risk flag"},
		{description: "Valid", widgets: "GetTab.tabID=custom", want: "invalid widget hint"},
		{description: "Valid", widgets: "GetTab.tabID=number,GetTab.tabID=text", want: "duplicate widget target"},
		{description: "Valid", units: strings.Repeat("x", maxListBytes+1), want: "metadata list exceeds size limit"},
		{description: "Valid", widgets: strings.Repeat("x=text,", maxListEntries) + "y=text", want: "metadata list exceeds item limit"},
	}
	for _, tc := range cases {
		assertRejected(t, path, tc.want, func() {
			Update(cross(cur), path, tc.description, tc.units, tc.risks, tc.widgets, "", "")
		})
	}

	var units, widgets []string
	for i := 0; i < maxListEntries; i++ {
		target := strings.Repeat("a", 82) + strconv.Itoa(i)
		units = append(units, target+"="+strings.Repeat("u", 32))
		widgets = append(widgets, target+"=textarea")
	}
	assertRejected(t, path, "manifest exceeds storage limit", func() {
		Update(cross(cur), path, strings.Repeat("z", maxDescription), strings.Join(units, ","), "", strings.Join(widgets, ","), "", "")
	})
}

func TestSafeJSONAndMissingReads(cur realm, t *testing.T) {
	target := owner + "/json-output"
	path := realmPrefix + target
	if got := Lookup(path); got != missingEnvelope {
		t.Fatalf("missing Lookup returned %s", got)
	}
	if got := Render("api/manifest/" + target); got != missingEnvelope {
		t.Fatalf("missing Render returned %s", got)
	}
	assertRejected(t, path, "invalid registry API route", func() {
		Render("api/manifest/" + target + "?limit=1")
	})

	testing.SetRealm(testing.NewUserRealm(address(owner)))
	Publish(cross(cur), path, "Quotes \" and slashes \\\nInjected: \"publisher\"\t✓",
		"GetTab.Amount=ugnot", "experimental,payable", "GetTab.tabID=number", "", "")
	want := "{\"v\":1,\"data\":{\"realm\":\"" + path + "\",\"publisher\":\"" + owner +
		"\",\"description\":\"Quotes \\\" and slashes \\\\\\u000aInjected: \\\"publisher\\\"\\u0009✓\"," +
		"\"units\":[{\"target\":\"GetTab.Amount\",\"unit\":\"ugnot\"}]," +
		"\"riskFlags\":[\"experimental\",\"payable\"]," +
		"\"suggestedWidgets\":[{\"target\":\"GetTab.tabID\",\"widget\":\"number\"}]," +
		"\"descriptions\":[],\"functionRiskFlags\":[]},\"next\":null}"
	if got := Lookup(path); got != want {
		t.Fatalf("Lookup returned %s, want %s", got, want)
	}
	if got := Render("api/manifest/" + target); got != want {
		t.Fatalf("Render returned %s, want %s", got, want)
	}
}

func TestPublishAndUpdateTargetMetadata(cur realm, t *testing.T) {
	target := owner + "/target-metadata"
	path := realmPrefix + target
	testing.SetRealm(testing.NewUserRealm(address(owner)))
	Publish(cross(cur), path, "Realm description", "", "experimental", "",
		"GetTab,\"Read a \"\"tab\"\", its members, and \\notes\nOn the next\tline ✓\"\r\nGetTab.tabID,Tab identifier\nSettle.tabID,Tab to settle",
		"Settle=payable|moves-funds,OpenTab=grows-storage|admin-only")

	want := "{\"v\":1,\"data\":{\"realm\":\"" + path + "\",\"publisher\":\"" + owner +
		"\",\"description\":\"Realm description\",\"units\":[],\"riskFlags\":[\"experimental\"],\"suggestedWidgets\":[]," +
		"\"descriptions\":[{\"target\":\"GetTab\",\"description\":\"Read a \\\"tab\\\", its members, and \\\\notes\\u000aOn the next\\u0009line ✓\"}," +
		"{\"target\":\"GetTab.tabID\",\"description\":\"Tab identifier\"},{\"target\":\"Settle.tabID\",\"description\":\"Tab to settle\"}]," +
		"\"functionRiskFlags\":[{\"target\":\"Settle\",\"flags\":[\"payable\",\"moves-funds\"]}," +
		"{\"target\":\"OpenTab\",\"flags\":[\"grows-storage\",\"admin-only\"]}]},\"next\":null}"
	if got := Lookup(path); got != want {
		t.Fatalf("Lookup returned %s, want %s", got, want)
	}
	if got := Render("api/manifest/" + target); got != want {
		t.Fatalf("Render returned %s, want %s", got, want)
	}

	Update(cross(cur), path, "Updated realm description", "", "", "",
		"GetTab.tabID,Updated identifier", "OpenTab=admin-only")
	want = "{\"v\":1,\"data\":{\"realm\":\"" + path + "\",\"publisher\":\"" + owner +
		"\",\"description\":\"Updated realm description\",\"units\":[],\"riskFlags\":[],\"suggestedWidgets\":[]," +
		"\"descriptions\":[{\"target\":\"GetTab.tabID\",\"description\":\"Updated identifier\"}]," +
		"\"functionRiskFlags\":[{\"target\":\"OpenTab\",\"flags\":[\"admin-only\"]}]},\"next\":null}"
	if got := Lookup(path); got != want {
		t.Fatalf("updated Lookup returned %s, want %s", got, want)
	}
}

func TestRejectInvalidTargetMetadata(cur realm, t *testing.T) {
	path := realmPrefix + owner + "/target-limits"
	unpublished := realmPrefix + owner + "/invalid-targets"
	testing.SetRealm(testing.NewUserRealm(address(owner)))
	Publish(cross(cur), path, "Original", "", "", "", "GetTab,Read a tab", "OpenTab=payable")
	cases := []struct {
		descriptions, functionRisks, want string
	}{
		{descriptions: "GetTab,First\nGetTab,Second", want: "duplicate description target"},
		{descriptions: "GetTab.id,First\nGetTab.id,Second", want: "duplicate description target"},
		{descriptions: "GetTab.id.field,Invalid", want: "invalid description target"},
		{descriptions: strings.Repeat("a", 97) + ",Invalid", want: "invalid description target"},
		{descriptions: "GetTab,\"unclosed", want: "invalid description CSV"},
		{descriptions: "GetTab,Extra,column", want: "invalid description CSV"},
		{descriptions: "GetTab, \t", want: "invalid target description"},
		{descriptions: "GetTab,\x00", want: "invalid target description"},
		{descriptions: "GetTab,\xff", want: "invalid target description"},
		{descriptions: "GetTab," + strings.Repeat("é", maxDescription/2+1), want: "invalid target description"},
		{descriptions: strings.Repeat("x", maxListBytes+1), want: "metadata list exceeds size limit"},
		{descriptions: strings.Repeat("GetTab,Description\n", maxListEntries+1), want: "metadata list exceeds item limit"},
		{functionRisks: "OpenTab=payable,OpenTab=admin-only", want: "duplicate function risk target"},
		{functionRisks: "OpenTab.arg=payable", want: "invalid function risk target"},
		{functionRisks: "OpenTab=payable|other", want: "invalid risk flag"},
		{functionRisks: "OpenTab=payable|payable", want: "duplicate risk flag"},
		{functionRisks: "OpenTab=", want: "invalid risk flag"},
		{functionRisks: strings.Repeat("x", maxListBytes+1), want: "metadata list exceeds size limit"},
		{functionRisks: strings.Repeat("OpenTab=payable,", maxListEntries) + "Settle=moves-funds", want: "metadata list exceeds item limit"},
		{descriptions: "GetTab,\"x" + strings.Repeat("\n", 400) + "\"\nSettle,\"x" +
			strings.Repeat("\n", 400) + "\"", want: "manifest exceeds storage limit"},
	}
	for _, tc := range cases {
		assertRejected(t, unpublished, tc.want, func() {
			Publish(cross(cur), unpublished, "Invalid", "", "", "", tc.descriptions, tc.functionRisks)
		})
		assertRejected(t, path, tc.want, func() {
			Update(cross(cur), path, "Invalid", "", "", "", tc.descriptions, tc.functionRisks)
		})
	}
}

func assertRejected(t *testing.T, path, want string, call func()) {
	t.Helper()
	before, existed := records[path]
	var didPanic any
	didAbort := revive(func() {
		defer func() { didPanic = recover() }()
		call()
	})
	if didAbort != want && didPanic != want {
		t.Fatalf("expected rejection %q, got abort %v and panic %v", want, didAbort, didPanic)
	}
	after, exists := records[path]
	if exists != existed || after != before {
		t.Fatalf("rejected operation changed stored state for %q", path)
	}
}
