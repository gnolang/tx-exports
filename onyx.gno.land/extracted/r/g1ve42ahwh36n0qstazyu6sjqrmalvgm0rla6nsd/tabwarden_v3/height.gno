package tabwarden_v3

import "chain/runtime"

func runtimeHeight() int64 { return runtime.ChainHeight() }
