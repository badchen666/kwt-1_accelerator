"""Archive extraction, official indexing and immutable ordered manifests."""
import argparse
from collections import Counter
import hashlib
import json
import sys
import tarfile
import wave
import io
import numpy as np
from .common import ROOT, REPO, ASSETS, OUT, DATA, sha256, array_hash, save_json

LABELS = (ASSETS/'labels.txt').read_text().splitlines()

def waveform_path(row, data_dir=DATA):
    path=data_dir/row['relative_path']
    return path if path.is_file() else ROOT/'tests/fixtures/audio'/row['relative_path']

def waveform(row, data_dir=DATA):
    if row['generated_silence']:
        return np.zeros(16000, np.float32)
    with wave.open(str(waveform_path(row,data_dir)), 'rb') as f:
        assert f.getnchannels() == 1 and f.getsampwidth() == 2 and f.getframerate() == 16000
        x = np.frombuffer(f.readframes(f.getnframes()), dtype='<i2').astype(np.float32)/32768.0
    return np.pad(x[:16000], (0, max(0,16000-len(x)))).astype(np.float32)

def extract():
    archive = ROOT/'data/downloads/speech_commands_v0.02.tar.gz'
    DATA.mkdir(parents=True, exist_ok=True)
    count = 0
    with tarfile.open(archive, 'r:gz') as t:
        for m in t:
            dest = (DATA/m.name).resolve()
            if not dest.is_relative_to(DATA.resolve()) or m.issym() or m.islnk():
                raise ValueError('unsafe archive member: '+m.name)
            t.extract(m, DATA)
            count += 1
            if count % 20000 == 0:
                print('extracted', count, flush=True)
    save_json(OUT/'dataset_archive.json',dict(url='https://storage.googleapis.com/download.tensorflow.org/data/speech_commands_v0.02.tar.gz',bytes=archive.stat().st_size,sha256=sha256(archive),members=count))

def manifest():
    sys.path.insert(0, str(REPO))
    from kws_streaming.data import input_data as official
    flags = json.loads((ASSETS/'flags.json').read_text())
    processor = official.AudioProcessor.__new__(official.AudioProcessor)
    processor.data_dir = str(DATA)
    enumeration_path = OUT/'manifests/enumeration.json'
    if enumeration_path.exists():
        enumeration = json.loads(enumeration_path.read_text())
    else:
        enumeration = [str(__import__('pathlib').Path(p).relative_to(DATA)).replace('\\','/') for p in official.gfile.Glob(str(DATA/'*/*.wav'))]
        # Persist actual enumeration before unknown selection, not just the seed.
        save_json(enumeration_path, enumeration)
    original_glob = official.gfile.Glob
    official.gfile.Glob = lambda pattern: [str(DATA/p) for p in enumeration]
    try:
        processor.prepare_data_index(flags['silence_percentage'],flags['unknown_percentage'],flags['wanted_words'].split(','),10,10,1)
    finally:
        official.gfile.Glob = original_glob
    assert processor.words_list == LABELS
    splits = {}
    audio_checks = Counter()
    corpus_speakers = {s:set() for s in ['training','validation','testing']}
    corpus_files = {s:set() for s in corpus_speakers}
    inventory_path=OUT/'audio_inventory.json'
    if inventory_path.exists():
        inventory=json.loads(inventory_path.read_text())
    else:
        inventory={}
        # One sequential archive read avoids 100k small-file opens on Windows.
        with tarfile.open(ROOT/'data/downloads/speech_commands_v0.02.tar.gz','r:gz') as t:
            for m in t:
                rel=m.name.removeprefix('./')
                if not m.isfile() or not rel.endswith('.wav') or rel.startswith('_background_noise_/'):continue
                content=t.extractfile(m).read()
                with wave.open(io.BytesIO(content),'rb') as f:
                    assert f.getnchannels()==1 and f.getframerate()==16000 and f.getsampwidth()==2,rel
                    count=f.getnframes()
                    x=np.frombuffer(f.readframes(count),dtype='<i2').astype(np.float32)/32768.0
                x=np.pad(x[:16000],(0,max(0,16000-len(x)))).astype(np.float32)
                inventory[rel]=dict(frames=count,source_file_sha256=hashlib.sha256(content).hexdigest(),waveform_sha256=array_hash(x),sample_rate=16000,channels=1,sample_width_bytes=2)
                if len(inventory)%20000==0:print('audited archive WAVs',len(inventory),flush=True)
        save_json(inventory_path,inventory)
    # Audit all real non-background source audio, including unselected unknowns.
    for i,p in enumerate(enumeration):
        if p.startswith('_background_noise_/'):
            continue
        path = DATA/p
        n=inventory[p]['frames']
        audio_checks['total']+=1
        audio_checks['shorter_than_1s' if n<16000 else 'exactly_1s' if n==16000 else 'longer_than_1s']+=1
        s = official.which_set(p,10,10)
        corpus_files[s].add(p)
        corpus_speakers[s].add(path.name.split('_nohash_')[0])
    for s, items in processor.data_index.items():
        rows=[]
        for i,item in enumerate(items):
            silence = item['label']=='_silence_'
            rel = None if silence else str(__import__('pathlib').Path(item['file']).relative_to(DATA)).replace('\\','/')
            row=dict(sample_id=f'{s}:{i:06d}',relative_path=rel,source_word=item['label'],label_id=processor.word_to_index[item['label']],split=s,generated_silence=silence,selection_seed=59185,manifest_version=1,speaker_id=None if silence else __import__('pathlib').Path(rel).name.split('_nohash_')[0])
            row['waveform_sha256']=array_hash(np.zeros(16000,np.float32)) if silence else inventory[rel]['waveform_sha256']
            row['source_file_sha256']=None if silence else inventory[rel]['source_file_sha256']
            rows.append(row)
        splits[s]=rows
        write_manifest(s+'.jsonl', rows)
    smoke=[]
    for label in range(12):
        smoke.extend([r for r in splits['validation'] if r['label_id']==label][:4])
    # Uniform deterministic subset of the frozen training list, preserving prevalence.
    order=np.random.RandomState(59185).permutation(len(splits['training']))[:1024]
    calibration=[splits['training'][int(i)] for i in order]
    assert len({r['label_id'] for r in calibration})==12
    write_manifest('smoke.jsonl',smoke)
    write_manifest('calibration.jsonl',calibration)
    intersections={}
    for a,b in [('training','validation'),('training','testing'),('validation','testing')]:
        intersections[a+'__'+b]=dict(real_file_count=len(corpus_files[a]&corpus_files[b]),speaker_count=len(corpus_speakers[a]&corpus_speakers[b]))
    assert all(not x['real_file_count'] and not x['speaker_count'] for x in intersections.values())
    save_json(OUT/'data_audit.json',dict(passed=True,labels=LABELS,enumeration_sha256=sha256(enumeration_path),audio_checks=dict(audio_checks),corpus_split_counts={s:len(v) for s,v in corpus_files.items()},corpus_speaker_counts={s:len(v) for s,v in corpus_speakers.items()},intersections=intersections,counts={s:dict(Counter(LABELS[r['label_id']] for r in rows)) for s,rows in splits.items()},smoke_count=len(smoke),calibration_count=len(calibration),calibration_counts=dict(Counter(LABELS[r['label_id']] for r in calibration)),waveform_policy='TF PCM int16 / 32768; first 16000 samples then right zero pad; no augmentation; silence all zero; float32 little endian hash',testing_policy='indexed and audited only; no tuning or evaluation',official_600='not available; no claim of official evaluation set'))
    print('data manifests and corpus audit PASS',flush=True)

def write_manifest(name, rows):
    path=OUT/'manifests'/name
    path.parent.mkdir(parents=True,exist_ok=True)
    path.write_text(''.join(json.dumps(r,ensure_ascii=False)+'\n' for r in rows),encoding='utf-8')

if __name__=='__main__':
    p=argparse.ArgumentParser(); p.add_argument('action',choices=['extract','manifest']); a=p.parse_args()
    extract() if a.action=='extract' else manifest()
