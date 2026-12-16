#!/usr/bin/env python3
"""Drive ultraprompt in a real pty against dev/fake-claude.js and assert on the
rendered screen. Usage: python3 dev/e2e.py [--show]"""
import codecs, os, pty, re, select, signal, struct, sys, tempfile, time, fcntl, termios, json, unicodedata

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
COLS, ROWS = 120, 32
SHOW = '--show' in sys.argv


class Screen:
    def __init__(self):
        self.g = [[' '] * COLS for _ in range(ROWS)]
        self.r = self.c = 0
        self.buf = ''
        self.dec = codecs.getincrementaldecoder('utf8')('replace')

    def feed(self, raw):
        s = self.buf + self.dec.decode(raw)
        self.buf = ''
        i = 0
        while i < len(s):
            ch = s[i]
            if ch == '\x1b':
                m = re.match(r'\x1b\[([0-9;?<>=]*)([ -/]*)([@-~])', s[i:])
                if not m:
                    if len(s) - i < 16:
                        self.buf = s[i:]
                        return
                    i += 1
                    continue
                params, _, final = m.groups()
                if final == 'H' and not params.startswith(('?', '<', '>')):
                    p = [int(x) if x else 1 for x in params.split(';')] if params else [1, 1]
                    self.r, self.c = p[0] - 1, (p[1] - 1 if len(p) > 1 else 0)
                elif final == 'J' and params == '2':
                    self.g = [[' '] * COLS for _ in range(ROWS)]
                i += len(m.group(0))
                continue
            if ch in '\r\n\x07':
                i += 1
                continue
            w = 2 if unicodedata.east_asian_width(ch) in 'WF' else 1
            if 0 <= self.r < ROWS and 0 <= self.c < COLS:
                self.g[self.r][self.c] = ch
                if w == 2 and self.c + 1 < COLS:
                    self.g[self.r][self.c + 1] = ''
            self.c += w
            i += 1

    def text(self):
        return '\n'.join(''.join(row) for row in self.g)


def run():
    home = tempfile.mkdtemp(prefix='up-home-')
    work = tempfile.mkdtemp(prefix='up-work-')
    env = dict(os.environ, ULTRAPROMPT_HOME=home, ULTRAPROMPT_CLAUDE_BIN=os.path.join(ROOT, 'dev/fake-claude.js'), TERM='xterm-256color')
    scr = Screen()

    def launch():
        return launch_args([])

    def launch_args(extra):
        pid, fd = pty.fork()
        if pid == 0:
            os.chdir(work)
            os.execvpe('node', ['node', os.path.join(ROOT, 'bin/ultraprompt.js')] + extra, env)
        fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack('HHHH', ROWS, COLS, 0, 0))
        os.kill(pid, signal.SIGWINCH)
        return pid, fd

    def pump(fd, secs):
        end = time.time() + secs
        while time.time() < end:
            r, _, _ = select.select([fd], [], [], 0.02)
            if r:
                try:
                    data = os.read(fd, 65536)
                except OSError:
                    return False
                if not data:
                    return False
                scr.feed(data)
        return True

    def send(fd, keys, wait=0.15):
        for k in keys if isinstance(keys, list) else [keys]:
            os.write(fd, k.encode())
            pump(fd, 0.03)
        pump(fd, wait)

    def expect(cond, label):
        t = scr.text()
        ok = cond(t) if callable(cond) else cond in t
        print(('PASS ' if ok else 'FAIL ') + label)
        if not ok or SHOW:
            print(t)
        return ok

    results = []
    pid, fd = launch()
    pump(fd, 0.8)
    results.append(expect('ULTRAPROMPT v0', 'welcome screen'))
    results.append(expect('TELEMETRY', 'stats panel'))

    send(fd, ['i'] + list('hello there') + ['\r'], 0.6)
    results.append(expect('echo: hello there', 'streamed reply'))
    results.append(expect('$0.0100', 'turn cost line'))

    send(fd, ['\x1b', 'o'] + list('please edit') + ['\r'], 0.6)
    results.append(expect(lambda t: 'Edit' in t and '+2 −1' in t, 'edit tool line with diff'))
    results.append(expect(lambda t: re.search(r'2 .*#2', t) is not None, 'second session in sidebar'))

    send(fd, ['\x1b', 'k'], 0.2)
    results.append(expect('echo: hello there', 'k switches back to session 1'))
    send(fd, ['g', 't'], 0.2)
    results.append(expect('please edit', 'gt goes to session 2'))
    send(fd, ['d', 'd'], 0.2)
    results.append(expect('u to undo', 'dd closes with undo hint'))
    send(fd, ['u'], 0.2)
    results.append(expect('please edit', 'u restores session'))

    send(fd, ['i'] + list('slow one') + ['\r'] + list('second') + ['\r'], 0.3)
    results.append(expect('1 queued', 'prompt queued while busy'))
    pump(fd, 2.2)
    results.append(expect('echo: second', 'queued prompt ran after the first'))

    send(fd, ['\x1b', ':', 'q', '\r'], 0.5)
    alive = pump(fd, 0.5)
    _, status = os.waitpid(pid, 0)
    results.append(expect(lambda t: not alive and os.WEXITSTATUS(status) == 0, 'clean exit on :q'))
    state = json.load(open(os.path.join(home, 'state.json')))
    print(('PASS' if len(state['sessions']) == 2 and all(s['started'] for s in state['sessions']) else 'FAIL') + ' state saved', [s['name'] for s in state['sessions']])
    results.append(len(state['sessions']) == 2)

    # relaunch: sessions restored
    scr.__init__()
    pid, fd = launch()
    pump(fd, 0.8)
    results.append(expect(lambda t: '#2' in t and '2 sessions' in t, 'sessions restored on relaunch'))
    send(fd, ['Z', 'Z'], 0.5)
    os.waitpid(pid, 0)

    # history restore from a (fake) Claude session log
    cfg = tempfile.mkdtemp(prefix='up-cfg-')
    sid = '11111111-2222-3333-4444-555555555555'
    real = os.path.realpath(work)
    logdir = os.path.join(cfg, 'projects', re.sub(r'[^A-Za-z0-9]', '-', real))
    os.makedirs(logdir)
    with open(os.path.join(logdir, sid + '.jsonl'), 'w') as f:
        for o in [{'type': 'user', 'message': {'content': 'old prompt from yesterday'}},
                  {'type': 'assistant', 'message': {'content': [{'type': 'tool_use', 'id': 't1', 'name': 'Bash', 'input': {'command': 'npm test'}}]}},
                  {'type': 'user', 'message': {'content': [{'type': 'tool_result', 'tool_use_id': 't1', 'is_error': False}]}},
                  {'type': 'assistant', 'message': {'content': [{'type': 'text', 'text': 'old answer'}]}}]:
            f.write(json.dumps(o) + '\n')
    json.dump({'version': 1, 'active': 0, 'sessions': [{'adapter': 'claude', 'name': 'old', 'cwd': work, 'agentId': sid, 'started': True}]},
              open(os.path.join(home, 'state.json'), 'w'))
    env['CLAUDE_CONFIG_DIR'] = cfg
    scr.__init__()
    pid, fd = launch()
    pump(fd, 1.0)
    results.append(expect(lambda t: all(x in t for x in ['old prompt from yesterday', 'Bash npm test', 'old answer', 'restored 3 entries']) and 'ULTRAPROMPT v0' not in t,
                          'history restored from session log'))
    send(fd, ['i'] + list('continue') + ['\r'], 0.6)
    results.append(expect('echo: continue', 'resumed session accepts prompts'))
    send(fd, ['\x1b', 'Z', 'Z'], 0.5)
    os.waitpid(pid, 0)

    # persona: flag, UI copy, system prompt passed, live switch respawns + resumes
    del env['CLAUDE_CONFIG_DIR']
    home2 = tempfile.mkdtemp(prefix='up-home-')
    env['ULTRAPROMPT_HOME'] = home2
    scr.__init__()
    pid, fd = launch_args(['--persona', 'daemon'])
    pump(fd, 0.8)
    results.append(expect(lambda t: 'D·A·E·M·O·N' in t and 'THIS TERMINAL BELONGS TO ME NOW.' in t and 'VESSELS' in t, 'persona UI'))
    send(fd, ['i'] + list('hi') + ['\r'], 0.6)
    results.append(expect('echo: hi [persona]', 'persona system prompt passed to agent'))
    send(fd, ['\x1b', ':'] + list('persona off') + ['\r'], 0.3)
    send(fd, ['i'] + list('again') + ['\r'], 0.8)
    results.append(expect(lambda t: 'echo: again [resumed]' in t and 'again [persona]' not in t and 'SESSIONS' in t, 'persona off respawns agent (resumed, no prompt)'))
    send(fd, ['\x1b', 'Z', 'Z'], 0.5)
    os.waitpid(pid, 0)
    st2 = json.load(open(os.path.join(home2, 'state.json')))
    results.append(st2.get('settings', {}).get('persona') is None)
    print(('PASS' if results[-1] else 'FAIL') + ' persona setting saved')
    print(f'\n{sum(results)}/{len(results)} passed')
    return all(results)


if __name__ == '__main__':
    sys.exit(0 if run() else 1)
