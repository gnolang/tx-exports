package stampbook

import "testing"

func TestStampAndVerify(cur realm, t *testing.T) {
	id := StampWork(cross(cur), "My Work", "abcdef0123456789", "first")
	if id != 1 {
		t.Fatalf("expected id 1, got %d", id)
	}
	if Verify("abcdef0123456789") != 1 {
		t.Fatalf("verify failed")
	}
	if Verify("unknown-hash-123") != 0 {
		t.Fatalf("unknown hash should be 0")
	}
	if Count() != 1 {
		t.Fatalf("count should be 1")
	}
}

func TestDuplicateRejected(cur realm, t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatalf("duplicate hash should panic")
		}
	}()
	StampWork(cross(cur), "Copy", "abcdef0123456789", "")
}
