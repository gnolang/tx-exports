package shipcard

import "strconv"

// Ship is one deploy passport entry.
type Ship struct {
	PkgPath   string
	TxHash    string
	GasUsed   int64
	Deposit   int64 // ugnot storage deposit locked
	Note      string
	Owner     string
	CreatedAt int64 // block height when registered
}

var ships []Ship
var byPath map[string]int // pkgpath -> index+1

func init() {
	byPath = map[string]int{}
}

// Register records a deploy. Caller should be the ship owner namespace.
// gasUsed and depositUgnot are from the addpkg receipt; 0 if unknown.
func Register(cur realm, pkgPath string, txHash string, gasUsed int64, depositUgnot int64, note string) string {
	if pkgPath == "" {
		return "error: empty pkgPath"
	}
	if len(pkgPath) > 200 {
		return "error: pkgPath too long"
	}
	if len(txHash) > 128 {
		return "error: txHash too long"
	}
	if len(note) > 200 {
		return "error: note too long"
	}
	owner := cur.Previous().Address().String()
	s := Ship{
		PkgPath:   pkgPath,
		TxHash:    txHash,
		GasUsed:   gasUsed,
		Deposit:   depositUgnot,
		Note:      note,
		Owner:     owner,
		CreatedAt: 0,
	}
	if idx, ok := byPath[pkgPath]; ok {
		ships[idx-1] = s
		return "updated:" + pkgPath
	}
	ships = append(ships, s)
	byPath[pkgPath] = len(ships)
	return "registered:" + pkgPath
}

func Count(_ realm) int {
	return len(ships)
}

func Get(path string) string {
	idx, ok := byPath[path]
	if !ok {
		return "not found"
	}
	return formatShip(ships[idx-1])
}

func formatShip(s Ship) string {
	out := "## Shipcard\n\n"
	out += "- **path:** `" + s.PkgPath + "`\n"
	out += "- **tx:** `" + s.TxHash + "`\n"
	out += "- **gas used:** " + strconv.FormatInt(s.GasUsed, 10) + "\n"
	out += "- **storage deposit (ugnot):** " + strconv.FormatInt(s.Deposit, 10) + "\n"
	out += "- **owner:** `" + s.Owner + "`\n"
	if s.Note != "" {
		out += "- **note:** " + s.Note + "\n"
	}
	// Canonical public gnoweb-style link for current testnet alias.
	out += "- **open:** https://latest.testnets.gno.land/r/" + stripRealmPrefix(s.PkgPath) + "\n"
	out += "- **gpas:** https://gpas.onyx.testnets.gno.land/?path=" + s.PkgPath + "\n"
	return out
}

func stripRealmPrefix(pkg string) string {
	const p = "gno.land/r/"
	if len(pkg) > len(p) && pkg[:len(p)] == p {
		return pkg[len(p):]
	}
	return pkg
}

func Render(path string) string {
	if path != "" {
		idx, ok := byPath[path]
		if !ok {
			// try full path as data
			idx, ok = byPath[path]
		}
		if ok {
			return formatShip(ships[idx-1])
		}
		// path may be index
		n, err := strconv.Atoi(path)
		if err == nil && n >= 0 && n < len(ships) {
			return formatShip(ships[n])
		}
		return "Shipcard: no ship for `" + path + "`\n\n" + listAll()
	}
	return "# Shipcard\n\nDeploy passports for Gno packages.\n\n" + listAll()
}

func listAll() string {
	if len(ships) == 0 {
		return "_No ships registered yet._\n"
	}
	out := "## Ships (" + strconv.Itoa(len(ships)) + ")\n\n"
	for i, s := range ships {
		out += strconv.Itoa(i) + ". `" + s.PkgPath + "` gas=" + strconv.FormatInt(s.GasUsed, 10) + " deposit=" + strconv.FormatInt(s.Deposit, 10) + "\n"
	}
	return out
}
