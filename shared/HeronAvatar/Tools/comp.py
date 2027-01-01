import meas,numpy as np,sys
from scipy.sparse import coo_matrix
from scipy.sparse.csgraph import connected_components as cc
from pxr import Usd,UsdGeom
def tri(m):
    I=np.array(m.GetFaceVertexIndicesAttr().Get()); N=np.array(m.GetFaceVertexCountsAttr().Get()); o=np.concatenate([[0],np.cumsum(N)[:-1]]); T=[];F=[]
    for k in range(3,N.max()+1):
        f=np.where(N>=k)[0]; T.append(np.stack([I[o[f]],I[o[f]+k-2],I[o[f]+k-1]],1)); F.append(f)
    return np.concatenate(T),np.concatenate(F)
def comps(P,I,q=5):
    _,w=np.unique(np.round(P,q),axis=0,return_inverse=True); w=w.ravel(); I=w[I]
    a=np.concatenate([I[:,0],I[:,1]]);b=np.concatenate([I[:,1],I[:,2]]); k,l=cc(coo_matrix((np.ones(len(a)),(a,b)),shape=(w.max()+1,)*2),directed=False); return l[w]
if __name__=='__main__':
  for n in sys.argv[1:]:
    P,J,W,js,piv,sub=meas.L(n); s=Usd.Stage.Open(f'out/{n}.usdz'); m=next(UsdGeom.Mesh(p) for p in s.Traverse() if p.IsA(UsdGeom.Mesh))
    I=tri(m)[0]; l=comps(P,I); cnt=np.bincount(l); print(n,len(cnt))
    for i in cnt.argsort()[::-1]:
        q=P[l==i]; lo,hi=q.min(0),q.max(0)
        if lo[1]>.3 and hi[1]<.75 and cnt[i]>100 and abs((lo+hi)[0])<.14: print('  ',cnt[i],np.round(lo,2),np.round(hi,2))
