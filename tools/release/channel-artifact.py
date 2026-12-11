#!/usr/bin/env python3
"""Record a release file and its optional mirrors in an unsigned channel."""
import argparse
import hashlib
import json
import os
import pathlib
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('channel', type=pathlib.Path)
    parser.add_argument('entry', help='Platform key, for example macos-aarch64-zip')
    parser.add_argument('file', type=pathlib.Path)
    parser.add_argument('url', help='Primary package URL')
    parser.add_argument('--mirror', action='append', default=[], help='Alternate URL of the same file')
    args = parser.parse_args()

    signature = args.channel.with_name(args.channel.name + '.sig')
    if signature.exists():
        parser.error('use an unsigned channel file')
    if '-mirror-' in args.entry:
        parser.error('use --mirror to add alternate addresses')
    channel = json.loads(args.channel.read_text(encoding='utf-8'))
    platforms = channel['platforms']
    if args.entry.endswith('-zip') and args.entry.removesuffix('-zip') not in platforms:
        parser.error('add the macOS DMG entry first')
    with args.file.open('rb') as package:
        size = os.fstat(package.fileno()).st_size
        sha256 = hashlib.file_digest(package, 'sha256').hexdigest()

    for key in list(platforms):
        if key.startswith(args.entry + '-mirror-'):
            del platforms[key]
    info = {'size': size, 'sha256': sha256}
    platforms[args.entry] = {'url': args.url, **info}
    for order, url in enumerate(args.mirror, start=1):
        platforms[f'{args.entry}-mirror-{order}'] = {'url': url, **info}

    with tempfile.NamedTemporaryFile(
        mode='w', encoding='utf-8', dir=args.channel.parent, delete=False,
    ) as pending:
        temporary = pathlib.Path(pending.name)
        try:
            json.dump(channel, pending, indent=2, ensure_ascii=False)
            pending.write('\n')
            pending.close()
            temporary.replace(args.channel)
        finally:
            temporary.unlink(missing_ok=True)


if __name__ == '__main__':
    main()
