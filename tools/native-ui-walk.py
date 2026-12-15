"""Revisit the slow demo screens with an isolated simulator. No login, network or production data."""
import json
import re
import subprocess
import sys
import time
from pathlib import Path

BUNDLE = 'com.linea.messenger.preview'
# Keep the same launch arguments and observation period as native-ios-sim.yml.
CASES = {
    '09c-attach-demo': '-demo 1 -chat 1 -attachdemo 1',
    '25-chat-menu': '-demo 1 -chat 1 -chatdemo menu',
    '35-video-demo': '-demo 1 -chat 1 -videodemo 1',
    '23-music-player': '-musicdemo player',
    '175-chatlook-reply': '-demo 1 -chat 1 -chatlook reply',
    '151-saved-search': '-demo 1 -chatsdemo savedsearch',
    '102-avatar-art': '-profiledemo art',
    '119-banner-preview': '-profiledemo banner',
    # The original full walk stores this palette just before the second player visit.
    '312-music-player-cover': '-musicdemo player -settheme lagoon -setplatina 1',
    '313-music-equalizer': '-musicdemo equalizer',
    '315-voice-member-menu': '-channelsdemo voicemenu',
}


# Run controls separately, outside the count of the eleven previous cases.
CONTROLS = {
    '314-voice': '-channelsdemo voice',
    'video-reopen': CASES['35-video-demo'],
    'saved-search-large': CASES['151-saved-search'] + ' -savedsearchlarge 1',
    'reply-preview-parity': CASES['175-chatlook-reply'] + ' -replypreviewcheck 1',
    'music-progress-isolation': CASES['23-music-player'] + ' -musicprogresscheck 1 -perfmetrics 1',
    'expanded-reactions': '-demo 1 -chat 1 -chatdemo menu -expandreactions 1 -settheme black',
    'pulse-controls': '-demo 1 -chat 1 -pulsecheck 1',
    'pulse-note-layout': '-demo 1 -chat 1 -notedemo 1 -pulsenotecheck 1',
    'pulse-navigation': '-demo 1',
}
EXPECT = {
    '35-video-demo': 'video frame ready',
    'video-reopen': 'video frame ready',
    '23-music-player': 'player backdrop ready',
    '312-music-player-cover': 'player backdrop ready',
    '313-music-equalizer': 'player backdrop ready',
    '315-voice-member-menu': 'voice menu presented',
    '151-saved-search': 'saved search ready 1 of 4',
    'saved-search-large': 'saved search ready 1 of 5000',
    'reply-preview-parity': 'reply preview parity 9/9',
    'music-progress-isolation': 'music progress isolation 20/20',
    'expanded-reactions': 'reaction buttons 7 to 42',
    'pulse-controls': 'pulse controls 4/4',
    'pulse-note-layout': 'pulse note layout passed',
}


def simulator(*args, timeout=120):
    return subprocess.check_output(['xcrun', 'simctl', *args], text=True, timeout=timeout).strip()


def device():
    devices = json.loads(simulator('list', 'devices', 'available', '--json'))['devices']
    phones = [(tuple(map(int, re.findall(r'\d+', runtime))), d['name'], d['udid'])
              for runtime, options in devices.items() if 'iOS' in runtime
              for d in options if 'iPhone' in d['name']]
    latest = max(v for v, _, _ in phones)
    current = [d for d in phones if d[0] == latest]
    return max([d for d in current if 'Pro' in d[1] and 'Max' not in d[1]] or current)


def measurements(log, pid):
    # Never attribute pauses of another launch (including a previous run) to this case.
    lines = [line for line in log.splitlines() if f'Invizent[{pid}:' in line]
    if not any('Linea: app active' in line for line in lines):
        raise RuntimeError(f'Missing simulator watchdog for PID {pid}')
    return [int(match[1]) for line in lines if (match := re.search(r'main thread stalled (\d+) ms', line))]


def resident_kib(pid):
    # The simulator is a host process. RSS is a single snapshot, not peak memory or iOS physical footprint.
    try:
        result = subprocess.check_output(['ps', '-p', str(pid), '-o', 'rss='], text=True, timeout=5).strip()
        return int(result) if result.isdigit() and int(result) > 0 else None
    except (subprocess.SubprocessError, ValueError, OSError):
        return None


def walk(app, out):
    version, phone, udid = device()
    print(phone, version, flush=True)
    simulator('bootstatus', udid, '-b', timeout=600)
    simulator('ui', udid, 'appearance', 'dark')
    simulator('status_bar', udid, 'override', '--time', '9:41', '--batteryState', 'charged', '--batteryLevel', '100')
    simulator('spawn', udid, 'defaults', 'write', 'com.apple.keyboard.preferences',
              'DidShowContinuousPathIntroduction', '-bool', 'true')
    simulator('install', udid, str(app.resolve()), timeout=300)
    for service in ('camera', 'microphone', 'photos'):
        simulator('privacy', udid, 'grant', service, BUNDLE)
    report = {}
    missing = []
    for name, flags in {**CASES, **CONTROLS}.items():
        launch = simulator('launch', '--terminate-running-process', udid, BUNDLE, *flags.split())
        pid = int(launch.rsplit(':', 1)[1])
        time.sleep(8)
        rss = resident_kib(pid)
        simulator('io', udid, 'screenshot', str(out / (name + '.png')))
        simulator('terminate', udid, BUNDLE)
        log = simulator('spawn', udid, 'log', 'show', '--last', '10m', '--style', 'compact',
                        '--predicate', 'eventMessage CONTAINS "Linea: "')
        pauses = measurements(log, pid)
        events = [line.partition('Linea: ')[2] for line in log.splitlines() if f'Invizent[{pid}:' in line]
        checks = [e for e in events if e.startswith(('player backdrop', 'voice menu', 'reaction buttons', 'video ', 'saved search ready', 'reply preview parity', 'music progress isolation', 'frame callbacks', 'pulse controls', 'pulse note layout'))]
        if any(e.startswith('video failed') for e in checks):
            missing.append(name + ' (playback failure)')
        elif name in EXPECT and not any(e.startswith(EXPECT[name]) for e in checks):
            missing.append(name)
        if name == 'music-progress-isolation' and not any(e.startswith('frame callbacks ') for e in checks):
            missing.append(name + ' (frame callback probe)')
        if checks:
            print(name, checks, flush=True)
        print(name, 'host RSS KiB:', rss, flush=True)
        report[name] = {'pid': pid, 'stalls_ms': pauses, 'checks': checks, 'control': name in CONTROLS,
                        'stall_details': [e for e in events if e.startswith('main thread stalled')],
                        'host_rss_kib': rss}
        print(name, 'stalls > 250 ms:', pauses, flush=True)
        (out / 'timings.json').write_text(json.dumps(report, indent=2))
    print('Pauses across the selected screens:', sum(len(report[name]['stalls_ms']) for name in CASES))
    if missing:
        raise RuntimeError(f'Screen readiness not confirmed at the 8 second capture: {missing}')


if __name__ == '__main__':
    walk(Path(sys.argv[1]), Path(sys.argv[2]))

