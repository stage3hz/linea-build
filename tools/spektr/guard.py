"""Protect the native appearance and motion implementations in this experiment."""
from pathlib import Path
from hashlib import sha256
import sys
root=Path(__file__).resolve().parents[2]
manifest=Path(__file__).with_name('native-effects.sha256')
errors=[]
for entry in manifest.read_text().splitlines():
    digest,name=entry.split('  ',1)
    path=root/name
    if not path.is_file() or sha256(path.read_bytes()).hexdigest()!=digest:
        errors.append(name)
    else:
        print("NATIVE_EFFECT_UNCHANGED",name)
if errors:
    sys.exit('Native effect changes outside the scope of this build: '+', '.join(errors))
