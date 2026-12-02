# `r/aegisledger` — AegisLedger On-Chain Evidence & DeFi Valuation Portal

Stateful Gno.land realm (`gno = "0.9"`) bridging **tamper-evident public evidence verification** and **deterministic on-chain DeFi protocol valuation**.

## Architecture & Security Hardening (M2.2)

- **Separated Submission vs. Accredited Review & Two-Step Admin Handover**: Anyone may permissionlessly submit sealed evidence (`SubmitEvidence` / `SubmitEvidenceWithSources`, 1–8 sources with lossless `aegis-sources-v1|...` framing) and onboard community-declared protocols (`RegisterProtocol`). Genesis demo showcase peers hold zero active voting authority; binding consensus (`AttestEvidence`, `ChallengeVerified`) requires `2` independent accredited reviewers distinct from the submitter (committee operational readiness target: `4` independent reviewers so verification and independent dispute never overlap). Admin transfers use safe two-step `ProposeAdmin` -> `AcceptAdmin` (with `CancelAdminProposal`) and strict bech32 address checks.
- **Unbounded History with Bounded Operational Indexes**: Per-protocol immutable history (`AllHistory`) has no lifetime ceiling; active `PendingQueue` (cap 50, per-author cap 5, permissionless expiry after 2,000 blocks) and `ActiveSignals` (cap 100 with finalized-window archival into `FinalizedTGEBps`) bound write and replay gas.
- **O(log N) RFC 6962 §2.1 Incremental Merkle Commitment**: Uses `evidence.MerkleFrontier` (`rfc6962-v1:<leaf_count>:<root_hex>`), eliminating O(N²) append cost and tail-duplication ambiguity.
- **Frozen Signal Weights & Deterministic Replay**: Each verified claim freezes its submitter's `SignalWeightBps` and `ShiftBps` at resolution height so subsequent reputation changes on other protocols never drift historical valuations; disputes recompute cleanly from baseline while preserving all other remaining valid signals.
- **O(pageSize) Indexed Reads, Clamped Pagination & Non-Payable Guard**: Secondary AVL indexes (`protocolsByFDV`, `verifiersByRep`, per-protocol `ValuationHistory`) eliminate quadratic scans; page numbers clamp before offset multiplication; every crossing write entrypoint rejects direct attached coins (`unsafe.OriginSend()`) so user GNOT cannot be stranded.
- **Genesis Showcase Separation**: Pre-seeded benchmark data (`IsGenesis=true`) including genesis valuation events is strictly separated from live on-chain telemetry in both Markdown Render and JSON queries.

## Attribution & Dependencies

Built on Gno.land using `gno.land/p/nt/avl/v0`, `gno.land/p/nt/seqid/v0`, `gno.land/p/nt/markdown/sanitize/v0`, and reusable pure package `gno.land/p/g1zyxq3dwrjyq3f97wgm0att0wpmz5my5x97z0je/evidence`.
