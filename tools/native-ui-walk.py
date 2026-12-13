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
    '312-music-player-cover': '-musicdemo player',
    '313-music-equalizer': '-musicdemo equalizer',
    '315-voice-member-menu': '-channelsdemo voicemenu',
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


def walk(app, out):
    version, phone, udid = device()
    print(phone, version, flush=True)
    simulator('bootstatus', udid, '-b', timeout=600)
    simulator('ui', udid, 'appearance', 'dark')
    simulator('install', udid, str(app.resolve()), timeout=300)
    for service in ('camera', 'microphone', 'photos'):
        simulator('privacy', udid, 'grant', service, BUNDLE)
    report = {}
    for name, flags in CASES.items():
        launch = simulator('launch', '--terminate-running-process', udid, BUNDLE, *flags.split())
        pid = int(launch.rsplit(':', 1)[1])
        time.sleep(8)
        simulator('io', udid, 'screenshot', str(out / (name + '.png')))
        simulator('terminate', udid, BUNDLE)
        log = simulator('spawn', udid, 'log', 'show', '--last', '2m', '--style', 'compact',
                        '--predicate', 'eventMessage CONTAINS "Linea: app active" OR eventMessage CONTAINS "main thread stalled"')
        pauses = measurements(log, pid)
        report[name] = {'pid': pid, 'stalls_ms': pauses}
        print(name, 'stalls > 250 ms:', pauses, flush=True)
        (out / 'timings.json').write_text(json.dumps(report, indent=2))
    print('Pauses across the selected screens:', sum(len(item['stalls_ms']) for item in report.values()))


if __name__ == '__main__':
    walk(Path(sys.argv[1]), Path(sys.argv[2]))
