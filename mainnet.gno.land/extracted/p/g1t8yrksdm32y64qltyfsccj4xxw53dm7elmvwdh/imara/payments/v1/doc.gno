// Package payments accepts existing Live IMD through the canonical GRC20 token.
//
// Import it into a merchant realm. Store immutable Request values privately,
// with the merchant's own one-time status, then call Checkout(0, cur, request,
// grc20reg.MustGet(IMDTokenKey)) from its authenticated crossing function.
// The payer must approve that merchant realm, not this pure package or the
// token realm. No caller-provided payer, teller or callback is accepted.
package payments
