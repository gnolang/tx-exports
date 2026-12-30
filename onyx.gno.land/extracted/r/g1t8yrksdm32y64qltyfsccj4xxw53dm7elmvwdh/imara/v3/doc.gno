// Package imara is a GNOT-backed dollar (IMD) for Gno.land.
//
// Lock GNOT in a trove and mint IMD. Anyone can redeem 1 IMD for $1 of GNOT,
// the Stability Pool absorbs unsafe troves, and fees flow to savers.
// A council of three team keys (2 of 3) can change a few settings, only
// inside limits written into this code and only after a 48-hour wait; any one
// key can pause new borrowing for up to 7 days. Nobody can take collateral,
// mint IMD outside a loan, or set the price. See briefing/NEXT_VERSION_DESIGN.md.
package imara
