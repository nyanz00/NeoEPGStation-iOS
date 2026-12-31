"""Exercise real audio selection on the prepared iOS simulator.

Run after scripts/simulator-smoke.py --prepare on the macOS Actions runner.
Requires ffmpeg with libx264 and AAC support.
"""
import json
import os
from pathlib import Path
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

from http_byte_range import byte_range


def run(*args, timeout=120):
    return subprocess.check_output(args, text=True, timeout=timeout).strip()


dist = Path('dist')
dist.mkdir(exist_ok=True)
fixture = dist / 'audio-track-fixture'
fixture.mkdir(exist_ok=True)
video_path = fixture / 'two-tracks.mkv'
subprocess.run([
    'ffmpeg', '-hide_banner', '-loglevel', 'error', '-y',
    '-f', 'lavfi', '-i', 'testsrc2=size=320x180:rate=25',
    '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000',
    '-f', 'lavfi', '-i', 'sine=frequency=880:sample_rate=48000',
    '-map', '0:v', '-map', '1:a', '-map', '2:a', '-t', '80',
    '-c:v', 'libx264', '-preset', 'ultrafast', '-pix_fmt', 'yuv420p', '-g', '100',
    '-c:a', 'aac', '-b:a', '96k', '-metadata:s:a:0', 'language=jpn',
    '-metadata:s:a:1', 'language=eng', '-disposition:a:0', 'default',
    '-disposition:a:1', '0', str(video_path),
], check=True, timeout=240)
for index in range(2):
    target = fixture / str(index)
    target.mkdir(exist_ok=True)
    subprocess.run([
        'ffmpeg', '-hide_banner', '-loglevel', 'error', '-y', '-i', str(video_path),
        '-map', '0:v:0', '-map', f'0:a:{index}', '-c', 'copy', '-f', 'hls',
        '-hls_time', '4', '-hls_list_size', '0', '-hls_playlist_type', 'vod',
        '-hls_segment_filename', str(target / '%03d.ts'), str(target / 'playlist.m3u8'),
    ], check=True, timeout=120)
video = video_path.read_bytes()
device = json.loads((dist / 'simulator-device.json').read_text())['udid']
bundle = 'io.github.nyanz00.NeoEPGStation'
run('xcrun', 'simctl', 'bootstatus', device, '-b', timeout=600)
run('xcrun', 'simctl', 'install', device,
    'build/simulator/Build/Products/Release-iphonesimulator/NeoEPGStation.app', timeout=300)
documents = Path(run('xcrun', 'simctl', 'get_app_container', device, bundle, 'data')) / 'Documents'
results = []

for mode, initial in [('vlc', 0), ('aether', 0), ('hls', 0), ('hls-aether', 1)]:
    rows = []

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def respond(self, data=b'{}', mime='application/json', code=200, head=False, extra=()):
            self.send_response(code)
            self.send_header('Content-Type', mime)
            self.send_header('Content-Length', str(len(data)))
            for key, value in extra:
                self.send_header(key, value)
            self.end_headers()
            if not head:
                try:
                    self.wfile.write(data)
                except (BrokenPipeError, ConnectionResetError):
                    pass

        def json(self, value):
            self.respond(json.dumps(value).encode())

        def do_HEAD(self):
            self.get(True)

        def do_GET(self):
            self.get(False)

        def get(self, head):
            parsed = urlparse(self.path)
            path, query = parsed.path, parse_qs(parsed.query)
            rows.append({'get': path, 'query': query, 'head': head,
                         'range': self.headers.get('Range'), 'user': self.headers.get('X-EPGStation-User-Id')})
            if path == '/api/videos/1/audioTracks':
                self.json({'selectedAudioIndex': initial, 'items': [
                    {'audioIndex': i, 'language': lang, 'codecName': 'aac', 'isDefault': i == 0}
                    for i, lang in enumerate(['jpn', 'eng'])]})
            elif path == '/api/videos/1/duration':
                self.json({'duration': 80})
            elif path == '/api/videos/1/subtitles':
                self.json({'items': []})
            elif path == '/api/videos/1':
                try:
                    begin, end = byte_range(self.headers.get('Range'), len(video))
                except ValueError:
                    self.respond(code=416)
                    return
                extra = [('Accept-Ranges', 'bytes')]
                if self.headers.get('Range'):
                    extra.append(('Content-Range', f'bytes {begin}-{end}/{len(video)}'))
                self.respond(video[begin:end+1], 'video/x-matroska',
                             206 if self.headers.get('Range') else 200, head, extra)
            elif path == '/api/streams/recorded/1/vodhls/playlist':
                index = query.get('audioIndex', [''])[0]
                if index not in ('0', '1'):
                    self.respond(code=400)
                    return
                lines = (fixture / index / 'playlist.m3u8').read_text().splitlines()
                lines.insert(1, '#EXT-X-START:TIME-OFFSET=' + query.get('ss', ['0'])[0] + ',PRECISE=YES')
                lines = [line if line.startswith('#') else f'segments/{index}/{line}' for line in lines]
                self.respond(('\n'.join(lines)+'\n').encode(), 'application/vnd.apple.mpegurl', head=head)
            elif path.startswith('/api/streams/recorded/1/vodhls/segments/'):
                parts = path.rsplit('/', 2)
                index, name = parts[-2:]
                if index in ('0', '1') and name.endswith('.ts') and name[:-3].isdigit():
                    target = fixture / index / name
                    if target.is_file():
                        self.respond(target.read_bytes(), 'video/mp2t', head=head)
                        return
                self.respond(code=404)
            else:
                self.respond(code=404)

        def do_PUT(self):
            data = self.rfile.read(int(self.headers.get('Content-Length', '0')))
            rows.append({'put': urlparse(self.path).path, 'body': json.loads(data or b'{}'),
                         'user': self.headers.get('X-EPGStation-User-Id')})
            self.json({})

        def do_DELETE(self):
            self.json({})

    server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        result_path = documents / 'audio-track-smoke.json'
        result_path.unlink(missing_ok=True)
        env = os.environ.copy()
        env.update(SIMCTL_CHILD_NEO_EPG_AUDIO_SMOKE=f'http://127.0.0.1:{server.server_port}',
                   SIMCTL_CHILD_NEO_EPG_AUDIO_MODE=mode, SIMCTL_CHILD_NEO_EPG_AUDIO_INITIAL=str(initial))
        try:
            subprocess.run(['xcrun', 'simctl', 'launch', '--terminate-running-process', device, bundle],
                           env=env, check=True, timeout=120)
        except subprocess.TimeoutExpired:
            print('Waiting for the launched app after simctl timeout', flush=True)
        deadline = time.monotonic() + 110
        while time.monotonic() < deadline and not result_path.exists():
            time.sleep(0.5)
        result = json.loads(result_path.read_text()) if result_path.exists() else {'success': False, 'error': 'timeout'}
        if mode.startswith('hls'):
            playlists = [row['query'].get('audioIndex', []) for row in rows
                         if row.get('get') == '/api/streams/recorded/1/vodhls/playlist']
            result['hlsRequests'] = playlists
            result['hlsSelectionVerified'] = bool(playlists) and playlists[0] == [str(initial)] and \
                [str(1-initial)] in playlists and [str(initial)] in playlists[1:]
        puts = [row for row in rows if row.get('put') == '/api/videos/1/audioTracks']
        result['persistenceVerified'] = any(row['body'].get('audioIndex') == 1-initial and
                                            row['user'] == '1' for row in puts)
        result['startupUserVerified'] = any(row.get('get') == '/api/videos/1/audioTracks' and
                                           row.get('user') == '1' for row in rows)
        result['success'] = bool(result.get('success') and result['persistenceVerified'] and
                                 result['startupUserVerified'] and result.get('hlsSelectionVerified', True))
        results.append({'mode': mode, 'initial': initial, **result})
        (dist / f'audio-{mode}-result.json').write_text(json.dumps({'result': result, 'requests': rows}, indent=2))
        print(mode, json.dumps(result), flush=True)
    finally:
        subprocess.run(['xcrun', 'simctl', 'terminate', device, bundle], capture_output=True, timeout=30)
        server.shutdown()
        server.server_close()

(dist / 'audio-track-results.json').write_text(json.dumps({'success': all(r['success'] for r in results),
                                                           'cases': results}, indent=2))
assert all(r['success'] for r in results), 'Audio track smoke failed; see dist/audio-*-result.json'
