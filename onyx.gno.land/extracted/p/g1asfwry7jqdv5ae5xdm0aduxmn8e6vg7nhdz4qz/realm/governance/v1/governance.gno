// Package governance validates quorum and approval policy for Gno realms.
package governance

// Passes applies quorum and majority thresholds to a completed vote.
// The caller supplies the electorate size at the start of voting.
func Passes(electorate, yes, no, abstain, quorumBPS, approvalBPS int64) bool {
	if electorate < 1 || electorate > 1_000_000_000 || yes < 0 || no < 0 || abstain < 0 ||
		yes > electorate || no > electorate || abstain > electorate ||
		quorumBPS < 1 || quorumBPS > 10000 || approvalBPS < 5001 || approvalBPS > 10000 {
		return false
	}
	total := yes + no + abstain
	return total <= electorate && yes + no > 0 && total*10000 >= quorumBPS*electorate &&
		yes*10000 >= approvalBPS*(yes+no)
}
