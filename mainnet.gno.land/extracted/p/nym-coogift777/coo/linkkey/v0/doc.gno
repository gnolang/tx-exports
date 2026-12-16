// Package linkkey is the cryptography of Coo gift links.
//
// Every link carries an ed25519 secret key.
// The creator registers its public key;
// a claim is authorized by the link key's signature over the claim message (ClaimMessage),
// checked with VerifyClaim.
// In sealed mode, each link also carries a sealed amount whose commitment (SealCommit)
// only the link holder and the creator can open.
package linkkey
