// Package coo persists Coo campaigns for one realm: the campaigns and their indexes,
// the packed link keys, message cards, shared-mode claimants and the per-asset gift reserves.
//
// Storage layout and gas: Gno charges a storage deposit per byte,
// every stored object carries a few hundred bytes of metadata,
// and interpreting a string char by char costs about 8k gas per char.
// So links, claimants and message cards are packed into strings,
// a few tree entries per campaign instead of one per link,
// and are cut at fixed offsets instead of scanned.
//
// Store methods take entities validated by the campaign package's Check* methods,
// apply the matching campaign transition and keep every index in step with it.
// They re-check what protects funds and panic through fault.Invariant when it does not hold.
//
// Store methods do no authentication: whoever holds a *Store (or one of its parts) can
// change every campaign in it, under the owning realm's storage authority.
// The realm must keep the Store in an unexported variable and never return it,
// its parts or a *campaign.Campaign it holds from an exported function.
package coo
