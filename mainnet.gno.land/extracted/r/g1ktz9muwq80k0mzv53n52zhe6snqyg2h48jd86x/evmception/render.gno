package evmception

import (
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1ktz9muwq80k0mzv53n52zhe6snqyg2h48jd86x/evm"
	"gno.land/p/moul/txlink/v0"
)

const traceLimit = 200

// Signatures of well-known functions, so pages can show names for selectors.
var known = map[string]string{
	"06661abd": "count()(uint256)",
	"d09de08a": "increment()",
	"2baeceb7": "decrement()",
	"06fdde03": "name()(string)",
	"95d89b41": "symbol()(string)",
	"313ce567": "decimals()(uint8)",
	"18160ddd": "totalSupply()(uint256)",
	"70a08231": "balanceOf(address)(uint256)",
	"dd62ed3e": "allowance(address,address)(uint256)",
	"a9059cbb": "transfer(address,uint256)(bool)",
	"095ea7b3": "approve(address,uint256)(bool)",
	"23b872dd": "transferFrom(address,address,uint256)(bool)",
}

// Render serves the home page, "c/<address>" and
// "trace/<address>/<calldata>[/<caller>]".
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case parts[0] == "c" && len(parts) == 2:
		if c := get(parts[1]); c != nil {
			return renderContract(c)
		}
	case parts[0] == "trace" && (len(parts) == 3 || len(parts) == 4):
		if c := get(parts[1]); c != nil {
			return renderTrace(c, parts[2], strings.Join(parts[3:], ""))
		}
	}
	return "# Not found\n\n[Home](" + link("") + ")\n"
}

func link(path string) string {
	base := pkgPath
	if i := strings.Index(base, "/"); i >= 0 {
		base = base[i:]
	}
	if path == "" {
		return base
	}
	return base + ":" + path
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# EVMception\n\n**A virtual machine inside a virtual machine.** Unmodified Solidity bytecode, running on gno.land.\n\n")
	b.WriteString("`Solidity → solc → EVM bytecode → EVM written in Gno → GnoVM`\n\n")
	b.WriteString("**" + strconv.Itoa(len(recent)) + "** contracts · **" + strconv.Itoa(totalTxs) + "** EVM transactions\n\n")
	b.WriteString("[Deploy bytecode](" + txlink.Call("Deploy", "name", "", "bytecode", "", "ctorTypes", "", "ctorArgs", "") + ")\n\n## Contracts\n\n")
	if len(recent) == 0 {
		b.WriteString("None yet. Be the first!\n")
		return b.String()
	}
	b.WriteString("| Name | Address | Code | Transactions |\n| --- | --- | --- | --- |\n")
	for i := len(recent) - 1; i >= 0 && i >= len(recent)-20; i-- {
		c := mustGet(recent[i])
		b.WriteString("| [" + c.name + "](" + link("c/"+recent[i]) + ") | `" + recent[i] + "` | " + strconv.Itoa(len(c.code)) + " bytes | " + strconv.Itoa(c.txs) + " |\n")
	}
	return b.String()
}

// selectors finds the dispatcher's "PUSH4 selector EQ" comparisons.
func selectors(code string) []string {
	var out []string
	for i := 0; i < len(code); i++ {
		op := code[i]
		if op == 0x63 && i+5 < len(code) && code[i+5] == 0x14 {
			out = append(out, hex.EncodeToString([]byte(code[i+1:i+5])))
		}
		if op >= 0x60 && op <= 0x7f {
			i += int(op) - 0x5f
		}
	}
	return out
}

func renderContract(c *contract) string {
	id := evm.Hex([]byte(c.address))
	var b strings.Builder
	b.WriteString("# " + c.name + "\n\n[← All contracts](" + link("") + ")\n\n")
	b.WriteString("- Address: `" + id + "`\n- Deployed by: " + c.creator.String() + "\n- Runtime code: " + strconv.Itoa(len(c.code)) + " bytes of EVM bytecode\n- Transactions: " + strconv.Itoa(c.txs) + "\n\n")

	b.WriteString("## Functions\n\nFound by reading the bytecode.\n\n| Selector | Function | Send | Debug |\n| --- | --- | --- | --- |\n")
	for _, s := range selectors(c.code) {
		sig, ok := known[s]
		label, send := "unknown", "[send raw]("+txlink.Call("SendRaw", "contract", id, "calldata", s)+")"
		if ok {
			label = "`" + sig + "`"
			send = "[send](" + txlink.Call("Send", "contract", id, "sig", sig, "args", "") + ")"
		}
		b.WriteString("| `" + s + "` | " + label + " | " + send + " | [step through](" + link("trace/"+id+"/"+s) + ") |\n")
	}

	b.WriteString("\n## Storage\n\n")
	if c.storage.Size() == 0 {
		b.WriteString("Empty.\n")
		return b.String()
	}
	b.WriteString("| Slot | Value |\n| --- | --- |\n")
	c.storage.IterateByOffset(0, 20, func(key string, v any) bool {
		b.WriteString("| `" + short(hex.EncodeToString([]byte(key))) + "` | `0x" + hex.EncodeToString([]byte(v.(string))) + "` |\n")
		return false
	})
	if n := c.storage.Size(); n > 20 {
		b.WriteString("\n" + strconv.Itoa(n-20) + " more slots not shown.\n")
	}
	return b.String()
}

func renderTrace(c *contract, calldata, caller string) string {
	id := evm.Hex([]byte(c.address))
	input, err := evm.ParseHex(calldata)
	if err != nil {
		return "# Invalid calldata\n\nCalldata must be hex.\n"
	}
	from := zeroAddress
	if caller != "" {
		if from, err = evm.ParseAddress(caller); err != nil {
			return "# Invalid caller\n\nThe caller must be a g1… or 0x… address.\n"
		}
	}
	ctx := newContext(c, from, input)
	ctx.TraceLimit = traceLimit
	r := evm.Run(ctx)

	var b strings.Builder
	b.WriteString("# Debugger: " + c.name + "\n\n[← Contract](" + link("c/"+id) + ")\n\nSimulated on-chain just now. Nothing was saved.\n\n")
	b.WriteString("- Caller: `" + evm.Hex([]byte(from)) + "`\n- Calldata: `" + evm.Hex(input) + "`\n- Steps: " + strconv.Itoa(r.Steps) + "\n")
	if r.OK() {
		b.WriteString("- Result: success, returned `" + evm.Hex(r.Return) + "`\n")
	} else {
		b.WriteString("- Result: `" + strings.ReplaceAll(r.Failure(), "`", "'") + "`\n")
	}
	for _, w := range r.Writes {
		b.WriteString("- Would write slot `" + short(hex.EncodeToString([]byte(w.Key))) + "` = `0x" + hex.EncodeToString([]byte(w.Value)) + "`\n")
	}
	b.WriteString("\n| # | PC | Opcode | Stack before (top first) |\n| --- | --- | --- | --- |\n")
	for i, s := range r.Trace {
		var items []string
		for _, v := range s.Stack {
			items = append(items, "`"+short(v)+"`")
		}
		if s.Depth > len(s.Stack) {
			items = append(items, "…")
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + strconv.Itoa(s.PC) + " | **" + evm.OpName(s.Op) + "** | " + strings.Join(items, " ") + " |\n")
	}
	if r.Steps > len(r.Trace) {
		b.WriteString("\nShowing the first " + strconv.Itoa(traceLimit) + " steps.\n")
	}
	return b.String()
}

// short abbreviates long hex: 000…0000 slots become their number.
func short(h string) string {
	t := strings.TrimLeft(h, "0")
	if t == "" {
		return "0"
	}
	if len(t) > 20 {
		return t[:8] + "…" + t[len(t)-8:]
	}
	return t
}
