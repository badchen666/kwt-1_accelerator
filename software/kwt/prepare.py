"""Restore external data and regenerate cache files for the frozen baseline."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tarfile
from .common import ROOT, OUT, DATA, save_json, sha256, read_manifest

ARCHIVE=ROOT/'data/downloads/speech_commands_v0.02.tar.gz'
METADATA=ROOT/'provenance/dataset_archive.json'

def download():
    info=json.loads(METADATA.read_text(encoding='utf-8'))
    if ARCHIVE.exists() and sha256(ARCHIVE)==info['sha256']:
        return ARCHIVE
    ARCHIVE.parent.mkdir(parents=True,exist_ok=True)
    partial=ARCHIVE.with_suffix(ARCHIVE.suffix+'.partial')
    curl=shutil.which('curl.exe') or shutil.which('curl')
    if curl is None:raise RuntimeError('curl is required to download and resume the external dataset')
    subprocess.run([curl,'--location','--fail','--retry','8','--retry-all-errors','--continue-at','-','--connect-timeout','30','--output',str(partial),info['url']],check=True)
    if partial.stat().st_size!=info['bytes'] or sha256(partial)!=info['sha256']:
        raise ValueError('Dataset size/SHA-256 mismatch; no unverified data will be extracted')
    partial.replace(ARCHIVE)
    return ARCHIVE

def restore_full():
    targets={}
    for manifest in ['validation.jsonl','calibration.jsonl']:
        for r in read_manifest(manifest):
            if not r['generated_silence']:targets[r['relative_path']]=r['source_file_sha256']
    missing={n:h for n,h in targets.items() if not (DATA/n).is_file() or sha256(DATA/n)!=h}
    if not missing:
        print('Frozen validation + calibration audio already verified',flush=True)
        return
    archive=download()
    with tarfile.open(archive,'r:gz') as t:
        for m in t:
            n=m.name.removeprefix('./')
            if n not in missing:continue
            if not m.isfile():raise ValueError('Expected regular WAV: '+n)
            content=t.extractfile(m).read()
            if hashlib.sha256(content).hexdigest()!=missing[n]:raise ValueError('Audio hash mismatch: '+n)
            dest=(DATA/n).resolve()
            if not dest.is_relative_to(DATA.resolve()):raise ValueError('Unsafe member path')
            dest.parent.mkdir(parents=True,exist_ok=True);dest.write_bytes(content)
            missing.pop(n)
    if missing:raise ValueError('Missing selected audio: '+str(list(missing)[:3]))
    print('Frozen validation + calibration audio restored and hash-verified',flush=True)

def audit():
    download()
    from .data import manifest
    manifest()

if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('stage',choices=['download','full','audit']);a=p.parse_args()
    {'download':download,'full':restore_full,'audit':audit}[a.stage]()
