//
//  SearchPattern.swift
//  SwiftTerm
//
//  Ported from xterm.js search addon infrastructure.
//

#if !SWIFTTERM_EMBEDDED
/// Literal searches use Unicode equivalence. Regular expressions can
/// distinguish a single scalar from its decomposed spelling.
struct SearchPattern: Equatable {
    let term: String
    let options: SearchOptions

    func hasSameTerm (as other: String?) -> Bool {
        guard let other else { return false }
        return options.regex ? term.utf8.elementsEqual(other.utf8) : term == other
    }

    static func == (lhs: SearchPattern, rhs: SearchPattern) -> Bool {
        lhs.options == rhs.options && lhs.hasSameTerm(as: rhs.term)
    }
}

#endif // !SWIFTTERM_EMBEDDED
