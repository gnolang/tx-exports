package charterdao

// foundingMembers are the members when the realm is deployed. After that
// the list changes only through passed AddMember / RemoveMember proposals.
// The first three are the project's dedicated demo accounts; the tests
// refer to them by the same names. The fourth is the project author's
// Adena account (on onyx-1 it joined by passed proposal #2; here it is a
// founding member), so a browser wallet can vote; the tests call it author.
var foundingMembers = []address{
	"g1u59fdzszzlkf5put245euvdnn4dml5v8ljs42j", // alice
	"g10v3zrlm8fr6zlfccue5fkydk3gv6t9nfz3l39s", // bob
	"g1hfhfm0znqpjaj2cqxx3ksmnkwn3vtr7hx8726z", // carol
	"g1nv4pwas6xd76u9sdxvkrw2mlhjdce77zs6cpg7", // project author's Adena account
}
