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


def captured_simulator(*args, timeout=120):
    # Keep simctl's own stdout and stderr separate from the launched app's redirected file descriptors.
    try:
        result = subprocess.run(['xcrun', 'simctl', *args], text=True, capture_output=True,
                                timeout=timeout, check=True)
        return {'stdout': result.stdout, 'stderr': result.stderr, 'returncode': result.returncode, 'error': None}
    except (subprocess.SubprocessError, OSError, UnicodeError) as error:
        def text(value):
            return value.decode('utf-8', errors='replace') if isinstance(value, bytes) else value or ''
        return {'stdout': text(getattr(error, 'stdout', None)), 'stderr': text(getattr(error, 'stderr', None)),
                'returncode': getattr(error, 'returncode', None),
                'error': {'type': type(error).__name__, 'message': str(error)}}


def launch_events(log, pid, source):
    if source not in ('console', 'unified'):
        raise ValueError(f'Unknown log source: {source}')
    events = []
    for line in log.splitlines():
        header, marker, event = line.partition('Linea: ')
        if not marker:
            continue
        if source == 'unified':
            # The query is PID-scoped; also reject foreign processes in returned text.
            process = re.search(r'\bInvizent\[(\d+):[^\]]*\]', header)
            if not process or int(process[1]) != pid:
                continue
        # Console files belong to this launch. Do not invent PID prefixes for unprefixed NSLog output.
        events.append(event)
    return events


def measurements(log, pid, source='unified'):
    events = launch_events(log, pid, source)
    if not any(event.startswith('app active') for event in events):
        raise RuntimeError(f'Missing simulator watchdog for PID {pid}')
    return [int(match[1]) for event in events if (match := re.search(r'main thread stalled (\d+) ms', event))]


def resident_kib(pid):
    # The simulator is a host process. RSS is a single snapshot, not peak memory or iOS physical footprint.
    try:
        result = subprocess.check_output(['ps', '-p', str(pid), '-o', 'rss='], text=True, timeout=5).strip()
        return int(result) if result.isdigit() and int(result) > 0 else None
    except (subprocess.SubprocessError, ValueError, OSError):
        return None


def walk(app, out):
    out = out.resolve()
    out.mkdir(parents=True, exist_ok=True)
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
    help_result = captured_simulator('help', 'launch', timeout=30)
    (out / 'simctl-launch-help.json').write_text(json.dumps(help_result, indent=2), encoding='utf-8')
    help_text = help_result['stdout'] + '\n' + help_result['stderr']
    console_supported = help_result['error'] is None and all(flag in help_text for flag in ('--stdout', '--stderr'))
    report = {}
    missing = []
    for name, flags in {**CASES, **CONTROLS}.items():
        stdout_file, stderr_file = out / (name + '.stdout.log'), out / (name + '.stderr.log')
        meta_file = out / (name + '.metadata.json')
        meta = {'case': name, 'pid': None, 'host_rss_kib': None, 'launch_flags': flags,
                'phone': phone, 'runtime': list(version), 'simulator_udid': udid, 'bundle': BUNDLE,
                'observation_seconds': 8, 'console_capture_supported': console_supported,
                'source': None, 'errors': [], 'screenshot': name + '.png',
                'expected_marker': EXPECT.get(name), 'launch_help': 'simctl-launch-help.json'}
        launch_args = ['launch', '--terminate-running-process']
        if console_supported:
            # Truncate before launch so a reused results directory cannot contribute stale markers.
            stdout_file.write_text('', encoding='utf-8')
            stderr_file.write_text('', encoding='utf-8')
            launch_args += ['--stdout=' + str(stdout_file), '--stderr=' + str(stderr_file)]
            meta['console_files'] = [stdout_file.name, stderr_file.name]
        meta['launch'] = captured_simulator(*launch_args, udid, BUNDLE, *flags.split())
        pid = None
        if meta['launch']['error']:
            meta['errors'].append({'stage': 'launch', **meta['launch']['error']})
        else:
            match = re.search(r'^' + re.escape(BUNDLE) + r':\s*(\d+)\s*$', meta['launch']['stdout'], re.MULTILINE)
            if match:
                pid = int(match[1])
                meta['pid'] = pid
            else:
                meta['errors'].append({'stage': 'launch', 'type': 'ValueError', 'message': 'No PID in simctl launch stdout'})
        meta_file.write_text(json.dumps(meta, indent=2), encoding='utf-8')
        log, source = '', None
        if pid is not None:
            time.sleep(8)
            meta['host_rss_kib'] = resident_kib(pid)
            for stage, args in [('screenshot', ('io', udid, 'screenshot', str(out / (name + '.png')))),
                                ('terminate', ('terminate', udid, BUNDLE))]:
                meta[stage + '_result'] = captured_simulator(*args)
                if meta[stage + '_result']['error']:
                    meta['errors'].append({'stage': stage, **meta[stage + '_result']['error']})
            if console_supported:
                source = 'console'
                try:
                    log = stdout_file.read_text(encoding='utf-8') + '\n' + stderr_file.read_text(encoding='utf-8')
                except (OSError, UnicodeError) as error:
                    meta['errors'].append({'stage': 'console-read', 'type': type(error).__name__, 'message': str(error)})
            if source is None or not any(event.startswith('app active') for event in launch_events(log, pid, source)):
                source = 'unified'
                predicate = f'processID == {pid} AND eventMessage CONTAINS "Linea: "'
                fallback = captured_simulator('spawn', udid, 'log', 'show', '--last', '10m', '--style', 'compact',
                                              '--predicate', predicate)
                meta['fallback'] = {'predicate': predicate, **fallback}
                for stream in ('stdout', 'stderr'):
                    (out / (name + '.unified.' + stream + '.log')).write_text(fallback[stream], encoding='utf-8')
                if fallback['error']:
                    meta['errors'].append({'stage': 'unified-read', **fallback['error']})
                log = fallback['stdout']
            meta['source'] = source
        # Raw console/fallback files and all capture errors survive even when the following gates fail.
        meta_file.write_text(json.dumps(meta, indent=2), encoding='utf-8')
        events = launch_events(log, pid, source) if source is not None else []
        checks = [e for e in events if e.startswith(('player backdrop', 'voice menu', 'reaction buttons', 'video ', 'saved search ready', 'reply preview parity', 'music progress isolation', 'frame callbacks', 'pulse controls', 'pulse note layout'))]
        reasons = [error['stage'] + ': ' + error['type'] + ': ' + error['message'] for error in meta['errors']]
        pauses = None
        if source is not None:
            try:
                pauses = measurements(log, pid, source)
            except RuntimeError as error:
                reasons.append(str(error))
        else:
            reasons.append('No launch-scoped log available')
        if any(e.startswith('video failed') for e in checks):
            reasons.append('playback failure')
        elif name in EXPECT and not any(e.startswith(EXPECT[name]) for e in checks):
            reasons.append('Missing expected marker: ' + EXPECT[name])
        if name == 'music-progress-isolation' and not any(e.startswith('frame callbacks ') for e in checks):
            reasons.append('Missing frame callback probe')
        passed = not reasons
        if not passed:
            missing.append(name)
        meta['passed'], meta['gate_errors'] = passed, reasons
        meta_file.write_text(json.dumps(meta, indent=2), encoding='utf-8')
        report[name] = {'pid': pid, 'stalls_ms': pauses if passed else None, 'checks': checks, 'control': name in CONTROLS,
                        'stall_details': [e for e in events if e.startswith('main thread stalled')],
                        'host_rss_kib': meta['host_rss_kib'], 'passed': passed, 'source': source,
                        'errors': reasons, 'metadata': meta_file.name}
        print(name, 'source:', source, 'passed:', passed, 'host RSS KiB:', meta['host_rss_kib'], flush=True)
        if checks:
            print(name, checks, flush=True)
        print(name, 'stalls > 250 ms:', report[name]['stalls_ms'], 'errors:', reasons, flush=True)
        (out / 'timings.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
    if all(report[name]['stalls_ms'] is not None for name in CASES):
        print('Pauses across the selected screens:', sum(len(report[name]['stalls_ms']) for name in CASES))
    else:
        print('Pauses across the selected screens: unavailable because some checks failed')
    if missing:
        raise RuntimeError(f'Screen readiness not confirmed at the 8 second capture: {missing}')


if __name__ == '__main__':
    walk(Path(sys.argv[1]), Path(sys.argv[2]))

