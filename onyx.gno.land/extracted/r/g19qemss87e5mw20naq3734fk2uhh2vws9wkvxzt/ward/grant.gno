package ward

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g19qemss87e5mw20naq3734fk2uhh2vws9wkvxzt/ocap"
)

// Grant issues a root-level Object-Capability from a vault owner to a primary
// delegate (e.g., an AI Coordinator Agent or DAO Operations Committee).
func Grant(
	cur realm,
	vaultID uint64,
	grantee address,
	label string,
	maxPerTx int64,
	bucketCap int64,
	refillPerSec int64,
	totalAllowance int64,
	targetRealm string,
	allowedFuncsCSV string,
	expiresAtUnix int64,
	maxDepth int,
) uint64 {
	v := mustVault(vaultID)
	caller := cur.Previous().Address()
	if caller != v.owner {
		panic("ward: only vault owner can issue root Grant")
	}
	if v.frozen {
		panic("ward: vault is frozen")
	}
	if !grantee.IsValid() {
		panic("ward: invalid grantee address")
	}
	cleanLabel := validateText(label, maxLabelLen, false, "label")
	cleanTarget := strings.TrimSpace(targetRealm)

	normFuncs, err := ocap.NormalizeFuncsCSV(allowedFuncsCSV)
	if err != nil {
		panic("ward: " + err.Error())
	}

	nowUnix := time.Now().Unix()
	if expiresAtUnix > 0 && expiresAtUnix <= nowUnix {
		panic("ward: expiresAtUnix must be in the future (or 0 for no expiry)")
	}

	cav := ocap.Caveat{
		MaxPerTx:       maxPerTx,
		BucketCapacity: bucketCap,
		RefillPerSec:   refillPerSec,
		TotalAllowance: totalAllowance,
		TargetRealm:    cleanTarget,
		AllowedFuncs:   normFuncs,
		ExpiresAtUnix:  expiresAtUnix,
		MaxDepth:       maxDepth,
	}
	if err := cav.Validate(); err != nil {
		panic("ward: " + err.Error())
	}

	nextCapID++
	id := nextCapID
	node := &CapNode{
		id:        id,
		vaultID:   v.id,
		parentID:  0,
		depth:     1,
		grantor:   caller,
		grantee:   grantee,
		label:     cleanLabel,
		caveat:    cav,
		bucket:    ocap.NewTokenBucket(bucketCap, refillPerSec, nowUnix),
		status:    StatusActive,
		createdAt: nowUnix,
	}

	caps.Set(keyU64(id), node)
	vaultCaps.Set(pairKey(v.id, id), id)
	agentCaps.Set(addrCapKey(grantee, id), id)
	v.capCount++

	recordAudit(v.id, id, caller, cur.Previous().PkgPath(), "Grant", OutcomeGranted, totalAllowance, "granted root cap '"+cleanLabel+"' to "+grantee.String(), nowUnix, runtime.ChainHeight())
	chain.Emit(
		"CapabilityGranted",
		"vaultID", strconv.FormatUint(v.id, 10),
		"capID", strconv.FormatUint(id, 10),
		"grantee", grantee.String(),
		"maxPerTx", strconv.FormatInt(maxPerTx, 10),
		"bucketCap", strconv.FormatInt(bucketCap, 10),
		"totalAllowance", strconv.FormatInt(totalAllowance, 10),
		"targetRealm", cleanTarget,
		"maxDepth", strconv.Itoa(maxDepth),
	)
	return id
}

// SubDelegate derives a strictly attenuated child capability from parentCapID.
// Only parent.grantee may call SubDelegate. Enforces ocap.CheckAttenuation across
// every caveat dimension (caps, refill rate, allowance, realm scope, function
// allowlist subset, expiry, and strictly decreasing MaxDepth).
func SubDelegate(
	cur realm,
	parentCapID uint64,
	grantee address,
	label string,
	maxPerTx int64,
	bucketCap int64,
	refillPerSec int64,
	totalAllowance int64,
	targetRealm string,
	allowedFuncsCSV string,
	expiresAtUnix int64,
	maxDepth int,
) uint64 {
	parent := mustCap(parentCapID)
	v := mustVault(parent.vaultID)
	caller := cur.Previous().Address()
	if caller != parent.grantee {
		panic("ward: only parent capability grantee can sub-delegate")
	}
	if v.frozen {
		panic("ward: vault is frozen")
	}
	if !grantee.IsValid() {
		panic("ward: invalid child grantee address")
	}
	cleanLabel := validateText(label, maxLabelLen, false, "label")
	cleanTarget := strings.TrimSpace(targetRealm)

	nowUnix := time.Now().Unix()

	// Ensure entire ancestor chain is active and unexpired.
	for _, anc := range collectChain(parent) {
		if anc.status == StatusRevoked {
			panic("ward: cannot sub-delegate from revoked capability chain")
		}
		if anc.caveat.IsExpired(nowUnix) {
			panic("ward: cannot sub-delegate from expired capability chain")
		}
	}

	if parent.depth >= ocap.MaxDelegationDepth {
		panic("ward: maximum delegation tree depth reached")
	}

	normFuncs, err := ocap.NormalizeFuncsCSV(allowedFuncsCSV)
	if err != nil {
		panic("ward: " + err.Error())
	}
	if expiresAtUnix > 0 && expiresAtUnix <= nowUnix {
		panic("ward: child expiresAtUnix must be in the future")
	}

	childCav := ocap.Caveat{
		MaxPerTx:       maxPerTx,
		BucketCapacity: bucketCap,
		RefillPerSec:   refillPerSec,
		TotalAllowance: totalAllowance,
		TargetRealm:    cleanTarget,
		AllowedFuncs:   normFuncs,
		ExpiresAtUnix:  expiresAtUnix,
		MaxDepth:       maxDepth,
	}

	// Mathematical monotonic attenuation gate: child <= parent on ALL dimensions.
	if err := ocap.CheckAttenuation(parent.caveat, childCav); err != nil {
		panic("ward: " + err.Error())
	}

	// Cannot sub-delegate more lifetime budget than the parent actually has remaining.
	if childCav.TotalAllowance > parent.remainingAllowance() {
		panic("ward: child totalAllowance exceeds parent remaining allowance")
	}

	nextCapID++
	id := nextCapID
	node := &CapNode{
		id:        id,
		vaultID:   v.id,
		parentID:  parent.id,
		depth:     parent.depth + 1,
		grantor:   caller,
		grantee:   grantee,
		label:     cleanLabel,
		caveat:    childCav,
		bucket:    ocap.NewTokenBucket(bucketCap, refillPerSec, nowUnix),
		status:    StatusActive,
		createdAt: nowUnix,
	}

	caps.Set(keyU64(id), node)
	vaultCaps.Set(pairKey(v.id, id), id)
	agentCaps.Set(addrCapKey(grantee, id), id)
	capChildren.Set(pairKey(parent.id, id), id)
	v.capCount++

	recordAudit(v.id, id, caller, cur.Previous().PkgPath(), "SubDelegate", OutcomeSubDelegated, totalAllowance, "sub-delegated from #"+strconv.FormatUint(parent.id, 10)+" to "+grantee.String(), nowUnix, runtime.ChainHeight())
	chain.Emit(
		"CapabilitySubDelegated",
		"vaultID", strconv.FormatUint(v.id, 10),
		"parentCapID", strconv.FormatUint(parent.id, 10),
		"capID", strconv.FormatUint(id, 10),
		"depth", strconv.Itoa(node.depth),
		"grantee", grantee.String(),
		"maxPerTx", strconv.FormatInt(maxPerTx, 10),
		"totalAllowance", strconv.FormatInt(totalAllowance, 10),
	)
	return id
}

// RevokeSubtree performs a deterministic cascading DFS revocation of capID and
// every descendant capability underneath it in one atomic transaction.
// Authorized for: vault owner, cap grantor, cap grantee (self-revoke), or any
// ancestor capability's grantee. Returns the number of newly revoked nodes.
func RevokeSubtree(cur realm, capID uint64) int {
	target := mustCap(capID)
	v := mustVault(target.vaultID)
	caller := cur.Previous().Address()

	authorized := caller == v.owner || caller == target.grantor || caller == target.grantee
	if !authorized {
		for _, anc := range collectChain(target) {
			if anc.grantee == caller || anc.grantor == caller {
				authorized = true
				break
			}
		}
	}
	if !authorized {
		panic("ward: caller not authorized to revoke capability subtree")
	}

	nowUnix := time.Now().Unix()
	revokedCount := 0

	// Iterative DFS over deterministic AVL child index (no recursion stack risk).
	stack := []uint64{capID}
	for len(stack) > 0 {
		currID := stack[len(stack)-1]
		stack = stack[:len(stack)-1]

		node := getCap(currID)
		if node == nil {
			continue
		}
		if node.status != StatusRevoked {
			node.status = StatusRevoked
			node.revokedAt = nowUnix
			node.revokedBy = caller
			revokedCount++
		}

		capChildren.Iterate(pairStart(currID), pairEnd(currID), func(_ string, val any) bool {
			if childID, ok := val.(uint64); ok {
				stack = append(stack, childID)
			}
			return false
		})
	}

	recordAudit(v.id, capID, caller, cur.Previous().PkgPath(), "RevokeSubtree", OutcomeRevoked, 0, "cascaded DFS revoke count="+strconv.Itoa(revokedCount), nowUnix, runtime.ChainHeight())
	chain.Emit(
		"CapabilitySubtreeRevoked",
		"vaultID", strconv.FormatUint(v.id, 10),
		"rootCapID", strconv.FormatUint(capID, 10),
		"revokedCount", strconv.Itoa(revokedCount),
		"by", caller.String(),
	)
	return revokedCount
}

// GetCap returns an immutable value copy of a capability node with live refilled bucket balance.
func GetCap(capID uint64) CapSnapshot {
	c := mustCap(capID)
	v := getVault(c.vaultID)
	return c.snapshot(v, time.Now().Unix())
}

// GetAgentPolicy returns a structured, value-copy policy manifest for an agent address,
// designed for zero-overhead machine consumption via gnomcp / vm/qeval_json.
func GetAgentPolicy(agent address) AgentPolicySnapshot {
	nowUnix := time.Now().Unix()
	out := AgentPolicySnapshot{
		Agent:        agent,
		Capabilities: make([]CapSnapshot, 0),
	}
	if !agent.IsValid() {
		return out
	}

	agentCaps.Iterate(addrStart(agent), addrEnd(agent), func(_ string, val any) bool {
		if len(out.Capabilities) >= maxPageSize {
			return true
		}
		capID, ok := val.(uint64)
		if !ok {
			return false
		}
		c := getCap(capID)
		if c == nil {
			return false
		}
		v := getVault(c.vaultID)
		snap := c.snapshot(v, nowUnix)
		out.Capabilities = append(out.Capabilities, snap)
		out.TotalCount++
		if snap.Status == StatusActive {
			out.ActiveCount++
		}
		return false
	})

	return out
}
