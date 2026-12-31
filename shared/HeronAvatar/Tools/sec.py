from pxr import Usd,UsdGeom,UsdSkel
import numpy as np
np.set_printoptions(precision=3,suppress=True,linewidth=200)
B='/home/claude/HERON-Project/shared/'
def load(n):
    p=B+('HeronAvatar/Sources/HeronAvatar/Companions/' if n in('Cocoa','Fledge') else 'HeronVisit/Sources/HeronVisit/Assets3D/')+n+'.usdz'
    s=Usd.Stage.Open(p); m=UsdGeom.Mesh(s.GetPrimAtPath(f'/Cast/Performance/{n}/{n}'));b=UsdSkel.BindingAPI(m.GetPrim())
    P=np.array(m.GetPointsAttr().Get()); e=b.GetJointIndicesPrimvar().GetElementSize()
    J=np.array(b.GetJointIndicesAttr().Get()).reshape(-1,e); W=np.array(b.GetJointWeightsAttr().Get()).reshape(-1,e)
    js=[j.split('/')[-1] for j in UsdSkel.Skeleton(s.GetPrimAtPath('/Cast/Performance/Performance')).GetJointsAttr().Get()]
    return s,m,P,J,W,js
if __name__=='__main__':
  for n in 'Cocoa Vesper Quill Basil Iris Ember'.split():
    s,m,P,J,W,js=load(n); print('==',n)
    for k,j in enumerate(js):
        w=(W*(J==k)).sum(1); v=P[w>.5]
        print('  ',j,(w>.01).sum(), v.min(0) if len(v) else '', v.max(0) if len(v) else '')
    for z in np.arange(.02,.72,.04):
        q=P[abs(P[:,2]-z)<.012]; h=np.histogram(q[:,0],bins=np.arange(-.36,.361,.02))[0]
        print('%.2f'%z,''.join(' ' if c==0 else '.' if c<4 else 'o' if c<15 else '#' for c in h),q[:,1].min().round(2),q[:,1].max().round(2))
