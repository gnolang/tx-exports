# Assayer board, sealed results (commit-reveal)

On-chain registry of Assayer reports, like `assayer2/board`, except that a
report's result stays sealed while other wallets attest it.

1. `Submit(pkgPath, sourceHash, tool, workload, resultCommit, window)`
   stores the metadata and `resultCommit = sha256(salt "\n" result)`, with
   `result = scores "\n" funcs "\n" findings`. The attestation window opens
   for `window` blocks (0: `DefaultWindow`, 24,000 blocks, about 23 hours at
   mainnet's 3.5 s per block).
2. During the window, any other wallet calls `Attest(id, sha256(result "\n"
   its address))`. It has to re-run the audit to know the result, and it
   cannot reuse another wallet's commitment, because that one names the
   other address.
3. After the window, within `RevealWindow` blocks, the submitter calls
   `Reveal(id, salt, scores, funcs, findings)`. It must match the commitment.
   A report not revealed in time shows as *never revealed*.
4. After the reveal, each attester calls `Open(id)`. The board recomputes its
   commitment and counts it only if it matches.

The submitter cannot attest; each address attests once. `ScoreBy(pkgPath,
submitter)` returns a score only once it is revealed.

**What it proves.** Each counted wallet knew the result before it was
public. **What it does not prove.** That the wallets are independent: a
submitter can share the result with wallets it controls, or with friends,
before the reveal. Count attestations from wallets you have a reason to
trust.

Render routes: `""`, `pkg/<pkgpath>`, `report/<id>`, `badge/<pkgpath>` and
`api/…` (JSON, the same keys as `assayer2/board`, plus `state`, `openUntil`,
`revealBy`, `sealed`, `sealedBy`, `resultCommit` and `salt`).

CLI: `assayer submit report.json -board <this board>`, `assayer attest <id>`,
`assayer reveal <id> report.json`, `assayer open <id>`.
