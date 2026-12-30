import os, sys
import json, time, shutil
import psutil as ps

def traffic():
    # Ignore loopback and virtual tunnels to avoid counting the same traffic twice.
    ports = ps.net_io_counters(pernic=True)
    try:
        links = ps.net_if_stats()
    except (OSError,ps.Error):
        links = None
    return {k:v for k,v in ports.items() if k.startswith(('en','eth','wl','ww','usb')) and (links is None or k in links and links[k].isup)}

def sample(widgets=False):
    previous = traffic()
    start = time.monotonic()
    ps.cpu_percent()
    while True:
        ram, swap, disk = ps.virtual_memory(), ps.swap_memory(), shutil.disk_usage('/')
        current = traffic()
        now = time.monotonic()
        elapsed = max(.01, now-start)
        def rate(key):
            return sum(max(0,getattr(current[k],key)-getattr(previous[k],key)) for k in current.keys() & previous.keys())/elapsed
        if widgets:
            yield dict(cpu=ps.cpu_percent(), cores=ps.cpu_count(), ram=ram.total-ram.available,
                       total=ram.total, available=ram.available, disk=disk.used, diskTotal=disk.total,
                       free=disk.free, down=rate('bytes_recv'), up=rate('bytes_sent'), links=list(current))
            previous,start=current,now
            continue
        rows=[]
        for p in ps.process_iter():
            try:
                with p.oneshot():
                    name=p.name()
                    if name=="exe":
                        try: name=os.path.basename(p.exe()) or name
                        except (ps.Error, OSError): pass
                    rows.append([name,p.memory_info().rss,round(p.cpu_percent(),1),p.pid])
            except (ps.Error,OSError):
                continue
        yield dict(cpu=ps.cpu_percent(),cores=ps.cpu_count(),ram=ram.total-ram.available,total=ram.total,
                   available=ram.available,swap=swap.used,swapTotal=swap.total,disk=disk.used,diskTotal=disk.total,
                   down=rate('bytes_recv'),up=rate('bytes_sent'),links=list(current),count=len(rows),
                   memoryRows=sorted(rows,key=lambda x:-x[1])[:5],cpuRows=sorted(rows,key=lambda x:-x[2])[:5],
                   netRows=[[k,v.bytes_recv,v.bytes_sent] for k,v in current.items()][:5])
        previous,start=current,now

if __name__=='__main__':
    try:
        widgets = "--widgets" in sys.argv
        for i,data in enumerate(sample(widgets)):
            if i: print(json.dumps(data),flush=True)
            time.sleep(.25 if not i else (2 if widgets else 1))
    except BrokenPipeError:
        pass
