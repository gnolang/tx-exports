package plumbline

import (
	"chain/runtime"

	"gno.land/p/nt/avl/v0"
)

func chainHeight() int64 { return runtime.ChainHeight() }

func avl_new() *avl.Tree { return avl.NewTree() }
