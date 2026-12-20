"""Launch the Release UIKit application and verify playback, storage and UI."""
import json
import os
import subprocess
import sys
import time
import shutil
from pathlib import Path

def run(*args, timeout=120):
    return subprocess.check_output(args, text=True, timeout=timeout).strip()

def capture_ui(udid, stage, prefix, terminate_existing=True, failures=None):
    print(f'UI smoke: starting {prefix}/{stage}', flush=True)
    if terminate_existing:
        subprocess.run(['xcrun', 'simctl', 'terminate', udid, 'io.github.nyanz00.NeoEPGStation'],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)
    ui_container = Path(run('xcrun', 'simctl', 'get_app_container', udid, 'io.github.nyanz00.NeoEPGStation', 'data'))
    (ui_container / 'Documents').mkdir(exist_ok=True)
    if stage == 'mini-player':
        shutil.copyfile('tests/fixtures/player-tap.ts', ui_container / 'Documents/player-tap.ts')
    marker = ui_container / f'Documents/ui-{stage}-smoke.json'
    marker.unlink(missing_ok=True)
    os.environ['SIMCTL_CHILD_NEO_EPG_UI_SMOKE'] = stage
    launched_at = time.time()
    launch_arguments = ('xcrun', 'simctl', 'launch',
                        f'--stdout={ui_container}/Documents/ui-{stage}-stdout.txt',
                        f'--stderr={ui_container}/Documents/ui-{stage}-stderr.txt',
                        udid, 'io.github.nyanz00.NeoEPGStation')
    try:
        launched = run(*launch_arguments)
    except subprocess.TimeoutExpired:
        # A freshly booted simulator can stall in SpringBoard before launch.
        # Restart only the synthetic UI scenario, never a production mutation.
        Path(f'dist/{prefix}-{stage}-launch-retry.txt').write_text('simctl launch timed out after 120s; retrying once\n')
        run('xcrun', 'simctl', 'bootstatus', udid, '-b', timeout=180)
        subprocess.run(['xcrun', 'simctl', 'terminate', udid, 'io.github.nyanz00.NeoEPGStation'],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)
        marker.unlink(missing_ok=True)
        launched = run(*launch_arguments, timeout=180)
    for _ in range(90):
        if marker.exists():
            break
        time.sleep(1)
    # Preserve partial evidence even if the application never completes a test.
    for pattern in (f'ui-{stage}-*.txt', 'ui-*-progress.txt', 'ui-*-smoke.json', 'recording-*.png', 'recording-*-geometry.json', 'recording-opening-times.json', 'recording-scroll-times.json'):
        for source in (ui_container/'Documents').glob(pattern):
            shutil.copyfile(source,Path('dist')/f'{prefix}-{source.name}')
    if not marker.exists():
        pid = launched.rsplit(':', 1)[-1].strip()
        process = subprocess.run(['ps','-p',pid,'-o','pid,state,etime,%cpu'],capture_output=True,text=True,timeout=10)
        Path(f'dist/{prefix}-{stage}-startup.json').write_text(json.dumps({'success':False,'reason':'completion result missing','launch':launched,'process':process.stdout,'processError':process.stderr},indent=2))
        try:
            run('xcrun','simctl','io',udid,'screenshot',f'dist/{prefix}-{stage}-timeout.png',timeout=30)
        except (subprocess.SubprocessError, OSError):
            pass
        for source in (Path.home()/'Library/Logs/DiagnosticReports').glob('NeoEPGStation*'):
            if source.is_file() and source.stat().st_mtime >= launched_at-30:
                shutil.copyfile(source,Path('dist')/f'{prefix}-{source.name}')
        raise RuntimeError(f'{prefix}/{stage} did not finish; startup logs and partial screenshots were preserved')
    result = json.loads(marker.read_text())
    if prefix == 'ui-ipad' and stage == 'ipad-player':
        # UIKit on iPad can draw the small thumb while currentThumbImage is nil.
        # Preserve that API observation, and assert the actual pixels/geometry.
        picture = ui_container / 'Documents/ipad-player-landscape.png'
        state = result.get('state', {})
        logical_width = max(state.get('windowWidth', 0), state.get('windowHeight', 0))
        painted = json.loads(run('swift', 'scripts/check-seek-thumb.swift', str(picture), str(logical_width)))
        metrics = result.get('ipadSeekThumbMetrics', {})
        flags = ['buttonRotates', 'swipeReturnsPortrait', 'swipeEntersLandscape', 'deniedSceneUsesOwnedRotation',
                 'autoRestoresWindowLayout', 'manualDirectionSurvivesWindowResize',
                 'rotationNoticeExpiresWhilePlaying', 'rotationKeepsMediaAndPlayback']
        result['nativeImageGetterAssertion'] = result.get('ipadSeekThumbSmall')
        result['nativeOverallAssertion'] = result.get('success')
        result['renderedSeekThumb'] = painted
        result['ipadSeekThumbSmall'] = (painted.get('success') is True and
            0 < metrics.get('thumbWidth', 999) <= 16 and metrics.get('height', 0) >= 32)
        result['success'] = (result['ipadSeekThumbSmall'] and all(result.get(flag) == True for flag in flags)
                             and all(result.get('playerGestureChecks', {}).values()))
    Path(f'dist/{prefix}-{stage}.json').write_text(json.dumps(result, indent=2) + '\n')
    if stage == 'recording-features':
        for pattern in ('recording-*.png', 'recording-*-geometry.json', 'recording-opening-times.json', 'recording-scroll-times.json'):
            for source in (ui_container/'Documents').glob(pattern):
                shutil.copyfile(source,Path('dist')/f'{prefix}-{source.name}')
    if stage in ('recorded-bulk','encode'):
        for source in (ui_container/'Documents').glob('encode-*.png' if stage == 'encode' else 'recorded-bulk-*.png'):
            shutil.copyfile(source,Path('dist')/f'{prefix}-{source.name}')
    if stage == 'program-search':
        for pattern in ('program-search-*.png', 'rules-*.png'):
            for source in (ui_container/'Documents').glob(pattern):
                shutil.copyfile(source,Path('dist')/f'{prefix}-{source.name}')
    expected_route = ('connection' if stage == 'ipad-connection' else 'settings' if stage.startswith('settings')
                      else 'history' if stage == 'history' else 'search' if stage == 'program-search' else 'recorded')
    if (result.get('success') is not True or result.get('recordCount') != 4
        or result.get('theme') != 'neon-teal-dark'
        or result.get('uiEngine') != 'Swift / UIKit'
        or result.get('retainedList') is not True
        or result.get('route') != expected_route):
        if failures is None:
            raise RuntimeError(f'UI smoke failed: {result}')
        failures.append(f'{prefix}/{stage}: {[key for key, value in result.get("checks", {}).items() if value is not True]}')
    if prefix == 'ui-ipad' and result.get('sidebarWidth') != (0 if stage == 'ipad-connection' else 240):
        if failures is None:
            raise RuntimeError(f"Unexpected iPad sidebar width: {result.get('sidebarWidth')}")
        failures.append(f"{prefix}: unexpected sidebar width {result.get('sidebarWidth')}")
    run('xcrun', 'simctl', 'io', udid, 'screenshot', f'dist/{prefix}-{stage}.png')
    print(f'UI smoke: captured {prefix}/{stage}', flush=True)

def capture_ipad(app, device):
    available = json.loads(run('xcrun', 'simctl', 'list', 'devices', 'available', '--json'))['devices']
    runtime = next(runtime for runtime, devices in available.items()
        if any(item['udid'] == device['udid'] for item in devices))
    pad_source = next(item for item in available[runtime]
                      if item['isAvailable'] and item['name'].startswith('iPad Pro'))
    pad = pad_source['udid']
    print(f"UI smoke: booting {pad_source['name']}", flush=True)
    print('UI smoke: shutting down iPhone', flush=True)
    phone_state = next(item['state'] for item in available[runtime] if item['udid'] == device['udid'])
    if phone_state != 'Shutdown':
        run('xcrun', 'simctl', 'shutdown', device['udid'], timeout=90)
    print('UI smoke: starting iPad boot', flush=True)
    run('xcrun', 'simctl', 'boot', pad)
    run('xcrun', 'simctl', 'bootstatus', pad, '-b', timeout=600)
    print('UI smoke: iPad boot completed', flush=True)
    print('UI smoke: installing application on iPad', flush=True)
    run('xcrun', 'simctl', 'install', pad, str(app), timeout=600)
    print('UI smoke: iPad installation completed', flush=True)
    capture_ui(pad, 'recorded', 'ui-ipad', terminate_existing=False)
    capture_ui(pad, 'detail', 'ui-ipad')
    capture_ui(pad, 'settings-account', 'ui-ipad')
    pad_container = Path(run('xcrun', 'simctl', 'get_app_container', pad, 'io.github.nyanz00.NeoEPGStation', 'data'))
    shutil.copyfile('tests/fixtures/player-tap.ts', pad_container / 'Documents/player-tap.ts')
    captured = False
    try:
        for stage in ['ipad-connection', 'ipad-menu', 'ipad-player']:
            capture_ui(pad, stage, 'ui-ipad')
        captured = True
    finally:
        # Preserve the player's own snapshot/metrics even when an assertion
        # fails before capture_ui can take its screen image.
        for name, source in [
            ('ipad-orientation-diagnostics.json', pad_container / 'tmp/NeoPlaybackDiagnostics/ipad-orientation-diagnostics.json'),
            ('ipad-player-landscape.png', pad_container / 'Documents/ipad-player-landscape.png'),
        ]:
            if source.exists():
                shutil.copyfile(source, Path('dist') / name)
            elif captured:
                raise FileNotFoundError(source)

Path('dist').mkdir(exist_ok=True)
ui_stages = ['recorded', 'pagination', 'detail', 'record-actions', 'detail-actions', 'play-popup',
             'list-actions', 'drop-dialog', 'menu', 'settings', 'settings-viewing', 'settings-account', 'settings-display', 'recorded-search', 'history', 'gestures']
device_file = Path('dist/simulator-device.json')
if '--prepare' in sys.argv or not device_file.exists():
    available = json.loads(run('xcrun', 'simctl', 'list', 'devices', 'available', '--json'))['devices']
    devices = [(runtime, d) for runtime, items in available.items() if '.iOS-' in runtime
               for d in items if d['isAvailable'] and d['name'].startswith('iPhone')]
    if not devices:
        raise RuntimeError('No installed iPhone simulator is available')
    runtime, source = devices[0]
    types = json.loads(run('xcrun', 'simctl', 'list', 'devicetypes', '--json'))['devicetypes']
    device_type = next(item['identifier'] for item in types if item['name'] == source['name'])
    device = {'name': source['name'], 'udid': run('xcrun', 'simctl', 'create', 'NeoEPGStation-CI', device_type, runtime)}
    device_file.write_text(json.dumps(device))
    if '--no-boot' not in sys.argv:
        run('xcrun', 'simctl', 'boot', device['udid'])
    if '--prepare' in sys.argv:
        sys.exit(0)
else:
    device = json.loads(device_file.read_text())
app = Path('build/simulator/Build/Products/Release-iphonesimulator/NeoEPGStation.app')
if '--ipad-only' in sys.argv:
    capture_ipad(app, device)
    sys.exit(0)
focused_stages = ('program-search', 'encode', 'recorded-bulk', 'detail-tools', 'recording-actions',
                  'recorded-fixes', 'captions', 'recording-features', 'navigation')
focused_stage = next((stage for stage in focused_stages if f'--{stage}-only' in sys.argv), None)
only_pad = '--only-ipad' in sys.argv
if only_pad and focused_stage is None:
    raise ValueError('--only-ipad requires a focused recording or navigation check')
if not only_pad:
    run('xcrun', 'simctl', 'bootstatus', device['udid'], '-b', timeout=600)
    run('xcrun', 'simctl', 'install', device['udid'], str(app), timeout=600)
if focused_stage is not None:
    failures = []
    if not only_pad:
        capture_ui(device['udid'], focused_stage, 'ui-iphone', failures=failures)
        if focused_stage == 'navigation':
            capture_ui(device['udid'], 'mini-player', 'ui-iphone', failures=failures)
        if '--navigation-after' in sys.argv and focused_stage == 'recording-features':
            capture_ui(device['udid'], 'navigation', 'ui-iphone', failures=failures)
        run('xcrun', 'simctl', 'shutdown', device['udid'], timeout=90)
    available = json.loads(run('xcrun', 'simctl', 'list', 'devices', 'available', '--json'))['devices']
    runtime = next(key for key, values in available.items() if any(d['udid'] == device['udid'] for d in values))
    pad = next(d for d in available[runtime] if d['isAvailable'] and d['name'].startswith('iPad Pro'))
    # Do not boot the next device with the preceding phone's stage in the
    # simulator-child environment. Every launch below receives its own stage.
    os.environ.pop('SIMCTL_CHILD_NEO_EPG_UI_SMOKE', None)
    pad_was_shutdown = pad['state'] == 'Shutdown'
    if pad_was_shutdown:
        run('xcrun', 'simctl', 'boot', pad['udid'])
    run('xcrun', 'simctl', 'bootstatus', pad['udid'], '-b', timeout=600)
    run('xcrun', 'simctl', 'install', pad['udid'], str(app), timeout=600)
    # A just-booted device has not launched this app. simctl terminate may
    # stall while SpringBoard is still settling; there is nothing to stop.
    # Later scenarios on this device still terminate the preceding process.
    capture_ui(pad['udid'], focused_stage, 'ui-ipad', terminate_existing=not pad_was_shutdown, failures=failures)
    if focused_stage == 'navigation':
        capture_ui(pad['udid'], 'mini-player', 'ui-ipad', failures=failures)
    if '--navigation-after' in sys.argv and focused_stage == 'recording-features':
        capture_ui(pad['udid'], 'navigation', 'ui-ipad', failures=failures)
    if failures:
        raise RuntimeError(f'Combined UI smoke failed: {failures}')
    sys.exit(0)
if '--ui-only' in sys.argv:
    # Recheck navigation against the exact same binary independently of the
    # synthetic video encoder used by the native playback suite.
    requested_stage = next((arg.split('=', 1)[1] for arg in sys.argv if arg.startswith('--ui-stage=')), None)
    if requested_stage is not None and requested_stage not in ui_stages+list(focused_stages):
        raise ValueError('Unknown iPhone UI stage')
    for index, stage in enumerate([requested_stage] if requested_stage else ui_stages):
        capture_ui(device['udid'], stage, 'ui-iphone', terminate_existing=index > 0)
    sys.exit(0)
fixture_container = Path(run('xcrun', 'simctl', 'get_app_container', device['udid'], 'io.github.nyanz00.NeoEPGStation', 'data'))
(fixture_container / 'Documents').mkdir(exist_ok=True)
shutil.copyfile('tests/fixtures/player-tap.ts', fixture_container / 'Documents/player-tap.ts')
shutil.copyfile('tests/fixtures/player-seek.mkv', fixture_container / 'Documents/player-seek.mkv')
sys.path.insert(0, str(Path('tests/fixtures').resolve()))
from http_range_server import start_server
range_server = start_server(fixture_container / 'Documents')
os.environ['SIMCTL_CHILD_NEO_EPG_RANGE_SMOKE'] = f'http://127.0.0.1:{range_server.server_port}'
os.environ['SIMCTL_CHILD_NEO_EPG_STORAGE_SMOKE'] = '1'
for fixture_attempt in range(2):
    try:
        launch = run('xcrun', 'simctl', 'launch', device['udid'], 'io.github.nyanz00.NeoEPGStation')
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
        logs = run('xcrun', 'simctl', 'spawn', device['udid'], 'log', 'show', '--last', '3m',
                   '--style', 'compact', '--predicate',
                   'process == "NeoEPGStation" OR process == "runningboardd" OR process == "SpringBoard"')
        Path('dist/simulator-launch-errors.log').write_text(logs)
        raise
    pid = launch.rsplit(':', 1)[1].strip()
    container = Path(run('xcrun', 'simctl', 'get_app_container', device['udid'], 'io.github.nyanz00.NeoEPGStation', 'data'))
    fixture_error = None
    for attempt in range(36):
        time.sleep(5)
        pip_result = container / 'Documents/pip-player-smoke.json'
        phase_result = container / 'Documents/playback-phase-smoke.json'
        if pip_result.exists() and phase_result.exists():
            pip_value = json.loads(pip_result.read_text())
            # Only retry the synthetic writer before any player was opened.
            # A playback/gesture failure is never retried or overwritten here.
            if (json.loads(phase_result.read_text()).get('phase') == 'encode' and
                pip_value.get('success') is False and
                ('合成動画の書き込み' in pip_value.get('error', '') or pip_value.get('error') == 'fixture encoding')):
                fixture_error = pip_value
                break
        if pip_result.exists() and (container / 'Documents/pip-composition-smoke.json').exists() and (container / 'Documents/player-tap-smoke.json').exists():
            break
    if fixture_error is None or fixture_attempt == 1:
        break
    Path('dist/fixture-encoding-retry.json').write_text(json.dumps({'attempt': 1, 'fixtureError': fixture_error}, indent=2))
    run('xcrun', 'simctl', 'terminate', device['udid'], 'io.github.nyanz00.NeoEPGStation')
    for marker in (container / 'Documents').glob('*-smoke.json'):
        marker.unlink()
processes = run('xcrun', 'simctl', 'spawn', device['udid'], 'launchctl', 'list')
if not any(line.split()[0] == pid for line in processes.splitlines() if line.split()):
    # Keep diagnostics even if a native worker crashes before UI checks finish.
    for name in ['storage-smoke', 'danmaku-smoke', 'pip-composition-smoke', 'pip-player-smoke']:
        for extension in ['json', 'png']:
            source = container / f'Documents/{name}.{extension}'
            if source.exists():
                Path(f'dist/{name}.{extension}').write_bytes(source.read_bytes())
    logs = run('xcrun', 'simctl', 'spawn', device['udid'], 'log', 'show', '--last', '3m',
               '--style', 'compact', '--predicate', 'process == "NeoEPGStation"')
    Path('dist/simulator-crash.log').write_text(logs)
    reports = sorted((Path.home() / 'Library/Logs/DiagnosticReports').glob('NeoEPGStation*.ips'))
    for index, report in enumerate(reports[-3:]):
        Path(f'dist/native-crash-{index}.log').write_bytes(report.read_bytes())
    raise RuntimeError('Application exited after launch; inspect simulator crash logs')
Path('dist/simulator-launch.txt').write_text(f"{device['name']}\n{launch}\nProcess remained running through native rendering tests.\n")
run('xcrun', 'simctl', 'io', device['udid'], 'screenshot', 'dist/simulator.png')
container = Path(run('xcrun', 'simctl', 'get_app_container', device['udid'], 'io.github.nyanz00.NeoEPGStation', 'data'))
# Preserve every synthetic native result before an assertion can stop the run.
for source in (container / 'Documents').glob('*-smoke.json'):
    Path('dist', source.name).write_bytes(source.read_bytes())
for source in (container / 'Documents').glob('*.png'):
    Path('dist', source.name).write_bytes(source.read_bytes())
if not (container / 'Documents/player-tap-smoke.json').exists():
    # A stalled main thread can leave the process alive without completing the
    # native suite. Capture its stacks before subsequent assertions fail.
    try:
        run('sample', pid, '3', '-file', str(Path('dist/simulator-stalled-stacks.log').resolve()), timeout=20)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
        pass
    logs = run('xcrun', 'simctl', 'spawn', device['udid'], 'log', 'show', '--last', '3m',
               '--style', 'compact', '--predicate', 'process == "NeoEPGStation"')
    Path('dist/simulator-native.log').write_text(logs)
if fixture_error is not None:
    raise RuntimeError(f'Synthetic fixture encoding failed before playback: {fixture_error}')
storage = json.loads((container / 'Documents/storage-smoke.json').read_text())
Path('dist/storage-smoke.json').write_text(json.dumps(storage, indent=2) + '\n')
if storage.get('success') is not True:
    raise RuntimeError(f"Keychain storage round-trip failed: {storage.get('error')}")
if storage.get('navigationSuccess') is not True:
    raise RuntimeError('Navigation preferences round-trip or invalid-item validation failed')
danmaku = json.loads((container / 'Documents/danmaku-smoke.json').read_text())
Path('dist/danmaku-smoke.json').write_text(json.dumps(danmaku, indent=2) + '\n')
if danmaku.get('success') is not True:
    raise RuntimeError(f"Native comment rendering failed: {danmaku.get('error')}")
Path('dist/danmaku-smoke.png').write_bytes((container / 'Documents/danmaku-smoke.png').read_bytes())

for name in ['pip-composition-smoke', 'player-landscape-smoke', 'player-initial-portrait', 'player-paused-portrait', 'player-controls-landscape', 'player-controls-portrait', 'player-info-landscape', 'player-info-portrait', 'player-rules-portrait', 'player-settings-portrait', 'player-drawer-landscape', 'player-pip-notice', 'player-settings-landscape', 'player-comment-settings-landscape', 'player-subtitle-settings-landscape', 'player-comment-settings-portrait', 'player-subtitle-settings-portrait']:
    source = container / f'Documents/{name}.png'
    if source.exists():
        Path(f'dist/{name}.png').write_bytes(source.read_bytes())
results = {}
for name in ['account-smoke', 'player-initial-resume-smoke', 'player-mkv-seek-smoke', 'player-recovery-smoke', 'comment-preparation-smoke', 'pip-composition-smoke', 'pip-player-smoke', 'player-ui-smoke', 'player-playback-smoke', 'player-controls-smoke', 'player-settings-smoke', 'player-exit-smoke', 'player-tap-smoke', 'rewind-cache-smoke', 'player-seek-state-smoke', 'player-ended-smoke']:
    result = json.loads((container / f'Documents/{name}.json').read_text())
    Path(f'dist/{name}.json').write_text(json.dumps(result, indent=2) + '\n')
    results[name] = result
for name, result in results.items():
    if result.get('success') is not True:
        raise RuntimeError(f"{name} failed: {result}")
assert range_server.progress, 'Native player never registered Web playback history'
assert range_server.comment_requests, 'TS comment API was never requested'
jikkyo = json.loads((container / 'Documents/jikkyo-comments-smoke.json').read_text())
Path('dist/jikkyo-comments-smoke.json').write_text(json.dumps(jikkyo, indent=2))
assert jikkyo.get('success') is True, jikkyo
for _ in range(10):
    if range_server.progress[-1]['position'] == range_server.progress[-1]['duration']:
        break
    time.sleep(0.5)
assert range_server.progress[-1]['position'] == range_server.progress[-1]['duration'], 'End position was not flushed'
assert '8' not in range_server.history_requests, 'History was sent despite the do-not-send setting'
disabled = json.loads((container / 'Documents/player-history-disabled-smoke.json').read_text())
assert disabled.get('success') is True, f'Disabled-history playback failed: {disabled}'
Path('dist/playback-history-smoke.json').write_text(json.dumps({'success': True, 'requests': len(range_server.progress),
    'disabledViewerRequests': range_server.history_requests.count('8'),
    'checks': ['recordingID', 'viewerHeader', 'resumeSeconds', 'cumulativeSessionTotal', 'finalFlush', 'doNotSendSetting']}, indent=2))
range_server.shutdown()
del os.environ['SIMCTL_CHILD_NEO_EPG_RANGE_SMOKE']

# Further launches check the actual UIKit Release UI and interactive transitions.
# Fixtures are enabled only on the simulator, never in the device application.
del os.environ['SIMCTL_CHILD_NEO_EPG_STORAGE_SMOKE']
for stage in ui_stages:
    capture_ui(device['udid'], stage, 'ui-iphone')
if '--iphone-only' not in sys.argv:
    capture_ipad(app, device)
