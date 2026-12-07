package brinedemo

import (
	"errors"

	"gno.land/p/g17hq5aqqkt0lf2prx2x0lcy9zljg3v6rvm583l0/brine/v0"
)

const startSupply = 100

// machine describes the ledger to Brine: one command (transfer between two
// pool addresses) and one invariant (the total never differs from the supply).
// A rejected transfer is fine; a ledger that mints or burns is not.
func machine(buggy bool) brine.Machine {
	return brine.Machine{
		Init: func() any { return NewLedger(brine.AddressN(0), startSupply) },
		Cmds: []brine.Cmd{{
			Name: "transfer",
			Arg:  brine.Zip(brine.Address(), brine.Address(), brine.Amount(120)),
			Run: func(state any, arg any) error {
				l, op := state.(*Ledger), arg.([]any)
				from, to, amt := brine.ArgAddress(op, 0), brine.ArgAddress(op, 1), brine.ArgInt(op, 2)
				if buggy {
					l.TransferBuggy(from, to, amt)
				} else {
					l.Transfer(from, to, amt)
				}
				return nil
			},
		}},
		Invariant: func(state any) error {
			if l := state.(*Ledger); l.Total() != l.Supply {
				return errors.New("total is " + itoa(l.Total()) + ", supply is " + itoa(l.Supply))
			}
			return nil
		},
		MaxCmds: 12,
	}
}

// Run checks conservation against the buggy or the fixed ledger.
func Run(buggy bool, seed uint64, runs int) brine.Result {
	return brine.CheckMachine(machine(buggy), brine.Config{Seed: seed, Runs: runs})
}
