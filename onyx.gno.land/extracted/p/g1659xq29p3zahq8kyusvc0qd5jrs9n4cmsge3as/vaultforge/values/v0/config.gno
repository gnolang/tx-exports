// This instance uses a local-only namespace. Public deployment requires a
// separately verified namespace, source identities and instance manifest.
package values

const LocalOnly = false
const ProfileID = "vfusd-onyx-test-v1"
const AssetPath = "gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/test_asset/vfusd/v0"
const CorePath = "gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/vault/v0"
const DepositEscrowPath = "gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/deposit_escrow/v0"
const ClaimEscrowPath = "gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/claim_escrow/v0"
const SimulatedStrategyPath = "gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/strategy_simulated/v0"
const IdleStrategyPath = "gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/strategy_idle/v0"
const SimulationLossSinkPath = "gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/simulation_loss_sink/v0"
const SimulationEnabled = false

const Decimals = 6
const Seed int64 = 100_000_000
const MinimumDeposit int64 = 1_000_000
const MinimumRedeem int64 = 1_000_000
const EpochSeconds int64 = 60
const RedemptionBudgetBps int64 = 10_000
const FaucetGrant int64 = 1_000_000_000
const FaucetCooldown int64 = 60
const PerAddressIssuanceCap int64 = 10_000_000_000
const GlobalIssuanceCap int64 = 1_000_000_000_000
const InitialTestSubCap int64 = 10_000_000_000
const MaxControllers = 32

// Immutable local demo policy, in settlement-asset base units. These limits
// bound cost-basis capital and gross transfers, not market-value exposure.
const MaxActiveAllocation int64 = 500_000_000
const MaxOperationInput int64 = 250_000_000
const MaxEpochGrossOutflow int64 = 1_000_000_000
const MaxEpochRiskOperations int64 = 16
const MaxOperationSeconds int64 = 60
const MaxSimulationProfit int64 = 10_000_000
const MaxEpochSimulationProfit int64 = 20_000_000
const SimulationLifetimeCap int64 = 100_000_000
