package escrow

import "testing"

var (
payer   = address("g1payer")
builder = address("g1builder")
other   = address("g1other")
)

func TestNewRejectsBadAmount(t *testing.T) {
_, err := New(1, payer, "ugnot", 0)
if err != ErrBadAmount {
t.Fatalf("expected ErrBadAmount, got %v", err)
}
}

func TestHappyPath(t *testing.T) {
e, err := New(1, payer, "ugnot", 1000)
if err != nil {
t.Fatalf("New failed: %v", err)
}
if e.Status != StatusOpen {
t.Fatalf("expected Open, got %s", e.Status)
}
if err := e.Assign(payer, builder); err != nil {
t.Fatalf("Assign failed: %v", err)
}
to, err := e.Release(payer)
if err != nil {
t.Fatalf("Release failed: %v", err)
}
if to != builder {
t.Fatalf("expected payout to builder, got %s", to)
}
if e.Status != StatusReleased {
t.Fatalf("expected Released, got %s", e.Status)
}
}

func TestOnlyPayerCanAssignAndRelease(t *testing.T) {
e, _ := New(1, payer, "ugnot", 1000)
if err := e.Assign(other, builder); err != ErrNotPayer {
t.Fatalf("expected ErrNotPayer on Assign, got %v", err)
}
e.Assign(payer, builder)
if _, err := e.Release(other); err != ErrNotPayer {
t.Fatalf("expected ErrNotPayer on Release, got %v", err)
}
}

func TestCannotReleaseBeforeAssign(t *testing.T) {
e, _ := New(1, payer, "ugnot", 1000)
if _, err := e.Release(payer); err != ErrBadStatus {
t.Fatalf("expected ErrBadStatus, got %v", err)
}
}

func TestCannotPayTwice(t *testing.T) {
e, _ := New(1, payer, "ugnot", 1000)
e.Assign(payer, builder)
e.Release(payer)
if _, err := e.Release(payer); err != ErrBadStatus {
t.Fatalf("expected ErrBadStatus on second Release, got %v", err)
}
if err := e.Refund(payer); err != ErrBadStatus {
t.Fatalf("expected ErrBadStatus on Refund after Release, got %v", err)
}
}

func TestRefundWhenOpenOrRejected(t *testing.T) {
e, _ := New(1, payer, "ugnot", 1000)
if err := e.Refund(payer); err != nil {
t.Fatalf("cancel refund failed: %v", err)
}
if e.Status != StatusRefunded {
t.Fatalf("expected Refunded, got %s", e.Status)
}

e2, _ := New(2, payer, "ugnot", 1000)
e2.Assign(payer, builder)
if err := e2.Refund(payer); err != nil {
t.Fatalf("reject refund failed: %v", err)
}
}
