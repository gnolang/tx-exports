package stake_guard

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/r/g140slt64r9dwj8v847czzwevp6qnnsulyjscwj2/intent"
	"gno.land/r/gnoswap/gns"
)

const staker = "gno.land/r/gnoswap/gov/staker"

// CheckRemainder runs after the swap and before the signer grants GNS approval.
// A changed remainder aborts the batch before any of the signer's GNS can be staked.
func CheckRemainder(cur realm, nonce string, amount int64) {
	runtime.AssertOriginCall()
	previous := cur.Previous()
	if !previous.IsUserCall() {
		panic("expected a direct signer call")
	}
	signer := previous.Address()
	if amount < 1000000 || amount%1000000 != 0 {
		panic("GnoSwap stakes whole GNS only")
	}
	fields := strings.Split(intent.Receipt(signer, nonce), "|")
	if len(fields) != 8 || fields[7] != strconv.FormatInt(amount, 10) {
		panic("actual swap remainder does not match the reviewed stake")
	}
	expires, err := strconv.ParseInt(fields[1], 10, 64)
	if err != nil || expires <= time.Now().Unix() {
		panic("stake review expired")
	}
	if gns.Allowance(signer, chain.PackageAddress(staker)) != 0 {
		panic("clear the existing GNS staking allowance first")
	}
	chain.Emit("BartenderStakeChecked", "signer", signer.String(), "nonce", nonce, "amount", fields[7])
}
