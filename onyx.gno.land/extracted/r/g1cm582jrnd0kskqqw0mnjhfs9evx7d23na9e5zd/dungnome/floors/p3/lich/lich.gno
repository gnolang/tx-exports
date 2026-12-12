// Package lich is a helper realm for the P3 vault project: the attacker. The
// P3 trial uses it to call a player's treasury as a realm that is neither the
// owner nor the account whose coins it wants.
package lich

// treasury is the part of the P3 Treasury interface the lich needs.
type treasury interface {
	Deposit(cur realm, amount int) error
	Withdraw(cur realm, amount int) error
	SetPaused(cur realm, paused bool) error
}

// Deposit deposits as this realm.
func Deposit(cur realm, t treasury, amount int) error { return t.Deposit(cross(cur), amount) }

// Withdraw withdraws as this realm.
func Withdraw(cur realm, t treasury, amount int) error { return t.Withdraw(cross(cur), amount) }

// SetPaused tries to pause or unpause as this realm.
func SetPaused(cur realm, t treasury, paused bool) error { return t.SetPaused(cross(cur), paused) }
