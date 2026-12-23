"""Extract the actual Swift calculation paths, excluding unrelated UIKit/Vision/app dependencies."""
from pathlib import Path
import sys
src = Path(__file__).resolve().parents[1] / 'Sources'
out = Path(sys.argv[1])
def between(s, start, stop):
    i = s.index(start)
    return s[i:s.index(stop, i+len(start))]
photo = (src/'Attachments/PhotoPixels.swift').read_text()
voice = (src/'Voice/RecordParts.swift').read_text()
pool = (src/'Offline/ServerPool.swift').read_text()
parts = [
    'import Foundation\nimport CoreGraphics\n',
    between(photo,'struct PhotoFailure:', 'enum PhotoBackground {'),
    'enum VoicePreviewPanel {',
    between(voice,'    private static func waveBars(', '    @objc private func waveTapped('),
    '}',
    'enum NetQuality {',
    between(pool,'    static func classify(', '\n}\n'),
    '}',
    'enum ServerPool {',
    between(pool,'    enum Rtt: Equatable {','    private static let reprobeSeconds:'),
    between(pool,'    static func choose(', '    /// After'),
    '}'
]
joined='\n'.join(parts)+'\n'
# Valid fixtures must never silently time a Swift fallback. Guard only the test copy.
# The upscaler has this check in the application source under SPEKTR_REQUIRE_NATIVE.
for call in [
    'if let result = SpektrVoice.waveBars(samples, count: count) { return result }',
    'if let tier = SpektrQuality.classify(rtt: rtt, kbps: kbps) { return tier }',
    'if let winner = SpektrRoute.choose(current, rtt) { return winner }',
    'if monochrome, let values = SpektrScan.luminance(image) {\n      return (image, values)\n    }',
]:
    if joined.count(call)!=1: raise RuntimeError('Test extraction no longer matches '+call)
    condition=' if monochrome' if call.startswith('if monochrome') else ''
    joined=joined.replace(call,call+' else'+condition+' { preconditionFailure("unexpected Swift fallback") }')
for flag in ('PHOTOS','VOICE','DOCUMENT','ROUTE','QUALITY'):
    if '#if SPEKTR_'+flag not in joined: raise RuntimeError('Missing '+flag)
out.write_text(joined)
