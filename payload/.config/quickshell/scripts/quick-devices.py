import os,sys,subprocess,json
os.environ['LC_ALL']='C.UTF-8'
def run(*a,optional=False):
    try:
        p=subprocess.run(a,text=True,capture_output=True,timeout=5)
        if p.returncode: raise ValueError(p.stderr.strip() or 'Устройство недоступно')
        return p.stdout.strip()
    except (OSError,ValueError,subprocess.TimeoutExpired):
        if optional:return ''
        raise

def network():
    devices=[]
    for line in run('nmcli','-t','-e','no','-f','DEVICE,TYPE,STATE,CONNECTION','device',optional=True).splitlines():
        dev,kind,state,name=line.split(':',3)
        if kind not in ('ethernet','wifi'):continue
        ip=run('nmcli','-g','IP4.ADDRESS','device','show',dev,optional=True).split('/')[0]
        devices.append(dict(dev=dev,kind=kind,up=state.startswith('connected'),name=name,ip=ip))
    bt=run('bluetoothctl','show',optional=True) if os.path.isdir('/sys/class/bluetooth') else ''
    connected=run('bluetoothctl','devices','Connected',optional=True) if 'Powered: yes' in bt else ''
    return dict(devices=devices,wifi=run('nmcli','radio','wifi',optional=True)=='enabled',
        bluetooth='Powered:' in bt,on='Powered: yes' in bt,paired=[s.split(' ',2)[2] for s in connected.splitlines() if s.startswith('Device ') and s.count(' ')>=2])
def audio():
    result={}
    for kind in ['sink','source']:
        current=run('pactl','get-default-'+kind,optional=True)
        items=json.loads(run('pactl','-f','json','list',kind+'s',optional=True) or '[]')
        rows=[]
        for d in items:
            if d['name'].endswith('.monitor'):continue
            vol=list(d['volume'].values())
            rows.append(dict(name=d['name'],label=d.get('description') or d['name'],active=d['name']==current,muted=d['mute'],level=round(sum(x['value'] for x in vol)*100/65536/max(1,len(vol)))))
        result[kind]=rows
    return result
try:
    page,*args=sys.argv[1:]
    if args:
        op,val=args
        if op=='wifi' and val in ['on','off']:run('nmcli','radio','wifi',val)
        elif op=='bt' and val in ['on','off']:run('bluetoothctl','power',val)
        elif op in ['sink','source']:run('pactl','set-default-'+op,val)
        elif op in ['sink-volume','source-volume','sink-mute','source-mute']:
            kind,action=op.split('-')
            run('pactl','set-'+op,'@DEFAULT_'+kind.upper()+'@','toggle' if action=='mute' else str(min(100,max(0,int(val))))+'%')
    print(json.dumps(network() if page=='network' else audio()))
except Exception as e:print(json.dumps(dict(error=str(e)[:140])))
