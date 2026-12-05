// Package sbnftwallet implements a Soulbound KYC-NFT & Dual-Biometric AI Agent Wallet
// for Gno.land (Gnome Tavern Hackathon + Terminal 3 DID).
//
// Core invariants:
//   - Soulbound: KYC NFTs are strictly non-transferable.
//   - Dual-Biometric 2-of-2: Agent actions require two distinct biometric proofs + monotonic nonce.
//   - Zero-Seed On-Chain: No raw biometrics or seed phrases ever touch the chain (commitments only).
package sbnftwallet

import (
	"strconv"
	"strings"
)

type SoulboundIdentity struct {
	Owner       address
	T3Did       string // Terminal 3 Decentralized Identifier (e.g. did:t3n:...)
	KycHash     string // SHA-256 commitment of off-chain Terminal 3 KYC attestation
	Bio1Commit  string // Commitment of Biometric Factor #1 (e.g. WebAuthn Passkey Device A)
	Bio2Commit  string // Commitment of Biometric Factor #2 (e.g. WebAuthn Passkey Device B / Voice)
	AgentAddr   address
	AgentFrozen bool
	Nonce       uint64
	TxCount     uint64
}

type AuditEvent struct {
	Seq    uint64
	Owner  address
	Action string
	Status string
}

var (
	identities = make(map[address]*SoulboundIdentity)
	auditLog   []AuditEvent
	nextSeq    uint64 = 1
)

// MintSoulbound mints a non-transferable KYC SB-NFT bound to the caller, their Terminal 3 DID,
// and two distinct biometric commitments.
func MintSoulbound(cur realm, t3Did, kycHash, bio1Commit, bio2Commit string, agentAddr address) {
	caller := cur.Previous().Address()
	if _, exists := identities[caller]; exists {
		panic("sbnftwallet: identity already minted for this address")
	}
	if !strings.HasPrefix(t3Did, "did:") || len(t3Did) < 12 {
		panic("sbnftwallet: valid Terminal 3 DID (did:...) is required")
	}
	if len(kycHash) < 16 || len(bio1Commit) < 16 || len(bio2Commit) < 16 {
		panic("sbnftwallet: commitments must be at least 16 chars")
	}
	if bio1Commit == bio2Commit {
		panic("sbnftwallet: biometric factors must be distinct")
	}

	identities[caller] = &SoulboundIdentity{
		Owner:       caller,
		T3Did:       t3Did,
		KycHash:     kycHash,
		Bio1Commit:  bio1Commit,
		Bio2Commit:  bio2Commit,
		AgentAddr:   agentAddr,
		AgentFrozen: false,
		Nonce:       0,
		TxCount:     0,
	}

	recordAudit(caller, "MINT_SBNFT:"+sanitize(t3Did), "SIC")
}

// Transfer is explicitly forbidden: Soulbound NFTs cannot be transferred or stolen.
func Transfer(_ realm, _ address) {
	panic("sbnftwallet: soulbound token is strictly non-transferable (LATRATUS!)")
}

// AuthorizeAgentAction executes a guarded action only when BOTH biometric proofs match
// and the monotonic nonce prevents replay attacks.
func AuthorizeAgentAction(cur realm, owner address, bio1Proof, bio2Proof string, expectedNonce uint64, actionLabel string) {
	id, exists := identities[owner]
	if !exists {
		panic("sbnftwallet: identity not found")
	}
	if id.AgentFrozen {
		panic("sbnftwallet: agent is frozen by owner (NON)")
	}
	caller := cur.Previous().Address()
	if caller != id.Owner && caller != id.AgentAddr {
		panic("sbnftwallet: unauthorized caller (NON)")
	}
	if expectedNonce != id.Nonce {
		panic("sbnftwallet: invalid nonce / replay detected (NON)")
	}
	if bio1Proof != id.Bio1Commit || bio2Proof != id.Bio2Commit {
		recordAudit(owner, "AUTH_FAIL:"+sanitize(actionLabel), "NON")
		panic("sbnftwallet: dual-biometric 2-of-2 verification failed (NON)")
	}

	id.Nonce++
	id.TxCount++
	recordAudit(owner, "AGENT_EXEC:"+sanitize(actionLabel), "SIC")
}

// FreezeAgent lets the SB-NFT owner immediately revoke their AI agent's execution rights.
func FreezeAgent(cur realm, frozen bool) {
	caller := cur.Previous().Address()
	id, exists := identities[caller]
	if !exists {
		panic("sbnftwallet: identity not found")
	}
	id.AgentFrozen = frozen
	if frozen {
		recordAudit(caller, "AGENT_FREEZE", "LATRATUS!")
	} else {
		recordAudit(caller, "AGENT_UNFREEZE", "SIC")
	}
}

func recordAudit(owner address, action, status string) {
	auditLog = append(auditLog, AuditEvent{
		Seq:    nextSeq,
		Owner:  owner,
		Action: action,
		Status: status,
	})
	nextSeq++
}

func sanitize(s string) string {
	s = strings.TrimSpace(s)
	if len(s) > 48 {
		return s[:48]
	}
	if s == "" {
		return "unnamed"
	}
	return s
}

// Render produces a clean Markdown dashboard directly on gnoweb.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# ASGARD KYC / Soulbound-NFT AI Agent Wallet (Terminal 3 + Gno.land)\n\n")
	b.WriteString("> **No Ledger. No paper seed phrase.** Terminal 3 DID + Dual-Biometric 2-of-2 + Soulbound KYC Identity on Gno.land.\n\n")
	b.WriteString("- Registered SB-NFT Identities: **" + strconv.Itoa(len(identities)) + "**\n")
	b.WriteString("- Total Audit Events: **" + strconv.Itoa(len(auditLog)) + "**\n\n")

	b.WriteString("## Recent Audit Trail\n\n")
	if len(auditLog) == 0 {
		b.WriteString("_No events recorded yet._\n")
		return b.String()
	}

	b.WriteString("| # | Owner | Action | Verdict |\n")
	b.WriteString("| --- | --- | --- | --- |\n")
	start := 0
	if len(auditLog) > 15 {
		start = len(auditLog) - 15
	}
	for i := len(auditLog) - 1; i >= start; i-- {
		ev := auditLog[i]
		b.WriteString("| " + strconv.FormatUint(ev.Seq, 10) + " | `" + ev.Owner.String() + "` | " + ev.Action + " | **" + ev.Status + "** |\n")
	}
	return b.String()
}
