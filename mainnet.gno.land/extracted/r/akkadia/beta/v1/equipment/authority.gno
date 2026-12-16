package equipment

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/akkadia/beta/accesscontrol"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/akkadia/beta/admin"
)

var mintRealms = avl.NewTree()

func SetMintRealm(cur realm, pkgPath string, allowed bool) {
	assertAdmin(0, cur)
	if !strings.HasPrefix(pkgPath, "gno.land/r/") || len(pkgPath) > 256 || strings.Contains(pkgPath, "#") || strings.Contains(pkgPath, "..") || strings.ContainsAny(pkgPath, " \t\n\r") || strings.HasSuffix(pkgPath, "/") {
		panic("invalid realm path")
	}
	addr := chain.PackageAddress(pkgPath)
	if allowed {
		mintRealms.Set(addr.String(), pkgPath)
	} else {
		mintRealms.Remove(addr.String())
	}
	chain.Emit("SetMintRealm", "path", pkgPath, "address", addr.String(), "allowed", strconv.FormatBool(allowed))
}

func IsMintRealm(addr address) bool { return mintRealms.Has(addr.String()) }

func ListMintRealms(page, count int) Page {
	offset := mustPageOffset(page, count)
	result := []map[string]string{}
	mintRealms.IterateByOffset(offset, count, func(key string, value any) bool {
		result = append(result, map[string]string{"address": key, "path": value.(string)})
		return false
	})
	return Page{Total: mintRealms.Size(), Rows: result}
}

func assertIssuer(_ int, rlm realm) {
	caller := accesscontrol.MustGetUserCaller(0, rlm)
	if !admin.IsAdmin(caller) && !admin.IsOperator(caller) {
		panic("admin or operator access required")
	}
	assertNoCoins()
}

func assertMintRealmCaller(_ int, rlm realm, owner address) {
	accesscontrol.AssertCurrentRealm(0, rlm)
	prev := rlm.Previous()
	if prev.IsUserCall() || prev.PkgPath() == "" || !IsMintRealm(prev.Address()) {
		panic("mint realm required")
	}
	if owner != unsafe.OriginCaller() {
		panic("owner must be origin caller")
	}
	assertAddress(owner)
}

// Nested market/shop calls may carry payment to their origin realm.
func assertMutationCaller(_ int, rlm realm) address {
	accesscontrol.AssertCurrentRealm(0, rlm)
	if rlm.Previous().IsUserCall() {
		assertNoCoins()
	}
	return rlm.Previous().Address()
}

func assertAdmin(_ int, rlm realm) {
	caller := accesscontrol.MustGetUserCaller(0, rlm)
	if !admin.IsAdmin(caller) {
		panic("admin access required")
	}
	assertNoCoins()
}

func assertNoCoins() {
	if len(unsafe.OriginSend()) != 0 {
		panic("attached coins not allowed")
	}
}
