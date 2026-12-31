from pxr import Usd,UsdGeom,UsdSkel
import numpy as np,json
def L(n):
    s=Usd.Stage.Open(f'out/{n}.usdz' if n!='Cocoa' else '/home/claude/HERON-Project/shared/HeronAvatar/Sources/HeronAvatar/Companions/Cocoa.usdz')
    m=next(UsdGeom.Mesh(p) for p in s.Traverse() if p.IsA(UsdGeom.Mesh)); b=UsdSkel.BindingAPI(m.GetPrim())
    P=np.array(m.GetPointsAttr().Get()).astype(float); P=np.stack([P[:,0],P[:,2],-P[:,1]],1)
    e=b.GetJointIndicesPrimvar().GetElementSize(); J=np.array(b.GetJointIndicesAttr().Get()).reshape(-1,e); W=np.array(b.GetJointWeightsAttr().Get()).reshape(-1,e)
    k=UsdSkel.Skeleton(next(p for p in s.Traverse() if p.IsA(UsdSkel.Skeleton))); js=[j.split('/')[-1] for j in k.GetJointsAttr().Get()]
    piv={j:[t[3][0],t[3][2],-t[3][1]] for j,t in zip(js,[np.array(x) for x in k.GetBindTransformsAttr().Get()])}
    I=np.array(m.GetFaceVertexIndicesAttr().Get()); N=np.array(m.GetFaceVertexCountsAttr().Get()); off=np.concatenate([[0],np.cumsum(N)])
    sub={g.GetPrim().GetName():np.unique(np.concatenate([I[off[F]+t] for t in range(3)])) for g in UsdGeom.Subset.GetAllGeomSubsets(m) for F in [np.array(g.GetIndicesAttr().Get())] if len(F)}
    return P,J,W,js,piv,sub
def meas(n):
    P,J,W,js,piv,sub=L(n); f=lambda *a:sum((W*(J==js.index(x))).sum(1) for x in a)
    x,y,z=P.T; limb=f('armL','armR')>.35; o={}
    if n=='Dragon': limb|=(z<-.04)&(y<.7)&(y>.1)|(abs(x)>.2)&(y>.45)&(y<.66)
    if n in('Fox','Cat'): limb|=(z<-.12)
    brass=np.zeros(len(P),bool)
    for k in sub:
        if 'Brass' in k: brass[sub[k]]=1
    eyes=f('eyeL','eyeR','lidUpperL','lidUpperR','lidLowerL','lidLowerR')>.5
    hat=f('brim')>.5
    keep=~limb&~brass&~eyes
    sec=[]
    eyeY=(piv['eyeL'][1]+piv['eyeR'][1])/2; brimY=piv['brim'][1]
    for h in [.16,.24,.33,.40,.47,.52,.56,.60,.64,.68,.72,.76,.80,.84,.88,.92,.96]:
        q=P[keep&(abs(y-h)<.010)]
        if len(q)<30 or (y[keep].min()>h): continue
        r=np.percentile(abs(q[:,0]),96); mid=q[abs(q[:,0])<max(.03,r*.25)]
        if len(mid)<8: continue
        back,front=np.percentile(mid[:,2],3),np.percentile(mid[:,2],96)
        # muzzle/nose: use a robust front beside the nose
        side=q[(abs(q[:,0])>r*.45)&(abs(q[:,0])<r*.62)&(q[:,2]>0)]
        fs=np.percentile(side[:,2],95) if len(side)>4 else front
        sec.append([h,(back+front)/2,r,front,fs])
    o['sections']=sec; o['piv']=piv
    e=P[f('eyeL')>.5]; c=np.array(piv['eyeL']); o['eyeR']=float(np.percentile(np.linalg.norm(e-c,axis=1),90))
    for s_,j in (('L','eyeL'),('R','eyeR')):
        near=P[(np.hypot(x-piv[j][0],y-piv[j][1])<.06)&~brass]; o['eyefront'+s_]=float(near[:,2].max())
    for s_ in 'LR':
        q=P[(f('leg'+s_)>.9)&(y<.012)]; o['sole'+s_]=[*q[:,0].min(keepdims=1),*q[:,0].max(keepdims=1),*q[:,2].min(keepdims=1),*q[:,2].max(keepdims=1)]
        q=P[f('leg'+s_)>.9]; pv=piv['leg'+s_]; d=[]
        for t in np.linspace(-.35,.35,29): 
            v=np.cos(t)*(q[:,1]-pv[1])-np.sin(t)*(q[:,2]-pv[2]); i=v.argmin(); d.append((round(q[i,1]-pv[1],4),round(q[i,2]-pv[2],4)))
        o['hull'+s_]=list(dict.fromkeys(d)); o['leglow'+s_]=float(q[:,1].min())
    o['back']=float(np.percentile(P[keep&(abs(y-.47)<.03)&(abs(x)<.05)][:,2],3)); o['wide']=float(abs(x).max()); o['max']=P.max(0).tolist(); o['min']=P.min(0).tolist()
    top=P[keep&~hat]; o['nohat']=float(top[:,1].max())
    return o
if __name__=='__main__':
    for n in (__import__('sys').argv[1:] or 'Cocoa Fox Owl Frog Person Dragon Cat Dog Rabbit Robot'.split()):
        o=meas(n); json.dump(o,open(f'm_{n}.json','w')); print('==',n,'eyeR %.4f'%o['eyeR'],'front %.3f %.3f'%(o['eyefrontL'],o['eyefrontR']),'back %.3f wide %.3f'%(o['back'],o['wide']),'nohat %.3f'%o['nohat'],{k:[round(a,3) for a in v] for k,v in {a:list(map(float,b)) for a,b in o['piv'].items()}.items() if k in('head','brim','jaw','eyeL','eyeR')})
        print('  sole',[round(float(a),3) for a in o['soleL']],[round(float(a),3) for a in o['soleR']],'low %.3f %.3f'%(o['leglowL'],o['leglowR']),len(o['hullL']),len(o['hullR']))
        for r in o['sections']: print('   ',' '.join('%.3f'%a for a in r))
