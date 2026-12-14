// Package evmception runs unmodified Solidity bytecode on gno.land.
//
// Deploy stores EVM bytecode as data; Send and Query execute it with the
// interpreter in p/evmception/evm. No Gno code is generated per contract.
package evmception

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1ktz9muwq80k0mzv53n52zhe6snqyg2h48jd86x/evm"
	"gno.land/p/nt/avl/v0"
)

const (
	chainID     = 0x676e6f // "gno"
	maxCodeSize = 24576    // EIP-170
)

type contract struct {
	name    string
	address string // 20 raw bytes
	creator address
	code    string
	jumps   string
	storage *avl.Tree // 32-byte key -> trimmed big-endian value
	txs     int
}

var (
	contracts = avl.NewTree() // 0x address -> *contract
	recent    []string        // addresses in deployment order
	nonces    = avl.NewTree() // creator -> int
	totalTxs  int
	pkgPath   string
)

func init(cur realm) { pkgPath = cur.PkgPath() }

// Deploy runs creation bytecode and returns the new contract's 0x address.
// Constructor arguments are optional, e.g. ctorTypes "uint256", ctorArgs "1000".
func Deploy(cur realm, name, bytecode, ctorTypes, ctorArgs string) string {
	rejectCoins()
	checkName(name)
	code, err := evm.ParseHex(bytecode)
	must(err)
	if len(code) == 0 || len(code) > 2*maxCodeSize {
		panic("bytecode is empty or too large")
	}
	args, err := evm.EncodeArgs(strings.ReplaceAll(ctorTypes, " ", ""), ctorArgs)
	must(err)

	creator := cur.Previous().Address()
	sender := rawAddress(creator)
	nonce := 0
	if v := nonces.Get(creator.String()); v != nil {
		nonce = v.(int)
	}
	nonces.Set(creator.String(), nonce+1)

	c := &contract{
		name:    name,
		address: evm.CreateAddress(sender, uint64(nonce)),
		creator: creator,
		storage: avl.NewTree(),
	}
	ctx := newContext(c, sender, nil)
	ctx.Code = string(code) + string(args)
	ctx.Jumps = ""
	ctx.Creating = true
	ctx.Origin = rawAddress(unsafe.OriginCaller())
	r := evm.Run(ctx)
	if !r.OK() {
		panic("constructor " + r.Failure())
	}
	if len(r.Return) == 0 || len(r.Return) > maxCodeSize {
		panic("constructor returned no code, or more than 24576 bytes")
	}
	c.code = string(r.Return)
	c.jumps = evm.AnalyzeJumps(c.code)

	id := evm.Hex([]byte(c.address))
	contracts.Set(id, c)
	recent = append(recent, id)
	chain.Emit("EVMDeploy", "contract", id, "name", name, "creator", creator.String())
	commit(c, r)
	return id
}

// Send executes a state-changing call, e.g.
// Send("0x...", "transfer(address,uint256)(bool)", "g1..., 250").
func Send(cur realm, contract, sig, args string) string {
	input, err := evm.EncodeCall(sig, args)
	must(err)
	out, err := evm.DecodeReturn(sig, transact(cur.Previous().Address(), contract, input))
	must(err)
	return out
}

// SendRaw is Send with ABI-encoded calldata in hex.
func SendRaw(cur realm, contract, calldata string) string {
	input, err := evm.ParseHex(calldata)
	must(err)
	return evm.Hex(transact(cur.Previous().Address(), contract, input))
}

// Query simulates a call and discards any state change, like eth_call.
// The call comes from the zero address; use QueryAs to choose the sender.
func Query(contract, sig, args string) string {
	return QueryAs("", contract, sig, args)
}

// QueryAs is Query with msg.sender set to caller, a g1... or 0x... address.
// It only simulates, so anyone may name any caller.
func QueryAs(caller, contract, sig, args string) string {
	input, err := evm.EncodeCall(sig, args)
	must(err)
	r := evm.Run(newContext(mustGet(contract), callerOrZero(caller), input))
	if !r.OK() {
		panic(r.Failure())
	}
	out, err := evm.DecodeReturn(sig, r.Return)
	must(err)
	return out
}

// EVMAddress shows the 0x form of a g1 address. Both are the same 20 bytes.
func EVMAddress(addr address) string { return evm.Hex([]byte(rawAddress(addr))) }

var zeroAddress = strings.Repeat("\x00", 20)

// callerOrZero parses the sender of a simulated call; empty means the zero address.
func callerOrZero(caller string) string {
	if strings.TrimSpace(caller) == "" {
		return zeroAddress
	}
	raw, err := evm.ParseAddress(caller)
	must(err)
	return raw
}

func transact(from address, id string, input []byte) []byte {
	rejectCoins()
	c := mustGet(id)
	ctx := newContext(c, rawAddress(from), input)
	ctx.Origin = rawAddress(unsafe.OriginCaller())
	r := evm.Run(ctx)
	if !r.OK() {
		panic(r.Failure()) // aborts the whole Gno transaction, like an EVM revert
	}
	commit(c, r)
	return r.Return
}

func newContext(c *contract, caller string, input []byte) *evm.Context {
	return &evm.Context{
		Code:      c.code,
		Jumps:     c.jumps,
		Input:     input,
		Address:   c.address,
		Caller:    caller,
		Origin:    caller,
		Timestamp: time.Now().Unix(),
		Number:    runtime.ChainHeight(),
		ChainID:   chainID,
		Load: func(key string) string {
			if v := c.storage.Get(key); v != nil {
				return v.(string)
			}
			return ""
		},
	}
}

func commit(c *contract, r *evm.Result) {
	for _, w := range r.Writes {
		if w.Value == "" {
			c.storage.Remove(w.Key)
		} else {
			c.storage.Set(w.Key, w.Value)
		}
	}
	c.txs++
	totalTxs++
	id := evm.Hex([]byte(c.address))
	for _, l := range r.Logs {
		attrs := []string{"contract", id}
		for i, t := range l.Topics {
			attrs = append(attrs, "topic"+strconv.Itoa(i), evm.Hex([]byte(t)))
		}
		chain.Emit("EVMLog", append(attrs, "data", evm.Hex(l.Data))...)
	}
}

func get(id string) *contract {
	if v := contracts.Get(strings.ToLower(strings.TrimSpace(id))); v != nil {
		return v.(*contract)
	}
	return nil
}

func mustGet(id string) *contract {
	c := get(id)
	if c == nil {
		panic("no contract at this address")
	}
	return c
}

func rawAddress(a address) string {
	raw, err := evm.ParseAddress(a.String())
	must(err)
	return raw
}

func checkName(name string) {
	if len(name) == 0 || len(name) > 32 {
		panic("name must have 1 to 32 characters")
	}
	for i := 0; i < len(name); i++ {
		ch := name[i]
		if !(ch >= 'a' && ch <= 'z' || ch >= 'A' && ch <= 'Z' || ch >= '0' && ch <= '9') {
			panic("name may only contain letters and digits")
		}
	}
}

// rejectCoins refuses attached coins: contracts here cannot hold or return them.
func rejectCoins() {
	if len(unsafe.OriginSend()) > 0 {
		panic("do not send coins: native value is not supported")
	}
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}
