#!/usr/bin/env python3
"""Exercise real key dispatch and cached pane painting on a private tmux socket."""
import os
from pathlib import Path
import pty
import select
import shlex
import subprocess
import tempfile
import termios
import time
import unittest

PLUGIN = Path(__file__).resolve().parents[1] / 'tubular.tmux'


class Surfaces(unittest.TestCase):
    def tm(self, *args):
        return subprocess.check_output(self.cmd + list(args), env=self.env, text=True,
                                       timeout=5).rstrip('\n')

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.env = dict(HOME=tmp.name, SHELL='/bin/sh', TERM='xterm-256color',
                        PATH=os.environ['PATH'], LANG='C.UTF-8')
        self.cmd = ['tmux', '-S', tmp.name + '/socket']
        self.tm('-f', '/dev/null', 'new-session', '-ds', 'one', 'cat')
        self.addCleanup(self.tm, 'kill-server')
        self.tm('set', '-g', '@tubular_prefix_key', 'C-a', ';',
                'set', '-g', '@tubular_prefixes', 'C-w', ';',
                'set', '-g', '@tubular_prefix_C-w', 'move red white', ';',
                'set', '-g', '@tubular_move_extra_bold', '0', ';',
                'set', '-g', '@tubular_move_pane_bg', 'green', ';',
                'set', '-g', '@tubular_prefix_pane_fg', 'yellow', ';',
                'set', '-g', '@tubular_normal_pane_bg', 'black', ';',
                'set', '-g', '@tubular_zoom_pane_bg', 'cyan', ';',
                'set', '-g', '@tubular_copy_pane_bg', 'magenta', ';',
                'set', '-g', '@tubular_tables', 'size-repeat:size', ';',
                'set', '-g', '@tubular_size_color', 'blue', ';',
                'set', '-g', '@tubular_size_status_fg', 'white', ';',
                'set', '-g', '@tubular_size_pane_fg', 'red', ';',
                'set', '-g', '@tubular_size_pane_bg', 'blue', ';',
                'set', '-g', 'repeat-time', '300', ';',
                'bind', '-T', 'move', 'n', 'set', '-g', '@ran', 'yes', ';',
                'bind', '-T', 'move', 'r', "switch-client -T size-repeat; run -C '#{@tubular_refresh}'", ';',
                'bind', '-T', 'size-repeat', '-r', 'r', 'display-message', 'repeat', ';',
                'bind', '-T', 'size-repeat', '-r', 'e', 'run', '-C', '#{@tubular_end}', ';',
                'set-hook', '-g', 'pane-mode-changed[23]', 'set -g @user-hook fired')
        self.reload()
        self.a = self.attach('one')

    def reload(self):
        self.tm('run-shell', shlex.quote(str(PLUGIN)))

    def attach(self, session):
        fd, slave = pty.openpty()
        termios.tcsetwinsize(slave, (24, 90))
        proc = subprocess.Popen(self.cmd + ['attach', '-t', session], env=self.env,
                                stdin=slave, stdout=slave, stderr=slave)
        os.close(slave)
        self.addCleanup(proc.wait, timeout=3)
        self.addCleanup(os.close, fd)
        self.read(fd, .1)
        return fd

    def read(self, fd, duration):
        end = time.monotonic() + duration
        data = bytearray()
        while (left := end - time.monotonic()) > 0 and select.select([fd], [], [], left)[0]:
            data.extend(os.read(fd, 65536))
        return bytes(data)

    def press(self, key, fd=None):
        fd = fd or self.a
        os.write(fd, key)
        return self.read(fd, .12)

    def fmt(self, fmt='#{E:window-active-style}', target='one:'):
        return self.tm('display', '-p', '-t', target, fmt)

    def test_bound_key_and_repeat(self):
        normal = self.fmt()
        self.assertIn(b'\x1b[42m', self.press(b'\x17'))  # actual green pane, not just a format
        self.assertEqual(self.fmt('#{E:pane-active-border-style}'), 'fg=red,bg=#16161d')
        self.assertTrue(self.fmt().endswith('fg=yellow,bg=green'))
        self.assertIn(b'\x1b[40m', self.press(b'n'))
        self.assertEqual(self.tm('show', '-gv', '@ran'), 'yes')
        self.assertEqual(self.fmt(), normal)
        self.press(b'\x17')
        self.press(b'r')
        self.assertEqual(self.fmt('#{E:@tubular_mode_fg} #{E:pane-active-border-style}'),
                         'white fg=blue,bg=blue')
        self.assertTrue(self.fmt().endswith('fg=red,bg=blue'))
        self.press(b'r')
        self.read(self.a, .35)
        self.assertEqual(self.fmt(), normal)
        self.assertEqual(self.tm('show', '-gqv', '@_tubular_watching'), '')
        self.press(b'\x17')
        self.press(b'r')
        self.press(b'e')
        self.assertEqual(self.fmt('#{client_key_table}'), 'root')
        self.assertEqual(self.fmt(), normal)

    def test_live_base_reload_and_transparency(self):
        self.tm('split-window', '-h', 'cat')
        self.press(b'\x01')
        self.tm('resize-pane', '-Z')
        self.assertTrue(self.fmt().endswith('bg=cyan,fg=yellow'))
        self.press(b'[')
        self.assertTrue(self.fmt().endswith('bg=magenta'))
        self.assertEqual(self.tm('show', '-gv', '@user-hook'), 'fired')
        # Copy mode owns C-w. Enter as an external helper would.
        client = self.tm('list-clients', '-F', '#{client_name}')
        self.tm('switch-client', '-c', client, '-T', 'move', ';', 'refresh-client', '-t', client)
        self.assertTrue(self.fmt().endswith('bg=green'))
        self.reload()
        self.assertTrue(self.fmt().endswith('bg=green'))
        self.press(b'!')  # Any
        self.assertTrue(self.fmt().endswith('bg=magenta'))
        self.tm('send-keys', '-X', 'cancel')
        self.assertTrue(self.fmt().endswith('bg=cyan'))
        self.tm('set', '-g', '@tubular_pane_bg', 'off')
        self.reload()
        self.press(b'\x17')
        self.assertNotIn('bg=', self.fmt())
        self.assertTrue(self.fmt().endswith('fg=yellow'))

    def test_automatic_tints(self):
        self.tm('set', '-g', '@tubular_pane_tint', 'on', ';',
                'set', '-g', '@tubular_pane_tint_percent', '25', ';',
                'set', '-g', '@tubular_bg', '#102030', ';',
                'set', '-g', '@tubular_active_color', '#502010', ';',
                'set', '-g', '@tubular_copy_color', '#ff0080', ';',
                'set', '-g', '@tubular_prefix_C-w', 'move #00A0f0 white', ';',
                'set', '-g', '@tubular_size_color', '#ffffff', ';',
                'set', '-g', '@tubular_size_pane_tint', 'off', ';',
                'set', '-gu', '@tubular_normal_pane_bg', ';',
                'set', '-gu', '@tubular_copy_pane_bg', ';',
                'set', '-gu', '@tubular_move_pane_bg', ';',
                'set', '-gu', '@tubular_size_pane_bg')
        self.reload()
        self.assertTrue(self.fmt().endswith('bg=#202028'))
        self.press(b'\x17')
        self.assertTrue(self.fmt().endswith('fg=yellow,bg=#0c4060'))
        self.press(b'r')
        self.assertTrue(self.fmt().endswith('bg=#202028,fg=red'))
        self.press(b'e')
        self.tm('split-window', 'cat', ';', 'resize-pane', '-Z')
        self.assertTrue(self.fmt().endswith('bg=cyan'))  # manual override
        self.tm('copy-mode')
        self.assertTrue(self.fmt().endswith('bg=#4c1844'))

    def test_light_theme_tint(self):
        theme = Path(self.env['HOME']) / 'light.theme'
        theme.write_text('th_bg="#ffffff"; th_fg="#202020"; th_prefix="#0066cc"\n')
        self.tm('set', '-g', '@tubular_theme', str(theme), ';',
                'set', '-g', '@tubular_pane_tint', 'on', ';',
                'set', '-g', '@tubular_normal_pane_tint', 'off', ';',
                'set', '-gu', '@tubular_normal_pane_bg', ';',
                'set', '-gu', '@tubular_prefix_pane_fg')
        self.reload()
        normal = 'fg=#202020,bg=#ffffff'
        self.assertEqual(self.fmt(), normal)
        self.press(b'\x01')
        self.assertEqual(self.fmt(), normal + ',bg=#f5f9fd')
        self.press(b'!')
        self.assertEqual(self.fmt(), normal)

    def test_table_tint_opt_in(self):
        self.tm('set', '-g', '@tubular_bg', '#000000', ';',
                'set', '-g', '@tubular_size_color', '#ffffff', ';',
                'set', '-g', '@tubular_size_pane_tint', 'on', ';',
                'set', '-g', '@tubular_move_pane_tint', 'on', ';',
                'set', '-gu', '@tubular_size_pane_bg', ';',
                'set', '-gu', '@tubular_move_pane_bg')
        self.reload()
        self.press(b'\x17')  # named red can't be mixed
        self.assertTrue(self.fmt().endswith('bg=black,fg=yellow'))
        self.press(b'r')
        self.assertTrue(self.fmt().endswith('fg=red,bg=#0a0a0a'))
        self.press(b'e')
        self.tm('set', '-g', '@tubular_pane_bg', 'off')
        self.reload()
        self.press(b'\x17')
        self.press(b'r')
        self.assertNotIn('bg=', self.fmt())

    def test_live_state_tint_and_priority(self):
        self.tm('set', '-g', '@tubular_pane_tint', 'on', ';',
                'set', '-g', '@tubular_normal_pane_tint', 'off', ';',
                'set', '-g', '@tubular_pane_tint_percent', '50', ';',
                'set', '-g', '@tubular_bg', '#000000', ';',
                'set', '-g', '@tubular_state_color', '#{@accent}')
        self.reload()
        normal = self.fmt()
        self.read(self.a, .1)
        self.tm('set', '-g', '@accent', '#00ffff')
        self.assertIn(b'\x1b[48;5;30m', self.read(self.a, .12))  # real pane repaint
        self.assertTrue(self.fmt().endswith('bg=#008080'))
        self.assertEqual(self.tm('show', '-gqv', '@_tubular_watching'), '')
        self.press(b'\x17')
        self.assertTrue(self.fmt().endswith('bg=green'))
        self.tm('set', '-g', '@accent', '#A01E0b')
        self.press(b'!')
        self.assertTrue(self.fmt().endswith('bg=#500f06'))
        self.tm('split-window', 'cat', ';', 'resize-pane', '-Z')
        self.assertTrue(self.fmt().endswith('bg=cyan'))
        self.tm('copy-mode')
        self.assertTrue(self.fmt().endswith('bg=magenta'))
        self.tm('send-keys', '-X', 'cancel', ';', 'resize-pane', '-Z')
        self.assertTrue(self.fmt().endswith('bg=#500f06'))
        self.tm('set', '-gu', '@accent')
        self.assertEqual(self.fmt(), normal)

    def test_state_tint_options(self):
        self.tm('set', '-g', '@tubular_bg', '#ffffff', ';',
                'set', '-g', '@tubular_state_color', '#0066cc')
        self.reload()
        normal = self.fmt()
        self.assertTrue(normal.endswith('bg=black'))
        self.tm('set', '-g', '@tubular_state_pane_tint', 'on')
        self.reload()
        self.assertTrue(self.fmt().endswith('bg=#f5f9fd'))
        self.tm('set', '-g', '@tubular_state_color', 'blue')
        self.assertEqual(self.fmt(), normal)
        self.tm('set', '-g', '@tubular_state_color', '#0066cc', ';',
                'set', '-g', '@tubular_pane_tint', 'on', ';',
                'set', '-g', '@tubular_state_pane_tint', 'off')
        self.reload()
        self.assertEqual(self.fmt(), normal)
        self.assertEqual(self.fmt('#{E:@tubular_mode_bg}'), '#0066cc')
        self.tm('set', '-g', '@tubular_state_pane_bg', 'green')
        self.reload()
        self.assertTrue(self.fmt().endswith('bg=green'))
        self.tm('set', '-g', '@tubular_pane_bg', 'off')
        self.reload()
        self.assertNotIn('bg=', self.fmt())

    def test_state_follows_client(self):
        pid, client = self.fmt('#{client_pid} #{client_name}').split()
        self.tm('set', '-g', '@tubular_state_pane_tint', 'on', ';',
                'set', '-g', '@tubular_pane_tint_percent', '100', ';',
                'set', '-g', '@tubular_state_color',
                '#{?#{m:*:#{client_pid}:*,#{@owners}},#abcd00,}', ';',
                'set', '-g', '@owners', ':' + pid + ':')
        self.reload()
        self.tm('new-session', '-ds', 'two', 'cat')
        self.attach('two')
        self.assertTrue(self.fmt().endswith('bg=#abcd00'))
        self.assertTrue(self.fmt(target='two:').endswith('bg=black'))
        self.tm('split-window', '-t', 'one:', 'cat')
        self.assertTrue(self.fmt().endswith('bg=#abcd00'))
        self.assertTrue(self.fmt(target='one:.0').endswith('bg=black'))
        other = self.attach('one')
        self.assertTrue(self.fmt().endswith('bg=#abcd00'))
        # Drain redraws so the client can flush its final output and detach.
        self.read(self.a, .1)
        self.tm('detach-client', '-t', client)
        self.read(other, .12)
        self.assertTrue(self.fmt().endswith('bg=black'))

    def test_shared_pane_and_rapid_reentry(self):
        b = self.attach('one')
        self.press(b'\x17')
        self.press(b'\x01', b)
        self.assertTrue(self.fmt().endswith('bg=black,fg=yellow'))
        self.press(b'!', b)
        self.assertTrue(self.fmt().endswith('bg=green'))
        # The old repeat's timeout must not cancel or repaint over the new leader.
        self.press(b'r')
        self.press(b'r')
        self.press(b'\x01')
        self.read(self.a, .35)
        self.assertTrue(self.fmt().endswith('bg=black,fg=yellow'))
        self.press(b'!')
        self.assertTrue(self.fmt().endswith('bg=black'))

    def test_clients_and_detach(self):
        first = self.tm('list-clients', '-F', '#{client_name}')
        self.tm('new-session', '-ds', 'two', 'cat')
        b = self.attach('two')
        self.press(b'\x17')
        self.assertNotIn('green', self.fmt(target='two:'))
        self.press(b'\x01', b)
        self.assertTrue(self.fmt().endswith('bg=green'))
        self.tm('detach-client', '-t', first)
        self.read(b, .12)
        self.assertTrue(self.fmt().endswith('bg=black'))
        self.assertTrue(self.fmt(target='two:').endswith('fg=yellow'))
        self.press(b'!', b)
        self.assertTrue(self.fmt(target='two:').endswith('bg=black'))
        self.assertEqual(self.tm('show', '-gqv', '@_tubular_held'), '')


if __name__ == '__main__':
    unittest.main()
