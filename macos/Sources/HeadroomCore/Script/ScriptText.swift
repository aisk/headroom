import Foundation

/// Unicode-scalar based string helpers shared by the built-ins.
enum ScriptText {
    static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace
    }

    static func trim(_ text: String, leading: Bool = true, trailing: Bool = true) -> String {
        var scalars = Substring(text).unicodeScalars[...]
        if leading {
            while let first = scalars.first, isWhitespace(first) { scalars.removeFirst() }
        }
        if trailing {
            while let last = scalars.last, isWhitespace(last) { scalars.removeLast() }
        }
        return String(String.UnicodeScalarView(scalars))
    }

    static func scalars(_ text: String) -> [Unicode.Scalar] {
        Array(text.unicodeScalars)
    }

    static func string(_ scalars: some Sequence<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    static func asciiLower(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        (65...90).contains(scalar.value) ? Unicode.Scalar(scalar.value + 32)! : scalar
    }

    static func asciiUpper(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        (97...122).contains(scalar.value) ? Unicode.Scalar(scalar.value - 32)! : scalar
    }

    /// Index of the first occurrence of `needle` in `haystack` at or after `start`, in scalars.
    /// Knuth–Morris–Pratt, so the time is linear in both lengths.
    static func indexOf(
        _ needle: [Unicode.Scalar], in haystack: [Unicode.Scalar], from start: Int = 0, ignoreCase: Bool = false
    ) -> Int? {
        let fold: (Unicode.Scalar) -> Unicode.Scalar = ignoreCase ? asciiLower : { $0 }
        let pattern = needle.map(fold)
        guard !pattern.isEmpty else { return start <= haystack.count ? start : nil }
        var failure = [Int](repeating: 0, count: pattern.count)
        var k = 0
        for i in pattern.indices.dropFirst() {
            while k > 0 && pattern[i] != pattern[k] { k = failure[k - 1] }
            if pattern[i] == pattern[k] { k += 1 }
            failure[i] = k
        }
        k = 0
        var i = max(start, 0)
        while i < haystack.count {
            let scalar = fold(haystack[i])
            while k > 0 && scalar != pattern[k] { k = failure[k - 1] }
            if scalar == pattern[k] {
                k += 1
                if k == pattern.count { return i - k + 1 }
            }
            i += 1
        }
        return nil
    }

    static func lastIndexOf(_ needle: [Unicode.Scalar], in haystack: [Unicode.Scalar]) -> Int? {
        guard needle.count <= haystack.count,
              let index = indexOf(Array(needle.reversed()), in: Array(haystack.reversed()))
        else {
            return nil
        }
        return haystack.count - needle.count - index
    }
}
