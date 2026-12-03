package ward

import (
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1525jkqqf4htcyp0kych09e4hsxe2xt28p9mlny/wardpolicy"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	maxOverviewAgents   = 20
	maxOverviewReceipts = 15
	maxAgentReceipts    = 25
)

// Render serves the interactive gnoweb UI for Ward across sub-routes:
//   - ""            : dashboard overview (metrics, agents, recent receipts)
//   - "register"    : interactive agent registration form
//   - "audit"       : live 3-way escrow solvency & invariant verifier
//   - "agent/<id>"  : agent policy, vault balance, receipts, operator controls
//   - "receipt/<id>": receipt SHA-256 verification, session badge & challenge flow
func Render(path string) string {
	clean := strings.Trim(path, "/")
	switch {
	case clean == "":
		return renderHome()
	case clean == "register":
		return renderRegister()
	case clean == "audit":
		return renderAudit()
	case strings.HasPrefix(clean, "agent/"):
		idStr := strings.TrimPrefix(clean, "agent/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return renderNotFound("Invalid agent ID: " + sanitize.InlineText(idStr))
		}
		return renderAgent(id)
	case strings.HasPrefix(clean, "receipt/"):
		idStr := strings.TrimPrefix(clean, "receipt/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return renderNotFound("Invalid receipt ID: " + sanitize.InlineText(idStr))
		}
		return renderReceipt(id)
	default:
		return renderNotFound("Unknown route: " + sanitize.InlineText(clean))
	}
}

func routeHref(sub string) string {
	base := "/r/ward"
	if strings.HasPrefix(realmPkgPath, "gno.land/") {
		base = "/" + strings.TrimPrefix(realmPkgPath, "gno.land/")
	} else if realmPkgPath != "" {
		base = "/" + strings.TrimPrefix(realmPkgPath, "/")
	}
	if sub == "" {
		return base
	}
	return base + ":" + sub
}

func renderNav(active string) string {
	var b strings.Builder
	b.WriteString("# Ward — On-Chain AI Agent Policy Vault & Action Ledger\n\n")
	b.WriteString("Programmable GNOT spending guardrails, instant operator kill-switches, and SHA-256 action receipts for autonomous agents on Gno.land.\n\n")

	homeVar := "outline"
	regVar := "outline"
	audVar := "outline"
	if active == "home" {
		homeVar = "info"
	} else if active == "register" {
		regVar = "info"
	} else if active == "audit" {
		audVar = "info"
	}

	b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="Dashboard" variant="%s" /> `, routeHref(""), homeVar))
	b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="Register Agent" variant="%s" /> `, routeHref("register"), regVar))
	b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="Solvency Audit" variant="%s" />`, routeHref("audit"), audVar))
	b.WriteString("\n\n")
	return b.String()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString(renderNav("home"))

	invOK, _ := VerifyInvariant()
	if invOK {
		b.WriteString("> [!SUCCESS] Solvency Invariant Verified\n")
		b.WriteString(ufmt.Sprintf("> All vaults reconciled live at block **#%d** (`deposited == locked + spent + withdrawn`, backed by realm banker balance).\n\n", runtime.ChainHeight()))
	} else {
		b.WriteString("> [!CAUTION] Solvency Invariant Mismatch\n")
		b.WriteString("> Inspect the Solvency Audit page immediately.\n\n")
	}

	b.WriteString("<gno-columns>\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Agents & Activity\n\n")
	b.WriteString(ufmt.Sprintf("- **Registered:** %d (%d active, %d paused, %d revoked)\n", nextAgentID, metrics.ActiveAgents, metrics.PausedAgents, metrics.RevokedAgents))
	b.WriteString(ufmt.Sprintf("- **Action Receipts:** %d\n", nextReceiptID))
	b.WriteString(ufmt.Sprintf("- **Challenges:** %d total (%d open, %d slashed)\n", metrics.TotalChallenges, metrics.OpenChallenges, metrics.SlashedChallenges))
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Escrow Accounting\n\n")
	b.WriteString(ufmt.Sprintf("- **Locked in Vaults:** %s\n", wardpolicy.FormatGNOT(metrics.TotalLocked)))
	b.WriteString(ufmt.Sprintf("- **Policy-Capped Spend:** %s\n", wardpolicy.FormatGNOT(metrics.TotalSpent)))
	b.WriteString(ufmt.Sprintf("- **Total Deposited:** %s\n", wardpolicy.FormatGNOT(metrics.TotalDeposited)))
	b.WriteString(ufmt.Sprintf("- **Withdrawn / Refunded:** %s\n", wardpolicy.FormatGNOT(metrics.TotalWithdrawn)))
	b.WriteString("</gno-frame>\n")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("## Registered AI Agents\n\n")
	if nextAgentID == 0 {
		b.WriteString("_No agents registered yet. Open **Register Agent** to onboard your first policy-guarded agent._\n\n")
	} else {
		b.WriteString("| ID | Label | Model | Status | Vault Balance | Epoch Remaining | Receipts |\n")
		b.WriteString("|---|---|---|---|---|---|---|\n")
		height := runtime.ChainHeight()
		shown := 0
		agentsByID.ReverseIterate("", "", func(_ string, v any) bool {
			if shown >= maxOverviewAgents {
				return true
			}
			a := v.(*agentRecord)
			rem := wardpolicy.RemainingEpochBudget(a.policy(), a.budgetSnapshot(), height)
			b.WriteString(ufmt.Sprintf(
				"| [#%d](%s) | %s | %s | `%s` | %s | %s | %d |\n",
				a.ID,
				routeHref("agent/"+strconv.FormatUint(a.ID, 10)),
				sanitize.TableCell(a.Label),
				sanitize.TableCell(a.ModelTag),
				a.Status,
				wardpolicy.FormatGNOT(a.VaultBalance),
				wardpolicy.FormatGNOT(rem),
				a.ReceiptCount,
			))
			shown++
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Recent Action Receipts\n\n")
	if nextReceiptID == 0 {
		b.WriteString("_No action receipts recorded yet._\n\n")
	} else {
		b.WriteString("| Receipt | Agent | Kind | Target | Spend | Input SHA-256 | Status |\n")
		b.WriteString("|---|---|---|---|---|---|---|\n")
		shown := 0
		receiptsByID.ReverseIterate("", "", func(_ string, v any) bool {
			if shown >= maxOverviewReceipts {
				return true
			}
			r := v.(*actionReceipt)
			b.WriteString(ufmt.Sprintf(
				"| [#%d](%s) | [#%d](%s) | %s | `%s` | %s | `%s` | `%s` |\n",
				r.ID,
				routeHref("receipt/"+strconv.FormatUint(r.ID, 10)),
				r.AgentID,
				routeHref("agent/"+strconv.FormatUint(r.AgentID, 10)),
				sanitize.TableCell(r.ActionKind),
				sanitize.TableCell(r.TargetRealm),
				wardpolicy.FormatGNOT(r.SpendAmount),
				wardpolicy.ShortHash(r.InputHash),
				r.Status,
			))
			shown++
			return false
		})
		b.WriteString("\n")
	}

	return b.String()
}

func renderRegister() string {
	var b strings.Builder
	b.WriteString(renderNav("register"))

	b.WriteString("## Register a Policy-Guarded AI Agent\n\n")
	b.WriteString("> [!NOTE] Direct Operator Ownership\n")
	b.WriteString("> The signing wallet becomes the agent's **operator** with exclusive authority to update policy, pause/resume, withdraw unused vault funds, or resolve receipt challenges.\n\n")

	b.WriteString("<gno-frame>\n")
	b.WriteString("### On-Chain Registration Form\n\n")
	b.WriteString(`<gno-form exec="RegisterAgent">` + "\n")
	b.WriteString(`<gno-input name="agentAddr" placeholder="Agent g1... address" required="true" />` + "\n")
	b.WriteString(`<gno-input name="label" placeholder="Agent label (e.g. Treasury Scout)" required="true" />` + "\n")
	b.WriteString(`<gno-input name="modelTag" placeholder="Model / runtime tag (e.g. gpt-5 / openminion)" required="true" />` + "\n")
	b.WriteString(`<gno-input name="maxPerAction" type="number" placeholder="Max spend per action (ugnot)" value="500000" required="true" />` + "\n")
	b.WriteString(`<gno-input name="maxPerEpoch" type="number" placeholder="Max spend per epoch (ugnot)" value="2000000" required="true" />` + "\n")
	b.WriteString(`<gno-input name="epochBlocks" type="number" placeholder="Epoch window length (blocks)" value="100" required="true" />` + "\n")
	b.WriteString(`<gno-input name="allowedTargets" placeholder="Allowed target prefixes CSV or *" value="gno.land/r/" required="true" />` + "\n")
	b.WriteString("</gno-form>\n")
	b.WriteString("</gno-frame>\n\n")

	b.WriteString("### CLI Registration & Initial Funding Example\n\n")
	b.WriteString("```sh\n")
	b.WriteString(ufmt.Sprintf("gnokey maketx call \\\n  -pkgpath %q \\\n  -func RegisterAgent \\\n  -args \"<agent_g1_addr>\" -args \"Scout\" -args \"claude-sonnet\" \\\n  -args 500000 -args 2000000 -args 100 -args \"gno.land/r/\" \\\n  -send 5000000ugnot -gas-fee 10000ugnot -gas-wanted 5000000 \\\n  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <operator_key>\n", realmPkgPath))
	b.WriteString("```\n")
	return b.String()
}

func renderAgent(agentID uint64) string {
	a, exists := agentsByID.Get(padID(agentID)).(*agentRecord)
	if !exists {
		return renderNotFound("Agent #" + strconv.FormatUint(agentID, 10) + " does not exist.")
	}
	height := runtime.ChainHeight()
	pol := a.policy()
	rolled := wardpolicy.RollEpoch(pol, a.budgetSnapshot(), height)
	rem := wardpolicy.RemainingEpochBudget(pol, a.budgetSnapshot(), height)
	blocksLeft := int64(0)
	if rolled.EpochStartHeight+pol.EpochBlocks > height {
		blocksLeft = rolled.EpochStartHeight + pol.EpochBlocks - height
	}

	var b strings.Builder
	b.WriteString(renderNav(""))
	b.WriteString(ufmt.Sprintf("## Agent #%d — %s\n\n", a.ID, sanitize.InlineText(a.Label)))

	switch a.Status {
	case StatusActive:
		b.WriteString("> [!SUCCESS] Agent Active\n")
		b.WriteString("> Policy enforcement is live. Only the registered agent key can submit receipts and draw up to its caps.\n\n")
	case StatusPaused:
		b.WriteString("> [!WARNING] Agent Paused (Kill-Switch Active)\n")
		b.WriteString("> Reason: " + sanitize.InlineText(a.StatusReason) + "\n\n")
	case StatusRevoked:
		b.WriteString("> [!CAUTION] Agent Permanently Revoked\n")
		b.WriteString("> Reason: " + sanitize.InlineText(a.StatusReason) + "\n\n")
	}

	b.WriteString("<gno-columns>\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Identity & Policy\n\n")
	b.WriteString(ufmt.Sprintf("- **Operator:** `%s`\n", a.Operator.String()))
	b.WriteString(ufmt.Sprintf("- **Agent Signer:** `%s`\n", a.AgentAddr.String()))
	b.WriteString(ufmt.Sprintf("- **Model / Runtime:** %s\n", sanitize.InlineText(a.ModelTag)))
	b.WriteString(ufmt.Sprintf("- **Max Per Action:** %s\n", wardpolicy.FormatGNOT(a.MaxPerAction)))
	b.WriteString(ufmt.Sprintf("- **Max Per Epoch:** %s / %d blocks\n", wardpolicy.FormatGNOT(a.MaxPerEpoch), a.EpochBlocks))
	b.WriteString(ufmt.Sprintf("- **Allowed Targets:** `%s`\n", sanitize.InlineText(a.AllowedTargets)))
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Vault & Rolling Epoch\n\n")
	b.WriteString(ufmt.Sprintf("- **Vault Balance:** **%s**\n", wardpolicy.FormatGNOT(a.VaultBalance)))
	b.WriteString(ufmt.Sprintf("- **Epoch Remaining:** %s\n", wardpolicy.FormatGNOT(rem)))
	b.WriteString(ufmt.Sprintf("- **Epoch Spent:** %s (resets in %d blocks)\n", wardpolicy.FormatGNOT(rolled.EpochSpent), blocksLeft))
	b.WriteString(ufmt.Sprintf("- **Lifetime Deposited:** %s\n", wardpolicy.FormatGNOT(a.TotalDeposited)))
	b.WriteString(ufmt.Sprintf("- **Lifetime Spent:** %s\n", wardpolicy.FormatGNOT(a.TotalSpent)))
	b.WriteString(ufmt.Sprintf("- **Withdrawn / Violations:** %s / %d\n", wardpolicy.FormatGNOT(a.TotalWithdrawn), a.Violations))
	b.WriteString("</gno-frame>\n")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("### Recorded Action Receipts\n\n")
	if a.ReceiptCount == 0 {
		b.WriteString("_This agent has not submitted any receipts yet._\n\n")
	} else {
		b.WriteString("| Receipt | Block | Kind | Target | Spend | Output SHA-256 | Status |\n")
		b.WriteString("|---|---|---|---|---|---|---|\n")
		startKey := padID(a.ID) + "/"
		endKey := padID(a.ID) + "0" // '/' (0x2F) < '0' (0x30)
		shown := 0
		receiptsByAgent.ReverseIterate(startKey, endKey, func(_ string, v any) bool {
			if shown >= maxAgentReceipts {
				return true
			}
			rcptID := v.(uint64)
			r := mustGetReceipt(rcptID)
			b.WriteString(ufmt.Sprintf(
				"| [#%d](%s) | #%d | %s | `%s` | %s | `%s` | `%s` |\n",
				r.ID,
				routeHref("receipt/"+strconv.FormatUint(r.ID, 10)),
				r.BlockHeight,
				sanitize.TableCell(r.ActionKind),
				sanitize.TableCell(r.TargetRealm),
				wardpolicy.FormatGNOT(r.SpendAmount),
				wardpolicy.ShortHash(r.OutputHash),
				r.Status,
			))
			shown++
			return false
		})
		b.WriteString("\n")
	}

	if a.Status != StatusRevoked {
		idVal := strconv.FormatUint(a.ID, 10)
		b.WriteString("### Operator Controls\n\n")
		b.WriteString("<gno-columns>\n")
		b.WriteString("<gno-frame>\n")
		if a.Status == StatusActive {
			b.WriteString("#### Emergency Kill-Switch\n\n")
			b.WriteString(`<gno-form exec="PauseAgent">` + "\n")
			b.WriteString(ufmt.Sprintf(`<gno-input name="agentID" type="number" placeholder="Agent ID" value="%s" readonly="true" />`+"\n", idVal))
			b.WriteString(`<gno-input name="reason" placeholder="Reason for pause" required="true" />` + "\n")
			b.WriteString("</gno-form>\n")
		} else {
			b.WriteString("#### Resume Agent\n\n")
			b.WriteString(`<gno-form exec="ResumeAgent">` + "\n")
			b.WriteString(ufmt.Sprintf(`<gno-input name="agentID" type="number" placeholder="Agent ID" value="%s" readonly="true" />`+"\n", idVal))
			b.WriteString("</gno-form>\n")
		}
		b.WriteString("</gno-frame>\n")
		b.WriteString("<gno-columns-sep />\n")
		b.WriteString("<gno-frame>\n")
		b.WriteString("#### Withdraw Vault Balance\n\n")
		b.WriteString(`<gno-form exec="WithdrawVault">` + "\n")
		b.WriteString(ufmt.Sprintf(`<gno-input name="agentID" type="number" placeholder="Agent ID" value="%s" readonly="true" />`+"\n", idVal))
		b.WriteString(`<gno-input name="amount" type="number" placeholder="Amount to withdraw (ugnot)" required="true" />` + "\n")
		b.WriteString("</gno-form>\n")
		b.WriteString("</gno-frame>\n")
		b.WriteString("</gno-columns>\n\n")
	}

	return b.String()
}

func renderReceipt(receiptID uint64) string {
	r, exists := receiptsByID.Get(padID(receiptID)).(*actionReceipt)
	if !exists {
		return renderNotFound("Receipt #" + strconv.FormatUint(receiptID, 10) + " does not exist.")
	}
	agent := mustGetAgent(r.AgentID)

	var b strings.Builder
	b.WriteString(renderNav(""))
	b.WriteString(ufmt.Sprintf("## Action Receipt #%d\n\n", r.ID))

	switch r.Status {
	case ReceiptVerified:
		b.WriteString("> [!SUCCESS] Verified On-Chain Action Receipt\n")
		b.WriteString("> Policy checks passed atomically at execution time.\n\n")
	case ReceiptChallenged:
		b.WriteString("> [!WARNING] Receipt Challenged — Awaiting Operator Resolution\n")
		b.WriteString("> An anomaly has been flagged against this receipt.\n\n")
	case ReceiptSlashed:
		b.WriteString("> [!CAUTION] Violation Upheld (Slashed)\n")
		b.WriteString("> Operator confirmed this receipt violated operational policy.\n\n")
	case ReceiptCleared:
		b.WriteString("> [!INFO] Challenge Cleared\n")
		b.WriteString("> Operator reviewed the challenge and cleared this receipt.\n\n")
	}

	b.WriteString("<gno-frame>\n")
	b.WriteString("### Attestation Details\n\n")
	b.WriteString(ufmt.Sprintf("- **Agent:** [#%d — %s](%s) (`%s`)\n", agent.ID, sanitize.InlineText(agent.Label), routeHref("agent/"+strconv.FormatUint(agent.ID, 10)), r.AgentAddr.String()))
	b.WriteString(ufmt.Sprintf("- **Block Height:** #%d\n", r.BlockHeight))
	b.WriteString(ufmt.Sprintf("- **Action Kind:** %s\n", sanitize.InlineText(r.ActionKind)))
	b.WriteString(ufmt.Sprintf("- **Target Realm / Surface:** `%s`\n", sanitize.InlineText(r.TargetRealm)))
	b.WriteString(ufmt.Sprintf("- **Spend Executed:** %s\n", wardpolicy.FormatGNOT(r.SpendAmount)))
	if r.SpendAmount > 0 {
		b.WriteString(ufmt.Sprintf("- **Payout Recipient:** `%s`\n", r.Recipient.String()))
	}
	if r.SignedBySession {
		b.WriteString(ufmt.Sprintf("- **Auth Mode:** Delegated Gno Session Key (`%s`)\n", r.SessionPubKey.String()))
	} else {
		b.WriteString("- **Auth Mode:** Direct Agent EOA (`MsgCall`)\n")
	}
	b.WriteString("- **Summary:** " + sanitize.InlineText(r.Summary) + "\n\n")
	b.WriteString("**Cryptographic Digests (SHA-256):**\n\n")
	b.WriteString(ufmt.Sprintf("- `inputHash`: `%s`\n", r.InputHash))
	b.WriteString(ufmt.Sprintf("- `outputHash`: `%s`\n", r.OutputHash))
	b.WriteString("</gno-frame>\n\n")

	if ch, hasCh := challengesByRcpt.Get(padID(r.ID)).(*challengeRecord); hasCh {
		b.WriteString("<gno-frame>\n")
		b.WriteString("### Human Oversight Record\n\n")
		b.WriteString(ufmt.Sprintf("- **Challenger:** `%s` (block #%d)\n", ch.Challenger.String(), ch.OpenedHeight))
		b.WriteString("- **Reason:** " + sanitize.InlineText(ch.Reason) + "\n")
		if ch.Resolved {
			outcome := "Cleared"
			if ch.Upheld {
				outcome = "Violation Upheld (Slashed)"
			}
			b.WriteString(ufmt.Sprintf("- **Outcome:** %s (block #%d)\n", outcome, ch.ResolvedHeight))
			b.WriteString("- **Operator Note:** " + sanitize.InlineText(ch.ResolutionNote) + "\n")
		}
		b.WriteString("</gno-frame>\n\n")
	}

	idVal := strconv.FormatUint(r.ID, 10)
	if r.Status == ReceiptVerified {
		b.WriteString("<gno-frame>\n")
		b.WriteString("### Flag / Challenge This Receipt\n\n")
		b.WriteString(`<gno-form exec="ChallengeReceipt">` + "\n")
		b.WriteString(ufmt.Sprintf(`<gno-input name="receiptID" type="number" placeholder="Receipt ID" value="%s" readonly="true" />`+"\n", idVal))
		b.WriteString(`<gno-input name="reason" placeholder="Describe anomaly or policy concern" required="true" />` + "\n")
		b.WriteString("</gno-form>\n")
		b.WriteString("</gno-frame>\n\n")
	} else if r.Status == ReceiptChallenged {
		b.WriteString("<gno-frame>\n")
		b.WriteString("### Operator Resolution\n\n")
		b.WriteString(`<gno-form exec="ResolveChallenge">` + "\n")
		b.WriteString(ufmt.Sprintf(`<gno-input name="receiptID" type="number" placeholder="Receipt ID" value="%s" readonly="true" />`+"\n", idVal))
		b.WriteString(`<gno-input name="uphold" type="checkbox" placeholder="Uphold violation (slash receipt & keep paused)" />` + "\n")
		b.WriteString(`<gno-input name="resolutionNote" placeholder="Operator audit note" required="true" />` + "\n")
		b.WriteString("</gno-form>\n")
		b.WriteString("</gno-frame>\n\n")
	}

	b.WriteString("### Off-Chain Verification Command\n\n")
	b.WriteString("```sh\n")
	b.WriteString(ufmt.Sprintf("ward verify %d --input-file prompt.json --output-file result.json\n", r.ID))
	b.WriteString("```\n")
	return b.String()
}

func renderAudit() string {
	var b strings.Builder
	b.WriteString(renderNav("audit"))
	b.WriteString("## Live Solvency & Security Audit\n\n")

	invOK, detail := VerifyInvariant()
	bankBalance := int64(0)
	if realmAddr.IsValid() {
		bankBalance = banker.NewReadonlyBanker().GetCoin(realmAddr, ugnotDenom)
	}
	summedVaults := int64(0)
	agentsByID.Iterate("", "", func(_ string, v any) bool {
		summedVaults += v.(*agentRecord).VaultBalance
		return false
	})

	if invOK {
		b.WriteString("> [!SUCCESS] All 3 Solvency Invariants Hold\n")
		b.WriteString("> Verified dynamically at block **#" + strconv.FormatInt(runtime.ChainHeight(), 10) + "**.\n\n")
	} else {
		b.WriteString("> [!CAUTION] Invariant Check Failed\n")
		b.WriteString("> `" + sanitize.InlineText(detail) + "`\n\n")
	}

	b.WriteString("| Check | Expected | Observed | Status |\n")
	b.WriteString("|---|---|---|---|\n")
	eqSum := metrics.TotalLocked + metrics.TotalSpent + metrics.TotalWithdrawn
	b.WriteString(ufmt.Sprintf("| Conservation (`deposited == locked + spent + withdrawn`) | %s | %s | `%t` |\n",
		wardpolicy.FormatGNOT(metrics.TotalDeposited),
		wardpolicy.FormatGNOT(eqSum),
		metrics.TotalDeposited == eqSum,
	))
	b.WriteString(ufmt.Sprintf("| AVL Tree Reconciliation (`sum(vaults) == locked`) | %s | %s | `%t` |\n",
		wardpolicy.FormatGNOT(metrics.TotalLocked),
		wardpolicy.FormatGNOT(summedVaults),
		summedVaults == metrics.TotalLocked,
	))
	b.WriteString(ufmt.Sprintf("| Bank Keeper Solvency (`GetCoin(realm, ugnot) >= locked`) | >= %s | %s | `%t` |\n\n",
		wardpolicy.FormatGNOT(metrics.TotalLocked),
		wardpolicy.FormatGNOT(bankBalance),
		bankBalance >= metrics.TotalLocked,
	))

	b.WriteString("<gno-frame>\n")
	b.WriteString("### Gno v1.8 Security Controls Implemented\n\n")
	b.WriteString("- **Direct EOA Gate (`cur.Previous().IsUserCall()`):** Blocks intermediate-realm payment spoofing (`OriginSend` TOCTOU) and `MsgRun` ephemeral proxies on all mutating calls.\n")
	b.WriteString("- **Single-Denom Solvency Reads (`GetCoin`):** Avoids unbounded multi-denom dust gas attacks (`GetCoins`).\n")
	b.WriteString("- **Checks-Effects-Interactions (CEI):** Every vault payout, withdrawal, and revoke refund updates AVL & global accounting state before `SendCoins`.\n")
	b.WriteString("- **Safety Hypothesis (A) + No Exported Globals:** All persisted mutable structs are unexported inside `/r/ward`; `/p/wardpolicy` is pure stateless logic.\n")
	b.WriteString("- **Render Sanitization (`p/nt/markdown/sanitize/v0`):** Every user-supplied string is escaped once at output to prevent `<gno-button>` or link injection.\n")
	b.WriteString("- **Native Session-Key Visibility (`runtime.GetSessionInfo()`):** Records whether each receipt was signed by a delegated Gno session key or master EOA.\n")
	b.WriteString("</gno-frame>\n")
	return b.String()
}

func renderNotFound(msg string) string {
	var b strings.Builder
	b.WriteString(renderNav(""))
	b.WriteString("> [!WARNING] Not Found\n")
	b.WriteString("> " + msg + "\n")
	return b.String()
}
