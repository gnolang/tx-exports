package conformance

import (
	"chain/runtime"
	"strings"

	"gno.land/p/g1vyc2jesk5sw3j746630mw4du9cz7g2c0mmzpdl/signdoc"
	"gno.land/p/nt/ufmt/v0"
)

// Render shows the registry. Paths: "" lists the sets and their results,
// "set/<name>" shows one set with its groups, and "payload" shows the bytes a
// wallet signs to submit a result here, rendered on chain by the signdoc
// package.
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "set/"):
		return renderSet(strings.TrimPrefix(path, "set/"))
	case path == "payload":
		return renderPayload()
	}
	return "# Not found\n\nNo page " + path + ".\n"
}

func link(path string) string {
	return strings.TrimPrefix(realmPath, "gno.land") + ":" + path
}

func short(h string) string {
	if len(h) < 12 {
		return h
	}
	return "`" + h[:12] + "`"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# tm2 conformance registry\n\n")
	b.WriteString("Test vectors for how gno.land clients encode and sign transactions, and results from running them. ")
	b.WriteString("A vector gives a transaction and the bytes the node expects for it: the payload each signer signs, the signature, ")
	b.WriteString("and the canonical encoding the node accepts (gno v1.8.0 refuses any other encoding). ")
	b.WriteString("Vector sets are registered by sha256, so a result points at exact inputs.\n\n")
	b.WriteString("Source, vectors and checker: https://github.com/zachsplat/tm2-conformance\n\n")
	b.WriteString("## Vector sets\n\n")
	if sets.Size() == 0 {
		b.WriteString("None registered yet.\n")
		return b.String()
	}
	b.WriteString("| set | vectors | sha256 | reference | registered at |\n|---|---|---|---|---|\n")
	sets.Iterate("", "", func(_ string, v any) bool {
		s := v.(*Set)
		b.WriteString(ufmt.Sprintf("| [%s](%s) | %d | %s | %s | block %d |\n", s.Name, link("set/"+s.Name), s.Vectors, short(s.SHA256), s.Reference, s.Height))
		return false
	})
	sets.Iterate("", "", func(_ string, v any) bool {
		s := v.(*Set)
		b.WriteString("\n## Results for " + s.Name + "\n\n")
		writeResults(&b, s.Name)
		return false
	})
	b.WriteString("\n[The payload a wallet signs to submit a result](" + link("payload") + ")\n")
	return b.String()
}

func renderSet(name string) string {
	if !sets.Has(name) {
		return "# Not found\n\nNo set named " + name + ".\n"
	}
	s := sets.Get(name).(*Set)
	var b strings.Builder
	b.WriteString("# " + s.Name + "\n\n")
	b.WriteString(ufmt.Sprintf("- vectors: %d\n- sha256 of vectors.jsonl: `%s`\n- reference: %s\n- source: %s\n- registered at block %d\n\n", s.Vectors, s.SHA256, s.Reference, s.URL, s.Height))
	b.WriteString("## Groups\n\n")
	if len(s.Groups) == 0 {
		b.WriteString("No group hashes registered.\n")
	} else {
		b.WriteString("| group | vectors | sha256 |\n|---|---|---|\n")
		for _, g := range s.Groups {
			b.WriteString(ufmt.Sprintf("| %s | %d | `%s` |\n", g.Name, g.Vectors, g.SHA256))
		}
	}
	b.WriteString("\n## Results\n\n")
	writeResults(&b, s.Name)
	return b.String()
}

func writeResults(b *strings.Builder, set string) {
	rs := Results(set)
	if len(rs) == 0 {
		b.WriteString("No results submitted yet.\n")
		return
	}
	b.WriteString("| client | mode | pass | diverge | refused | skip | results sha256 | by | block |\n|---|---|---|---|---|---|---|---|---|\n")
	for _, r := range rs {
		b.WriteString(ufmt.Sprintf("| %s | %s | %d | %d | %d | %d | %s | %s | %d |\n",
			r.Client, r.Mode, r.Pass, r.Diverge, r.Refused, r.Skip, short(r.ResultsSHA256), r.By.String(), r.Height))
	}
}

// renderPayload shows, as an example of what the vectors pin down, the exact
// payload a wallet signs for a SubmitResult call to this realm.
func renderPayload() string {
	caller := "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
	msg := signdoc.Call(caller, "", "", realmPath, "SubmitResult",
		[]string{"tm2-tx-v1", "example-client 1.0.0", "sign", "45", "0", "0", "0", strings.Repeat("0", 64)})
	doc := signdoc.Doc{
		ChainID:       runtime.ChainID(),
		AccountNumber: 1,
		Sequence:      0,
		GasWanted:     2000000,
		FeeDenom:      "ugnot",
		FeeAmount:     2000000,
		Msgs:          []signdoc.Value{msg},
	}
	var b strings.Builder
	b.WriteString("# What a wallet signs\n\n")
	b.WriteString("A wallet does not sign the transaction bytes. It signs a JSON document: the chain ID, the signer's account number and sequence, ")
	b.WriteString("the fee, the memo and the messages, with every key sorted and every number written as a string. ")
	b.WriteString("This page builds that document on chain, with the signdoc package, for a SubmitResult call to this realm ")
	b.WriteString("from the account " + caller + " (account 1, sequence 0, on " + runtime.ChainID() + "):\n\n")
	b.WriteString("```json\n" + signdoc.Payload(doc) + "\n```\n\n")
	b.WriteString("Nodes also accept the older rendering, with the fee as gas_fee and gas_wanted:\n\n")
	b.WriteString("```json\n" + signdoc.LegacyPayload(doc) + "\n```\n\n")
	b.WriteString("A client that produces one different byte gets a signature the node refuses as unauthorized. ")
	b.WriteString("The tm2-conformance vectors check this payload, the signature and the encoded transaction for every transaction in the set.\n")
	return b.String()
}
