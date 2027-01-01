"""Sews a cord along both lips of the bear and the two made from it, so the ragged edge of the cloth never shows while they talk.
The chin moves less than the lip, and the dog and the rabbit get the bear's tongue colour back.
Run once on files that don't have the cord yet: python3 mouth.py Bear.usdz In.usdz Out.usdz"""
import os,sys,tempfile,zipfile
import numpy as np
from PIL import Image,ImageDraw,ImageFilter
from scipy.spatial import cKDTree
from scipy.ndimage import gaussian_filter,map_coordinates,maximum_filter,minimum_filter,grey_closing
from pxr import Sdf,Usd,UsdGeom,UsdSkel,Vt
JAW,DROP,PITCH=np.array([.02,.703,.194]),-.0325,.068   # `CompanionBinding.cocoa` when the edges were traced
OPEN=.7
# the edges of the open mouth seen from the front: x, then heights along a line from corner to corner
X=(-.0420,.0745)
STEPS,SIDES,THICK=56,10,.0021
def y_up(P): return np.c_[P[:,0],P[:,2],-P[:,1]]
def y_down(P): return np.c_[P[:,0],-P[:,2],P[:,1]]
def opened(P,w,o=OPEN):
    a=o*PITCH; R=np.array([[1,0,0],[0,np.cos(a),-np.sin(a)],[0,np.sin(a),np.cos(a)]]); return P+w[:,None]*((P-JAW)@R.T+JAW+[0,o*DROP,0]-P)
def edges():
    """Upper and lower lip in x, y, fitted to the traced edge."""
    x=np.linspace(*X,STEPS); return x,np.polyval(UPPER,x-.02),np.polyval(LOWER,x-.02)
UPPER=[1339.43,4.63998,1.45035,0.0248713,0.698627]
LOWER=[-878314,2028.15,5615.28,22.3687,3.31649,-0.00469396,0.670963]
def mesh(path):
    d=tempfile.mkdtemp(); z=zipfile.ZipFile(path); z.extractall(d); root=os.path.join(d,z.namelist()[0]); s=Usd.Stage.Open(root)
    return d,z.namelist(),root,s,next(UsdGeom.Mesh(p) for p in s.Traverse() if p.IsA(UsdGeom.Mesh))
def triangles(m):
    N=np.array(m.GetFaceVertexCountsAttr().Get()); I=np.array(m.GetFaceVertexIndicesAttr().Get()); o=np.r_[0,np.cumsum(N)[:-1]]
    return np.concatenate([np.stack([I[o[N>k]],I[o[N>k]+k-1],I[o[N>k]+k]],1) for k in range(2,N.max())])
def front(P,T,x,y):
    """The triangle and place in it that the eye meets first at x, y."""
    a,b,c=(P[T[:,k]] for k in range(3)); d=(b[:,1]-c[:,1])*(a[:,0]-c[:,0])+(c[:,0]-b[:,0])*(a[:,1]-c[:,1]); d=np.where(np.abs(d)<1e-14,np.inf,d)
    u=((b[:,1]-c[:,1])*(x-c[:,0])+(c[:,0]-b[:,0])*(y-c[:,1]))/d; v=((c[:,1]-a[:,1])*(x-c[:,0])+(a[:,0]-c[:,0])*(y-c[:,1]))/d; w=1-u-v
    z=np.where((u>=0)&(v>=0)&(w>=0)&np.isfinite(d),u*a[:,2]+v*b[:,2]+w*c[:,2],-9); k=int(z.argmax()); assert z[k]>-9; return T[k],np.array([u[k],v[k],w[k]])
def smooth(a,n=5):
    for _ in range(n): a[1:-1]=(a[:-2]+2*a[1:-1]+a[2:])/4
    return a
def cord(line):
    """A round thread along a line, thinner at its ends."""
    t=np.gradient(line,axis=0); t/=np.linalg.norm(t,axis=1)[:,None]; out=np.cross(t,[0,0,1.]); out/=np.linalg.norm(out,axis=1)[:,None]; up=np.cross(out,t)
    s=np.linspace(0,1,len(line)); r=THICK*np.clip(np.sin(np.pi*s)*3.2,.12,1)**.6; a=np.linspace(0,2*np.pi,SIDES,endpoint=False)
    n=out[:,None]*np.cos(a)[None,:,None]+up[:,None]*np.sin(a)[None,:,None]; p=line[:,None]+n*r[:,None,None]
    q=[(i*SIDES+j,i*SIDES+(j+1)%SIDES,(i+1)*SIDES+(j+1)%SIDES,(i+1)*SIDES+j) for i in range(len(line)-1) for j in range(SIDES)]
    return p.reshape(-1,3),n.reshape(-1,3),np.array(q)
def ease(a): a=np.clip(a,0,1); return a*a*(3-2*a)
def heights(P,T,c,half,n):
    """How far forward the front of the face reaches, on a square of n by n points; row 0 is the lowest."""
    S=np.c_[(P[:,0]-c[0]+half)/(2*half)*n,(P[:,1]-c[1]+half)/(2*half)*n,P[:,2]]; Z=np.full((n,n),np.nan); A=S[T]; A=A[(A[:,:,:2].max(1)>0).all(1)&(A[:,:,:2].min(1)<n).all(1)&(A[:,:,2].max(1)>.02)]
    for a in A:
        x0,y0=np.maximum(a[:,:2].min(0).astype(int),0); x1,y1=np.minimum(a[:,:2].max(0).astype(int)+1,n-1); gx,gy=np.meshgrid(np.arange(x0,x1+1)+.5,np.arange(y0,y1+1)+.5)
        d=(a[1,1]-a[2,1])*(a[0,0]-a[2,0])+(a[2,0]-a[1,0])*(a[0,1]-a[2,1])
        if abs(d)<1e-12: continue
        u=((a[1,1]-a[2,1])*(gx-a[2,0])+(a[2,0]-a[1,0])*(gy-a[2,1]))/d; v=((a[2,1]-a[0,1])*(gx-a[2,0])+(a[0,0]-a[2,0])*(gy-a[2,1]))/d; z=u*a[0,2]+v*a[1,2]+(1-u-v)*a[2,2]
        old=Z[y0:y1+1,x0:x1+1]; hit=(u>=0)&(v>=0)&(u+v<=1)&~(z<=old); old[hit]=z[hit]
    return Z
def bulging(a,ok):
    """Each row without its hollows: a thread pulled tight over it from side to side."""
    out=a.copy()
    for r,(z,o) in enumerate(zip(a,ok)):
        i=np.flatnonzero(o)
        if len(i)<3: continue
        h=[]
        for k in i:
            while len(h)>1 and (z[h[-1]]-z[h[-2]])*(k-h[-2])<=(z[k]-z[h[-2]])*(h[-1]-h[-2]): h.pop()
            h.append(k)
        out[r,i]=np.interp(i,h,z[h])
    return out
def round_chin(P,T,own,line,hole):
    """The chin was sewn crooked, with hollows. Both sides now follow the fuller one, rounded from side to side. The lips keep their place."""
    c,half,n=(sum(X)/2,.69),.13,520; mm=.001*n/(2*half); Z=heights(P,T,c,half,n); g=(np.arange(n)+.5)/n*2*half-half; gx,gy=np.meshgrid(g+c[0],g+c[1])
    lip=np.interp(gx,line[:,0],line[:,1]); side=np.abs(gx-c[0])
    def soft(a,sigma,ok): return gaussian_filter(np.where(ok,a,0),sigma*mm)/np.maximum(gaussian_filter(ok.astype(float),sigma*mm),1e-6)
    ok=np.isfinite(Z)&(gy<lip); Z=np.nan_to_num(Z,nan=-1); M,okm=Z[:,::-1],ok[:,::-1]; full=np.where(ok&okm,.8*np.maximum(Z,M)+.2*(Z+M)/2,np.where(ok,Z,M)); full=bulging(full,(ok|okm)&(side<.08))
    w=ease((lip-gy-.002)/.012)*ease((SIDE-side)/.05)*ease((gy-.612)/.022)
    # the pits beside the corners of the mouth, filled to the level around them
    seen_=np.isfinite(Z0:=np.where(Z<0,np.nan,Z)); flat=grey_closing(np.where(seen_,Z,0),int(26*mm)); pit=sum(ease((.028-np.hypot(gx-a,gy-b))/.018) for a,b in line[[0,-1],:2])
    new=soft(full,ROUND,ok|okm); new=np.where(w+pit>1e-6,(new*w+soft(flat,3.,seen_)*pit*(1-w))/np.maximum(w+pit*(1-w),1e-6),new); w=w+pit*(1-w)*.85
    at=lambda a,Q:map_coordinates(a,[(Q[:,1]-c[1]+half)/(2*half)*n-.5,(Q[:,0]-c[0]+half)/(2*half)*n-.5],order=1,mode='constant')
    # what the old chin hung over moves close behind the new one, but the inside of the mouth stays
    top=at(maximum_filter(Z,3),P); deep=top-P[:,2]; hidden=deep>.004; _,key=np.unique(P.round(6),axis=0,return_inverse=True); key=key.ravel(); inner=np.zeros(key.max()+1,bool); inner[key[hole]]=True; inner&=(hid:=np.bincount(key,~hidden)==0); K=key[T]
    for _ in range(400):
        grown=inner.copy(); grown[K[inner[K].any(1)]]=True; grown&=hid
        if (grown==inner).all(): break
        inner=grown
    inner=inner[key]; k=own*at(w,P)*(P[:,2]>.02)*~inner; sheer=(maximum_filter(Z,7)-minimum_filter(Z,7)>.008)|~seen_; sheer=np.maximum(ease(at(gaussian_filter(maximum_filter(sheer,int(3*mm)).astype(float),1.2*mm),P)*2),hidden)
    fine=np.clip(P[:,2]-at(soft(Z,1.5,seen_),P),-.002,.002)*(1-sheer); Q=P.copy(); col=np.clip(((P[:,0]-c[0]+half)/(2*half)*n).astype(int),0,n-1); row=np.clip(((P[:,1]-c[1]+half)/(2*half)*n).astype(int),0,n-1)
    for v in np.flatnonzero(hidden&(k>.02)):   # slides down to where it first came into sight
        r=row[v]
        while r>0 and Z[r,col[v]]>P[v,2]+.002: r-=1
        Q[v,1]+=k[v]*min(0,(r+.5)/n*2*half-half+c[1]-P[v,1])
    Q[:,2]+=k*(at(new,Q)+fine-np.where(hidden,.0004,0)-P[:,2])
    print('chin',int((k>0).sum()),'inner',int(inner.sum()),'moved',(Q-P)[:,2].min().round(4),(Q-P)[:,2].max().round(4)); ny,nx=np.gradient(new,2*half/n); face=np.c_[-at(nx,Q),-at(ny,Q),0*top+1]; return Q,k,np.where(hidden,k,0),face/np.linalg.norm(face,axis=1)[:,None]
SIDE=.105
EVEN=.004   # the lower lip's cloth is lifted evenly over this distance
HEM=(.003,.007)   # how far under the lower thread the strip of cloth reaches
ROUND=7.   # millimetres over which the chin is evened out
def set_(attr,a): attr.Set(type(attr.Get()).FromNumpy(a))
def main(bear,src,dst):
    _,_,_,sb,mb=mesh(bear); d,names,root,s,m=mesh(src); T=triangles(mb); jb=UsdSkel.BindingAPI(m.GetPrim()); ji,jw=jb.GetJointIndicesPrimvar(),jb.GetJointWeightsPrimvar(); e=ji.GetElementSize()
    J=np.array(ji.Get()).reshape(-1,e); W=np.array(jw.Get(),float).reshape(-1,e); joints=[str(x).split('/')[-1] for x in UsdSkel.Skeleton(next(p for p in s.Traverse() if p.IsA(UsdSkel.Skeleton))).GetJointsAttr().Get()]
    jaw,head=joints.index('jaw'),joints.index('head'); share=lambda W:(W*(J==jaw)).sum(1)
    B=y_up(np.array(mb.GetPointsAttr().Get(),float)); P=y_up(np.array(m.GetPointsAttr().Get(),float)); assert len(B)==len(P); w=share(W); V=opened(B,w); N0=y_up(np.array(m.GetNormalsAttr().Get(),float))
    x,up,lo=edges(); seam=np.array([(lambda t,k:k@P[t])(*front(V,T,a,b)) for a,b in zip(x,up)]); P0_=P; P,moved,slid,face=round_chin(P,T,np.clip(((W*((J==jaw)|(J==head))).sum(1)-.4)/.3,0,1),seam,[i for a in x[8:-8:4] for t in front(V,T,a,float(np.interp(a,x,(up+lo)/2)))[0:1] for i in t]); lines=[]; weights=[]
    # cloth that slid to another place on the chin moves with the cloth it now lies behind
    gone_=np.flatnonzero(slid>.02); there=np.flatnonzero((slid==0)&(P[:,2]>.05)&(np.abs(P[:,0]-.016)<.14)&(P[:,1]<.72)); there=there[P0_[there,2]>=P0_[there,2].min()]; near_=there[cKDTree(P[there]).query(P[gone_])[1]]; J[gone_],W[gone_]=J[near_],W[near_]; w=share(W)
    for y in(up,lo):
        hit=[front(V,T,a,b) for a,b in zip(x,y)]
        lines.append(np.array([k@P[t] for t,k in hit])); weights.append(np.array([k@w[t] for t,k in hit]))
    # the corners are shared, the thread lies on the cloth, and its jaw share runs evenly along it
    for q in(lines,weights): q[0][[0,-1]]=q[1][[0,-1]]=(q[0][[0,-1]]+q[1][[0,-1]])/2
    # closed, the lower thread lies against the upper one, so nothing shows between them
    was=lines[1][:,1].copy(); old=lines[1].copy(); u=lines[0]; lines[1][:,1]=np.maximum(old[:,1],u[:,1]-.8*THICK); lines[1][:,2]=np.maximum(old[:,2],u[:,2]+.4*THICK)
    # and the cloth below it comes along, less and less towards the chin
    pull=smooth(np.r_[[[0,0,0]],np.clip(lines[1]-old,-.02,.02),[[0,0,0]]],12)[1:-1]; at=lambda a:np.interp(P[:,0],x,a,left=0,right=0); under=at(old[:,1])-P[:,1]; near=ease(1-under/.02)*ease((under+.003)/.003)*ease((.026-np.abs(P[:,2]-at(old[:,2])))/.01)*ease(w/.05)
    # neighbours come along alike, or the lip pleats like a fan
    some=np.flatnonzero((w>.01)&(np.abs(under)<.04)); tree=cKDTree(P[some]); pairs=tree.query_ball_point(P[some],EVEN)
    for _ in range(2): near[some]=[near[some[j]].mean() for j in pairs]
    P=P+near[:,None]*np.c_[0*under,at(pull[:,1]),at(pull[:,2])]; moved=np.maximum(moved,near)
    _,key=np.unique(P0_.round(6),axis=0,return_inverse=True); key=key.ravel(); full=np.zeros((key.max()+1,3)); f=np.cross(P[T[:,1]]-P[T[:,0]],P[T[:,2]]-P[T[:,0]])
    for v in range(3): np.add.at(full,key[T[:,v]],f)
    unit=lambda a:a/np.maximum(np.linalg.norm(a,axis=1),1e-12)[:,None]; soft_=ease(moved/.3)[:,None]; N0=unit(N0*(1-soft_)+soft_*unit(full)[key]); soft_=ease(slid/.2)[:,None]; N0=unit(N0*(1-soft_)+soft_*face)
    print('lower lip moved',pull.min(0).round(4),pull.max(0).round(4))
    P0=len(P); points=[P]; more=[]; NN=[N0]; Wn=[W.copy()]; Jn=[J]; base=P0
    uv0=np.array(UsdGeom.PrimvarsAPI(m.GetPrim()).GetPrimvar('st').Get(),float); own_uv={}
    for L,k in zip(lines,weights):
        lower=lines[1]; last=L is lower; L=smooth(L.copy(),40); k=smooth(k.copy(),40); L[:,2]+=THICK*.35; p,n,q=cord(L); points.append(p); NN.append(n); more.append(q+base); base+=len(p)
        a=np.zeros((len(p),e)); b=np.full((len(p),e),head); a[:,0]=k.repeat(SIDES); a[:,1]=1-a[:,0]; b[:,0]=jaw; Jn.append(b); Wn.append(a)
        if last:   # a shelf reaches back from the thread to under the upper lip, so the tongue never shows between closed lips from above
            back_=L.copy(); back_[:,2]=np.minimum(L[:,2],np.interp(L[:,0],x,lines[0][:,2]))-.006; back_[:,1]+=.0025; p=np.concatenate([L,back_]); q=np.array([(i,i+1,STEPS+i+1,STEPS+i) for i in range(STEPS-1)])
            points.append(p); NN.append(np.tile([0,-.35,-.94],(len(p),1))); more.append(q+base); base+=len(p); hem=np.zeros((len(p),e)); hem[:,0]=np.tile(k,2); hem[:,1]=1-hem[:,0]; b=np.full((len(p),e),head); b[:,0]=jaw; Jn.append(b); Wn.append(hem)
            # the edge of the lower lip is cut like a saw, and the dark shelf showed between its teeth: a strip of the lip's own cloth hangs from the thread just behind it
            rows_=[[front(P,T,a_,b_-d_) for a_,b_ in zip(L[:,0],L[:,1])] for d_ in HEM]; hp=[np.array([k_@P[t] for t,k_ in r])-[0,0,.0015] for r in rows_]; hp=[np.c_[L[:,:2],np.minimum(L[:,2],hp[0][:,2]+.001)]]+[np.c_[L[:,0],h[:,1],smooth(h[:,2].copy(),2)] for h in hp]
            hu=[np.array([k_@uv0[t] for t,k_ in r]) for r in rows_]; hu=[hu[0]]+hu; hn=[unit(np.array([k_@N0[t] for t,k_ in r])) for r in rows_]; hn=[hn[0]]+hn; hk=[k]+[(k+smooth(np.array([k_@w[t] for t,k_ in r]),3))/2 for r in rows_]
            cut=lambda a_:np.concatenate([a_[j+d_][i+c_][None] for j in range(len(HEM)) for i in range(STEPS-1) for d_,c_ in((0,0),(1,0),(1,1),(0,1))]); hu=[hu[0][:-1].repeat(4,0)]*len(HEM); hp,hn,hk=cut(hp),cut(hn),cut(hk); q=np.arange(len(hp)).reshape(-1,4); p=hp; points.append(p); NN.append(hn); more.append(q+base); base+=len(p); own_uv[len(np.concatenate(points))-P0-len(p)]=np.concatenate(hu)   # every piece one colour of the lip's cloth: neighbours lie on different parts of the cloth picture
            a=np.zeros((len(p),e)); a[:,0]=hk; a[:,1]=1-a[:,0]; b=np.full((len(p),e),head); b[:,0]=jaw; Jn.append(b); Wn.append(a)
    # below the lip the jaw's pull fades towards the seam of the muzzle, so the chin keeps its shape
    ylip=np.interp(P[:,0],x,lines[1][:,1]); down=np.clip((ylip-P[:,1]-.008)/.045,0,1); down=down*down*(3-2*down); inside=(w>0)&(P[:,2]>.12)
    keep=np.where(inside,1-.62*down,1); A=Wn[0]; at=J==jaw; gone=(A*at).sum(1)*(1-keep); A=np.where(at,A*keep[:,None],A)
    hs=(J==head)&(A>0); first=np.where(hs.any(1),hs.argmax(1),-1); r=np.arange(P0); fix=(gone>0)&(first>=0); A[r[fix],first[fix]]+=gone[fix]; lost=(gone>0)&(first<0)
    A[lost]/=A[lost].sum(1,keepdims=True); Wn[0]=A
    # only cloth inside the open mouth: the nose lies beside the tongue in the picture
    # what the eye sees between the lips, without what it sees around them
    c=V[T].mean(1); near_=T[(np.abs(c[:,0]-.016)<.09)&(c[:,1]>.6)&(c[:,1]<.76)&(c[:,2]>.05)]; grid=np.arange(x[0]-.012,x[-1]+.012,.0008)
    def seen(ys): return {tuple(front(V,near_,g,y)[0]) for g in grid for y in ys(g)}
    hi=lambda g:np.interp(g,x,up); within=lambda g:x[0]+.006<g<x[-1]-.006
    def split(lo):
        low=lambda g:np.interp(g,x,lo)
        return seen(lambda g:np.arange(low(g)-THICK*.5,hi(g),.0008) if within(g) else []),seen(lambda g:np.r_[np.arange(low(g)-.012,low(g)-THICK*.8,.0008),np.arange(hi(g)+THICK*.8,hi(g)+.012,.0008)])
    hole,fur=split(lo)
    uvp=UsdGeom.PrimvarsAPI(m.GetPrim()).GetPrimvar('st'); uv=np.array(uvp.Get()); nose=THREAD
    # the walls of the mouth face away from the lamps, so they stay dark. The tongue keeps its shine
    cloth=np.asarray(Image.open(zipfile.ZipFile(bear).open('textures/CocoaCloth.png')).convert('RGB'),float); H,Wd=cloth.shape[:2]; at=cloth[((1-uv[:,1])*H).astype(int).clip(0,H-1),(uv[:,0]*Wd).astype(int).clip(0,Wd-1)]
    tongue=(at[:,0]>105)&(at[:,0]>1.4*at[:,1]); wall=np.zeros(P0,bool); wall[list({i for t in hole-fur for i in t})]=True; wall[list({i for t in fur for i in t})]=False; wall&=~tongue&(V[:,1]>np.interp(V[:,0],x,lo)); NN[0]=np.where(wall[:,None],[0,-.35,-.94],NN[0]); print('walls',int(wall.sum()))
    # the dog and the rabbit open a mouth of their own shape: whatever lies behind their own threads, between them, is wall too
    Po=opened(P,w); rim=[opened(l,k_) for l,k_ in zip(lines,weights)]; rim=[r[np.argsort(r[:,0])] for r in rim]; on=lambda r,c_:np.interp(Po[:,0],r[:,0],r[:,c_]); depth=on(rim[1],2)+(on(rim[0],2)-on(rim[1],2))*np.clip((Po[:,1]-on(rim[1],1))/np.maximum(on(rim[0],1)-on(rim[1],1),1e-6),0,1)-Po[:,2]
    own=(Po[:,0]>rim[0][0,0]+.001)&(Po[:,0]<rim[0][-1,0]-.001)&(Po[:,1]>on(rim[1],1)+THICK)&(Po[:,1]<on(rim[0],1))&(depth>.001)&(depth<.08)&~tongue; NN[0]=np.where(own[:,None],[0,-.35,-.94],NN[0]); print('own walls',int((own&~wall).sum()))
    back=np.zeros(P0,bool); back[list({i for t in hole-fur for i in t})]=True; back&=tongue; back[list({i for t in fur for i in t})]=False; points[0]=P-np.where(back[:,None],[0,.001,.008],0)   # and lies a little deeper, out of sight behind closed lips
    allp=np.concatenate(points); set_(m.GetPointsAttr(),y_down(allp).astype('f4')); set_(m.GetNormalsAttr(),y_down(np.concatenate(NN)).astype('f4'))
    added=np.tile(nose,(len(allp)-P0,1))
    for at_,u_ in own_uv.items(): added[at_:at_+len(u_)]=u_
    set_(uvp,np.r_[uv,added].astype('f4')); set_(ji,np.concatenate(Jn).reshape(-1).astype('i4')); set_(jw,np.concatenate(Wn).reshape(-1).astype('f4'))
    N=np.array(m.GetFaceVertexCountsAttr().Get()); I=np.array(m.GetFaceVertexIndicesAttr().Get()); q=np.concatenate(more)
    # cloth that hung under the old chin and now lies flat behind the new one shows its back, which would catch the light: turn it round
    turned=0; ends=np.cumsum(N)
    for a,b in zip(ends-N,ends):
        t=I[a:b]
        if (slid[t].max()>.05 or moved[t].max()>.02 and P[t,1].mean()<.655) and np.cross(P[t[1]]-P[t[0]],P[t[2]]-P[t[0]])@face[t].sum(0)<0: I[a:b]=t[::-1]; turned+=1
    print('turned',turned); set_(m.GetFaceVertexCountsAttr(),np.r_[N,np.full(len(q),4)].astype('i4')); set_(m.GetFaceVertexIndicesAttr(),np.r_[I,q.reshape(-1)].astype('i4'))
    face=next(g for g in UsdGeom.Subset.GetAllGeomSubsets(m) if g.GetPrim().GetName()=='Face'); g=face.GetIndicesAttr(); set_(g,np.r_[np.array(g.Get()),np.arange(len(N),len(N)+len(q))].astype('i4'))
    pic=os.path.join(d,'textures/FaceCocoaCloth.jpg')
    if os.path.exists(pic):
        z=zipfile.ZipFile(bear); own=Image.open(pic).convert('RGB'); a=np.asarray(Image.open(z.open('textures/CocoaCloth.png')).convert('RGB').resize(own.size,Image.LANCZOS),float)
        pink=(a[:,:,0]>105)&(a[:,:,0]>1.55*a[:,:,1])&(a[:,:,2]>.82*a[:,:,1])
        inner=Image.new('L',own.size); pen=ImageDraw.Draw(inner)
        hole,fur=split(lo+lines[1][:,1]-was)   # the raised thread shows a little more of the lip
        for some,ink in((hole,255),(fur,0)): [pen.polygon([(u*own.width,(1-v)*own.height) for u,v in uv[list(t)]],fill=ink) for t in some]
        near=np.asarray(inner)>0; near&=(a[:,:,0]>45)&(a[:,:,0]>1.35*a[:,:,1])
        soft=np.asarray(Image.fromarray((near*255).astype('uint8')).filter(ImageFilter.MedianFilter(5)).filter(ImageFilter.MaxFilter(7)).filter(ImageFilter.GaussianBlur(2)),float)[:,:,None]/255*(np.asarray(inner)>0)[:,:,None]
        Image.fromarray((np.asarray(own,float)*(1-soft)+a*soft).round().astype('uint8')).save(pic,quality=93); print('tongue',int(near.sum()),'pixels')
    new=os.path.join(d,'w_'+os.path.basename(root)); s.GetRootLayer().Export(new); os.replace(new,root); dst=os.path.abspath(dst); cwd=os.getcwd(); os.chdir(d)
    if os.path.exists(dst): os.remove(dst)
    zw=Sdf.ZipFileWriter.CreateNew(dst); [zw.AddFile(f) for f in names]; zw.Save(); del zw; os.chdir(cwd)
THREAD=(.170641,.880350)   # dark brown wool of the nose
if __name__=='__main__': main(*sys.argv[1:4])
