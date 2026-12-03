package hub

// InitialOwner curates sources until ownership is transferred (for example
// to a DAO realm with TransferOwnership).
//
// It is set here, not read at init, because the deploying address is not
// reliably visible to init in every environment, and an ownerless hub could
// never approve a source.
//
// This is the deployer's own address, which is also the namespace the Pocket
// packages are published under.
const InitialOwner = address("g1cdpj7qg4ygf8kndtyvsnvep47mjemc44ql8g52")
