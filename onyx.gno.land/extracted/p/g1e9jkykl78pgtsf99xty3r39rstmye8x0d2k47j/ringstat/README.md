# `ringstat`

Pure Gno package providing a fixed-capacity ring buffer of `int64` milli-unit sensor samples with deterministic, overflow-safe statistics (`Count`, `Latest`, `Min`, `Max`, `Mean`, fixed-point `EWMA`), chronological `Slice(n)`, milli-unit formatting (`FormatMilli`), and Unicode block `Sparkline(n)` rendering (`▁▂▃▄▅▆▇█`).

Designed for IoT telemetry realms such as `gno.land/r/deviceledger/ledger`, and reusable by any Gno package needing bounded, float-free rolling window analytics.
