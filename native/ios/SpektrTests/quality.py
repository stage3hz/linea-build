"""Swift host-only comparison of four paths for the same valid RTT / throughput samples."""
from pathlib import Path
import tempfile, subprocess as sp, statistics as stats, sys
root=Path(__file__).resolve().parents[1]
src=root/'Sources'
module=root.parent/'shared/spektr'
server=(src/'Offline/ServerPool.swift').read_text()
s=server.index('    static func classify(')
fn=server[s:server.index('\n}',s)]
bridge=(src/'Core/SpektrKernels.swift').read_text()
s=bridge.index('enum SpektrQuality {')
adapter=bridge[s:bridge.index('#endif',s)]
start=adapter.index('        if let value')
stop=adapter.index('        var tier')
guards=adapter[start:stop]
assert guards.count('!value.isFinite')==2
without=adapter.replace('SpektrQuality','OnlyValidInputs').replace(guards,'')
def caller(name,mode):
    a=fn.index('#if SPEKTR_QUALITY')
    b=fn.index('#endif',a)+len('#endif')
    change={'swift':'','checked':guards.replace('return nil','preconditionFailure()'),
            'no_checks':fn[a:b].replace('SpektrQuality','OnlyValidInputs'),'spektr':fn[a:b]}[mode]
    return 'enum '+name+' {\n'+fn[:a]+change+fn[b:]+'\n}\n'
paths=[('Original','swift'),('Checked','checked'),('OnlyValid','no_checks'),('Candidate','spektr')]
code='import Foundation\nimport Dispatch\n'+adapter+without+''.join(caller(*p) for p in paths)
code+='''
let values: [Double?] = [nil, 180, 400, 1800, 2000, 2200]
let n = Int(CommandLine.arguments[1])!
@inline(never) func consume(_ tier: String) -> Int { tier == "slow" ? 1 : (tier == "medium" ? 2 : 3) }
'''
for name,mode in paths:
    code+='''
@inline(never) func runNAME(_ n: Int) -> Int {
    var sum = 0
    for i in 0..<n {
        sum &+= consume(NAME.classify(rtt: values[i % 6], kbps: values[(i / 6) % 6]))
    }
    return sum
}
'''.replace('NAME',name)
code+='''
let table: [(String, (Int)->Int)] = [ITEMS]
let bounds: [Double?] = [nil, 0, 199.99, 200, 350, 350.01, 900, 900.01, 1999.99, 2000, 4000]
for a in bounds {
    for b in bounds {
        let expected = Original.classify(rtt:a, kbps:b)
        precondition(Checked.classify(rtt:a,kbps:b)==expected)
        precondition(OnlyValid.classify(rtt:a,kbps:b)==expected)
        precondition(Candidate.classify(rtt:a,kbps:b)==expected)
    }
}
let target = runOriginal(n)
for (_, f) in table { precondition(f(n)==target) }
for r in 0..<20 {
    for i in 0..<4 {
        let (mode, f) = table[(r + (r/4%2==0 ? i : 3-i))%4]
        let t = DispatchTime.now().uptimeNanoseconds
        let actual = f(n)
        let elapsed = DispatchTime.now().uptimeNanoseconds - t
        precondition(actual==target)
        print("TIER_RAW",r,mode,n,elapsed,actual)
    }
}
'''.replace('ITEMS',','.join('("'+mode+'",run'+name+')' for name,mode in paths))
with tempfile.TemporaryDirectory() as td:
    dest=Path(td)
    (dest/'main.swift').write_text(code)
    sp.run(['swiftc','--version'],check=True)
    sp.run(['c++','-O3','-fexceptions','-fwrapv','-ffp-contract=off','-std=c++17','-c',module/'Invizent.cpp','-o',dest/'module.o'],check=True)
    sp.run(['swiftc','-O','-whole-module-optimization','-swift-version','5','-D','SPEKTR_QUALITY','-import-objc-header',module/'Invizent.h',dest/'main.swift',dest/'module.o','-lc++' if sys.platform=='darwin' else '-lstdc++','-o',dest/'test'],check=True)
    measured={mode:[] for name,mode in paths}
    for line in sp.check_output([dest/'test','1000000'],text=True,timeout=60).splitlines():
        print(line)
        tag,r,mode,n,t,total=line.split()
        assert tag=='TIER_RAW' and int(r)==len(measured[mode])
        measured[mode].append(int(t)/int(n))
    for mode,samples in measured.items():
        assert len(samples)==20 and min(samples)>0
        print('TIER_NS',mode,stats.median(samples))
    print('TIER_PASS cases=121 rounds=20 calls=1000000')
