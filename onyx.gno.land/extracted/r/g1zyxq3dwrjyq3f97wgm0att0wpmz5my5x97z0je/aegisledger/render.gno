package aegisledger

import (
	"strconv"
	"strings"

	"gno.land/p/g1zyxq3dwrjyq3f97wgm0att0wpmz5my5x97z0je/evidence"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render serves the paginated multi-route gnoweb Markdown portal for AegisLedger.
// All list views use O(pageSize) secondary AVL indexes (M4) and slot-accurate sanitization (L1).
func Render(path string) string {
	route, page := parseRouteAndPage(path)
	switch {
	case route == "":
		return renderHome()
	case route == "protocols":
		return renderProtocols(page)
	case strings.HasPrefix(route, "protocol/"):
		return renderProtocolDetail(strings.TrimPrefix(route, "protocol/"))
	case route == "evidences":
		return renderEvidences(page)
	case strings.HasPrefix(route, "evidence/"):
		return renderEvidenceDetail(strings.TrimPrefix(route, "evidence/"))
	case route == "verifiers":
		return renderVerifiers(page)
	case route == "verify":
		return renderVerifyGuide()
	default:
		return renderNotFound(path)
	}
}

func parseRouteAndPage(path string) (string, int) {
	const maxRequestedPage = 1000000000
	route := path
	page := 1
	if q := strings.IndexByte(path, '?'); q >= 0 {
		route = path[:q]
		query := path[q+1:]
		for _, part := range strings.Split(query, "&") {
			if strings.HasPrefix(part, "page=") {
				raw := strings.TrimPrefix(part, "page=")
				if isAllASCIIDigits(raw) && len(raw) > 0 {
					p, err := strconv.Atoi(raw)
					if err != nil || p > maxRequestedPage {
						// Overflowing huge positive page number clamps cleanly to last page.
						page = maxRequestedPage
					} else if p >= 1 {
						page = p
					}
				}
			}
		}
	}
	route = strings.Trim(route, "/")
	return route, page
}

func isAllASCIIDigits(s string) bool {
	if len(s) == 0 {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

// normalizePage clamps requested page into [1, totalPages] BEFORE computing offset,
// ensuring rendered rows and pager labels stay synchronized and immune to integer overflow.
func normalizePage(page, pageSize, total int) (int, int, int) {
	if pageSize <= 0 {
		pageSize = DefaultPageSize
	}
	totalPages := 1
	if total > 0 {
		totalPages = (total + pageSize - 1) / pageSize
	}
	if page < 1 {
		page = 1
	}
	if page > totalPages {
		page = totalPages
	}
	offset := (page - 1) * pageSize
	return page, totalPages, offset
}

func renderNav() string {
	return "[Dashboard](" + realmBasePath + ") · " +
		"[Protocols](" + realmBasePath + ":protocols) · " +
		"[Evidence Ledger](" + realmBasePath + ":evidences) · " +
		"[Verifiers & Committee](" + realmBasePath + ":verifiers) · " +
		"[Verify & CLI](" + realmBasePath + ":verify)\n\n"
}

func renderPager(baseRoute string, clampedPage, totalPages, total int) string {
	if total <= DefaultPageSize || totalPages <= 1 {
		return ""
	}
	var b strings.Builder
	b.WriteString("\nPage **" + strconv.Itoa(clampedPage) + "** / " + strconv.Itoa(totalPages) + " · ")
	if clampedPage > 1 {
		b.WriteString("[← Previous](" + realmBasePath + ":" + baseRoute + "?page=" + strconv.Itoa(clampedPage-1) + ") ")
	}
	if clampedPage < totalPages {
		b.WriteString("[Next →](" + realmBasePath + ":" + baseRoute + "?page=" + strconv.Itoa(clampedPage+1) + ")")
	}
	b.WriteByte('\n')
	return b.String()
}

func shortHex(h string) string {
	if len(h) <= 16 {
		return h
	}
	return h[:12] + "..." + h[len(h)-6:]
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 16 {
		return s
	}
	return s[:10] + "..." + s[len(s)-4:]
}

func renderHome() string {
	livePending := liveEvidenceCount - liveVerifiedCount - liveRejectedCount - liveDisputedCount - liveExpiredCount
	var b strings.Builder
	b.WriteString("# AegisLedger — On-Chain Evidence & DeFi Valuation Portal\n\n")
	b.WriteString(renderNav())
	b.WriteString("Composable, zero-float on-chain ledger on Gno.land where cryptographically sealed public evidence (**SHA-256 + RFC 6962 §2.1 Merkle frontier**) drives deterministic **8-factor DeFi protocol valuations** via independent accredited reviewer consensus.\n\n")

	b.WriteString("## Live Ledger Telemetry (Strictly Separated from Genesis Showcase Fixtures)\n\n")
	b.WriteString("| Metric | Live On-Chain | Genesis Showcase Fixtures |\n|---|---|---|\n")
	b.WriteString("| Tracked Protocols | **" + strconv.Itoa(liveProtocolCount) + "** (Community-Declared) | " + strconv.Itoa(genesisProtocolCount) + " (Benchmark) |\n")
	b.WriteString("| Sealed Evidences | **" + strconv.Itoa(liveEvidenceCount) + "** (" +
		strconv.Itoa(liveVerifiedCount) + " verified · " +
		strconv.Itoa(livePending) + " pending · " +
		strconv.Itoa(liveRejectedCount) + " rejected · " +
		strconv.Itoa(liveDisputedCount) + " disputed · " +
		strconv.Itoa(liveExpiredCount) + " expired) | " +
		strconv.Itoa(genesisEvidenceCount) + " (" + strconv.Itoa(genesisVerifiedCount) + " showcase) |\n")
	b.WriteString("| Valuation Recalculations | **" + strconv.Itoa(liveValuationEventCount) + "** live events | " + strconv.Itoa(genesisValuationEventCount) + " genesis showcase |\n")
	b.WriteString("| Participant Profiles | **" + strconv.Itoa(liveVerifierCount) + "** live profiles | " + strconv.Itoa(genesisVerifierCount) + " genesis profiles |\n")
	b.WriteString("| RFC 6962 Commitment | `" + merkleFrontier.VersionedCommitment() + "` | `O(log N)` frontier |\n\n")

	b.WriteString("**Accredited Reviewer Committee:** `" + CommitteeStatus() + "` (" +
		strconv.Itoa(reviewerCount) + " active accredited reviewers; quorum = " +
		strconv.Itoa(ReviewerQuorum) + ", independent dispute = " + strconv.Itoa(DisputeThreshold) +
		") · **Admin:** `" + shortAddr(adminAddr) + "`\n\n")

	b.WriteString("## Top Protocols by Implied FDV (8-Factor Deterministic Engine)\n\n")
	writeProtocolPageTable(&b, 0, 15)

	b.WriteString("\n## Recent Sealed Evidence Feed\n\n")
	writeEvidencePageTable(&b, 0, 10)

	b.WriteString("\n## Interact via Gnoweb Actions or `gnokey` (Non-Payable)\n\n")
	b.WriteString("- **`SubmitEvidence(...)`** / **`SubmitEvidenceWithSources(...)`** — Permissionlessly seal 1–8 sources on-chain (supports lossless `aegis-sources-v1|...` framing; mismatched `expectedSeal` triggers immediate rejection).\n")
	b.WriteString("- **`AttestEvidence(id, support, rationale)`** — Independent accredited reviewers (`quorum = 2`, submitter excluded) verify or reject `PENDING` claims.\n")
	b.WriteString("- **`ChallengeVerified(id, reason)`** — Accredited non-supporting reviewers may dispute a live `VERIFIED` claim within 1,000 blocks to exclude it and recompute valuation from baseline while preserving all other remaining valid signals.\n")
	b.WriteString("- **`RegisterProtocol(...)`** / **`RegisterVerifier(handle, bio)`** — Permissionlessly onboard community-declared protocols or submitter profiles.\n")
	b.WriteString("- See [Verify & CLI](" + realmBasePath + ":verify) for copy-paste `gnokey` commands and zero-gas `vm/qeval` tamper tests.\n")
	return b.String()
}

func renderProtocols(page int) string {
	total := protocolsByFDV.Size()
	clampedPage, totalPages, offset := normalizePage(page, DefaultPageSize, total)
	var b strings.Builder
	b.WriteString("# Protocol Valuation Board — AegisLedger\n\n")
	b.WriteString(renderNav())
	b.WriteString("Pure integer basis-point arithmetic (`0..10000` bps, zero floats) via `gno.land/p/g1zyxq3dwrjyq3f97wgm0att0wpmz5my5x97z0je/evidence`. Non-genesis listings are **Community-Declared** (permissionless registrations, not official protocol endorsements).\n\n")
	writeProtocolPageTable(&b, offset, DefaultPageSize)
	b.WriteString(renderPager("protocols", clampedPage, totalPages, total))
	return b.String()
}

func writeProtocolPageTable(b *strings.Builder, offset, limit int) {
	b.WriteString("| # | Protocol | Origin | Category | 8-Factor Score | TGE Prob (Base → Live) | Implied FDV | Evidence Delta |\n")
	b.WriteString("|---|---|---|---|---|---|---|---|\n")
	rank := offset
	protocolsByFDV.IterateByOffset(offset, limit, func(key string, value any) bool {
		rank++
		pr := value.(*ProtocolRecord)
		origin := "Community-Declared"
		if pr.IsGenesis {
			origin = "Genesis-Benchmark"
		}
		delta := pr.Current.ImpliedFDVUSD - pr.InitialFDVUSD
		deltaStr := "—"
		if delta != 0 {
			deltaStr = "**" + evidence.FormatSignedUSD(delta) + "**"
		}
		b.WriteString("| " + strconv.Itoa(rank) +
			" | [" + sanitize.TableCell(pr.Name) + "](" + realmBasePath + ":protocol/" + pr.Slug + ")" +
			" | " + origin +
			" | " + sanitize.TableCell(pr.Category) +
			" | " + evidence.FormatBpsPct(pr.Current.CompositeBps) +
			" | " + evidence.FormatBpsPct(pr.InitialTGEBps) + " → **" + evidence.FormatBpsPct(pr.Current.TGEProbBps) + "**" +
			" | **" + evidence.FormatUSD(pr.Current.ImpliedFDVUSD) + "**" +
			" | " + deltaStr + " |\n")
		return false
	})
}

func renderProtocolDetail(slug string) string {
	pr, ok := protocols.Get(slug).(*ProtocolRecord)
	if !ok {
		return renderNotFound("protocol/" + slug)
	}
	origin := "Community-Declared (unendorsed permissionless listing)"
	if pr.IsGenesis {
		origin = "Genesis-Benchmark (demo showcase fixture)"
	}

	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(pr.Name) + " (`" + pr.Slug + "`)\n\n")
	b.WriteString(renderNav())
	b.WriteString("**Origin:** " + origin +
		" · **Category:** " + sanitize.InlineText(pr.Category) +
		" · **Onboarded by:** `" + shortAddr(pr.Creator) + "` (block " + strconv.FormatInt(pr.CreatedHeight, 10) + ")\n\n")

	b.WriteString("## Live Valuation Summary\n\n")
	b.WriteString("| Field | Value |\n|---|---|\n")
	b.WriteString("| Base FDV Anchor | " + evidence.FormatUSD(pr.BaseFDVUSD) + " |\n")
	b.WriteString("| 8-Factor Composite Score | **" + evidence.FormatBpsPct(pr.Current.CompositeBps) + "** (" + strconv.FormatInt(pr.Current.CompositeBps, 10) + " bps) |\n")
	b.WriteString("| Fundamental Multiplier | " + evidence.FormatBpsPct(pr.Current.MultiplierBps) + " (`75% + 0.50 * composite`) |\n")
	b.WriteString("| Full-Launch FDV (100% TGE) | " + evidence.FormatUSD(pr.Current.FullLaunchFDV) + " |\n")
	b.WriteString("| Baseline → Live TGE Probability | " + evidence.FormatBpsPct(pr.InitialTGEBps) + " → **" + evidence.FormatBpsPct(pr.Current.TGEProbBps) + "** (" + evidence.FormatSignedBpsPct(pr.Current.TGEProbBps-pr.InitialTGEBps) + ") |\n")
	b.WriteString("| Baseline → Live Implied FDV | " + evidence.FormatUSD(pr.InitialFDVUSD) + " → **" + evidence.FormatUSD(pr.Current.ImpliedFDVUSD) + "** (" + evidence.FormatSignedUSD(pr.Current.ImpliedFDVUSD-pr.InitialFDVUSD) + ") |\n")
	b.WriteString("| Protocol Evidence Capacity | " + strconv.Itoa(pr.AllHistory.Size()) + " lifetime · " + strconv.Itoa(pr.PendingQueue.Size()) + "/" + strconv.Itoa(MaxPendingPerProtocol) + " pending · " + strconv.Itoa(pr.ActiveSignals.Size()) + " active signals · " + strconv.Itoa(pr.ArchivedSignalCount) + " archived |\n\n")

	b.WriteString("## 8-Factor Fundamental Breakdown\n\n")
	b.WriteString("| Factor | Weight | Score (bps) | Formatted |\n|---|---|---|---|\n")
	writeFactorRow(&b, "TVL Depth", evidence.WeightTVLBps, pr.Factors.TVLBps)
	writeFactorRow(&b, "Protocol Revenue", evidence.WeightRevenueBps, pr.Factors.RevenueBps)
	writeFactorRow(&b, "Growth Momentum", evidence.WeightGrowthBps, pr.Factors.GrowthBps)
	writeFactorRow(&b, "Active Users", evidence.WeightUsersBps, pr.Factors.UsersBps)
	writeFactorRow(&b, "Cohort Retention", evidence.WeightRetentionBps, pr.Factors.RetentionBps)
	writeFactorRow(&b, "Audit & Security", evidence.WeightAuditSecurityBps, pr.Factors.AuditSecurityBps)
	writeFactorRow(&b, "Tokenomics Design", evidence.WeightTokenomicsBps, pr.Factors.TokenomicsBps)
	writeFactorRow(&b, "Ecosystem Composability", evidence.WeightEcosystemBps, pr.Factors.EcosystemBps)

	b.WriteString("\n## On-Chain Valuation Audit Trail (Latest 25)\n\n")
	b.WriteString("| Event | Block | Evidence | Action | Frozen Weight / Shift | TGE Shift | Implied FDV Shift |\n|---|---|---|---|---|---|---|\n")
	if pr.ValuationHistory.Size() == 0 {
		b.WriteString("| — | — | — | No verified valuation shifts yet | — | — | — |\n")
	} else {
		pr.ValuationHistory.ReverseIterateByOffset(0, 25, func(key string, value any) bool {
			ve := value.(*ValuationEvent)
			b.WriteString("| `" + ve.ID + "` | " + strconv.FormatInt(ve.Height, 10) +
				" | [" + ve.EvidenceID + "](" + realmBasePath + ":evidence/" + ve.EvidenceID + ")" +
				" | " + ve.Reason +
				" | " + evidence.FormatBpsPct(ve.FrozenWeightBps) + " / " + evidence.FormatSignedBpsPct(ve.FrozenShiftBps) +
				" | " + evidence.FormatBpsPct(ve.BeforeTGEBps) + " → " + evidence.FormatBpsPct(ve.AfterTGEBps) +
				" | " + evidence.FormatUSD(ve.BeforeFDVUSD) + " → **" + evidence.FormatUSD(ve.AfterFDVUSD) + "** |\n")
			return false
		})
	}

	b.WriteString("\n## Recent Linked Evidence Packages (Latest 25 of " + strconv.Itoa(pr.AllHistory.Size()) + ")\n\n")
	if pr.AllHistory.Size() == 0 {
		b.WriteString("No evidence submitted for this protocol yet.\n")
	} else {
		b.WriteString("| ID | Scope | Status | Verdict | Confidence | Seal (SHA-256) |\n|---|---|---|---|---|---|\n")
		pr.AllHistory.ReverseIterateByOffset(0, 25, func(key string, value any) bool {
			rec, ok := evidenceByID.Get(value.(string)).(*EvidenceRecord)
			if !ok {
				return false
			}
			scope := "LIVE"
			if rec.IsGenesis {
				scope = "GENESIS"
			}
			b.WriteString("| [" + rec.ID + "](" + realmBasePath + ":evidence/" + rec.ID + ")" +
				" | " + scope +
				" | **" + rec.Status + "**" +
				" | `" + rec.Envelope.Verdict + "`" +
				" | " + evidence.FormatBpsPct(rec.Envelope.ConfidenceBps) +
				" | `" + shortHex(rec.Seal) + "` |\n")
			return false
		})
	}
	return b.String()
}

func writeFactorRow(b *strings.Builder, label string, weightBps, scoreBps int64) {
	b.WriteString("| " + label + " | " + evidence.FormatBpsPct(weightBps) +
		" | " + strconv.FormatInt(scoreBps, 10) + " | " + evidence.FormatBpsPct(scoreBps) + " |\n")
}

func renderEvidences(page int) string {
	total := evidencesBySeq.Size()
	clampedPage, totalPages, offset := normalizePage(page, DefaultPageSize, total)
	var b strings.Builder
	b.WriteString("# Sealed Evidence Ledger — AegisLedger\n\n")
	b.WriteString(renderNav())
	b.WriteString("**RFC 6962 Commitment:** `" + merkleFrontier.VersionedCommitment() + "`\n\n")
	writeEvidencePageTable(&b, offset, DefaultPageSize)
	b.WriteString(renderPager("evidences", clampedPage, totalPages, total))
	return b.String()
}

func writeEvidencePageTable(b *strings.Builder, offset, limit int) {
	if evidencesBySeq.Size() == 0 {
		b.WriteString("No evidence anchored yet.\n")
		return
	}
	b.WriteString("| ID | Scope | Protocol | Verdict | Conf | Status | Reviews (✓/✗) | Seal (SHA-256) |\n")
	b.WriteString("|---|---|---|---|---|---|---|---|\n")
	evidencesBySeq.ReverseIterateByOffset(offset, limit, func(key string, value any) bool {
		rec := value.(*EvidenceRecord)
		scope := "LIVE"
		if rec.IsGenesis {
			scope = "GENESIS"
		}
		b.WriteString("| [" + rec.ID + "](" + realmBasePath + ":evidence/" + rec.ID + ")" +
			" | " + scope +
			" | [" + rec.Envelope.ProtocolSlug + "](" + realmBasePath + ":protocol/" + rec.Envelope.ProtocolSlug + ")" +
			" | `" + rec.Envelope.Verdict + "`" +
			" | " + evidence.FormatBpsPct(rec.Envelope.ConfidenceBps) +
			" | **" + rec.Status + "**" +
			" | " + strconv.Itoa(rec.SupportCount) + " / " + strconv.Itoa(rec.RejectCount) +
			" | `" + shortHex(rec.Seal) + "` |\n")
		return false
	})
}

func renderEvidenceDetail(eid string) string {
	rec, ok := evidenceByID.Get(eid).(*EvidenceRecord)
	if !ok {
		return renderNotFound("evidence/" + eid)
	}
	sealCheck := VerifyEvidenceSeal(rec.ID)
	sealBadge := "SEAL MISMATCH"
	if strings.HasPrefix(sealCheck, "OK:") {
		sealBadge = "SEAL VERIFIED ✓ (live on-chain SHA-256 match)"
	}
	scope := "Live On-Chain Submission"
	if rec.IsGenesis {
		scope = "Genesis Demo Fixture (immutable showcase)"
	}

	var b strings.Builder
	b.WriteString("# Evidence Dossier `" + rec.ID + "`\n\n")
	b.WriteString(renderNav())
	b.WriteString("| Field | Value |\n|---|---|\n")
	b.WriteString("| Scope | **" + scope + "** |\n")
	b.WriteString("| Status | **" + rec.Status + "** (Independent Reviews: " + strconv.Itoa(rec.SupportCount) + "/" + strconv.Itoa(ReviewerQuorum) + " support, " + strconv.Itoa(rec.RejectCount) + "/" + strconv.Itoa(RejectThreshold) + " reject, Disputes: " + strconv.Itoa(rec.DisputeCount) + ") |\n")
	b.WriteString("| Linked Protocol | [" + rec.Envelope.ProtocolSlug + "](" + realmBasePath + ":protocol/" + rec.Envelope.ProtocolSlug + ") |\n")
	b.WriteString("| Case Slug | `" + rec.Envelope.CaseSlug + "` |\n")
	b.WriteString("| Verdict & Confidence | `" + rec.Envelope.Verdict + "` · **" + evidence.FormatBpsPct(rec.Envelope.ConfidenceBps) + "** |\n")
	if rec.FrozenWeightBps > 0 {
		b.WriteString("| Frozen Signal Weight / Shift | " + evidence.FormatBpsPct(rec.FrozenWeightBps) + " · " + evidence.FormatSignedBpsPct(rec.FrozenShiftBps) + " (archived: " + strconv.FormatBool(rec.Archived) + ") |\n")
	}
	b.WriteString("| Submitter | `" + rec.Submitter.String() + "` (block " + strconv.FormatInt(rec.CreatedHeight, 10) + ") |\n")
	// L1: Strict RFC-3339 UTC timestamp rendered as plain TableCell without nested hand-written backticks.
	b.WriteString("| Issued At (UTC) | " + sanitize.TableCell(rec.Envelope.IssuedAt) + " |\n")
	b.WriteString("| Canonical SHA-256 Seal | `" + rec.Seal + "` |\n")
	b.WriteString("| Live Integrity Check | **" + sealBadge + "** |\n\n")

	b.WriteString("## Claim\n\n")
	b.WriteString(sanitize.Block(rec.Envelope.Claim) + "\n\n")

	b.WriteString("## Public Sources\n\n")
	for i, src := range rec.Envelope.Sources {
		b.WriteString(strconv.Itoa(i+1) + ". [" + sanitize.InlineText(src.Title) + "](" + sanitize.URL(src.URL) + ")\n")
	}

	b.WriteString("\n## Accredited Reviewer Log\n\n")
	if rec.Votes.Size() == 0 {
		b.WriteString("Awaiting independent accredited reviewer votes (`0/" + strconv.Itoa(ReviewerQuorum) + "`).\n")
	} else {
		b.WriteString("| Reviewer | Position | Block | Rationale |\n|---|---|---|---|\n")
		rec.Votes.Iterate("", "", func(key string, value any) bool {
			vr := value.(*VoteRecord)
			pos := "SUPPORT"
			if !vr.Support {
				pos = "CHALLENGE"
			}
			b.WriteString("| `" + shortAddr(vr.Voter) + "` | " + pos + " | " + strconv.FormatInt(vr.Height, 10) +
				" | " + sanitize.TableCell(vr.Rationale) + " |\n")
			return false
		})
	}

	if rec.DisputeCount > 0 {
		b.WriteString("\n## Post-Verification Disputes\n\n")
		b.WriteString("| Accredited Challenger | Block | Reason |\n|---|---|---|\n")
		rec.Disputers.Iterate("", "", func(key string, value any) bool {
			vr := value.(*VoteRecord)
			b.WriteString("| `" + shortAddr(vr.Voter) + "` | " + strconv.FormatInt(vr.Height, 10) +
				" | " + sanitize.TableCell(vr.Rationale) + " |\n")
			return false
		})
	}
	return b.String()
}

func renderVerifiers(page int) string {
	total := verifiersByRep.Size()
	clampedPage, totalPages, offset := normalizePage(page, DefaultPageSize, total)
	var b strings.Builder
	b.WriteString("# Verifiers & Accredited Reviewer Committee — AegisLedger\n\n")
	b.WriteString(renderNav())
	b.WriteString("**Governance Admin:** `" + adminAddr.String() + "` · **Committee Status:** `" + CommitteeStatus() + "` (" + strconv.Itoa(reviewerCount) + " active accredited reviewers)\n\n")
	if pendingAdminAddr != "" {
		b.WriteString("**Pending Admin Handover:** `" + pendingAdminAddr.String() + "` (awaiting `AcceptAdmin`)\n\n")
	}
	b.WriteString("Reputation determines a submitter's frozen **Signal Weight** (`50.00%–100.00%`) when their claim reaches consensus. Reviewer vote tallies are unweighted (`1` vote per accredited reviewer, `quorum = 2`, submitter excluded).\n\n")
	b.WriteString("| # | Handle | Role | Address | Reputation | Signal Weight | Submitted | Active Verified | Rejected | Disputed | Reviews |\n")
	b.WriteString("|---|---|---|---|---|---|---|---|---|---|---|\n")
	rank := offset
	verifiersByRep.IterateByOffset(offset, DefaultPageSize, func(key string, value any) bool {
		rank++
		vp := value.(*VerifierProfile)
		role := "Submitter"
		if vp.IsReviewer {
			role = "**Accredited Reviewer**"
		}
		if vp.IsGenesis {
			role += " (Genesis)"
		}
		b.WriteString("| " + strconv.Itoa(rank) +
			" | **" + sanitize.TableCell(vp.Handle) + "**" +
			" | " + role +
			" | `" + shortAddr(vp.Addr) + "`" +
			" | **" + strconv.FormatInt(vp.Reputation, 10) + "**" +
			" | " + evidence.FormatBpsPct(vp.SignalWeightBps()) +
			" | " + strconv.Itoa(vp.SubmittedCount) +
			" | " + strconv.Itoa(vp.VerifiedCount) +
			" | " + strconv.Itoa(vp.RejectedCount) +
			" | " + strconv.Itoa(vp.DisputedCount) +
			" | " + strconv.Itoa(vp.AttestationCount) + " |\n")
		return false
	})
	b.WriteString(renderPager("verifiers", clampedPage, totalPages, total))
	return b.String()
}

func renderVerifyGuide() string {
	var b strings.Builder
	b.WriteString("# Independent Verification & CLI Guide — AegisLedger\n\n")
	b.WriteString(renderNav())
	b.WriteString("Every seal, RFC 6962 Merkle commitment, and valuation recalculation is deterministic and verifiable directly against the Onyx testnet without any backend.\n\n")
	b.WriteString("## 1. Verify Stored Evidence Seal (Zero-Gas `qeval`)\n\n")
	b.WriteString("```bash\ngnokey query vm/qeval -remote https://rpc.onyx.testnets.gno.land:443 \\\n  -data 'gno.land/r/g1zyxq3dwrjyq3f97wgm0att0wpmz5my5x97z0je/aegisledger.VerifyEvidenceSeal(\"ev-000001\")'\n```\n\n")
	b.WriteString("## 2. Check Versioned RFC 6962 Merkle Commitment\n\n")
	b.WriteString("```bash\ngnokey query vm/qeval -remote https://rpc.onyx.testnets.gno.land:443 \\\n  -data 'gno.land/r/g1zyxq3dwrjyq3f97wgm0att0wpmz5my5x97z0je/aegisledger.GetMerkleCommitment()'\n```\n\n")
	b.WriteString("## 3. Test Live 1-Byte Tamper Rejection & Seal Lookup\n\n")
	b.WriteString("Pass a modified claim or mismatched 64-hex `expectedSeal` into `SubmitEvidence` (or `VerifyExternalPackage` via `qeval`, which returns `SEAL_MATCH:<hex>` or `REJECTED:SEAL_MISMATCH:...`). Call `LookupSealStatus(\"<hex>\")` to verify on-chain anchoring and consensus status.\n\n")
	b.WriteString("## 4. Export Paginated Ledger JSON\n\n")
	b.WriteString("```bash\ngnokey query vm/qeval -remote https://rpc.onyx.testnets.gno.land:443 \\\n  -data 'gno.land/r/g1zyxq3dwrjyq3f97wgm0att0wpmz5my5x97z0je/aegisledger.GetLedgerSummaryJSON()'\n```\n")
	return b.String()
}

func renderNotFound(path string) string {
	// L1: sanitize.InlineCode already returns a complete fenced code span; do not wrap in extra backticks.
	return "# Not Found\n\n" + renderNav() +
		"Route " + sanitize.InlineCode(path) + " does not exist on AegisLedger.\n"
}
