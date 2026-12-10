package tabwarden

import "chain/runtime"

func runtimeHeight() int64 { return runtime.ChainHeight() }
