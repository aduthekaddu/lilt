import sys,io
p='Sources/LiltCore/Line/LineSum.swift'
s=open(p).read(); v=sys.argv[1]
never=lambda s,sig: s.replace(sig,'@inline(never) '+sig.strip() if False else sig.replace('private','@inline(never) private'),1)
MEAS='    private mutating func measured() throws -> Part {'
VAL='    private mutating func value() throws -> Part {'
SIG='    private mutating func signed() throws -> Part {'
POW='    private mutating func power() throws -> Part {'
old='''        let isRaised = tokens[at - 1].isAttached && next?.number.map { $0 == 2 || $0 == 3 } == true
'''
assert old in s
def split(s):
    a='''        depth += 1
        defer { depth -= 1 }
        guard depth <= 24 else { throw Stop.notASum }
        let base = try measured()'''
    assert a in s
    return s.replace(a,'''        depth += 1
        defer { depth -= 1 }
        guard depth <= 24 else { throw Stop.notASum }
        return try raised()
    }

    private mutating func raised() throws -> Part {
        let base = try measured()''')
def share(s):
    a='''            var share = Part(number: part.number / 100, unit: nil, text: "\\(part.text)%", isPercent: true, isBare: true)
            if let word = next?.word, let name = Self.shareNames[word] {
                at += 1
                share.text += " \\(name)"
                share.isDiscount = word == "discount"
            }
            return share
'''
    assert a in s
    return s.replace(a,'''            return Part(number: part.number / 100, unit: nil, text: "\\(part.text)%", isPercent: true, isBare: true)
''')
def simple(s): return s.replace(old,'''        let exponentStart = next?.number
        let isRaised = tokens[at - 1].isAttached && (exponentStart == 2 || exponentStart == 3)
''')
if v=='measured': s=never(s,MEAS)
if v=='value': s=never(s,VAL)
if v=='signed': s=never(s,SIG)
if v=='split': s=split(s)
if v=='noshare': s=share(s)
if v=='simple': s=simple(s)
if v=='all': s=never(never(never(split(simple(s)),MEAS),VAL),SIG)
open(p,'w').write(s)
