"""Makes a sculpture smaller without a change the eye can find: python3 slim.py FILE.usdz ...
Opaque PNG pictures become JPG at high quality. Shapes keep their triangles; points, normals, seams and joint shares are rounded
to steps far below a pixel, which packs better. Run it last, once per file."""
import io,os,sys,tempfile,zipfile
import numpy as np
from PIL import Image
from pxr import Sdf,Usd,Vt

QUALITY=94
def rounded(name,v):
    if name=='points': s=65536.
    elif name=='normals': s=512.
    elif name=='primvars:st': s=32768.
    else: return None
    return (np.round(np.asarray(v,float)*s)/s).astype('f4')
def shares(v,size):
    """Joint shares in steps of 1/255 that still add up to one."""
    w=np.asarray(v,float).reshape(-1,size); w=w/np.maximum(w.sum(1,keepdims=True),1e-9); q=np.round(w*255); q[np.arange(len(q)),w.argmax(1)]+=255-q.sum(1)
    return (q/255).astype('f4').reshape(-1)
def smaller(data):
    im=Image.open(io.BytesIO(data))
    if im.mode not in('RGB','L','P') and not (im.mode=='RGBA' and np.asarray(im)[...,3].min()==255): return None
    if im.mode=='P' and 'transparency' in im.info: return None
    b=io.BytesIO(); im.convert('L' if im.mode=='L' else 'RGB').save(b,'JPEG',quality=QUALITY,subsampling=0,optimize=True); return b.getvalue() if b.tell()<.8*len(data) else None
def main(path):
    was=os.path.getsize(path); path=os.path.abspath(path)
    with tempfile.TemporaryDirectory() as d:
        z=zipfile.ZipFile(path); names=[i.filename for i in z.infolist()]; z.extractall(d); new={}
        for n in names:
            if n.lower().endswith('.png') and (b:=smaller(open(os.path.join(d,n),'rb').read())):
                j=n[:-4]+'.jpg'
                if j in names or j in new.values(): continue
                open(os.path.join(d,j),'wb').write(b); new[n]=j
        for n in [n for n in names if n.endswith(('.usdc','.usda','.usd'))]:
            f=os.path.join(d,n); layer=Sdf.Layer.FindOrOpen(f); here=os.path.dirname(n)
            def visit(p):
                s=layer.GetAttributeAtPath(p) if p.IsPropertyPath() else None
                if not s: return
                v=s.default
                if isinstance(v,Sdf.AssetPath):
                    k=os.path.normpath(os.path.join(here,v.path))
                    if k in new: s.default=Sdf.AssetPath(os.path.splitext(v.path)[0]+'.jpg')
                elif s.name=='primvars:skel:jointWeights' and v is not None and not s.GetInfo('timeSamples'): s.default=Vt.FloatArray.FromNumpy(shares(v,s.GetInfo('elementSize') or 1))
                elif v is not None and hasattr(v,'__len__') and len(v)>500 and (r:=rounded(s.name,v)) is not None and not isinstance(v,(Vt.Vec3hArray,Vt.Vec2hArray)): s.default=type(v).FromNumpy(r)
            layer.Traverse(Sdf.Path.absoluteRootPath,visit); layer.Export(f+'.new.usdc' if n.endswith('.usdc') else f+'.new.usda'); os.replace(f+('.new.usdc' if n.endswith('.usdc') else '.new.usda'),f)
        out=path+'.new.usdz'; cwd=os.getcwd(); os.chdir(d)
        try:
            w=Sdf.ZipFileWriter.CreateNew(out); [w.AddFile(new.get(n,n)) for n in names]; w.Save(); del w
        finally: os.chdir(cwd)
    if os.path.getsize(out)<.97*was: os.replace(out,path)
    else: os.remove(out)
    print(os.path.basename(path),round(was/1e6,1),'->',round(os.path.getsize(path)/1e6,1),'MB',len(new),'pictures')
if __name__=='__main__': [main(p) for p in sys.argv[1:]]
