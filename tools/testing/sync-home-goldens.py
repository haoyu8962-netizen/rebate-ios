#!/usr/bin/env python3
"""按 contract.lock 的提交生成 iOS 单测输入。保留上游反例，不从解析器推断预期。"""

import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile


ROOT = Path(__file__).resolve().parents[2]
BASE = 'contracts/fixtures/home-golden/'
SCHEMA = 'contracts/home-schema.json'
TARGET = ROOT / 'specs/home-golden-vectors.json'


def read_vectors():
    lock = json.loads((ROOT / 'contract.lock').read_bytes())['rebate_platform']
    source = os.environ.get('REBATE_PLATFORM_DIR') or (ROOT / lock['repo'])
    archive = subprocess.check_output([
        'git', '-C', str(source), 'archive', '--format=tar', lock['commit'], SCHEMA, BASE,
    ])
    pages = {}
    with tarfile.open(fileobj=io.BytesIO(archive)) as fixtures:
        schema = fixtures.extractfile(SCHEMA).read()
        for entry in fixtures:
            if entry.isfile() and entry.name.startswith(BASE) and entry.name.endswith('.json'):
                pages[entry.name[len(BASE):-5]] = json.load(fixtures.extractfile(entry))
    if not pages:
        raise ValueError('锁定版本没有首页样例')
    return {
        'commit': lock['commit'],
        'schemaSha256': hashlib.sha256(schema).hexdigest(),
        'pages': pages,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    vectors = read_vectors()
    expected = (json.dumps(vectors, ensure_ascii=False, sort_keys=True, indent=2) + '\n').encode()
    if args.check:
        if not TARGET.is_file() or TARGET.read_bytes() != expected:
            raise SystemExit('首页样例与锁定的提交不同，请核对变更并运行 python3 tools/testing/sync-home-goldens.py。')
    else:
        TARGET.write_bytes(expected)
    print(f'{TARGET.name} 覆盖锁定版本的 {len(vectors["pages"])} 份首页与运营位样例')


if __name__ == '__main__':
    main()
