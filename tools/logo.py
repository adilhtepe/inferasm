#!/usr/bin/env python3
"""Writes the logo, docs/img/logo/: a chip with pins for legs, sixteen pixels by sixteen.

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


def png(scale):
    colour = {' ': (0, 0, 0, 0)}
    for k, c in (('K', BLACK), ('Y', YELLOW)):
        colour[k] = (*bytes.fromhex(c[1:]), 255)
    raw = b''.join((b'\0' + b''.join(bytes(colour[p]) * scale for p in row)) * scale for row in MARK)
    chunk = lambda t, d: struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d))
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 16 * scale, 16 * scale, 8, 6, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b''))


def main():
    assert len(MARK) == 16 and all(len(r) == 16 for r in MARK)
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'docs', 'img', 'logo')
    os.makedirs(out, exist_ok=True)
    mark, w = paths(MARK, {'Y': YELLOW, 'K': BLACK}), word()
    files = {'mark.svg': svg(16, mark).encode(), 'mark-512.png': png(32)}
    for name, first, second in (('logo-light.svg', BLACK, BLACK), ('logo-dark.svg', WHITE, YELLOW)):
        files[name] = svg(18 + len(w[0]), mark + paths(w, {'1': first, '2': second}, 18, 4)).encode()
    for name, data in files.items():
        with open(os.path.join(out, name), 'wb') as f:
            f.write(data)


if __name__ == '__main__':
    main()
