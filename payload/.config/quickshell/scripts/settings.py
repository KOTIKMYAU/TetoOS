import struct, os, subprocess, json, sys, re, runpy
from pathlib import Path
os.environ['LC_ALL']='C.UTF-8'
def run(*args, password=None):
    p=subprocess.run(args,input=password or '',text=True,capture_output=True,timeout=32)
    if p.returncode:
        raise ValueError(p.stderr.strip() or 'Команда не выполнена')
    return p.stdout.strip()

def preview(m, path):
    import base64, io
    try:
        image=m['cursor_image'](path,64)
        buf=io.BytesIO()
        image.save(buf,format="PNG")
        return "data:image/png;base64,"+base64.b64encode(buf.getvalue()).decode()
    except (ImportError, OSError, ValueError, IndexError, struct.error):
        return ""

def read(page):
    if page=='mouse':
        m=runpy.run_path(str(Path.home()/'.local/bin/mouse-panel'))
        vals=m['state'].read_text().splitlines()
        names=sorted(m['themes'])
        return dict(values=vals,themes=names,previews=[preview(m,m['themes'][name]) for name in names])
    if page=='net':
        wifi=run('nmcli','radio','wifi')=='enabled'
        devices=run('nmcli','-t','-e','no','-f','DEVICE,TYPE,STATE,CONNECTION','device').splitlines()
        rows=[]
        if wifi:
            for line in run('nmcli','-t','-e','no','-f','IN-USE,SIGNAL,SECURITY,SSID','dev','wifi','list').splitlines():
                active,power,security,name=line.split(':',3)
                if name and not any(x[0]==name for x in rows):
                    rows.append([name,power,security,active=='*'])
        return dict(wifi=wifi,devices=[x.split(':',3) for x in devices],rows=rows,
                    profiles=run('nmcli','-t','-e','no','-f','NAME','connection','show').splitlines())
    if page=='bt':
        info=run('bluetoothctl','show')
        if 'Powered:' not in info: raise ValueError('Нет адаптера Bluetooth')
        on='Powered: yes' in info
        def devices(*args):
            return {x[1]:x[2] for line in run('bluetoothctl','devices',*args).splitlines() if len(x:=line.split(' ',2))==3 and x[0]=='Device'}
        connected=devices('Connected') if on else {}
        return dict(on=on,rows=[[k,v,k in connected] for k,v in devices().items()] if on else [])
    if page=='audio':
        mic=run('wpctl','get-volume','@DEFAULT_AUDIO_SOURCE@')
        return dict(level=round(float(mic.split()[1])*100),mute='MUTED' in mic)
    if page=='screen':
        return dict(rows=[f"{x['name']}   {x['width']} × {x['height']}   ·   {round(x['refreshRate'])} Гц" for x in json.loads(run('hyprctl','-j','monitors'))])
    return {}
try:
    page,*args=sys.argv[1:]
    msg=''
    if args:
        if page=='mouse':
            m=runpy.run_path(str(Path.home()/'.local/bin/mouse-panel'))
            if len(args)==5:
                previous=m['state'].read_text().splitlines()
                args.append('true' if previous[5:6]==['true'] else 'false')
            theme,size,speed,profile,scroll,left_handed=args
            if left_handed not in ('true','false'):
                raise ValueError('Выбери основную кнопку мыши')
            if theme not in m['themes'] or profile not in ('adaptive','flat') or scroll not in ('true','false') or not (8<=int(size)<=128 and -1<=float(speed)<=1): raise ValueError('Проверь параметры мыши')
            msg=m['apply'](theme,int(size),float(speed),profile,scroll,left_handed)
        elif page=='net' and args[0]=='join':
            run('nmcli','-w','25','--ask','device','wifi','connect',args[1],password=sys.stdin.readline())
        elif page=='bt' and args[0]=='scan':
            run('bluetoothctl','--timeout','6','scan','on')
        else:
            run({'bt':'bluetoothctl','net':'nmcli','audio':'wpctl'}[page],*args)
    print(json.dumps(dict(data=read(page),msg=msg)))
except Exception as e:
    print(json.dumps(dict(error=str(e)[:250])))
