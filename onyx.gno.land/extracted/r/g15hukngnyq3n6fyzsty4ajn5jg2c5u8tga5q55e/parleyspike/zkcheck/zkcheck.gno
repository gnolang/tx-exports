// Package zkcheck is a spike: check a real zero-knowledge proof inside a
// realm and record the answer.
package zkcheck

import (
	"encoding/hex"

	"gno.land/p/g15hukngnyq3n6fyzsty4ajn5jg2c5u8tga5q55e/parleyspike/groth16"
)

var (
	vk      groth16.VerifyingKey
	checks  int
	accepts int
)

func init() {
	vk = groth16.VerifyingKey{
		Alpha: unhex("0368a0525dc52c4e0c0780823df71de4685d5e67224748563fe70ae57b09aa6023de784caaec7d9cfe31d77133fd86c48e8bd94b7ae4a4f83195f057d63ea620"),
		Beta:  unhex("113867b976c9df31e509eb601c5b711a9fb555e9b5cc2255bd9abcbb04c8d3c7180144b818a34a3ad75183cd6b3628952a231824805f0158b7513caaa4f806321fa20f8d9b9f8b772c4bd2b43313c5483d97691416908fc19db7fbcd54e131b4243adb080626403a36830c9f66219e001ca7479884ce590095be70b0fc38011f"),
		Gamma: unhex("198e9393920d483a7260bfb731fb5d25f1aa493335a9e71297e485b7aef312c21800deef121f1e76426a00665e5c4479674322d4f75edadd46debd5cd992f6ed090689d0585ff075ec9e99ad690c3395bc4b313370b38ef355acdadcd122975b12c85ea5db8c6deb4aab71808dcb408fe3d1e7690c43d37b4ce6cc0166fa7daa"),
		Delta: unhex("28f58418c15c163ed9454783079f3d3e9480d3d669c36aea67aeb3537dab67b227be6170e0c25b05e6cd3d4abd39da5343637926fd3cd24ceb0b71a2cd8ac7922bf39d7433236a61ad2f051627c2926989675c6a4630b635c4225d1cdedc22e902f841e2c462feaedd0da7b9ab624456ca61f8ee2d62a6925eb164e366310f9e"),
		IC: [][]byte{
			unhex("0b7a259790f367828a81314e590bedacc1721bdbcadca149bcafea18e8fdd8e00ddbe3d7d77723a8356ce2303d627f033e626b345f0083ca1abed0be8ce7f27d"),
			unhex("224fdcd9cb0834ed322466db14a15997cc151990366992b313455d8a705b35f51efb9c82e2f26ff7cfc893c00171bd400345f5acfcd55c249c68d03ba1adff6c"),
			unhex("08c0760ddcfc177c7aa61eec5ad1679cb959a47e3fdbc19c4f758a7c85545e081839f8021a6706c08b47bbbad5466459545778eb5e6db2c1b5961c95dd275e1b"),
			unhex("10efa10be4b473dc81a0f102ad24911affa8ebfde8cc99eff5679d0b26680892229ed10be0e8eb162deafe0bd0ae9dae8bfb7f5ff8d744ee179d52c67262710a"),
			unhex("11868a359c084935d1da36e74e79ca25b0aa15809aebc24320e9fc93c4ac22162006ea4c64579d1b734cb4d4c626ae1e820c6bd8ecf473fb51f534e964a9fd02"),
			unhex("147b98744a45ab6f011d134cea07435c211b21434dd3e67b14bfc1943f97acaf1eef66b9bba2008dafebb0ff499a3be0f0e7693fa95fa26f79cb337d2cff3063"),
		},
	}
	if !vk.WellFormed() {
		panic("bad key")
	}
}

func unhex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic("bad hex")
	}
	return b
}

// Check verifies one proof. Inputs are five hex field elements:
// meets, commitment, amount, direction, context.
func Check(cur realm, a, b, c, meets, commitment, amount, direction, context string) bool {
	proof := groth16.Proof{A: unhex(a), B: unhex(b), C: unhex(c)}
	inputs := [][]byte{unhex(meets), unhex(commitment), unhex(amount), unhex(direction), unhex(context)}
	ok := groth16.Verify(vk, proof, inputs)
	checks++
	if ok {
		accepts++
	}
	return ok
}

func Checks() int  { return checks }
func Accepts() int { return accepts }

func Render(_ string) string { return "zk check spike" }
