#!/usr/bin/env python3
"""Interactive VModem and VISP status console."""
import curses
import glob
import json
import os
import platform
import stat
import subprocess
import sys
import time
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from unicodedata import east_asian_width

REFRESH = 5
COMMAND_TIMEOUT = 3
JOURNAL_LINES = 200
INPUT_TIMEOUT = 200
ESC, TAB, CTRL_C = 27, 9, 3
TITLE = 'VModem & VISP Status'
NETWORK_SERVICES = (
    ('Virtual network', 'vmodem-network.service'),
    ('DNS resolver', 'vmodem-dns@dnsresolver.service'),
    ('DNS proxy', 'vmodem-dns@dnsproxy.service'),
    ('HTTP proxy', 'squid.service'),
    ('Web server', 'lighttpd.service'),
    ('FTP server', 'vsftpd.service'),
)
SOUND_ALIAS = 'vmodem-soundd.service'
OPTIONAL_SERVICES = (
    ('lgpio backend', 'vmodem-soundd_lgpio.service'),
    ('pigpio backend', 'vmodem-soundd_pigpio.service'),
    ('pigpiod', 'pigpiod.service'),
)


def run(*args):
    try:
        return subprocess.run(args, capture_output=True, text=True,
                              errors='replace', timeout=COMMAND_TIMEOUT)
    except (OSError, subprocess.TimeoutExpired) as exc:
        return subprocess.CompletedProcess(args, 1, '', str(exc))


@dataclass(frozen=True)
class Row:
    label: str
    value: str
    unit: str | None = None
    status: bool = False


@dataclass(frozen=True)
class Panel:
    title: str
    rows: tuple[Row, ...]


def runtime_state(unit):
    load = unit.get('LoadState')
    if load in ('not-found', 'masked'):
        return load.replace('-', ' ').upper()
    active, sub = unit.get('ActiveState'), unit.get('SubState')
    if active == 'active':
        if sub == 'running':
            return 'RUNNING'
        return f'ACTIVE ({sub})' if sub and sub != 'active' else 'ACTIVE'
    return (active or 'unknown').upper()


def parse_units(output):
    units = {}
    for block in output.strip().split('\n\n'):
        props = dict(line.split('=', 1) for line in block.splitlines() if '=' in line)
        for name in {props.get('Id', ''), *props.get('Names', '').split()} - {''}:
            units[name] = props
    return units


def collect_units(instances):
    # Query infrastructure and modem units for connected adapters only.
    names = [unit for _, unit in NETWORK_SERVICES + OPTIONAL_SERVICES]
    names += [SOUND_ALIAS, *instances]
    result = run('systemctl', 'show', '--no-pager', '-p', 'Id', '-p', 'Names',
                 '-p', 'LoadState', '-p', 'ActiveState', '-p', 'SubState', *names)
    # Missing units can produce a nonzero exit status alongside useful properties.
    return parse_units(result.stdout)


# Compact USB chipset and driver names are intentional: the udev hardware
# database descriptions can be too long or generic for the dashboard.
# These mappings are not a comprehensive USB database; unknown adapters
# fall back to kernel and USB device metadata.
USB_CHIPSETS = {
    ('0403', '6001'): 'FTDI FT232 family',
    ('0403', '6010'): 'FTDI FT2232 family',
    ('0403', '6011'): 'FTDI FT4232 family',
    ('0403', '6014'): 'FTDI FT232H',
    ('0403', '6015'): 'FTDI FT-X family',
    ('067b', '2303'): 'Prolific PL2303',
    ('10c4', 'ea60'): 'Silicon Labs CP210x',
    ('10c4', 'ea70'): 'Silicon Labs CP2105',
    ('10c4', 'ea71'): 'Silicon Labs CP2108',
    ('1a86', '7523'): 'WCH CH340/CH341',
    ('1a86', '5523'): 'WCH CH341',
}
SERIAL_DRIVERS = {
    'ftdi_sio': 'FTDI USB serial',
    'pl2303': 'Prolific PL2303',
    'cp210x': 'Silicon Labs CP210x',
    'ch341': 'WCH CH340/CH341',
    'ch343': 'WCH CH343 family',
    'cdc_acm': 'USB CDC ACM',
}


def read_sysfs(path):
    try:
        return path.read_text(errors='replace').strip()
    except OSError:
        return ''


def serial_chipset(name, sysfs=Path('/sys/class/tty')):
    try:
        device = (sysfs / Path(name).name / 'device').resolve(strict=True)
    except (OSError, RuntimeError):
        return 'UNKNOWN'
    driver = ''
    for parent in (device, *device.parents):
        if not driver:
            try:
                driver = (parent / 'driver').resolve(strict=True).name
            except (OSError, RuntimeError):
                pass
        vendor = read_sysfs(parent / 'idVendor').lower()
        product_id = read_sysfs(parent / 'idProduct').lower()
        if not (vendor and product_id):
            continue
        known = USB_CHIPSETS.get((vendor, product_id))
        if known:
            return known
        if driver in SERIAL_DRIVERS:
            return SERIAL_DRIVERS[driver]
        product = read_sysfs(parent / 'product')
        manufacturer = read_sysfs(parent / 'manufacturer')
        if product:
            return (manufacturer + ' ' + product if manufacturer and manufacturer.lower() not in product.lower() else product)
        return f'USB {vendor}:{product_id}'
    return SERIAL_DRIVERS.get(driver, driver or 'UNKNOWN')


def collect_services(units):
    def row(label, name):
        return Row(label, runtime_state(units.get(name, {})), name, True)

    network = tuple(row(label, name) for label, name in NETWORK_SERVICES)
    other = [row('Sound daemon', SOUND_ALIAS)]
    default = units.get(SOUND_ALIAS, {}).get('Id')
    for label, name in OPTIONAL_SERVICES:
        unit = units.get(name, {})
        if unit.get('LoadState') == 'not-found':
            continue
        if name == default:
            label += ' (default)'
        other.append(row(label, name))
    return network, tuple(other)


def collect_network():
    result = run('ip', '-j', 'address', 'show')
    try:
        links = json.loads(result.stdout) if result.returncode == 0 else None
        if not isinstance(links, list):
            raise ValueError('Invalid interface data')
        visp = next((link for link in links if link.get('ifname') == 'visp0'), None)
        state = 'NOT FOUND' if visp is None else ('UP' if 'UP' in visp.get('flags', []) else 'DOWN')
        rows = [Row('visp0', state, status=True)]
        if visp:
            rows.extend(Row('IPv4', f"{addr['local']}/{addr['prefixlen']}")
                        for addr in visp.get('addr_info', []) if addr.get('family') == 'inet')
        count = sum(link.get('ifname', '').startswith('ppp') and
                    'POINTOPOINT' in link.get('flags', []) for link in links)
        rows.append(Row('PPP interfaces', str(count)))
        return rows
    except (ValueError, KeyError, TypeError, AttributeError):
        return [Row('visp0', 'UNKNOWN', status=True), Row('PPP interfaces', 'UNKNOWN', status=True)]


def collect_firewall():
    result = run('nft', 'list', 'tables')
    tables = {line.strip() for line in result.stdout.splitlines()}
    return [Row(f'{name} firewall', ('UNKNOWN' if result.returncode != 0 else
                'PRESENT' if f'table ip {name}' in tables else 'NOT FOUND'), status=True)
            for name in ('subscriber', 'visp')]


def collect_devices():
    rows = []
    for name in sorted(glob.glob('/dev/ttyUSB*') + glob.glob('/dev/ttyACM*')):
        try:
            if stat.S_ISCHR(os.stat(name).st_mode):
                rows.append(Row(name, serial_chipset(name)))
        except OSError:
            continue
    return tuple(rows)


def collect_platform():
    try:
        hardware = Path('/proc/device-tree/model').read_bytes().rstrip(b'\0').decode(errors='replace')
    except OSError:
        hardware = platform.machine()
    try:
        operating = platform.freedesktop_os_release().get('PRETTY_NAME', 'Linux')
    except OSError:
        operating = 'Linux (distribution unknown)'
    return (Row('Operating system', operating), Row('Hardware', hardware),
            Row('Hostname', platform.node()))


def collect(platform_rows):
    # Use the same device snapshot for both panels. Disconnected adapters
    # may retain failed systemd units, which are not current modem instances.
    devices = collect_devices()
    instances = tuple(f'vmodem@{Path(row.label).name}.service' for row in devices)
    units = collect_units(instances)
    network, other = collect_services(units)
    modems = tuple(Row(name, runtime_state(units.get(name, {})), name, True)
                   for name in instances)
    return (
        Panel('Network Services', network),
        Panel('Network & Firewall', tuple(collect_network() + collect_firewall())),
        Panel('Other Services', other),
        Panel('Connected Character Devices', devices or
              (Row('USB serial devices', 'NONE', status=True),)),
        Panel('Platform', platform_rows),
        Panel('Emulated Modem Instances', modems or
              (Row('Modem instances', 'NONE', status=True),)),
    )


NORMAL, HEADING, GOOD, WARNING, BAD = range(1, 6)
STATE_STYLE = {**dict.fromkeys(('RUNNING', 'ACTIVE', 'UP', 'PRESENT'), GOOD),
               **dict.fromkeys(('INACTIVE', 'UNKNOWN', 'NONE', 'ACTIVATING', 'DEACTIVATING', 'RELOADING'), WARNING),
               **dict.fromkeys(('FAILED', 'DOWN', 'NOT FOUND', 'MASKED'), BAD)}


def clean(text):
    return ''.join(c if c.isprintable() and east_asian_width(c) not in ('W', 'F')
                   else '?' for c in text)


def preferred_width(panel):
    rows = panel.rows
    if any(row.unit and row.unit != row.label for row in rows):
        return max(40, max(len(r.label) for r in rows) +
                   max(len(r.unit or '') for r in rows) + 19)
    return max(36, len(panel.title) + 6,
               max(len(r.label) for r in rows) + 18)


def layout(panels, columns):
    placements = []
    y = 0
    for left, right in zip(panels[::2], panels[1::2]):
        lw, rw = preferred_width(left), preferred_width(right)
        if columns >= max(100, lw + rw + 1):
            split = max(lw, min(columns // 2, columns - rw - 1))
            height = max(len(left.rows), len(right.rows)) + 2
            placements.extend(((left, y, 0, split, height),
                               (right, y, split + 1, columns - split - 1, height)))
            y += height
        else:
            for panel in (left, right):
                height = len(panel.rows) + 2
                placements.append((panel, y, 0, columns, height))
                y += height
    return placements, y


def choices(panels):
    return [(p.title, r.unit) for p in panels for r in p.rows if r.unit]


def selected_position(placements, selection):
    for panel, y, _, _, _ in placements:
        for i, row in enumerate(panel.rows):
            if row.unit and (panel.title, row.unit) == selection:
                return y + i + 1
    return None


class Renderer:
    def __init__(self, screen):
        self.screen = screen
        self.colors = curses.has_colors() and not os.getenv('NO_COLOR')
        if self.colors:
            curses.start_color()
            for i, fg in enumerate((curses.COLOR_WHITE, curses.COLOR_CYAN,
                                    curses.COLOR_GREEN, curses.COLOR_YELLOW, curses.COLOR_RED), 1):
                curses.init_pair(i, fg, curses.COLOR_BLUE)
            screen.bkgd(' ', curses.color_pair(NORMAL))

    def attr(self, style=NORMAL, selected=False):
        result = curses.color_pair(style) if self.colors else curses.A_NORMAL
        if style != NORMAL:
            result |= curses.A_BOLD
        return result | (curses.A_REVERSE if selected else 0)

    def put(self, y, x, text, available, style=NORMAL, selected=False):
        h, w = self.screen.getmaxyx()
        if not (0 <= y < h and 0 <= x < w):
            return
        available = min(available, w - x - (1 if y == h - 1 else 0))
        if available <= 0:
            return
        try:
            self.screen.addstr(y, x, clean(text)[:available], self.attr(style, selected))
        except curses.error:
            # A terminal resize can invalidate coordinates between calls.
            pass

    def panel(self, placement, offset, selection):
        panel, top, x, w, height = placement
        h, _ = self.screen.getmaxyx()
        rows = panel.rows
        three = any(r.unit and r.unit != r.label for r in rows)
        inner = w - 4
        if inner < 1:
            return
        if three:
            # Preserve unit and status preferentially on a standard console.
            value_width = min(max(len(r.value) for r in rows), max(1, inner // 3))
            unit_width = min(max(len(r.unit or '') for r in rows), max(0, inner - value_width - 3))
            label_width = min(max(len(r.label) for r in rows),
                              max(0, inner - unit_width - value_width - 2))
        else:
            label_width = min(max(19, max(len(r.label) for r in rows)),
                              max(1, inner - min(18, max(len(r.value) for r in rows)) - 1))
            value_width = max(0, inner - label_width - 1)
        for i in range(height):
            y = top + i - offset + 2
            if not 2 <= y < h - 1:
                continue
            if i in (0, height - 1):
                a, b = ('┌', '┐') if i == 0 else ('└', '┘')
                self.put(y, x, a + '─' * (w - 2) + b, w, HEADING)
                if i == 0:
                    self.put(y, x + 2, ' ' + panel.title + ' ', w - 4, HEADING)
                continue
            self.put(y, x, '│', 1, HEADING)
            self.put(y, x + w - 1, '│', 1, HEADING)
            if i > len(rows):
                continue
            row = rows[i - 1]
            marked = row.unit is not None and (panel.title, row.unit) == selection
            if marked:
                self.put(y, x + 1, ' ' * (w - 2), w - 2, selected=True)
            self.put(y, x + 2, row.label, label_width, selected=marked)
            start = x + 3 + label_width
            if three:
                self.put(y, start, row.unit or '', unit_width, selected=marked)
                start += unit_width + 1
            style = STATE_STYLE.get(row.value.split(' (')[0], NORMAL) if row.status else NORMAL
            self.put(y, start, row.value, value_width, style, marked)

    def dashboard(self, placements, total, offset, selection, stamp):
        self.screen.erase()
        h, w = self.screen.getmaxyx()
        self.put(0, 1, TITLE, w - 2, HEADING)
        refreshed = 'Last Refreshed: ' + stamp
        if w >= len(TITLE) + len(refreshed) + 4:
            self.put(0, w - len(refreshed) - 1, refreshed, len(refreshed), HEADING)
        if h >= 4 and w >= 20:
            for p in placements:
                self.panel(p, offset, selection)
            if total > h - 3:
                self.put(1, 1, f'Rows {offset + 1}-{min(total, offset + h - 3)}/{total} | PgUp/PgDn: view', w - 2, HEADING)
        else:
            self.put(1, 1, 'Resize terminal', w - 2, WARNING)
        footer = '(Q)uit | Up/Down: select | ENTER: journal | Show FW Policies: (S)ubscriber | (V)ISP'
        if len(footer) > w - 2:
            footer = '(Q)uit | ↑↓ Select | ENTER: journal | FW: (S)ubscriber | (V)ISP'
        self.put(h - 1, 1, footer, w - 2, HEADING)
        self.screen.refresh()

    def detail(self, title, lines, offset, horizontal, follow, footer):
        self.screen.erase()
        h, w = self.screen.getmaxyx()
        visible = max(0, h - 3)
        self.put(0, 1, title, w - 2, HEADING)
        self.put(1, 1, f'Lines {min(offset + 1, len(lines))} to {min(offset + visible, len(lines))} of {len(lines)}' +
                 (' | FOLLOW' if follow else ''), w - 2, HEADING)
        for i, line in enumerate(lines[offset:offset + visible]):
            self.put(i + 2, 1, line.expandtabs(8)[horizontal:], w - 2)
        self.put(h - 1, 1, footer, w - 2, HEADING)
        self.screen.refresh()


def detail_lines(kind, unit):
    if kind == 'journal':
        args = ['journalctl', '--no-pager', '-n', str(JOURNAL_LINES), '-o', 'short-iso']
        if unit.startswith('vmodem@'):
            args.append('--namespace=vmodem')
        args += ['-u', unit]
    else:
        args = ['nft', 'list', 'table', 'ip', unit]
    result = run(*args)
    if result.returncode != 0:
        return ['Unable to retrieve information:', *(result.stderr or result.stdout).splitlines()]
    return (result.stdout or 'No entries available.').splitlines()


def scroll_position(key, offset, visible, maximum):
    moves = {curses.KEY_UP: offset - 1, curses.KEY_DOWN: offset + 1,
             curses.KEY_PPAGE: offset - visible, curses.KEY_NPAGE: offset + visible,
             curses.KEY_HOME: 0, curses.KEY_END: maximum}
    return max(0, min(moves[key], maximum)) if key in moves else None


def detail_view(renderer, kind, unit):
    journal = kind == 'journal'
    if journal:
        curses.raw()
    try:
        return detail_loop(renderer, kind, unit)
    finally:
        if journal:
            curses.noraw()
            curses.cbreak()


def detail_loop(renderer, kind, unit):
    screen = renderer.screen
    journal = kind == 'journal'
    follow = journal
    title = ('Journal: ' if journal else 'Firewall: ip ') + unit
    footer = ('(Esc) Back | Arrows/PgUp/PgDn/Home/End: scroll | '
              '(F)ollow | (R)efresh' if journal else
              '(Esc) Back | (Q)uit | Arrows/PgUp/PgDn/Home/End: scroll | (R)efresh')
    lines = detail_lines(kind, unit)
    deadline = time.monotonic() + REFRESH
    offset = horizontal = 0
    dirty = True
    while True:
        if follow and time.monotonic() >= deadline:
            updated = detail_lines(kind, unit)
            dirty |= updated != lines
            lines = updated
            deadline = time.monotonic() + REFRESH
        h, w = screen.getmaxyx()
        visible = max(1, h - 3)
        maximum = max(0, len(lines) - visible)
        offset = maximum if follow else min(offset, maximum)
        if dirty:
            longest = max((len(line.expandtabs(8)) for line in lines), default=0)
            horizontal = min(horizontal, max(0, longest - max(1, w - 2)))
            renderer.detail(title, lines, offset, horizontal, follow, footer)
            dirty = False
        key = screen.getch()
        if key in (ESC, curses.KEY_BACKSPACE):
            return False
        if key in (ord('q'), ord('Q'), CTRL_C):
            if not journal:
                return True
            continue
        position = scroll_position(key, offset, visible, maximum)
        if position is not None:
            follow = False
            offset = position
        elif key == curses.KEY_LEFT:
            horizontal = max(0, horizontal - 8)
        elif key == curses.KEY_RIGHT:
            longest = max((len(line.expandtabs(8)) for line in lines), default=0)
            horizontal = min(horizontal + 8, max(0, longest - max(1, w - 2)))
        elif key in (ord('f'), ord('F')) and journal:
            follow = not follow
            if follow:
                deadline = 0
        elif key in (ord('r'), ord('R')):
            lines = detail_lines(kind, unit)
            deadline = time.monotonic() + REFRESH
        elif key != curses.KEY_RESIZE:
            continue
        dirty = True


def dashboard(screen):
    renderer = Renderer(screen)
    platform_rows = collect_platform()
    panels = ()
    selection = None
    offset = 0
    deadline = -1
    screen.keypad(True)
    screen.timeout(INPUT_TIMEOUT)
    try:
        curses.curs_set(0)
    except curses.error:
        pass
    dirty = reveal = True
    while True:
        if time.monotonic() >= deadline:
            old_position = selected_position(placements, selection) if not reveal else None
            previous = selection
            panels = collect(platform_rows)
            available = choices(panels)
            if selection not in available:
                selection = available[0] if available else None
            stamp = datetime.now().strftime('%H:%M:%S')
            deadline = time.monotonic() + REFRESH
            reveal = reveal or previous != selection or (old_position is not None and offset <= old_position < offset + visible)
            dirty = True
        if dirty:
            h, w = screen.getmaxyx()
            placements, total = layout(panels, w)
            visible = max(1, h - 3)
            maximum = max(0, total - visible)
        if reveal:
            position = selected_position(placements, selection)
            if position is not None:
                if position < offset:
                    offset = max(0, position - 1)
                elif position >= offset + visible:
                    offset = position - visible + 1
            reveal = False
        offset = max(0, min(offset, maximum))
        if dirty:
            renderer.dashboard(placements, total, offset, selection, stamp)
            dirty = False
        key = screen.getch()
        if key in (ord('q'), ord('Q'), CTRL_C):
            return
        if key in (curses.KEY_UP, curses.KEY_DOWN, TAB, curses.KEY_BTAB) and available:
            index = available.index(selection) if selection in available else 0
            step = -1 if key in (curses.KEY_UP, curses.KEY_BTAB) else 1
            selection = available[(index + step) % len(available)]
            reveal = True
        elif key in (curses.KEY_PPAGE, curses.KEY_NPAGE, curses.KEY_HOME, curses.KEY_END):
            offset = scroll_position(key, offset, visible, maximum)
        elif key in (ord('s'), ord('S'), ord('v'), ord('V')):
            if detail_view(renderer, 'firewall', 'subscriber' if key in (ord('s'), ord('S')) else 'visp'):
                return
            deadline = 0
        elif key in (10, 13, curses.KEY_ENTER) and selection:
            detail_view(renderer, 'journal', selection[1])
            deadline = 0
            reveal = True
        elif key == curses.KEY_RESIZE:
            reveal = True
        else:
            continue
        dirty = True


def main():
    if os.geteuid() != 0:
        sys.exit('ERROR: Run as root.')
    try:
        curses.wrapper(dashboard)
    except KeyboardInterrupt:
        pass


if __name__ == '__main__':
    main()
