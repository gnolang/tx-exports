# `p/evidence` — Composable Tamper-Evident Evidence & Deterministic DeFi Valuation Package

Pure, stateless Gno package (`gno = "0.9"`, zero third-party dependencies, zero floating-point operations) designed for `r/aegisledger` and any third-party Gno.land DeFi, oracle, or prediction-market realm.

## Capabilities

1. **Canonical Length-Prefixed Sealing (`seal.gno`)**: Enforces valid UTF-8, normalized fields, strict `http(s)` hosts, and RFC-3339 UTC timestamps (`YYYY-MM-DDTHH:MM:SSZ`), then computes lowercase 64-hex SHA-256 seals (`crypto/sha256` + `encoding/hex`) over unambiguous `key=len:value` records.
2. **O(log N) RFC 6962 §2.1 Incremental Merkle Commitments (`merkle.gno`)**: Implements exact RFC 6962 §2.1 Merkle Tree Hashing (`SHA256("")` empty root, `0x00` leaf, `0x01` interior, largest power-of-two split without tail duplication) with an `O(log N)` append-only `MerkleFrontier` and versioned leaf-count commitments (`rfc6962-v1:<count>:<root>`).
3. **Zero-Float 8-Factor DeFi Valuation Engine (`valuation.gno`)**: Overflow-safe integer basis-point arithmetic (`MulDivBps`, exact mathematical floor division) scoring 8 protocol factors and replaying frozen verified signals deterministically from baseline.
4. **Strict Validation & Formatting (`format.gno`)**: RFC-3629 UTF-8 verification, URL host checks, `MinInt64`-safe USD/bps formatting, and RFC-8259 JSON escaping.

## Quick Usage

```go
import "gno.land/p/g1zyxq3dwrjyq3f97wgm0att0wpmz5my5x97z0je/evidence"

env := evidence.NormalizeEnvelope(evidence.Envelope{
    Version:       evidence.EnvelopeVersion,
    CaseSlug:      "veda-vault-tvl",
    ProtocolSlug:  "veda",
    Claim:         "Audited vault TVL crossed $2.4B.",
    Verdict:       evidence.VerdictConfirmed,
    ConfidenceBps: 8500,
    Sources:       []evidence.Source{{Title: "Veda Docs", URL: "https://veda.tech/"}},
    IssuedAt:      "2026-11-30T04:00:00Z",
})
seal, err := evidence.SealEnvelope(env)
```
