import AppKit

/// Render simple TeX expressions as selectable native text. Unrecognized commands
/// remain visible, and the original Markdown always remains the source of truth.
enum NativeMath {
    private static let symbols: [String:String] = [
        "alpha":"α", "beta":"β", "gamma":"γ", "delta":"δ", "epsilon":"ϵ", "varepsilon":"ε",
        "zeta":"ζ", "eta":"η", "theta":"θ", "vartheta":"ϑ", "iota":"ι", "kappa":"κ",
        "lambda":"λ", "mu":"μ", "nu":"ν", "xi":"ξ", "omicron":"ο", "pi":"π", "rho":"ρ",
        "sigma":"σ", "tau":"τ", "upsilon":"υ", "phi":"ϕ", "varphi":"φ", "chi":"χ", "psi":"ψ", "omega":"ω",
        "Gamma":"Γ", "Delta":"Δ", "Theta":"Θ", "Lambda":"Λ", "Xi":"Ξ", "Pi":"Π",
        "Sigma":"Σ", "Upsilon":"Υ", "Phi":"Φ", "Psi":"Ψ", "Omega":"Ω",
        "times":"×", "cdot":"·", "cdots":"⋯", "ldots":"…", "dots":"…", "vdots":"⋮", "ddots":"⋱",
        "pm":"±", "mp":"∓", "div":"÷", "ast":"∗", "circ":"∘", "oplus":"⊕", "otimes":"⊗", "bullet":"•",
        "sim":"∼", "simeq":"≃", "approx":"≈", "equiv":"≡", "propto":"∝", "leq":"≤", "le":"≤", "ge":"≥",
        "geq":"≥", "ne":"≠", "neq":"≠", "gg":"≫", "ll":"≪", "infty":"∞", "partial":"∂", "nabla":"∇",
        "prod":"∏", "sum":"∑", "int":"∫", "iint":"∬", "iiint":"∭", "oint":"∮", "hbar":"ℏ",
        "in":"∈", "notin":"∉", "subset":"⊂", "supset":"⊃", "subseteq":"⊆", "cup":"∪", "cap":"∩",
        "emptyset":"∅", "forall":"∀", "exists":"∃", "neg":"¬", "land":"∧", "lor":"∨",
        "to":"→", "mapsto":"↦", "rightarrow":"→", "leftarrow":"←", "Rightarrow":"⇒", "Leftarrow":"⇐",
        "leftrightarrow":"↔", "Leftrightarrow":"⇔", "implies":"⇒", "iff":"⇔", "uparrow":"↑", "downarrow":"↓",
        "langle":"⟨", "rangle":"⟩", "lvert":"|", "rvert":"|", "vert":"|", "Vert":"‖", "|":"‖",
        "quad":"　", "qquad":"　　", ",":" ", ":":" ", ";":" ", " ":" ", "!":"", "left":"", "right":"",
        "%":"%", "$":"$", "#":"#", "_":"_", "&":"&", "{":"{", "}":"}", "\\":"\n"
    ]
    private static let functions: Set<String> = ["sin","cos","tan","cot","exp","log","ln","lg","lim","max","min","argmax","argmin","sup","inf","det","Pr","arcsin","arccos","arctan","tanh","mod"]
    private static let accents = ["hat":"\u{0302}","bar":"\u{0305}","overline":"\u{0305}","vec":"\u{20D7}","dot":"\u{0307}","ddot":"\u{0308}","tilde":"\u{0303}"]

    static func inline(_ source: String, font: NSFont) -> NSAttributedString {
        var text = source.trimmingCharacters(in:.whitespacesAndNewlines)
        for pair in [("$$","$$"),("$","$"),("\\(","\\)"),("\\[","\\]")] {
            if text.hasPrefix(pair.0), text.hasSuffix(pair.1), text.count >= pair.0.count+pair.1.count {
                text = String(text.dropFirst(pair.0.count).dropLast(pair.1.count)).trimmingCharacters(in:.whitespacesAndNewlines)
                break
            }
        }
        var parser = Parser(chars:Array(text))
        return parser.read(font, shift:0, depth:0, group:false)
    }

    private struct Parser {
        let chars: [Character]
        var pos = 0

        mutating func read(_ font: NSFont, shift: CGFloat, depth: Int, group: Bool) -> NSAttributedString {
            let result = NSMutableAttributedString()
            var plain = ""
            func flush() {
                if !plain.isEmpty {
                    result.append(NSAttributedString(string:plain, attributes:[.font:font, .baselineOffset:shift]))
                    plain = ""
                }
            }
            if depth >= 32 {
                plain = String(chars[pos...])
                pos = chars.endIndex
                flush()
                return result
            }
            while pos < chars.count {
                let c = chars[pos]; pos += 1
                if c == "}" && group { break }
                if c == "{" {
                    flush()
                    result.append(read(font,shift:shift,depth:depth+1,group:true))
                } else if c == "^" || c == "_" {
                    flush()
                    let offset = font.pointSize * (c == "^" ? 0.38 : -0.22)
                    let small = NSFont(descriptor:font.fontDescriptor,size:max(8,font.pointSize*0.73)) ?? font
                    result.append(argument(small,shift:shift+offset,depth:depth))
                } else if c == "\\" && pos < chars.count {
                    let start = pos
                    while pos < chars.count, chars[pos].isASCII, chars[pos].isLetter { pos += 1 }
                    if pos == start { pos += 1 }
                    let name = String(chars[start..<pos])
                    if let symbol = NativeMath.symbols[name] { plain += symbol; continue }
                    if NativeMath.functions.contains(name) { plain += name; continue }
                    flush()
                    switch name {
                    case "frac","tfrac","dfrac":
                        let small = NSFont(descriptor:font.fontDescriptor,size:max(8,font.pointSize*0.86)) ?? font
                        let up = argument(small,shift:shift+font.pointSize*0.21,depth:depth)
                        let down = argument(small,shift:shift-font.pointSize*0.09,depth:depth)
                        func part(_ value:NSAttributedString) {
                            let grouped = value.string.contains { "+-−×÷⁄=±".contains($0) }
                            if grouped { plain = "("; flush() }
                            result.append(value)
                            if grouped { plain = ")"; flush() }
                        }
                        part(up)
                        plain = "⁄"; flush()
                        part(down)
                    case "sqrt":
                        if pos < chars.count && chars[pos] == "[", let last = chars[pos...].firstIndex(of:"]") {
                            let index = String(chars[(pos+1)..<last]); pos = last+1
                            result.append(NSAttributedString(string:index,attributes:[.font:NSFont.systemFont(ofSize:font.pointSize*0.65),.baselineOffset:shift+font.pointSize*0.4]))
                        }
                        let body = argument(font,shift:shift,depth:depth)
                        plain = "√("; flush()
                        result.append(body); plain = ")"
                    case "text","mathrm","operatorname","mathit","mathbf","textbf","mathsf","mathcal","mathbb":
                        let f: NSFont
                        if name == "mathbf" || name == "textbf" { f = .boldSystemFont(ofSize:font.pointSize) }
                        else if name == "mathit" { f = NSFont(name:"TimesNewRomanPS-ItalicMT",size:font.pointSize) ?? font }
                        else { f = font }
                        let atom = argument(f,shift:shift,depth:depth)
                        if name == "mathbb", let value = ["R":"ℝ","N":"ℕ","C":"ℂ","Z":"ℤ","Q":"ℚ","E":"𝔼","P":"ℙ"][atom.string] {
                            plain = value
                        } else { result.append(atom) }
                    case "begin","end":
                        let env = argument(font,shift:shift,depth:depth).string
                        if !["aligned","align","align*","equation","equation*","gathered"].contains(env) {
                            plain = "\\"+name+"{"+env+"}"
                        }
                    default:
                        if let accent = NativeMath.accents[name] {
                            result.append(argument(font,shift:shift,depth:depth))
                            plain = accent
                        } else { plain = "\\"+name }
                    }
                } else if c == "&", pos < chars.count, chars[pos] == "=" { continue }
                else { plain.append(c) }
            }
            flush()
            return result
        }

        mutating func argument(_ font: NSFont, shift: CGFloat, depth: Int) -> NSAttributedString {
            while pos < chars.count && chars[pos].isWhitespace { pos += 1 }
            guard pos < chars.count else { return NSAttributedString(string:"") }
            if chars[pos] == "{" { pos += 1; return read(font,shift:shift,depth:depth+1,group:true) }
            let start = pos; pos += 1
            if chars[start] == "\\" {
                while pos < chars.count && chars[pos].isASCII && chars[pos].isLetter { pos += 1 }
                if pos > start+1 {
                    var command = Parser(chars:Array(chars[start..<pos]))
                    return command.read(font,shift:shift,depth:depth+1,group:false)
                }
            }
            return NSAttributedString(string:String(chars[start]), attributes:[.font:font,.baselineOffset:shift])
        }
    }
}
