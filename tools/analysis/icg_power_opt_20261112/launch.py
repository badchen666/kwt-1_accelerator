"""Upload maintained experiment scripts; keep all builds, activity and reports remote."""
from pathlib import Path
import argparse, base64, json, subprocess

HERE = Path(__file__).resolve().parent
REMOTE = '/home/user005/work/encoder_icg_power_opt_20261112_v1'


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('entry')
    ap.add_argument('--upload-only', action='store_true')
    args = ap.parse_args()
    payload = {p.name: p.read_text(encoding='utf-8') for p in HERE.iterdir()
               if p.suffix in ('.py', '.tcl') and p.name != 'launch.py'}
    encoded = base64.b64encode(json.dumps(payload).encode()).decode()
    program = f'''from pathlib import Path
import base64,json,subprocess,time
r=Path({REMOTE!r});r.mkdir(exist_ok=True)
for name,source in json.loads(base64.b64decode({encoded!r})).items():(r/name).write_text(source)
entry={args.entry!r}
if not {args.upload_only!r}:
 with (r/(entry+'.launcher.log')).open('ab') as log:
  p=subprocess.Popen(['python3',str(r/entry)],cwd=r,stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
 print(json.dumps(dict(run=str(r),entry=entry,pid=p.pid)))
else:print(json.dumps(dict(run=str(r),uploaded=list(json.loads(base64.b64decode({encoded!r}))))))
'''
    r = subprocess.run(['ssh', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=15',
                        'user005@10.17.18.56', 'python3 -'], input=program,
                       text=True, encoding='utf-8', capture_output=True, check=True)
    print(r.stdout)


if __name__ == '__main__':
    main()
