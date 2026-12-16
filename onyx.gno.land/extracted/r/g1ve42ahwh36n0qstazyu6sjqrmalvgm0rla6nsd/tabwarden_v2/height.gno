package tabwarden_v2

import "chain/runtime"

func runtimeHeight() int64 { return runtime.ChainHeight() }
