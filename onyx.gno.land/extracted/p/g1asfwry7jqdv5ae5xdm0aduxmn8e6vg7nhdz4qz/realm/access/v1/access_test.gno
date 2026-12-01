package access

import "testing"

func TestExpiry(t *testing.T) {
	grant := Grant{Role: Maintainer, Expires: 100}
	if !grant.Allows(Reviewer, 99) || grant.Allows(Maintainer, 100) {
		t.Fatal("grant must expire at its exact deadline")
	}
	if (Grant{Role: Reviewer}).Allows(Maintainer, 99) {
		t.Fatal("reviewers cannot obtain maintainer permissions")
	}
}

func TestID(t *testing.T) {
	if !ID("a-12") || ID("-a") || ID("a-") || ID("a/b") || ID("") {
		t.Fatal("unexpected ID validation")
	}
}
