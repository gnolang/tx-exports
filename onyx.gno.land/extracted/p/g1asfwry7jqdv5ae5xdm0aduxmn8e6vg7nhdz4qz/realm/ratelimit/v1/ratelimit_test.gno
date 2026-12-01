package ratelimit

import "testing"

func TestRefillAndConsumption(t *testing.T) {
	if _, ok := New(5, 2, 0, 100); ok {
		t.Fatal("an empty interval must be rejected")
	}
	bucket, _ := New(5, 2, 10, 100)
	empty, ok := bucket.Consume(5, 100)
	if !ok || empty.Available(109) != 0 || empty.Available(110) != 2 || bucket.Available(100) != 5 {
		t.Fatal("unexpected refill or original balance")
	}
	if _, ok := empty.Consume(1, 109); ok {
		t.Fatal("spend before refill succeeded")
	}
	next, ok := empty.Consume(1, 119)
	if !ok || next.Available(120) != 3 {
		t.Fatal("a spend must preserve the refill interval")
	}
	if _, ok := next.Consume(1, 109); ok {
		t.Fatal("an earlier refill interval cannot be used")
	}
}

func TestRefillCapsAfterLongIdle(t *testing.T) {
	const maximum int64 = 1<<63 - 1
	bucket, _ := New(maximum, maximum-1, 1, 0)
	empty, _ := bucket.Consume(maximum, 0)
	if empty.Available(maximum) != maximum {
		t.Fatal("refills must cap before multiplying large values")
	}
}
