package clarity

// env.gno is the ONLY file that talks to chain/runtime APIs (caller identity,
// attached coins, events, clock). If the stdlib surface changes, adapt here.

import (
	"chain"
	unsaferealm "chain/runtime/unsafe"
	"time"
)

const denom = "ugnot"

// clockOffset shifts the market clock. It has no setter outside of tests, so in
// production it is always zero and now() == time.Now().
var clockOffset time.Duration

func now() time.Time { return time.Now().Add(clockOffset) }

// caller is the address that invoked the current crossing function.
func caller() address { return unsaferealm.PreviousRealm().Address() }

// requireUserCall rejects calls relayed through another realm, so attached
// funds can only come from the signer of the transaction.
func requireUserCall() {
	if !unsaferealm.PreviousRealm().IsUserCall() {
		panic("must be called directly by a user")
	}
}

// sentUgnot returns the ugnot attached to this call and rejects any other
// denomination, so unrelated coins can never get stuck in the realm.
func sentUgnot() uint64 {
	sent := unsaferealm.OriginSend()
	if len(sent) > 1 {
		panic("attach ugnot only")
	}
	for _, c := range sent {
		if c.Denom != denom {
			panic("attach ugnot only")
		}
	}
	amt := sent.AmountOf(denom)
	if amt < 0 {
		panic("invalid amount")
	}
	return uint64(amt)
}

// coins builds a single-denomination coin set.
func coins(amt uint64) chain.Coins {
	return chain.Coins{{Denom: denom, Amount: int64(amt)}}
}

// emit publishes an on-chain event (key/value string pairs).
func emit(name string, kv ...string) { chain.Emit(name, kv...) }
