package rewards

import (
	"strings"

	"gno.land/r/g1ks9gpljncpz4v04567fj73lmghtu36vahc3wmw/covenant/registry"
)

func Render(path string) string {
	if strategy, ok := strings.CutPrefix(path, "approval/"); ok {
		return state.RenderApproval(strategy, registry.Lookup(strategy))
	}
	return state.Render("Covenant rewards", path)
}
