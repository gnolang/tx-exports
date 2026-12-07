// Package phaigo holds the stateless parts of Phaigo: domain-separated
// hashing for claim secrets and commitments, SHA-256 Merkle proofs, the
// integer random-split used by red packets, overflow-checked arithmetic and
// small rendering helpers. It keeps no state and can be imported by any realm.
//
// The realm gno.land/r/<deployer>/phaigo uses it to hold and release funds;
// off-chain clients must reproduce the exact byte layouts documented on each
// hash function.
package phaigo
