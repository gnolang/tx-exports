// Package jobmath holds the pure maths of the job system: epochs, the pay
// formula and the deterministic destination. No state, no realm access, so it
// can be unit tested, reused, and reproduced exactly by the Unity client.
package jobmath

import cfg "gno.land/p/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/citycfg"

// EpochOf returns the epoch that contains the Unix time t (t >= 0).
func EpochOf(t int64) int64 { return t / cfg.EpochSeconds }

// EpochStart returns the first second of epoch e.
func EpochStart(e int64) int64 { return e * cfg.EpochSeconds }

// EpochEnd returns the first second after epoch e.
func EpochEnd(e int64) int64 { return (e + 1) * cfg.EpochSeconds }
