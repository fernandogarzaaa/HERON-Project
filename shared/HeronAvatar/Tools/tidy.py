"""Hands scraps of cloth that were taken for something else back to the outfit, so a new colour reaches all of it."""
import os,sys
import numpy as np
from pxr import Usd,UsdGeom,UsdShade,UsdUtils,Vt
from PIL import Image
from comp import tri
from scipy.sparse import coo_matrix
from scipy.sparse.csgraph import connected_components
DARK={'Owl':75,'Dragon':80}      # their waistcoats have dark hems
RULE=dict(Owl=(.20,.60,-3),Fox=(.28,.67,-2),Frog=(.25,.67,-3),Dragon=(.25,.72,-3),Person=(.38,.67,-5))
def main(n):
    lo,hi,cut=RULE[n]; D='/tmp/uz/out/'+n; s=Usd.Stage.Open(D+'/b.usdc'); m=next(UsdGeom.Mesh(p) for p in s.Traverse() if p.IsA(UsdGeom.Mesh)); r=np.array(m.GetPointsAttr().Get()).astype(float); P=np.stack([r[:,0],r[:,2],-r[:,1]],1); N=np.array(m.GetFaceVertexCountsAttr().Get()); I=np.array(m.GetFaceVertexIndicesAttr().Get()); o=np.concatenate([[0],np.cumsum(N)[:-1]]); y=np.add.reduceat(P[I][:,1],o)/N; uv=np.array(UsdGeom.PrimvarsAPI(m).GetPrimvar('st').ComputeFlattened()); fu=np.stack([np.add.reduceat(uv[:,k],o)/N for k in range(2)],1)%1
    G={g.GetPrim().GetName():g for g in UsdGeom.Subset.GetAllGeomSubsets(m)}
    for k,g in G.items():
        if k.endswith(('Coat','Skin','Outfit')) or k+'Outfit' not in G: continue
        F=np.array(g.GetIndicesAttr().Get()); mt=UsdShade.MaterialBindingAPI(g.GetPrim()).GetDirectBinding().GetMaterial(); f=[UsdShade.Shader(p).GetInput('file').Get().path for p in Usd.PrimRange(mt.GetPrim()) if p.IsA(UsdShade.Shader) and UsdShade.Shader(p).GetInput('file') and UsdShade.Shader(p).GetInput('sourceColorSpace').Get()=='sRGB'][0]
        im=np.asarray(Image.open(D+'/textures/'+os.path.basename(f)).convert('RGB')).astype(int); H,W,_=im.shape; col=im[((1-fu[F,1])*H).astype(int).clip(0,H-1),(fu[F,0]*W).astype(int).clip(0,W-1)]
        mv=(y[F]>lo)&(y[F]<hi)&((col[:,0]-col[:,2]<cut)|(col.mean(1)<DARK.get(n,0))); t=G[k+'Outfit']; t.GetIndicesAttr().Set(Vt.IntArray.FromNumpy(np.concatenate([np.array(t.GetIndicesAttr().Get()),F[mv]]).astype(np.int32))); g.GetIndicesAttr().Set(Vt.IntArray.FromNumpy(F[~mv].astype(np.int32))); print(n,k,'to outfit',mv.sum())
    # small islands inside the cloth
    lab=np.zeros(len(N),'U40')
    for k,g in G.items(): lab[np.array(g.GetIndicesAttr().Get(),int)]=k
    out=np.char.endswith(lab,'Outfit'); T,TF=tri(m); _,w=np.unique(np.round(P,5),axis=0,return_inverse=True); w=w.ravel(); W3=w[T]; plain=np.array([k+'Outfit' in G for k in lab])&(y>lo)&(y<hi)
    e=np.concatenate([W3[:,[0,1]],W3[:,[1,2]],W3[:,[2,0]]]); ef=np.tile(TF,3); e.sort(1); key=e[:,0]*(w.max()+1)+e[:,1]; od=key.argsort(); key,ef=key[od],ef[od]; same=np.where(key[1:]==key[:-1])[0]; a,b=ef[same],ef[same+1]; q=a!=b; a,b=a[q],b[q]
    q=plain[a]&plain[b]; _,cc=connected_components(coo_matrix((np.ones(q.sum()),(a[q],b[q])),shape=(len(N),len(N))),directed=False); size=np.bincount(cc[plain],minlength=cc.max()+1); hit=np.zeros(cc.max()+1); tot=np.zeros(cc.max()+1)
    for u,v in((a,b),(b,a)):
        z=plain[u]&~plain[v]; np.add.at(tot,cc[u[z]],1); np.add.at(hit,cc[u[z]],out[v[z]])
    fill=plain&(size[cc]<150)&(hit[cc]>.7*np.maximum(tot[cc],1)); print(n,'islands',fill.sum())
    for k,g in G.items():
        if k+'Outfit' not in G: continue
        F=np.array(g.GetIndicesAttr().Get()); mv=fill[F]; t=G[k+'Outfit']; t.GetIndicesAttr().Set(Vt.IntArray.FromNumpy(np.concatenate([np.array(t.GetIndicesAttr().Get()),F[mv]]).astype(np.int32))); g.GetIndicesAttr().Set(Vt.IntArray.FromNumpy(F[~mv].astype(np.int32)))
    s.GetRootLayer().Export(D+'/t.usdc'); os.replace(D+'/t.usdc',D+'/b.usdc'); os.chdir(D); z=D+'.usdz'; os.path.exists(z) and os.remove(z); UsdUtils.CreateNewUsdzPackage('b.usdc',z)
if __name__=='__main__':
    for n in sys.argv[1:]: main(n)
