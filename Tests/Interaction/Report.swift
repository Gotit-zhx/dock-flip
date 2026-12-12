import Foundation

// "DIFF" means the observed result differs from the proposed interaction.
// A diagnostic may include more than one check for the same user-facing issue.
private var total = 0
private var differences = 0

func compare(_ matches: Bool, _ name: String, _ detail: String = "") {
    total += 1
    if !matches { differences += 1 }
    print(matches ? "PASS" : "DIFF", name, detail)
}

func finish() {
    print("\(total) checks, \(total - differences) passed, \(differences) differed from UX goals")
    if differences > 0 { exit(1) }
}
