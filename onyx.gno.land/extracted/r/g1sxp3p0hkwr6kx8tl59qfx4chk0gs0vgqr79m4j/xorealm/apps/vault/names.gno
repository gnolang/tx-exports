package vault

// featureNames describes each of the 64 feature bits in plain words for
// receipts. The exact integer rules are in features.gno and docs/FEATURES.md.
var featureNames = []string{
	"amount is at least 10% of the balance",                                      // 0
	"amount is at least 25% of the balance",                                      // 1
	"amount is at least 50% of the balance",                                      // 2
	"amount is at least 75% of the balance",                                      // 3
	"amount is at least 90% of the balance",                                      // 4
	"amount is at least 95% of the balance",                                      // 5
	"amount is at least 99% of the balance",                                      // 6
	"amount is the whole balance",                                                // 7
	"at least 1 past payment",                                                    // 8
	"at least 3 past payments",                                                   // 9
	"at least 10 past payments",                                                  // 10
	"at least 30 past payments",                                                  // 11
	"amount is at least equal to the largest past payment",                       // 12
	"amount is at least 1.5x the largest past payment",                           // 13
	"amount is at least 2x the largest past payment",                             // 14
	"amount is at least 4x the largest past payment",                             // 15
	"amount is at least 10x the largest past payment",                            // 16
	"amount is at least 0.5x the average past payment",                           // 17
	"amount is at least 1x the average past payment",                             // 18
	"amount is at least 2x the average past payment",                             // 19
	"amount is at least 5x the average past payment",                             // 20
	"amount is at least 10x the average past payment",                            // 21
	"recipient paid at least 1 time before",                                      // 22
	"recipient paid at least 2 times before",                                     // 23
	"recipient paid at least 5 times before",                                     // 24
	"recipient is at least 20% of past payments",                                 // 25
	"recipient is at least 50% of past payments",                                 // 26
	"at least 1 payment in the last 10 minutes",                                  // 27
	"at least 2 payments in the last 10 minutes",                                 // 28
	"at least 4 payments in the last 10 minutes",                                 // 29
	"at least 1 payment in the last hour",                                        // 30
	"at least 3 payments in the last hour",                                       // 31
	"at least 6 payments in the last hour",                                       // 32
	"at least 3 payments in the last 24 hours",                                   // 33
	"at least 10 payments in the last 24 hours",                                  // 34
	"last payment was less than a minute ago",                                    // 35
	"last payment was less than 10 minutes ago",                                  // 36
	"last payment was less than an hour ago",                                     // 37
	"at least 2 distinct recipients in 24 hours",                                 // 38
	"at least 3 distinct recipients in 24 hours",                                 // 39
	"at least 5 distinct recipients in 24 hours",                                 // 40
	"at least 1 new recipient in 24 hours",                                       // 41
	"at least 2 new recipients in 24 hours",                                      // 42
	"at least 4 new recipients in 24 hours",                                      // 43
	"24-hour outflow with this payment reaches 25% of funds",                     // 44
	"24-hour outflow with this payment reaches 50% of funds",                     // 45
	"24-hour outflow with this payment reaches 75% of funds",                     // 46
	"24-hour outflow with this payment reaches 90% of funds",                     // 47
	"fewer than 35% of past payments at this hour of day",                        // 48
	"fewer than 20% of past payments at this hour of day",                        // 49
	"fewer than 10% of past payments at this hour of day",                        // 50
	"no past payment at this hour of day",                                        // 51
	"amount is at least 2x the largest past payment to this recipient",           // 52
	"half the balance or more to a never-paid address",                           // 53
	"established vault paying a never-paid address",                              // 54
	"recipient first paid within the last 24 hours",                              // 55
	"recipient looks like a confirmed address but is not one",                    // 56
	"at least 8 payments this week",                                              // 57
	"at least 32 payments this week",                                             // 58
	"week's spend with this payment reaches 50% of the owner's weekly reference", // 59
	"week's spend with this payment reaches 90% of the owner's weekly reference", // 60
	"owner inactive for an hour or more",                                         // 61
	"owner inactive for a day or more",                                           // 62
	"owner inactive for a week or more",                                          // 63
}
