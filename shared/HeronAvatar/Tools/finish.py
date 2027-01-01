"""Last step for a character: tidy names, measure it and write its table for the apps."""
import os,sys,json,shutil
import numpy as np
from pxr import Usd,UsdGeom,UsdShade,UsdSkel,UsdUtils,Sdf,Vt
from PIL import Image
from comp import tri
import meas
DST='/home/claude/HERON-Project/shared/HeronAvatar/Sources/HeronAvatar/Companions/'
srgb=lambda a:np.where(a<=.04045,a/12.92,((a+.055)/1.055)**2.4)
ROLE={'Shell':'Coat','Trim':'Outfit','Body':None}
def newname(n,k):
    for r in('Coat','Outfit','Skin'):
        if k.endswith(r) and k!=r: return r+k[:-len(r)]
    if n=='Robot': return {'Shell':'CoatShell','Trim':'OutfitTrim'}.get(k,k)
    if n in('Dog','Rabbit'): return {'Body':'CoatBody','CocoaNap':'CoatNap','CocoaLid':'CoatLid','Outfit':'OutfitKnit','KnitNap':'OutfitNap'}.get(k,k)
    return k
def main(n):
    D=f'/tmp/uz/out/{n}'; s=Usd.Stage.Open(D+'/b.usdc'); m=next(UsdGeom.Mesh(p) for p in s.Traverse() if p.IsA(UsdGeom.Mesh)); lay=s.GetRootLayer()
    P=np.array(m.GetPointsAttr().Get()).astype(float); T,TF=tri(m); N=np.array(m.GetFaceVertexCountsAttr().Get()); I=np.array(m.GetFaceVertexIndicesAttr().Get()); o=np.concatenate([[0],np.cumsum(N)[:-1]])
    uv=np.array(UsdGeom.PrimvarsAPI(m).GetPrimvar('st').ComputeFlattened()); uv=uv[I] if len(uv)==len(P) else uv; fu=np.stack([np.add.reduceat(uv[:,k],o)/N for k in range(2)],1)%1
    ar=np.zeros(len(N)); np.add.at(ar,TF,np.linalg.norm(np.cross(P[T[:,1]]-P[T[:,0]],P[T[:,2]]-P[T[:,0]]),axis=1)/2)
    names=[];val={}
    for g in UsdGeom.Subset.GetAllGeomSubsets(m):
        F=np.array(g.GetIndicesAttr().Get(),int); k=g.GetPrim().GetName(); mt=UsdShade.MaterialBindingAPI(g.GetPrim()).GetDirectBinding().GetMaterial()
        if not len(F): s.RemovePrim(g.GetPrim().GetPath()); s.RemovePrim(mt.GetPath()); continue
        nk=newname(n,mt.GetPrim().GetName()); names.append(nk)
        role=next((r for r in('Coat','Outfit','Skin') if nk.startswith(r)),None)
        if role:
            b=[UsdShade.Shader(p) for p in Usd.PrimRange(mt.GetPrim()) if p.GetName()=='Principled_BSDF'][0].GetInput('diffuseColor'); c=b.GetConnectedSource()
            if c: im=np.asarray(Image.open(D+'/textures/'+os.path.basename(UsdShade.Shader(c[0]).GetInput('file').Get().path)).convert('RGB'))/255.; H,W,_=im.shape; l=srgb(im[np.clip(((1-fu[F,1])*H).astype(int),0,H-1),np.clip((fu[F,0]*W).astype(int),0,W-1)])@[.2126,.7152,.0722]
            else: l=np.full(len(F),float(np.dot(b.Get(),[.2126,.7152,.0722])))
            val.setdefault(role,[]).append((l,ar[F]))
        if nk!=mt.GetPrim().GetName():
            old=mt.GetPath(); new=old.GetParentPath().AppendChild(nk); e=Sdf.BatchNamespaceEdit(); e.Add(old,new); gp=g.GetPrim().GetPath()
            conns=[(p.GetPath(),a.GetName(),a.GetConnections()) for p in Usd.PrimRange(mt.GetPrim()) for a in p.GetAttributes() if a.GetConnections()]
            assert lay.Apply(e)
            for pp,an,cs in conns: s.GetPrimAtPath(pp.ReplacePrefix(old,new)).GetAttribute(an).SetConnections([x.ReplacePrefix(old,new) for x in cs])
            UsdShade.MaterialBindingAPI.Apply(s.GetPrimAtPath(gp)).Bind(UsdShade.Material(s.GetPrimAtPath(new)))
        if nk!=k:
            gp=s.GetPrimAtPath(m.GetPath().AppendChild(k)).GetPath(); e=Sdf.BatchNamespaceEdit(); e.Add(gp,gp.GetParentPath().AppendChild(nk)); assert lay.Apply(e)
    base={}
    for r,v in val.items():
        l=np.concatenate([a for a,_ in v]); w=np.concatenate([b for _,b in v]); i=l.argsort(); base[r]=round(float(l[i][np.searchsorted(np.cumsum(w[i]),w.sum()/2)]),4)
    E=f'/tmp/uz/fin/{n}'; shutil.rmtree(E,ignore_errors=True); shutil.copytree(D+'/textures',E+'/textures'); 
    for p in s.Traverse():      # colour pictures as JPEG, a quarter of the size
        if p.IsA(UsdShade.Shader):
            i=UsdShade.Shader(p).GetInput('file'); c=UsdShade.Shader(p).GetInput('sourceColorSpace')
            if i and i.Get() and c and c.Get()=='sRGB' and i.Get().path.endswith('.png'):
                f=E+'/textures/'+os.path.basename(i.Get().path); g=f[:-4]+'.jpg'
                if os.path.exists(f): Image.open(f).convert('RGB').save(g,quality=91,subsampling=0); os.remove(f)
                i.Set(Sdf.AssetPath('./textures/'+os.path.basename(g)))
    lay.Export(E+'/'+n+'.usdc')
    z=E+'.usdz'; os.path.exists(z) and os.remove(z); os.chdir(E); UsdUtils.CreateNewUsdzPackage(n+'.usdc',z); shutil.copy(z,DST+n+'.usdz')
    json.dump(dict(names=names,base=base),open(f'/tmp/uz/n_{n}.json','w')); print(n,os.path.getsize(z)//1024,'KB',base,names)
if __name__=='__main__':
    for n in sys.argv[1:]: main(n)
