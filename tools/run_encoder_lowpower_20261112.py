from pathlib import Path
import argparse,json,os,subprocess
root=Path(__file__).resolve().parent.parent
p=argparse.ArgumentParser();p.add_argument('--image',required=True);p.add_argument('--reference',required=True);p.add_argument('--out',required=True);a=p.parse_args()
c=json.loads((root/'release/lowpower_driver_20261112.json').read_text());out=Path(a.out).resolve();out.mkdir(parents=True,exist_ok=True)
env=dict(os.environ,**c['env'],CPU_COPY_FIRMWARE=str(root/c['firmware']))
subprocess.run([c['simulator'],a.image,a.reference,str(out)],env=env,check=True)
