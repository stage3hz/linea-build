"""Remove only the Apple-specific rendering and timers from the reusable Swift fixture."""
from pathlib import Path
import sys
testdir = Path(__file__).resolve().parent
work = Path(sys.argv[1])
parts = (work/'Parts.swift').read_text().replace('import CoreGraphics','')
a = parts.index('    /// Bars 2 pt wide')
b = parts.index('enum NetQuality {',a)
parts = (parts[:a] + '}\n' + parts[b:]).replace('private static func waveBars(', 'static func waveBars(')
(work/'Parts.swift').write_text(parts)

s = (testdir/'main.swift').read_text().replace('import CoreGraphics\n','').replace('import Darwin','import Glibc')
s = s.replace('clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)', 'study_thread_ns()')
s = s.replace('let footprint = study_footprint_bytes()', 'let footprint: Int64 = -1')
a = s.index('        let path = VoicePreviewPanel.wavePath(')
b = s.index('    let times: [Double?]',a)
s = s[:a] + '''        let (bars, top) = VoicePreviewPanel.waveBars(samples: samples(n), count: 104)
        values.append(contentsOf: bars.map { $0.bitPattern })
        values.append(top.bitPattern)
    }
''' + s[b:]
a = s.index('    measure(64) {')
b = s.index('case "route":',a)
s = s[:a] + '''    measure(512) { i in
        let (bars, top) = VoicePreviewPanel.waveBars(samples: input, count: 104)
        return bars[i % 104].bitPattern &+ top.bitPattern
    }
''' + s[b:]
if 'CGPath' in s or 'wavePath' in parts: raise RuntimeError('Apple rendering path remained')
(work/'main.swift').write_text(s)
