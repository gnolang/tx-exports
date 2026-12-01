package nonces

import "testing"

func TestReplayAndWindowBoundary(t *testing.T) {
	var window Window
	if _, ok := window.Use(0); ok {
		t.Fatal("nonce zero was accepted")
	}
	window, ok := window.Use(65)
	if !ok {
		t.Fatal("first nonce was rejected")
	}
	next, ok := window.Use(2)
	if !ok {
		t.Fatal("oldest nonce in the window was rejected")
	}
	for _, nonce := range []uint64{1, 2, 65} {
		if _, ok := next.Use(nonce); ok {
			t.Fatalf("expired or used nonce %d was accepted", nonce)
		}
	}
	advanced, ok := next.Use(66)
	if !ok {
		t.Fatal("forward nonce was rejected")
	}
	if _, ok := advanced.Use(65); ok {
		t.Fatal("advancing the window lost the last accepted nonce")
	}
}

func TestMaximumNonce(t *testing.T) {
	var window Window
	const maximum uint64 = 1<<64 - 1
	next, ok := window.Use(maximum)
	if !ok {
		t.Fatal("maximum nonce was rejected")
	}
	if _, ok := next.Use(maximum-63); !ok {
		t.Fatal("valid nonce near uint64 limit was rejected")
	}
}
