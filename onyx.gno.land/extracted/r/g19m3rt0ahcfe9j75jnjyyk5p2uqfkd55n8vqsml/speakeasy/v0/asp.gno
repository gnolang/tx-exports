package speakeasy

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

// ASP is the association-set provider (Privacy Pools), set at deploy time.
// Empty means none: the vault works as a plain shielded pool. With a
// provider, notes are tied to the deposit their value came from by a label
// (label mode), value from different deposits never mixes, and every
// withdrawal proves its deposit's label is in a set the provider
// published. The provider can never move funds or see who withdraws.
//
// Liveness: deposits open only after the provider's first publish, and if
// it then stays silent for aspTimeout blocks, withdrawals no longer need a
// set, so a lost or abandoned provider key can never lock funds in.
const ASP = ""

const (
	// Only the latest root and the one before are accepted, so a label the
	// provider drops stops working after its next publish (the previous
	// root covers proofs in flight).
	assocHistory = 2
	aspTimeout   = 120_960 // blocks, about a week at 5 s
)

var (
	assocRoots  [assocHistory]string
	assocHead   int
	assocURI    string
	lastPublish int64
)

// PublishAssociation records a new association-set root (a Poseidon2 tree
// of approved deposit labels) and where clients can download its leaves.
// Only the provider may call it.
func PublishAssociation(cur realm, root []byte, uri string) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	if ASP == "" {
		panic("this vault has no association-set provider")
	}
	if cur.Previous().Address() != address(ASP) {
		panic("only the association-set provider can publish")
	}
	if !isFieldElement(root) || isZero(root) {
		panic("root must be a non-zero canonical 32-byte field element")
	}
	if len(uri) > 256 {
		panic("uri too long")
	}
	assocRoots[assocHead] = string(root)
	assocHead = (assocHead + 1) % assocHistory
	assocURI = uri
	lastPublish = runtime.ChainHeight()
}

func aspActive() bool {
	return ASP != "" && lastPublish > 0 && runtime.ChainHeight()-lastPublish <= aspTimeout
}

func checkDepositOpen() {
	if ASP != "" && lastPublish == 0 {
		panic("deposits open after the association-set provider publishes its first set")
	}
}

// checkAssoc: a withdrawal while the provider is active must prove against
// one of its recent roots; everything else proves against none (zero).
func checkAssoc(assocRoot []byte, withdrawal bool) {
	if !(withdrawal && aspActive()) {
		if !isZero(assocRoot) {
			panic("no association set applies to this transaction: the association root must be zero")
		}
		return
	}
	for _, r := range assocRoots {
		if r != "" && r == string(assocRoot) {
			return
		}
	}
	panic("unknown association root")
}

// labelMode is the circuit's LabelMode input: 1 with a provider.
func labelMode() []byte {
	if ASP != "" {
		return u64Field(1)
	}
	return u64Field(0)
}

// AssociationProvider returns the provider's address ("" when none).
func AssociationProvider() string { return ASP }

// AssociationActive reports whether withdrawals currently need a set.
func AssociationActive() bool { return aspActive() }

// LabelMode reports whether value from different deposits is kept apart.
func LabelMode() bool { return ASP != "" }

// AssociationRoot returns the latest published root as hex ("" when none).
func AssociationRoot() string {
	return hex.EncodeToString([]byte(assocRoots[(assocHead+assocHistory-1)%assocHistory]))
}

// AssociationURI returns where the latest set's leaves are published.
func AssociationURI() string { return assocURI }

// The deposit log: every deposit's label, amount and depositor, in order,
// so a provider can decide which labels to vouch for. Labels are unique.
const (
	depEntry = 32 + 8 + 40
	depChunk = 64
)

var (
	labelSet  = newChunkIndex()
	depOpen   = &shard{}
	depFull   = newChunkIndex()
	depCount  uint64
)

// labelOf mirrors shielded.DepositLabel: sha256(depositor | nonce) with the
// first byte cleared, so it is a field element bound to the depositor.
func labelOf(depositor address, nonce []byte) []byte {
	d := sha256.Sum256(append([]byte(string(depositor)), nonce...))
	d[0] = 0
	return d[:]
}

func labelUsed(label []byte) bool {
	return labelSet.Has(string(label))
}

func recordDeposit(label []byte, from address, amount int64) {
	// The depositor is kept by label for Ragequit.
	labelSet.Set(string(label), string(from))
	a := string(from)
	for len(a) < 40 {
		a += " "
	}
	depOpen.data += string(label) + string(be64(uint64(amount))) + a[:40]
	depCount++
	if depCount%depChunk == 0 {
		depFull.Set(outKey(depCount/depChunk-1), depOpen.data)
		depOpen.data = ""
	}
}

// DepositCount returns how many deposits have been made.
func DepositCount() uint64 { return depCount }

// Deposits returns up to count deposits from start as comma-separated
// "label:amount:depositor" (label in hex, amount in ugnot).
func Deposits(start, count int) string {
	if start < 0 || count <= 0 || uint64(start) >= depCount {
		return ""
	}
	if count > maxPage {
		count = maxPage
	}
	var b strings.Builder
	for i := start; i < start+count && uint64(i) < depCount; i++ {
		c := depOpen.data
		if uint64(i)/depChunk != depCount/depChunk {
			c, _ = depFull.Get(outKey(uint64(i) / depChunk)).(string)
		}
		e := c[(i%depChunk)*depEntry : (i%depChunk+1)*depEntry]
		if i > start {
			b.WriteString(",")
		}
		b.WriteString(hex.EncodeToString([]byte(e[:32])))
		b.WriteString(":")
		var amt uint64
		for _, x := range []byte(e[32:40]) {
			amt = amt<<8 | uint64(x)
		}
		b.WriteString(strconv.FormatUint(amt, 10))
		b.WriteString(":")
		b.WriteString(strings.TrimSpace(e[40:]))
	}
	return b.String()
}
