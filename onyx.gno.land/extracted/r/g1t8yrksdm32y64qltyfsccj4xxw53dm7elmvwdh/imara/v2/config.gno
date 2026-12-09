package imara

// Instance configuration. scripts/build-instances.sh rewrites the kind for the
// demo instance; the live instance keeps the Clarion price source.
const (
	InstanceKind  = "live" // "live" (Clarion price) or "demo" (deployer-set DemoFeed)
	ClarionSymbol = "GNOT/USD"
)
