# Counter Realm

A minimal shared counter.

| Function | Kind | Description |
|---|---|---|
| `Increment(cur realm) int` | crossing (tx) | Adds one and emits `CounterChanged`. |
| `Decrement(cur realm) int` | crossing (tx) | Subtracts one; panics at zero. |
| `Value() int` | query | Returns the current value. |
| `Render(path string) string` | query | Markdown view. |

Call from the CLI once deployed:

```sh
gnokey maketx call -pkgpath "<pkgpath>" -func "Increment" \
  -gas-fee 1000000ugnot -gas-wanted 5000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>
```
