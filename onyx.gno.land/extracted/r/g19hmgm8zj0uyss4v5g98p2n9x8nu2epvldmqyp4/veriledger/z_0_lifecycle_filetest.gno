// PKGPATH: gno.land/r/g19hmgm8zj0uyss4v5g98p2n9x8nu2epvldmqyp4/main
package main

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/g19hmgm8zj0uyss4v5g98p2n9x8nu2epvldmqyp4/escrowmath"
	"gno.land/r/g19hmgm8zj0uyss4v5g98p2n9x8nu2epvldmqyp4/veriledger"
)

func main(cur realm) {
	issuer := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	researcher := address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	realmAddr := chain.PackageAddress("gno.land/r/g19hmgm8zj0uyss4v5g98p2n9x8nu2epvldmqyp4/veriledger")

	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 2_000_000)))

	testing.SetRealm(testing.NewUserRealm(issuer))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 2_000_000)))
	bID := veriledger.CreateBounty(cross(cur), "Filetest Escrow", "https://github.com/alpharail/veriledger", "high", 150)

	digest, err := escrowmath.ComputeCommitDigest(bID, researcher, "ft-salt", "ipfs://QmFiletestReport")
	if err != nil {
		panic(err)
	}

	testing.SetRealm(testing.NewUserRealm(researcher))
	testing.SetOriginSend(chain.Coins{})
	subID := veriledger.CommitFinding(cross(cur), bID, digest)
	veriledger.RevealFinding(cross(cur), bID, subID, "ft-salt", "ipfs://QmFiletestReport")

	testing.SetRealm(testing.NewUserRealm(issuer))
	netAmt, feeAmt := veriledger.ApprovePayout(cross(cur), bID, subID, 10000)

	rb := banker.NewReadonlyBanker()
	println("bounty:", bID, "sub:", subID)
	println("net:", netAmt, "fee:", feeAmt)
	println("researcher balance:", rb.GetCoin(researcher, "ugnot"))
	println("stats:", veriledger.GetStatsJSON())
}

// Output:
// bounty: 1 sub: 1
// net: 1950000 fee: 50000
// researcher balance: 1950000
// stats: {"total_bounties":1,"total_escrowed_ugnot":0,"total_paid_ugnot":1950000,"treasury_ugnot":50000,"total_verified_findings":1,"protocol_fee_bps":250,"chain_height":123}
