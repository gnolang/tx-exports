package vietboard

import "chain/runtime"

func currentHeight() int64 { return runtime.ChainHeight() }
