"""Install the reviewed lock with Python 3.9 Windows proxy compatibility."""
import argparse
import os
from pathlib import Path
import subprocess
import sys
from urllib.parse import urlsplit, urlunsplit
from urllib.request import getproxies

def main():
    p=argparse.ArgumentParser();p.add_argument('--offline',action='store_true');a=p.parse_args()
    root=Path(__file__).resolve().parent
    env=os.environ.copy()
    env['PIP_DISABLE_PIP_VERSION_CHECK']='1'
    # urllib on old Python interprets a Windows "https=host:port" entry as
    # an HTTPS proxy transport; local HTTP CONNECT proxies expect plain HTTP.
    if os.name=='nt' and not any(k.lower()=='https_proxy' for k in env):
        proxy=urlsplit(getproxies().get('https',''))
        if proxy.scheme=='https' and proxy.hostname in ('127.0.0.1','localhost','::1'):
            env['HTTPS_PROXY']=urlunsplit(proxy._replace(scheme='http'))
    cmd=[sys.executable,'-m','pip','install','--timeout','180']
    if a.offline:cmd+=['--no-index','--find-links',str(root/'wheelhouse')]
    subprocess.run(cmd+['-r',str(root/'requirements.lock.txt')],env=env,check=True)

if __name__=='__main__':main()
