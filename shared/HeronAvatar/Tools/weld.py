"""Merges the corners of a sculpture that are the same in every way, so each point is stored once with its texture place.
Nothing changes to the eye; the graphics memory for a character drops to about a third.
Usage: python3 weld.py In.usdz Out.usdz"""
import os,sys,tempfile,zipfile
import numpy as np
from pxr import Sdf,Usd,UsdGeom,UsdUtils,Vt
def weld(src,dst):
    tmp=tempfile.mkdtemp(); zipfile.ZipFile(src).extractall(tmp)
    root=os.path.join(tmp,zipfile.ZipFile(src).namelist()[0]); stage=Usd.Stage.Open(root); out=[]
    for prim in stage.Traverse():
        if not prim.IsA(UsdGeom.Mesh): continue
        m=UsdGeom.Mesh(prim); I=np.array(m.GetFaceVertexIndicesAttr().Get()); n=len(m.GetPointsAttr().Get())
        pv=[p for p in UsdGeom.PrimvarsAPI(prim).GetPrimvars() if p.HasValue()]
        fv=[p for p in pv if p.GetInterpolation()=='faceVarying']; key=[I.astype(np.int64)]
        flat={p.GetName():np.array(p.ComputeFlattened()) for p in fv}
        nfv=m.GetNormalsInterpolation()=='faceVarying' and m.GetNormalsAttr().Get() is not None
        if nfv: flat['__n']=np.array(m.GetNormalsAttr().Get())
        for a in flat.values(): key.append(np.unique(a,axis=0,return_inverse=True)[1].reshape(-1))
        _,first,inv=np.unique(np.stack(key,1),axis=0,return_index=True,return_inverse=True); inv=inv.reshape(-1)
        order=np.argsort(first); rank=np.empty_like(order); rank[order]=np.arange(len(order)); first=first[order]; inv=rank[inv]; old=I[first]
        for attr in (m.GetPointsAttr(),None if nfv else m.GetNormalsAttr()):
            v=attr.Get() if attr else None
            if v is not None and len(v)==n: attr.Set(type(v).FromNumpy(np.array(v)[old]))
        for p in pv:
            if p.GetInterpolation()=='vertex':
                e=p.GetElementSize(); v=p.ComputeFlattened(); a=np.array(v); a=a.reshape(n,e,*a.shape[1:])[old]; 
                p.GetIndicesAttr().Block() if p.IsIndexed() else None
                p.Set(type(v).FromNumpy(a.reshape(-1,*a.shape[2:])))
        for p in fv:
            v=p.ComputeFlattened()
            if p.IsIndexed(): p.GetAttr().GetPrim().RemoveProperty(p.GetIndicesAttr().GetName())
            p.Set(type(v).FromNumpy(flat[p.GetName()][first])); p.SetInterpolation('vertex')
        if nfv: v=m.GetNormalsAttr().Get(); m.GetNormalsAttr().Set(type(v).FromNumpy(flat['__n'][first])); m.SetNormalsInterpolation('vertex')
        m.GetFaceVertexIndicesAttr().Set(Vt.IntArray.FromNumpy(inv.astype(np.int32))); out.append((n,len(I),len(old)))
    new=os.path.join(tmp,'w_'+os.path.basename(root)); stage.GetRootLayer().Export(new); os.replace(new,root)
    cwd=os.getcwd(); os.chdir(tmp)
    if os.path.exists(os.path.join(cwd,dst) if not os.path.isabs(dst) else dst): os.remove(os.path.join(cwd,dst) if not os.path.isabs(dst) else dst)
    w=Sdf.ZipFileWriter.CreateNew(dst if os.path.isabs(dst) else os.path.join(cwd,dst))
    for f in zipfile.ZipFile(src if os.path.isabs(src) else os.path.join(cwd,src)).namelist(): w.AddFile(f)
    w.Save(); del w; os.chdir(cwd); return out
if __name__=='__main__': print(sys.argv[1].split('/')[-1],weld(*sys.argv[1:3]),os.path.getsize(sys.argv[1])//1024,os.path.getsize(sys.argv[2])//1024)
