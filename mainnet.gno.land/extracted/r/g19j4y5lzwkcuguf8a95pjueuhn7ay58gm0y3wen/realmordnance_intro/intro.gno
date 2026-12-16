package realmordnance_intro

// Render is a read-only introduction. No state or transaction functions.
func Render(_ string) string {
    return "# Realm Ordnance\n\nAn interactive 3D atlas of Gno.land. Explore deployed realms as buildings across eight islands; activity shapes their appearance.\n\nThe on-chain snapshot is a demonstration sample: 175 of 795 catalogued realms, using activity from mainnet blocks 2316400–2321399. It is not the full live world.\n\n[Explore the live 3D world](https://adhdatom-max.github.io/Realm-Ordnance/)\n\n[Read the on-chain sample data](https://gno.land/r/g19j4y5lzwkcuguf8a95pjueuhn7ay58gm0y3wen/realmordnance)"
}
