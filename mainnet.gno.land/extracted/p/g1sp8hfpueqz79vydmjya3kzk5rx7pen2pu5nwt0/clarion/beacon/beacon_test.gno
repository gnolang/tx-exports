package beacon

import "testing"

func TestCombineDeterministic(t *testing.T) {
	a := Combine([]byte("left"), []byte("right"))
	b := Combine([]byte("left"), []byte("right"))
	if a != b {
		t.Fatal("Combine must be deterministic for the same inputs")
	}
}

func TestCombineOrderSensitive(t *testing.T) {
	a := Combine([]byte("left"), []byte("right"))
	b := Combine([]byte("right"), []byte("left"))
	if a == b {
		t.Fatal("Combine must not ignore input order")
	}
}

func TestVerifyCommitRoundTrip(t *testing.T) {
	secret := []byte("super-secret")
	salt := []byte("salt-1")
	commit := Combine(secret, salt)

	if !VerifyCommit(commit, secret, salt) {
		t.Fatal("expected matching secret/salt to verify")
	}
	if VerifyCommit(commit, []byte("wrong-secret"), salt) {
		t.Fatal("expected mismatched secret to fail verification")
	}
	if VerifyCommit(commit, secret, []byte("wrong-salt")) {
		t.Fatal("expected mismatched salt to fail verification")
	}
}
