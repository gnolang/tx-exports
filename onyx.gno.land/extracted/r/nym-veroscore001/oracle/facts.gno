package oracle

import "strings"

// leafKeys is the v1 leaf format, in order. The scorer writes exactly these keys in this
// order (scorer/leaf.py KEYS), so one set of facts has one encoding and anyone holding a
// snapshot's leaves rebuilds the same root. Change both together.
var leafKeys = []string{"gs", "gd", "gr", "ag", "hg", "aa", "av", "ak", "pk", "im", "us", "gv", "va"}

// flagKeys may only be 0 or 1.
var flagKeys = map[string]bool{"gs": true, "ag": true, "hg": true, "gv": true, "va": true}

const (
	maxLeaf  = 512 // bytes; a v1 leaf is about 120
	maxCount = 1000000000
)

// Facts is what the oracle saw for one wallet in one snapshot. The gno.land counts come
// from gnoland-1; the AtomOne and Cosmos Hub ones from the same key on those chains,
// which has the same 20 bytes when the same seed is used (coin type 118).
type Facts struct {
	GnoGenesis   bool // gs: in gnoland-1's genesis airdrop
	GnoDays      int  // gd: distinct days with a successful gnoland-1 tx
	GnoRealms    int  // gr: distinct realms it called on gnoland-1
	AtoneGenesis bool // ag: in atomone-1's genesis airdrop
	HubGenesis   bool // hg: in cosmoshub-4's 2021 genesis
	AtoneAge     int  // aa: days since its first atomone-1 tx
	AtoneVotes   int  // av: atomone-1 proposals it voted on
	AtoneStaked  int  // ak: days it had ATONE staked
	Packages     int  // pk: packages it deployed on gnoland-1
	Importers    int  // im: other namespaces importing those packages
	Users        int  // us: distinct wallets using its realms
	GovDAO       bool // gv: GovDAO member
	Validator    bool // va: gnoland-1 validator operator

	Root   string // hex root of the snapshot that proved these facts
	Height int64  // gnoland-1 height that snapshot was read at
}

// factValues are the facts as numbers in leafKeys order, flags as 0 or 1.
func factValues(f *Facts) []int {
	return []int{
		bit(f.GnoGenesis), f.GnoDays, f.GnoRealms, bit(f.AtoneGenesis), bit(f.HubGenesis),
		f.AtoneAge, f.AtoneVotes, f.AtoneStaked, f.Packages, f.Importers, f.Users,
		bit(f.GovDAO), bit(f.Validator),
	}
}

func bit(v bool) int {
	if v {
		return 1
	}
	return 0
}

func parseLeaf(leaf string) (address, *Facts, error) {
	if len(leaf) > maxLeaf {
		return "", nil, errLeaf
	}
	parts := strings.Split(leaf, ";")
	if len(parts) != 2+len(leafKeys) || parts[0] != "v1" {
		return "", nil, errLeaf
	}
	addr := address(parts[1])
	if !isCanonical(addr) { // capitals or bech32m would be another leaf for the same key
		return "", nil, errLeaf
	}
	v := make([]int, len(leafKeys))
	for i, key := range leafKeys {
		kv := parts[2+i]
		if !strings.HasPrefix(kv, key+"=") {
			return "", nil, errLeaf
		}
		n, ok := plainCount(kv[len(key)+1:])
		if !ok || n > maxCount || (flagKeys[key] && n > 1) {
			return "", nil, errLeaf
		}
		v[i] = n
	}
	return addr, &Facts{
		GnoGenesis:   v[0] == 1,
		GnoDays:      v[1],
		GnoRealms:    v[2],
		AtoneGenesis: v[3] == 1,
		HubGenesis:   v[4] == 1,
		AtoneAge:     v[5],
		AtoneVotes:   v[6],
		AtoneStaked:  v[7],
		Packages:     v[8],
		Importers:    v[9],
		Users:        v[10],
		GovDAO:       v[11] == 1,
		Validator:    v[12] == 1,
	}, nil
}

// plainCount reads a count written the one way the scorer writes it: decimal digits, no
// sign and no leading zero. strconv.Atoi also takes "+7", "07" and "-0", other leaves for
// the same facts.
func plainCount(s string) (int, bool) {
	if len(s) == 0 || len(s) > 10 || (s[0] == '0' && len(s) > 1) {
		return 0, false
	}
	n := 0
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
		n = n*10 + int(s[i]-'0')
	}
	return n, true
}
