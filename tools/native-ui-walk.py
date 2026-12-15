"""Revisit the slow demo screens with an isolated simulator. No login, network or production data."""
import json
import re
import subprocess
import sys
import time
from datetime import datetime, timezone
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


# The current setup/case record is saved before and after every blocking command.
command_record = None


def save(path, value):
    path.write_text(json.dumps(value, indent=2), encoding='utf-8')


def utc_now():
    return datetime.now(timezone.utc).isoformat()


def captured_command(command, timeout):
    began = time.monotonic()
    result = {'command': command, 'started_at_utc': utc_now(), 'finished_at_utc': None,
              'elapsed_seconds': None, 'stdout': '', 'stderr': '', 'returncode': None, 'error': None}
    if command_record is not None:
        command_record[1].setdefault('commands', []).append(result)
        save(*command_record)
    try:
        completed = subprocess.run(command, text=True, capture_output=True, timeout=timeout, check=True)
        result.update(stdout=completed.stdout, stderr=completed.stderr, returncode=completed.returncode)
    except (subprocess.SubprocessError, OSError, UnicodeError) as error:
        def text(value):
            return value.decode('utf-8', errors='replace') if isinstance(value, bytes) else value or ''
        result.update(stdout=text(getattr(error, 'stdout', None)), stderr=text(getattr(error, 'stderr', None)),
                      returncode=getattr(error, 'returncode', None),
                      error={'type': type(error).__name__, 'message': str(error)})
    result.update(finished_at_utc=utc_now(), elapsed_seconds=round(time.monotonic() - began, 6))
    if command_record is not None:
        save(*command_record)
    return result


def captured_simulator(*args, timeout=120):
    # simctl's own streams are separate from the launched app's redirected file descriptors.
    return captured_command(['xcrun', 'simctl', *args], timeout)


def simulator(*args, timeout=120):
    result = captured_simulator(*args, timeout=timeout)
    if result['error']:
        raise RuntimeError(f"simctl {' '.join(args)}: {result['error']}")
    return result['stdout'].strip()


def device():
    devices = json.loads(simulator('list', 'devices', 'available', '--json'))['devices']
    phones = [(tuple(map(int, re.findall(r'\d+', runtime))), d['name'], d['udid'])
              for runtime, options in devices.items() if 'iOS' in runtime
              for d in options if 'iPhone' in d['name']]
    latest = max(v for v, _, _ in phones)
    current = [d for d in phones if d[0] == latest]
    return max([d for d in current if 'Pro' in d[1] and 'Max' not in d[1]] or current)


def boot_only(out=Path('results')):
    global command_record
    out = out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    began = time.monotonic()
    meta = {'started_at_utc': utc_now(), 'completed': False, 'boot_requested': False}
    command_record = (out / 'preboot.json', meta)
    save(*command_record)
    try:
        version, phone, udid = device()
        devices = json.loads(simulator('list', 'devices', 'available', '--json'))['devices']
        state = next((d['state'] for options in devices.values() for d in options if d['udid'] == udid), None)
        meta.update(phone=phone, runtime=list(version), simulator_udid=udid, observed_state=state)
        if state == 'Shutdown':
            meta['boot_requested'] = True
            simulator('boot', udid)
        elif state not in ('Booted', 'Booting'):
            raise RuntimeError(f'Cannot preboot simulator {udid} in state {state!r}')
        meta['completed'] = True
        print('Simulator preboot:', phone, version, state, 'boot requested:', meta['boot_requested'], flush=True)
    finally:
        meta.update(finished_at_utc=utc_now(), elapsed_seconds=round(time.monotonic() - began, 6))
        save(*command_record)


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


def bounded_unified(log, pid, cutoff):
    """The query uses --timezone UTC. Unknown or late timestamps cannot prove readiness."""
    accepted, rejected = [], []
    end = datetime.fromisoformat(cutoff)
    for number, line in enumerate(log.splitlines(), 1):
        if not launch_events(line, pid, 'unified'):
            continue
        match = re.match(r'^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d(?:\.\d+)?(?:[+-]\d\d:?\d\d|Z)?)(?=\s)', line)
        try:
            stamp = datetime.fromisoformat(match[1].replace('Z', '+00:00')) if match else None
            if stamp is None:
                raise ValueError('no timestamp prefix')
            if stamp.tzinfo is None:
                stamp = stamp.replace(tzinfo=timezone.utc)
        except ValueError:
            rejected.append({'line': number, 'reason': 'unparseable timestamp'})
            continue
        if stamp > end:
            rejected.append({'line': number, 'reason': 'after observation cutoff', 'timestamp': stamp.isoformat()})
        else:
            accepted.append(line)
    return '\n'.join(accepted), rejected


def case_result(name, meta, log, source, complete=False):
    pid = meta['pid']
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
    meta.update(passed=not reasons, gate_errors=reasons, verdict_final=complete, source=source)
    return {'pid': pid, 'stalls_ms': pauses if not reasons else None, 'checks': checks,
            'control': name in CONTROLS, 'stall_details': [e for e in events if e.startswith('main thread stalled')],
            'host_rss_kib': meta['host_rss_kib'], 'passed': not reasons, 'complete': complete,
            'source': source, 'errors': reasons, 'metadata': name + '.metadata.json',
            'observation_cutoff_utc': meta.get('observation_cutoff_utc')}


def resident_kib(pid):
    # The simulator is a host process. RSS is a single snapshot, not peak memory or iOS physical footprint.
    result = captured_command(['ps', '-p', str(pid), '-o', 'rss='], timeout=5)
    value = result['stdout'].strip()
    return int(value) if result['error'] is None and value.isdigit() and int(value) > 0 else None


def walk(app, out):
    global command_record
    out = out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    began = time.monotonic()
    setup = {'started_at_utc': utc_now(), 'completed': False}
    command_record = (out / 'setup.json', setup)
    save(*command_record)
    try:
        version, phone, udid = device()
        setup.update(phone=phone, runtime=list(version), simulator_udid=udid)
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
        save(out / 'simctl-launch-help.json', help_result)
        setup['completed'] = True
    finally:
        setup.update(finished_at_utc=utc_now(), elapsed_seconds=round(time.monotonic() - began, 6))
        save(*command_record)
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
        command_record = (meta_file, meta)
        meta['phase'] = 'launch'
        save(*command_record)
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
        meta['phase'] = 'observation'
        meta['observation_started_at_utc'] = utc_now()
        observation_began = time.monotonic()
        save(*command_record)
        log, source = '', None
        if pid is not None:
            time.sleep(8)
            meta['host_rss_kib'] = resident_kib(pid)
            meta['phase'] = 'screenshot'
            meta['screenshot_result'] = captured_simulator('io', udid, 'screenshot', str(out / (name + '.png')))
            if meta['screenshot_result']['error']:
                meta['errors'].append({'stage': 'screenshot', **meta['screenshot_result']['error']})
            if console_supported:
                source = 'console'
                try:
                    log = stdout_file.read_text(encoding='utf-8') + '\n' + stderr_file.read_text(encoding='utf-8')
                except (OSError, UnicodeError) as error:
                    meta['errors'].append({'stage': 'console-read', 'type': type(error).__name__, 'message': str(error)})
            # Freeze the control slice before any diagnostic work. Never reread it for the verdict.
            meta['observation_cutoff_utc'] = utc_now()
            meta['observation_elapsed_seconds'] = round(time.monotonic() - observation_began, 6)
            meta['console_observation_file'] = name + '.observation.console.log'
            (out / meta['console_observation_file']).write_text(log, encoding='utf-8')
            report[name] = case_result(name, meta, log, source)
            meta['console_observation_passed'] = report[name]['passed']
            meta['console_observation_gate_errors'] = list(report[name]['errors'])
            meta['phase'] = 'observation-saved'
            save(*command_record)
            save(out / 'timings.json', report)
            events = launch_events(log, pid, source) if source is not None else []
            if (not any(e.startswith('app active') for e in events)
                    or name in EXPECT and not any(e.startswith(EXPECT[name]) for e in events)):
                meta['phase'] = 'diagnostic-ps'
                diagnostics = meta['diagnostics'] = {}
                diagnostics['ps'] = captured_command(['ps', '-p', str(pid), '-o', 'pid=,stat=,rss=,etime=,command='], timeout=5)
                for stream in ('stdout', 'stderr'):
                    (out / (name + '.ps.' + stream + '.log')).write_text(diagnostics['ps'][stream], encoding='utf-8')
                live = diagnostics['ps']['error'] is None and any(
                    line.split() and line.split()[0] == str(pid) for line in diagnostics['ps']['stdout'].splitlines())
                if live:
                    meta['phase'] = 'diagnostic-sample'
                    diagnostics['sample_file'] = name + '.sample.txt'
                    diagnostics['sample'] = captured_command(
                        ['/usr/bin/sample', str(pid), '2', '1', '-file', str(out / diagnostics['sample_file'])], timeout=10)
                    for stream in ('stdout', 'stderr'):
                        (out / (name + '.sample.' + stream + '.log')).write_text(diagnostics['sample'][stream], encoding='utf-8')
                else:
                    diagnostics['sample_skipped'] = 'PID not confirmed alive by ps'
            meta['phase'] = 'terminate'
            save(*command_record)
            meta['terminate_result'] = captured_simulator('terminate', udid, BUNDLE)
            if meta['terminate_result']['error']:
                meta['errors'].append({'stage': 'terminate', **meta['terminate_result']['error']})
            if source is None or not any(event.startswith('app active') for event in launch_events(log, pid, source)):
                meta['phase'] = 'unified-read'
                source = 'unified'
                predicate = f'processID == {pid} AND eventMessage CONTAINS "Linea: "'
                fallback = captured_simulator('spawn', udid, 'log', 'show', '--last', '10m', '--style', 'compact',
                                              '--timezone', 'UTC', '--predicate', predicate)
                meta['fallback'] = {'predicate': predicate, **fallback}
                for stream in ('stdout', 'stderr'):
                    (out / (name + '.unified.' + stream + '.log')).write_text(fallback[stream], encoding='utf-8')
                if fallback['error']:
                    meta['errors'].append({'stage': 'unified-read', **fallback['error']})
                log, meta['unified_rejected_events'] = bounded_unified(fallback['stdout'], pid, meta['observation_cutoff_utc'])
                meta['unified_observation_file'] = name + '.observation.unified.log'
                (out / meta['unified_observation_file']).write_text(log, encoding='utf-8')
            meta['source'] = source
        report[name] = case_result(name, meta, log, source, complete=True)
        meta['phase'] = 'complete'
        if not report[name]['passed']:
            missing.append(name)
        save(*command_record)
        save(out / 'timings.json', report)
        print(name, 'source:', source, 'passed:', report[name]['passed'], 'host RSS KiB:', meta['host_rss_kib'], flush=True)
        if report[name]['checks']:
            print(name, report[name]['checks'], flush=True)
        print(name, 'stalls > 250 ms:', report[name]['stalls_ms'], 'errors:', report[name]['errors'], flush=True)
    if all(report[name]['stalls_ms'] is not None for name in CASES):
        print('Pauses across the selected screens:', sum(len(report[name]['stalls_ms']) for name in CASES))
    else:
        print('Pauses across the selected screens: unavailable because some checks failed')
    if missing:
        raise RuntimeError(f'Screen readiness not confirmed at the 8 second capture: {missing}')


if __name__ == '__main__':
    if sys.argv[1:] == ['--boot-only']:
        boot_only()
    elif len(sys.argv) == 3 and '--boot-only' not in sys.argv:
        walk(Path(sys.argv[1]), Path(sys.argv[2]))
    else:
        raise SystemExit('Usage: native-ui-walk.py APP OUT | native-ui-walk.py --boot-only')

