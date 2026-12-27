import argparse
import json
import re
from pathlib import Path
from statistics import median


def matching(events, name, start=0, stop=float('inf')):
    return [event for event in events
            if start <= event[0] < stop and event[1] == name]


def first(events, name, start=0):
    return next(event for event in events if event[0] >= start and event[1] == name)


def ms(duration):
    return duration / 1000


def display_frames(file, start_us, finish_us):
    earliest = (start_us + 25000) * 1000
    latest = (finish_us - 25000) * 1000
    shown = set()
    for row in file.read_text(encoding='utf-8-sig').splitlines():
        if not row.strip():
            continue
        _, presented, ready = map(int, row.split())
        if earliest <= ready <= latest and ready <= presented < 2**63 - 1:
            shown.add(presented)
    if len(shown) < 30:
        raise RuntimeError(f'Insufficient screen frame data {file}')
    return sorted(shown)


def parse(path):
    events = []
    players = {}
    version = None
    for line in Path(path).read_text(encoding='utf-8-sig').splitlines():
        if 'GUO_VIDEO ' in line:
            ts, *parts = line.split('GUO_VIDEO ')[1].split()
            events.append((int(ts), *parts))
        elif match := re.match(r'I/GuoVideo: (\d+) (\d+) (.*)', line):
            pid, ts, text = match.groups()
            players.setdefault(int(pid), []).append((int(ts), *text.split()))
        elif 'variant ' in line:
            version = line.split('variant ')[-1]
    events.sort()
    if not version or matching(events, 'failure'):
        raise RuntimeError(f'Incomplete recording {path}')
    starts = matching(events, 'begin')
    suite = first(events, 'suite')[2]
    if suite != '/' and not suite.startswith('/' + version):
        raise RuntimeError(f'Mismatched versions {path}')
    if suite.endswith('direct'):
        cases = ['directEntry']
    elif suite.endswith('detail'):
        cases = ['autoplayEntry']
    elif suite.endswith('drag'):
        cases = ['portraitDrag', 'landscapeDrag', 'surfaceDrag', 'audioDrag']
    elif suite.endswith('coldproxy'):
        cases = ['proxyShort']
    elif suite.endswith('coldmp4'):
        cases = ['mp4']
    elif suite.endswith('proxy'):
        cases = ['proxyShort', 'proxyNext', 'proxySix']
    elif suite.endswith('jitter'):
        cases = ['tight', 'early', 'double', 'speed']
    elif suite.endswith('controls'):
        cases = ['pausedNext', 'pauseNext', 'lateSwitch', 'lowMemory', 'seeks']
    elif suite.endswith('starts'):
        cases = ['hlsCold', 'prepared', 'tapEarly', 'pauseEarly', 'hlsWarm']
    elif suite.endswith('switch'):
        cases = ['mp4', 'manual', 'rapid']
    elif suite.endswith('stress'):
        cases = ['rapid', 'bursts', 'slow', 'limited']
    else:
        cases = ['mp4', 'manual', 'auto', 'short', 'hls', 'outage']
    if [e[2] for e in starts] != cases or len(starts) != len(players):
        raise RuntimeError(f'Unexpected scenarios {path}')
    metrics = {}
    for start, key in zip(starts, sorted(players)):
        name = start[2]
        begin = start[0]
        native = sorted(players[key])
        summary = first(events, 'summary', begin)
        stop = summary[0]
        if summary[2] != name or summary[-2:] != ('1080', '1920'):
            raise RuntimeError(f'Incorrect output dimensions {summary}')
        if first(events, 'end', stop)[2] != name:
            raise RuntimeError(f'Missing end for {name}')
        targets = {'manual': 1, 'mp4': 2, 'auto': 1, 'short': 1, 'pausedNext': 1,
                   'pauseNext': 1, 'lateSwitch': 2, 'lowMemory': 2,
                   'proxyShort': 1, 'proxyNext': 1, 'proxySix': 1}
        if int(summary[3]) != targets.get(name, 0):
            raise RuntimeError(f'Wrong episode {summary}')
        actions = [e for e in events if begin <= e[0] < stop]
        requests = matching(actions, 'request')
        first_frames = [int(e[2]) for e in matching(native, 'first')]
        rendered = [(int(e[2]), int(e[3])) for e in matching(native, 'frame')]
        decoders = matching(native, 'decoder')
        if not decoders or not rendered or not first_frames:
            raise RuntimeError(f'Missing decoder events for {name}')
        playing = matching(native, 'playing', begin, stop)
        play_event = next(e for e in playing if e[2] == 'true')
        play = play_event[0]
        if not begin < first_frames[0] < stop:
            raise RuntimeError(f'Invalid clock for {name}')
        stats = {
            'firstFrameMs': ms(first_frames[0] - begin),
            'playingMs': ms(play - begin),
            'initialBufferMs': max(0, int(play_event[4]) - int(play_event[3])),
            'resolveStartMs': ms(first(actions, 'resolve')[0] - begin),
            'requestMs': ms(requests[0][0] - begin),
            'rendered': sum(int(e[2]) for e in decoders),
            'dropped': sum(int(e[3]) for e in decoders),
            'skipped': sum(int(e[4]) for e in decoders),
            'preloads': len(matching(actions, 'preload')),
            'resolves': len(matching(actions, 'resolve')),
        }
        if name == 'speed' and float(first(native, 'speed')[2]) != 1.5:
            raise RuntimeError(f'Incorrect playback speed {path}')
        engines = matching(native, 'engine')
        if engines:
            stats['systemHttp'] = int(engines[0][2] == 'true')
        video_codecs = matching(native, 'videoDecoder')
        if video_codecs:
            stats['videoDecoderOpens'] = len(video_codecs)
            stats['firstDecoderMs'] = int(video_codecs[0][3])
        if name == 'prepared':
            tap = first(actions, 'tap')[0]
            if play < tap or first_frames[0] > tap:
                raise RuntimeError(f'Invalid preopen state {path}')
            stats['tapToPlayMs'] = ms(play - tap)
        if name.endswith('Entry'):
            fetch = first(actions, 'detailStart')[0]
            loaded = first(actions, 'detailLoaded')[0]
            pushed = first(actions, 'viewerPush')[0]
            opened = first(actions, 'viewerOpened')[0]
            progress = first(actions, 'entryProgress')
            if not begin <= fetch < loaded <= pushed <= opened < progress[0] < stop:
                raise RuntimeError(f'Incorrect route order {path}')
            if loaded - fetch < 219000 or progress[2] != name or int(progress[3]) < 450:
                raise RuntimeError(f'Incomplete playback after entry {path}')
            if len(requests) != 1 or requests[0][2:5] != ('proxy', 'a.mp4', '0'):
                raise RuntimeError(f'Unexpected media requests {path}')
            selected = first(native, 'tracks')[0]
            measured = next(e[0] for e in matching(native, 'size') if e[2:] == ('1080', '1920'))
            stats.update({
                'detailMs': ms(loaded - fetch),
                'tracksMs': ms(selected - begin),
                'decoderSizeMs': ms(measured - begin),
                'navigationMs': ms(pushed - begin),
                'routeCompleteMs': ms(opened - begin),
                'settledPlaybackMs': ms(max(opened, first_frames[0], play) - begin),
                'continued': 1,
            })
        if name.endswith('Drag'):
            start_drag = first(actions, 'dragStart')
            end_drag = first(actions, 'dragEnd')
            window = first(actions, 'drawWindow')
            span = first(actions, 'dragSpanUs')
            position = first(actions, 'dragPosition')
            if any(e[2] != name for e in (start_drag, end_drag, window, span, position)):
                raise RuntimeError(f'Mismatched drag events {name}')
            a, b = map(int, window[3:])
            if not start_drag[0] < a < b <= end_drag[0] < position[0] or b - a != int(span[3]):
                raise RuntimeError(f'Invalid drag window {name}')
            for label in ('build', 'raster', 'frame'):
                event = first(actions, label + 'Us')
                durations = [int(v) for v in event[3:]]
                if event[2] != name or len(durations) != 120 or min(durations) < 0:
                    raise RuntimeError(f'Invalid drag timings {name}')
                stats[label + 'MedianMs'] = ms(median(durations))
                stats[label + 'P95Ms'] = ms(sorted(durations)[113])
                stats[label + 'Over8'] = sum(v > 8333 for v in durations)
                stats[label + 'Over16'] = sum(v > 16667 for v in durations)
            stats['moves'] = len(durations)
            stats['dragSpanMs'] = ms(b - a)
            _, _, _, end_position, duration = end_drag
            if not 0.68 <= float(end_position) / float(duration) <= 0.89:
                raise RuntimeError(f'Incorrect slider target {name}')
            if not -800 <= int(position[3]) - float(end_position) <= 3500:
                raise RuntimeError(f'Unconfirmed drag {name}')
            frame = next(t for t in first_frames if end_drag[0] <= t < position[0])
            resumed = next(e[0] for e in playing if end_drag[0] <= e[0] < position[0] and e[2] == 'true')
            stats['releaseToPlayMs'] = ms(max(frame, resumed) - end_drag[0])
            sf = Path(path).with_suffix('.sf')
            if sf.is_file():
                times = display_frames(sf, a, b)
                stats['screenFps'] = round((len(times) - 1) * 1e9 / (times[-1] - times[0]), 3)
        if name in ('tapEarly', 'pauseEarly'):
            opening = first(actions, 'duringOpen')
            check = first(actions, 'checkIntent')
            if opening[3] != 'true':
                raise RuntimeError(f'Tap outside open {path}')
            played = any(e[2] == 'true' for e in playing if e[0] < check[0])
            if played != (check[3] == 'true'):
                raise RuntimeError(f'Divergent playback state {path}')
            stats['intentHonored'] = int(played == (name == 'tapEarly'))
        if name in ('pausedNext', 'pauseNext'):
            check = first(actions, 'control')
            when = first(actions, 'next')[0]
            native_play = matching(native, 'playing', begin, check[0])[-1][2] == 'true'
            expected = name == 'pausedNext'
            stats['playbackCorrect'] = int(native_play == expected)
            stats['intentHonored'] = int(
                native_play == expected and (check[3] == 'false') == expected
                and (check[4] == 'true') == expected)
            stats['nextFrameMs'] = ms(next(t for t in first_frames if t >= when) - when)
            second = [r for r in requests if r[3] == 'b.mp4']
            if not second:
                raise RuntimeError(f'Missing second episode {path}')
            stats['noHeaderLeak'] = int(all(r[5] == '-' for r in second))
            stats['queued'] = int(any(r[0] < when for r in second))
        if name in ('lateSwitch', 'lowMemory'):
            when = first(actions, 'select')[0]
            idle = next(e[0] for e in matching(native, 'state', when, stop) if e[2] == '1')
            frame = next(t for t in first_frames if t >= when)
            if idle >= frame:
                raise RuntimeError(f'Missing idle transition before switch {path}')
            stats['idleWaitMs'] = ms(idle - when)
            stats['selectFrameMs'] = ms(frame - when)
        if name == 'seeks':
            jumps = matching(actions, 'jump')
            if [int(j[2]) for j in jumps] != [15, 2, 19, 3, 18, 4, 20, 5, 17, 1]:
                raise RuntimeError(f'Unexpected seek targets {path}')
            frame_times = []
            play_times = []
            for jump, following in zip(jumps, jumps[1:] + [summary]):
                when, limit = jump[0], following[0]
                frame = next(t for t in first_frames if when <= t < limit)
                resumed = next(e[0] for e in playing if when <= e[0] < limit and e[2] == 'true')
                frame_times.append(ms(frame - when))
                play_times.append(ms(max(resumed, frame) - when))
            stats['jumps'] = len(jumps)
            stats['jumpFrameMs'] = median(frame_times)
            stats['jumpPlayMs'] = median(play_times)
            stats['slowestJumpMs'] = max(play_times)
        if name.startswith('proxy'):
            second = [r for r in requests if r[3] == 'b.mp4']
            if not second:
                raise RuntimeError(f'Missing proxied video {path}')
            stats['nextRequests'] = len(second)
            stats['duplicateStarts'] = max(0, sum(r[4] == '0' for r in second) - 1)
            stats['queueManaged'] = int(any(p[3] == 'true' for p in matching(actions, 'preload')))
            stats['prefixBytes'] = sum(int(p[2]) for p in matching(actions, 'prepared'))
        if name in ('manual', 'auto', 'short') or name.startswith('proxy'):
            _, _, scenario, episode, position, duration = first(actions, 'saved')
            if scenario != name:
                raise RuntimeError(f'Wrong progress record {scenario}')
            valid = (episode == '1' and position != 'null' and duration != 'null'
                     and float(duration) > 0 and float(position) > 0)
            stats['progressSaved'] = int(valid)
            stats['progressCorrect'] = int(valid and (
                float(position) < float(duration) if name in ('manual', 'proxyNext')
                else abs(float(position) - float(duration)) < 0.1))
        if name == 'rapid':
            when = first(actions, 'rapid')[0]
            last_item = matching(native, 'item', when, stop)[-1]
            if not last_item[2].startswith('ep:0:'):
                raise RuntimeError(f'Wrong final selection {last_item}')
            stats['rapidFrameMs'] = ms(next(t for t in first_frames if t >= last_item[0]) - when)
            stats['rapidPlayMs'] = ms(next(e[0] for e in playing if e[0] >= last_item[0]
                                          and e[2] == 'true') - when)
        if name in ['manual', 'mp4', 'proxyNext']:
            for action in (['seek', 'select'] if name == 'mp4' else ['next']):
                when = first(actions, action)[0]
                frame = next(t for t in first_frames if t >= when)
                next_play = next((e[0] for e in playing
                                  if e[0] >= when and e[2] == 'true'), frame)
                stats[action + 'FrameMs'] = ms(frame - when)
                stats[action + 'PlayMs'] = ms(max(next_play, frame) - when)
        if name in ('auto', 'short', 'proxyShort', 'proxySix'):
            advanced = first(actions, 'advanced')[0]
            if advanced <= play:
                raise RuntimeError(f'Missing automatic transition {path}')
            stats['startToNextMs'] = ms(advanced - begin)
            pivot = next(i for i in range(1, len(rendered))
                         if rendered[i-1][0] - rendered[i][0] > 1500000)
            window = [r[1] for r in rendered[pivot-3:pivot+4]]
            stats['handoffMaxFrameIntervalMs'] = ms(max(b-a for a,b in zip(window, window[1:])))
            pauses = [e[0] for e in playing if e[0] > play and e[2] == 'false']
            stats['handoffPauseMs'] = ms(sum(
                next(e[0] for e in playing if e[0] > pause and e[2] == 'true') - pause
                for pause in pauses))
            stats['queued'] = int(any(e[3] == '1' for e in matching(native, 'item')))
        if name == 'hls':
            segments = [e for e in requests if e[3].endswith('.ts')]
            if len({e[3] for e in segments}) < 11:
                raise RuntimeError(f'Incomplete HLS coverage {path}')
            stats['segments'] = len(segments)
            stats['wrongHeaders'] = sum(e[5] != 'ep1' for e in segments)
        if name in ('outage', 'bursts', 'hls', 'slow', 'limited', 'tight', 'early', 'double', 'speed'):
            states = matching(native, 'state', play, stop)
            starts_buffering = [e[0] for e in states if e[2] == '2']
            finishes = [next(e[0] for e in states if e[0] > t and e[2] == '3')
                        for t in starts_buffering]
            stats['stalls'] = len(finishes)
            stats['stallMs'] = ms(sum(b-a for a,b in zip(starts_buffering, finishes)))
            if name == 'outage' and finishes:
                stats['afterNetworkMs'] = ms(finishes[0]-first(events, 'resumed', begin)[0])
            stats['maxFrameIntervalMs'] = ms(max(b[1]-a[1] for a,b in zip(rendered, rendered[1:])))
        metrics[name] = stats
    return {'version': version, 'cases': metrics}


def summarize(rows):
    if not rows or any(r['cases'].keys() != rows[0]['cases'].keys() for r in rows):
        raise ValueError('Summarize recordings of the same suite together')
    output = {}
    for name in rows[0]['cases']:
        columns = [r['cases'][name] for r in rows]
        output[name] = {}
        if any(c.keys() != columns[0].keys() for c in columns):
            raise ValueError(f'Inconsistent metrics for {name}')
        for key in columns[0]:
            values = [c[key] for c in columns]
            output[name][key] = median(values) if key.endswith(('Ms', 'Fps')) else sum(values)
    return output


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Summarize paired Android playback recordings')
    parser.add_argument('logs', type=Path, nargs='+')
    recordings = [parse(path) for path in parser.parse_args().logs]
    if any(row['cases'].keys() != recordings[0]['cases'].keys() for row in recordings):
        parser.error('Use logs from one suite at a time')
    for variant in ['before', 'after']:
        selected = [r for r in recordings if r['version'] == variant]
        if selected:
            print(variant, len(selected))
            for case, stats in summarize(selected).items():
                print(case, json.dumps(stats))
