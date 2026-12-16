// Package dropkit holds the stateless building blocks of Sealed Drop:
// input validation, the payout-bound secret commitment, a small bounty
// escrow state machine, and tamper-evident drop receipts.
//
// Nothing here touches coins or storage. The realm that imports it owns
// the state and the banker; dropkit only decides what is allowed.
//
// # The commitment scheme
//
// A source who submits a drop publishes
//
//	commitment = hex(sha256("sealeddrop/v1|" + secret + "|" + payout))
//
// where secret is a random string only the source knows and payout is the
// address that may later collect a reward. The payout address does not have
// to be the address that submitted the drop, so a source can submit from
// one throwaway account and get paid on another one without linking the two
// on-chain until the claim. Because the payout address is inside the hash,
// someone who copies the revealed secret out of a pending claim cannot
// redirect the reward to themselves.
package dropkit
