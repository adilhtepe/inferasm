#!/usr/bin/env python3
"""Writes the logo, docs/img/logo/: a chip with pins for legs, sixteen pixels by sixteen,
and social.png, the card of the repository (1280 by 640, set by hand in its settings).

  python3 tools/logo.py

To change it, change a letter below: K is black, Y is yellow, a space is transparent."""
import os
import struct
import zlib

BLACK, YELLOW, WHITE = '#0B0B0B', '#FFD60A', '#FFFFFF'
MARK = '''
  YYYYYYYYYYYY  
 YYYYYYYYYYYYYY 
YYYYKYKYYKYKYYYY
YYYYKYKYYKYKYYYY
YYYKKKKKKKKKKYYY
YKKKKKKKKKKKKKKY
YYYKYYKKKKYYKYYY
YKKKYYKKKKYYKKKY
YYYKKKKKKKKKKYYY
YKKKKYKKKKYKKKKY
YYYKKKYYYYKKKYYY
YYYKKKKKKKKKKYYY
YYYYKYKYYKYKYYYY
YYYKKYKYYKYKKYYY
 YYYYYYYYYYYYYY 
  YYYYYYYYYYYY  
'''.strip('\n').split('\n')
LETTERS = {
    'i': '#/./#/#/#/#/#',
    'n': '..../..../###./#..#/#..#/#..#/#..#',
    'f': '.##/#../###/#../#../#../#..',
    'e': '..../..../.##./#..#/####/#.../.###',
    'r': '.../.../#.#/##./#../#../#..',
    'a': '..../..../###./...#/.###/#..#/.###',
    's': '..../..../.###/#.../.##./...#/###.',
    'm': '...../...../####./#.#.#/#.#.#/#.#.#/#.#.#',
    # the card only
    'b': '#.../#.../###./#..#/#..#/#..#/###.',
    'd': '...#/...#/.###/#..#/#..#/#..#/.###',
    'c': '..../..../.###/#.../#.../#.../.###',
    'g': '..../..../.###/#..#/#..#/#..#/.###/...#/###.',
    'l': '#/#/#/#/#/#/#',
    'p': '..../..../###./#..#/#..#/#..#/###./#.../#...',
    'u': '..../..../#..#/#..#/#..#/#..#/.###',
    'v': '.../.../#.#/#.#/#.#/#.#/.#.',
    'y': '..../..../#..#/#..#/#..#/#..#/.###/...#/###.',
    'z': '..../..../####/..#./.#../#.../####',
    '0': '.##./#..#/#..#/#..#/#..#/#..#/.##.',
    '1': '.#/##/.#/.#/.#/.#/.#',
    ',': '../../../../../../.#/#.',
    '[': '##/#./#./#./#./#./##',
    ']': '##/.#/.#/.#/.#/.#/##',
    '>': '.../#../.#./..#/.#./#../...',
    '_': '..../..../..../..../..../..../####',
    ' ': '..',
}


def paths(rows, colours, dx=0, dy=0):
    """One path a colour, of runs of equal pixels."""
    out = ''
    for k, colour in colours.items():
        d = ''
        for y, row in enumerate(rows):
            x = 0
            while x < len(row):
                n = x
                while n < len(row) and row[n] == k:
                    n += 1
                if n > x:
                    d += f'M{x + dx} {y + dy}h{n - x}v1h-{n - x}z'
                x = max(n, x + 1)
        out += f'<path fill="{colour}" d="{d}"/>'
    return out


def word():
    rows = [''] * 7
    for i, c in enumerate('inferasm'):
        for y, r in enumerate(LETTERS[c].split('/')):
            rows[y] += r.replace('#', '1' if i < 5 else '2') + '.'
    return [r[:-1] for r in rows]


def svg(width, body):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} 16" width="{width * 8}" height="128" '
            f'shape-rendering="crispEdges" role="img" aria-label="inferasm"><title>inferasm</title>{body}</svg>\n')


def png(rows, scale=1):
    colour = {' ': (0, 0, 0, 0)}
    for k, c in (('K', BLACK), ('Y', YELLOW)):
        colour[k] = (*bytes.fromhex(c[1:]), 255)
    raw = b''.join((b'\0' + b''.join(bytes(colour[p]) * scale for p in row)) * scale for row in rows)
    chunk = lambda t, d: struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d))
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', len(rows[0]) * scale, len(rows) * scale, 8, 6, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b''))


def card():
    """The card: the chip, the name, what it is, and an instruction the kernels are made of."""
    rows = [['Y'] * 1280 for _ in range(544)] + [['K'] * 1280 for _ in range(96)]

    def put(x, y, scale, pixels, colour):
        for j, row in enumerate(pixels):
            for i, p in enumerate(row):
                if p in '#K':
                    for yy in range(y + j * scale, y + (j + 1) * scale):
                        rows[yy][x + i * scale:x + (i + 1) * scale] = colour * scale

    def text(x, y, scale, s, colour):
        for c in s:
            g = LETTERS[c].split('/')
            put(x, y, scale, g, colour)
            x += (len(g[0]) + 1) * scale
        assert x <= 1240

    put(90, 104, 28, [r[1:15] for r in MARK[2:14]], 'K')
    text(552, 104, 18, 'inferasm', 'K')
    text(552, 272, 8, 'inference engine', 'K')
    text(552, 360, 8, 'in pure assembly', 'K')
    text(90, 571, 6, '> vpdpbusd zmm0, zmm1, [rsi] _', 'Y')
    return rows


def main():
    assert len(MARK) == 16 and all(len(r) == 16 for r in MARK)
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'docs', 'img', 'logo')
    os.makedirs(out, exist_ok=True)
    mark, w = paths(MARK, {'Y': YELLOW, 'K': BLACK}), word()
    files = {'mark.svg': svg(16, mark).encode(), 'mark-512.png': png(MARK, 32),
             'social.png': png(card())}
    for name, first, second in (('logo-light.svg', BLACK, BLACK), ('logo-dark.svg', WHITE, YELLOW)):
        files[name] = svg(18 + len(w[0]), mark + paths(w, {'1': first, '2': second}, 18, 4)).encode()
    for name, data in files.items():
        with open(os.path.join(out, name), 'wb') as f:
            f.write(data)


if __name__ == '__main__':
    main()
