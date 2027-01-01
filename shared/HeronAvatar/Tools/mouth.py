"""Sews a cord along both lips of the bear and the two made from it, so the ragged edge of the cloth never shows while they talk.
The chin moves less than the lip, and the dog and the rabbit get the bear's tongue colour back.
Run once on files that don't have the cord yet: python3 mouth.py Bear.usdz In.usdz Out.usdz"""
import os,sys,tempfile,zipfile
import numpy as np
from PIL import Image,ImageDraw,ImageFilter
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
def set_(attr,a): attr.Set(type(attr.Get()).FromNumpy(a))
def main(bear,src,dst):
    _,_,_,sb,mb=mesh(bear); d,names,root,s,m=mesh(src); T=triangles(mb); jb=UsdSkel.BindingAPI(m.GetPrim()); ji,jw=jb.GetJointIndicesPrimvar(),jb.GetJointWeightsPrimvar(); e=ji.GetElementSize()
    J=np.array(ji.Get()).reshape(-1,e); W=np.array(jw.Get(),float).reshape(-1,e); joints=[str(x).split('/')[-1] for x in UsdSkel.Skeleton(next(p for p in s.Traverse() if p.IsA(UsdSkel.Skeleton))).GetJointsAttr().Get()]
    jaw,head=joints.index('jaw'),joints.index('head'); share=lambda W:(W*(J==jaw)).sum(1)
    B=y_up(np.array(mb.GetPointsAttr().Get(),float)); P=y_up(np.array(m.GetPointsAttr().Get(),float)); assert len(B)==len(P); w=share(W); V=opened(B,w)
    x,up,lo=edges(); lines=[]; weights=[]
    for y in(up,lo):
        hit=[front(V,T,a,b) for a,b in zip(x,y)]
        lines.append(np.array([k@P[t] for t,k in hit])); weights.append(np.array([k@w[t] for t,k in hit]))
    # the corners are shared, the thread lies on the cloth, and its jaw share runs evenly along it
    for q in(lines,weights): q[0][[0,-1]]=q[1][[0,-1]]=(q[0][[0,-1]]+q[1][[0,-1]])/2
    # closed, the lower thread lies against the upper one, so nothing shows between them
    was=lines[1][:,1].copy(); lines[1][:,1]=np.maximum(lines[1][:,1],lines[0][:,1]-.8*THICK); lines[1][:,2]=np.maximum(lines[1][:,2],lines[0][:,2]+.4*THICK)
    P0=len(P); points=[P]; more=[]; NN=[y_up(np.array(m.GetNormalsAttr().Get(),float))]; Wn=[W.copy()]; Jn=[J]; base=P0
    for L,k in zip(lines,weights):
        lower=lines[1]; last=L is lower; L=smooth(L.copy(),40); k=smooth(k.copy(),40); L[:,2]+=THICK*.35; p,n,q=cord(L); points.append(p); NN.append(n); more.append(q+base); base+=len(p)
        a=np.zeros((len(p),e)); b=np.full((len(p),e),head); a[:,0]=k.repeat(SIDES); a[:,1]=1-a[:,0]; b[:,0]=jaw; Jn.append(b); Wn.append(a)
        if last:   # a shelf reaches back from the thread to under the upper lip, so the tongue never shows between closed lips from above
            back_=L.copy(); back_[:,2]=np.minimum(L[:,2],np.interp(L[:,0],x,lines[0][:,2]))-.006; back_[:,1]+=.001; p=np.concatenate([L,back_]); q=np.array([(i,i+1,STEPS+i+1,STEPS+i) for i in range(STEPS-1)])
            points.append(p); NN.append(np.tile([0,-.35,-.94],(len(p),1))); more.append(q+base); base+=len(p); hem=np.zeros((len(p),e)); hem[:,0]=np.tile(k,2); hem[:,1]=1-hem[:,0]; b=np.full((len(p),e),head); b[:,0]=jaw; Jn.append(b); Wn.append(hem)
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
    back=np.zeros(P0,bool); back[list({i for t in hole-fur for i in t})]=True; back&=tongue; back[list({i for t in fur for i in t})]=False; points[0]=P-np.where(back[:,None],[0,.001,.008],0)   # and lies a little deeper, out of sight behind closed lips
    allp=np.concatenate(points); set_(m.GetPointsAttr(),y_down(allp).astype('f4')); set_(m.GetNormalsAttr(),y_down(np.concatenate(NN)).astype('f4'))
    set_(uvp,np.r_[uv,np.tile(nose,(len(allp)-P0,1))].astype('f4')); set_(ji,np.concatenate(Jn).reshape(-1).astype('i4')); set_(jw,np.concatenate(Wn).reshape(-1).astype('f4'))
    N=np.array(m.GetFaceVertexCountsAttr().Get()); I=np.array(m.GetFaceVertexIndicesAttr().Get()); q=np.concatenate(more); set_(m.GetFaceVertexCountsAttr(),np.r_[N,np.full(len(q),4)].astype('i4')); set_(m.GetFaceVertexIndicesAttr(),np.r_[I,q.reshape(-1)].astype('i4'))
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
