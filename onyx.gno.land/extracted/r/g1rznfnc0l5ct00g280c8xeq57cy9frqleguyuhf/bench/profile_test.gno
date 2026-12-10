package bench

import (
	"strings"
	"testing"
)

func TestSetProfileValidation(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(10)

	user := testAddr("profile-user")
	testing.SetRealm(testing.NewUserRealm(user))

	expectPanic(t, "empty name", func() {
		SetProfile(cross(cur), "", "", "", 0, true)
	})
	expectPanic(t, "long name", func() {
		SetProfile(cross(cur), strings.Repeat("x", MaxNameLen+1), "", "", 0, true)
	})
	expectPanic(t, "long bio", func() {
		SetProfile(cross(cur), "Ada", strings.Repeat("x", MaxBioLen+1), "", 0, true)
	})
	expectPanic(t, "long skills", func() {
		SetProfile(cross(cur), "Ada", "", strings.Repeat("x", MaxSkillsLen+1), 0, true)
	})
	expectPanic(t, "negative rate", func() {
		SetProfile(cross(cur), "Ada", "", "", -1, true)
	})
	expectPanic(t, "huge rate", func() {
		SetProfile(cross(cur), "Ada", "", "", MaxBudget+1, true)
	})

	if len(profileAddresses) != 0 {
		t.Fatalf("failed calls indexed %d addresses", len(profileAddresses))
	}
}

func TestSetProfileAndViews(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(10)

	ada := testAddr("ada")
	bob := testAddr("bob")

	testing.SetRealm(testing.NewUserRealm(ada))
	SetProfile(cross(cur), "Ada", "Realm engineer \"quoted\"", "gno, go", 5000000, true)
	testing.SetHeight(11)
	testing.SetRealm(testing.NewUserRealm(bob))
	SetProfile(cross(cur), "Bob", "", "design", 0, false)

	one := ProfileOfJSON(ada)
	for _, want := range []string{
		"\"name\":\"Ada\"",
		"\"bio\":\"Realm engineer \\\"quoted\\\"\"",
		"\"skills\":\"gno, go\"",
		"\"rate\":5000000",
		"\"available\":true",
		"\"updatedHeight\":10",
	} {
		if !strings.Contains(one, want) {
			t.Fatalf("ProfileOfJSON missing %s: %s", want, one)
		}
	}

	// Unset addresses render empty, bounded fields instead of failing.
	empty := ProfileOfJSON(testAddr("nobody"))
	if !strings.Contains(empty, "\"name\":\"\"") || !strings.Contains(empty, "\"available\":false") {
		t.Fatalf("empty ProfileOfJSON: %s", empty)
	}

	list := FreelancersJSON(0, 1)
	if !strings.Contains(list, "\"total\":2") || !strings.Contains(list, "\"limit\":1") {
		t.Fatalf("FreelancersJSON metadata: %s", list)
	}
	if !strings.Contains(list, "\"name\":\"Bob\"") || strings.Contains(list, "\"name\":\"Ada\"") {
		t.Fatalf("FreelancersJSON newest first: %s", list)
	}
	if got := FreelancersJSON(1, 10); !strings.Contains(got, "\"name\":\"Ada\"") {
		t.Fatalf("FreelancersJSON offset: %s", got)
	}
	if got := FreelancersJSON(9, 10); !strings.Contains(got, "\"profiles\":[]") {
		t.Fatalf("FreelancersJSON out of range: %s", got)
	}

	// Updating a profile replaces it and keeps a single directory entry.
	testing.SetRealm(testing.NewUserRealm(ada))
	SetProfile(cross(cur), "Ada Lovelace", "updated", "", 6000000, false)
	if len(profileAddresses) != 2 {
		t.Fatalf("directory grew on update: %d", len(profileAddresses))
	}
	if got := ProfileOfJSON(ada); !strings.Contains(got, "\"name\":\"Ada Lovelace\"") {
		t.Fatalf("update not applied: %s", got)
	}

	// ProfileJSON embeds the declared profile next to the records and stats.
	combined := ProfileJSON(ada, 0, 10)
	if !strings.Contains(combined, "\"profile\":{") ||
		!strings.Contains(combined, "\"name\":\"Ada Lovelace\"") {
		t.Fatalf("ProfileJSON missing profile: %s", combined)
	}

	// The gnoweb pages show the same declared profile.
	if page := Render("/people"); !strings.Contains(page, "Ada Lovelace") {
		t.Fatalf("Render people: %s", page)
	}
	if page := Render("/u/" + ada.String()); !strings.Contains(page, "Ada Lovelace") {
		t.Fatalf("Render profile: %s", page)
	}
}
