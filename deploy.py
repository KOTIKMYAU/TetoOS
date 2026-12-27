from pathlib import Path
import os, shutil, sys, tempfile
home=Path.home().resolve()
stage=Path(sys.argv[2]).resolve()
if stage.parent!=home or not stage.name.startswith('.archdesk-stage.'):
    raise SystemExit('Неверный временный каталог')
files=[]
for src in stage.rglob('*'):
    rel=src.relative_to(stage)
    if rel.parts[0] not in {'.config','.local','Pictures'}: continue
    if src.is_symlink(): raise SystemExit(f'Ссылка в дистрибутиве: {rel}')
    if not src.is_file(): continue
    dst=home/rel
    if dst.parent.resolve()!=dst.parent or dst.is_symlink() or (dst.exists() and not dst.is_file()):
        raise SystemExit(f'Конфликт пути: {dst}')
    files.append((src,dst,rel))
if sys.argv[1]=='prepare':
    for src,dst,rel in files:
        if rel.parts[0]=='Pictures' or src.suffix in {'.png','.svg'} or 'cursors' in rel.parts: continue
        data=src.read_bytes()
        if b'@@ARCH_HOME@@' in data:
            src.write_bytes(data.replace(b'@@ARCH_HOME@@',os.fsencode(home)))
    for f in (stage/'.local/state/quickshell').glob('*wallpaper-state.txt'):
        image=Path(f.read_text().strip()).relative_to(home)
        if not (stage/image).is_file(): raise SystemExit(f'Нет обоев: {image}')
    sys.exit(0)
if sys.argv[1]!='apply': raise SystemExit(2)
backup=Path(tempfile.mkdtemp(prefix='ArchDesk-backup-',dir=home))
print('Резервная копия:',backup,flush=True)
changes=[]
for src,dst,rel in files:
    old=backup/'files'/rel
    if dst.exists():
        old.parent.mkdir(parents=True,exist_ok=True)
        shutil.copy2(dst,old)
    changes.append((src,dst,old,rel))
(backup/'new-files.txt').write_text(''.join(str(rel)+'\n' for _,_,old,rel in changes if not old.exists()))
done=[]
def replace(src,dst):
    dst.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dst.parent) as tmp:
        tmpfile=Path(tmp)/'file'
        shutil.copy2(src,tmpfile)
        os.replace(tmpfile,dst)
try:
    for src,dst,old,rel in changes:
        done.append((dst,old))
        replace(src,dst)
except BaseException:
    for dst,old in reversed(done):
        if old.exists(): replace(old,dst)
        else: dst.unlink(missing_ok=True)
    raise
print('Установлено файлов:',len(done))
