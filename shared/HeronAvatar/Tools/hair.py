"""Takes the person's hair off as pieces of its own, mends the head under it and makes the other hairstyles from the same yarn."""
import os,shutil,sys
from pxr import Usd,UsdGeom,UsdSkel,UsdShade,UsdUtils,Sdf,Vt
import numpy as np
from PIL import Image
from comp import tri
D='/tmp/uz/out/Person'; rng=np.random.default_rng(11)
C=np.array([-.004,.772,.034]); R=np.array([.113,.118,.104])      # the head under the hair
usd=lambda p:np.stack([p[:,0],-p[:,2],p[:,1]],1).astype(np.float32)
def smooth(p,t):
    _,w=np.unique(np.round(p,5),axis=0,return_inverse=True); w=w.ravel(); f=np.cross(p[t[:,1]]-p[t[:,0]],p[t[:,2]]-p[t[:,0]]); n=np.zeros((w.max()+1,3)); [np.add.at(n,w[t[:,k]],f) for k in range(3)]; n/=np.maximum(np.linalg.norm(n,axis=1,keepdims=True),1e-12); return n[w]
def material(a,path,pic,nor,rough):
    mt=UsdShade.Material.Define(a,path); bs=UsdShade.Shader.Define(a,path+'/Principled_BSDF'); bs.CreateIdAttr('UsdPreviewSurface'); bs.CreateInput('roughness',Sdf.ValueTypeNames.Float).Set(rough); mt.CreateSurfaceOutput().ConnectToSource(bs.ConnectableAPI(),'surface')
    rd=UsdShade.Shader.Define(a,path+'/st'); rd.CreateIdAttr('UsdPrimvarReader_float2'); rd.CreateInput('varname',Sdf.ValueTypeNames.String).Set('st'); rd.CreateOutput('result',Sdf.ValueTypeNames.Float2)
    for key,f in(('diffuseColor',pic),('normal',nor)):
        if not f: continue
        tx=UsdShade.Shader.Define(a,path+'/'+key); tx.CreateIdAttr('UsdUVTexture'); tx.CreateInput('file',Sdf.ValueTypeNames.Asset).Set('./textures/'+f); tx.CreateInput('st',Sdf.ValueTypeNames.Float2).ConnectToSource(rd.ConnectableAPI(),'result'); tx.CreateInput('sourceColorSpace',Sdf.ValueTypeNames.Token).Set('sRGB' if key[0]=='d' else 'raw')
        for k in 'ST': tx.CreateInput('wrap'+k,Sdf.ValueTypeNames.Token).Set('repeat')
        if key=='normal': tx.CreateInput('scale',Sdf.ValueTypeNames.Float4).Set((2,2,2,1)); tx.CreateInput('bias',Sdf.ValueTypeNames.Float4).Set((-1,-1,-1,0))
        tx.CreateOutput('rgb',Sdf.ValueTypeNames.Float3); bs.CreateInput(key,Sdf.ValueTypeNames.Color3f if key[0]=='d' else Sdf.ValueTypeNames.Normal3f).ConnectToSource(tx.ConnectableAPI(),'rgb')
    return mt
def piece(name,p,t,uv,pic,nor=None,corner=False,rough=.9,mat='CoatHair'):
    E='/tmp/uz/out/'+name; shutil.rmtree(E,ignore_errors=True); os.makedirs(E+'/textures')
    for n_,im in((name+'.jpg',pic),(name+'N.png',nor)):
        if im is not None: im.save(E+'/textures/'+n_,**({'quality':91,'subsampling':0} if n_.endswith('jpg') else {}))
    a=Usd.Stage.CreateNew(E+'/b.usdc'); UsdGeom.SetStageUpAxis(a,'Z'); UsdGeom.SetStageMetersPerUnit(a,1); r=UsdGeom.Xform.Define(a,'/Cast'); a.SetDefaultPrim(r.GetPrim()); m=UsdGeom.Mesh.Define(a,'/Cast/Piece')
    m.CreatePointsAttr(Vt.Vec3fArray.FromNumpy(usd(p))); m.CreateFaceVertexCountsAttr([3]*len(t)); m.CreateFaceVertexIndicesAttr(Vt.IntArray.FromNumpy(t.astype(np.int32).ravel())); m.CreateSubdivisionSchemeAttr('none'); m.CreateNormalsAttr(Vt.Vec3fArray.FromNumpy(usd(smooth(p,t)))); m.SetNormalsInterpolation('vertex'); m.CreateDoubleSidedAttr(True)
    UsdGeom.PrimvarsAPI(m).CreatePrimvar('st',Sdf.ValueTypeNames.TexCoord2fArray,'faceVarying' if corner else 'vertex').Set(Vt.Vec2fArray.FromNumpy(uv.astype(np.float32)))
    UsdShade.MaterialBindingAPI.Apply(m.GetPrim()).Bind(material(a,'/Cast/'+mat,name+'.jpg',name+'N.png' if nor else None,rough)); a.GetRootLayer().Save(); z=E+'.usdz'; os.path.exists(z) and os.remove(z); cw=os.getcwd(); os.chdir(E); UsdUtils.CreateNewUsdzPackage('b.usdc',z); os.chdir(cw); print(name,len(p),os.path.getsize(z)//1024,'KB')
s=Usd.Stage.Open(D+'/b.usdc'); m=next(UsdGeom.Mesh(p) for p in s.Traverse() if p.IsA(UsdGeom.Mesh)); raw=np.array(m.GetPointsAttr().Get()).astype(float); P=np.stack([raw[:,0],raw[:,2],-raw[:,1]],1)
T,TF=tri(m); N=np.array(m.GetFaceVertexCountsAttr().Get()); I=np.array(m.GetFaceVertexIndicesAttr().Get()); o=np.concatenate([[0],np.cumsum(N)[:-1]]); tu=np.zeros((len(T),3),int); q0=0
for k in range(3,N.max()+1): f=np.where(N>=k)[0]; tu[q0:q0+len(f)]=np.stack([o[f],o[f]+k-2,o[f]+k-1],1); q0+=len(f)
st=UsdGeom.PrimvarsAPI(m).GetPrimvar('st'); uv=np.array(st.ComputeFlattened()); uv=uv[I] if len(uv)==len(P) else uv
sub={g.GetPrim().GetName():g for g in UsdGeom.Subset.GetAllGeomSubsets(m)}; hair=np.array(sub['IrisMerinoCoat'].GetIndicesAttr().Get())
b=UsdSkel.BindingAPI(m.GetPrim()); JI=np.array(b.GetJointIndicesAttr().Get()).reshape(-1,4); JW=np.array(b.GetJointWeightsAttr().Get()).reshape(-1,4); js=[j.split('/')[-1] for j in UsdSkel.Skeleton(next(p for p in s.Traverse() if p.IsA(UsdSkel.Skeleton))).GetJointsAttr().Get()]; br=(JW*(JI==js.index('brim'))).sum(1)
hf=np.zeros(len(N),bool); hf[hair]=1; c=np.stack([np.add.reduceat(P[I][:,k],o)/N for k in range(3)],1)

rr=np.linalg.norm((c-C)/R,axis=1); out_=(rr>1.03)&(c[:,1]>.69)&((c[:,2]<.07)|(c[:,1]>.862)); own0=hf.copy()
for k_ in('IrisMerino','IrisMerinoSkin'):
    g=sub[k_]; F=np.array(g.GetIndicesAttr().Get()); mv=F[out_[F]]; hf[mv]=1; g.GetIndicesAttr().Set(Vt.IntArray.FromNumpy(np.setdiff1d(F,mv).astype(np.int32))); print(k_,'to hair',len(mv))
hair=np.where(hf)[0]; sub['IrisMerinoCoat'].GetIndicesAttr().Set(Vt.IntArray.FromNumpy(hair.astype(np.int32)))
ht=hf[TF]; tt=T[ht]; use,inv=np.unique(tt,return_inverse=True); inv=inv.reshape(-1,3); hp=P[use]; huv=uv[tu[ht]].reshape(-1,2)
mt=UsdShade.MaterialBindingAPI(sub['IrisMerinoCoat'].GetPrim()).GetDirectBinding().GetMaterial(); fl={}
for p in Usd.PrimRange(mt.GetPrim()):
    if p.IsA(UsdShade.Shader):
        i=UsdShade.Shader(p).GetInput('file')
        if i and i.Get(): fl['d' if UsdShade.Shader(p).GetInput('sourceColorSpace').Get()=='sRGB' else 'n']=os.path.basename(i.Get().path)
pic=Image.open(D+'/textures/'+fl['d']).convert('RGB'); print(fl,'hair verts',len(use),'brim',(br[use]>.5).sum())
S=lambda a,b,x:(lambda t:t*t*(3-2*t))(np.clip((x-a)/(b-a),0,1))

lin=lambda a:float(np.median(np.where(a<=.04045,a/12.92,((a+.055)/1.055)**2.4)@[.2126,.7152,.0722]))
pq=np.asarray(pic).astype(float)/255; bunl=lin(pq[((1-huv[:,1]%1)*pq.shape[0]).astype(int).clip(0,pq.shape[0]-1),(huv[:,0]%1*pq.shape[1]).astype(int).clip(0,pq.shape[1]-1)])
piece('PersonBun',hp,inv,huv,pic,corner=True,mat='CoatBun')
# yarn for the strands: a strip of the braid, tiled
W,H=128,256; y,x=np.mgrid[0:H,0:W]; tw=abs(np.sin((y/H*2+x/W*2)*np.pi)); fib=np.asarray(Image.fromarray((rng.random((H,W))*255).astype(np.uint8)).resize((W,H))).astype(float)/255
fib=(fib+np.roll(fib,1,0)+np.roll(fib,2,0)+np.roll(fib,3,0))/4; L=.50+.42*tw**.6+.5*(fib-.5); base=np.array([58,45,42]); yarn=Image.fromarray(np.clip(base*L[...,None]*1.25,0,255).astype(np.uint8))

ya=np.asarray(yarn).astype(float)/255
for _ in range(6): ya=np.clip(ya*(bunl/lin(ya))**(1/2.4),0,1)
yarn=Image.fromarray((ya*255).astype(np.uint8)); print('bun light',bunl,'yarn',lin(ya)); g=(tw**.6)*5+fib*.9; gy,gx=np.gradient(g); gx=gx; nn=np.stack([-gx,gy,np.ones_like(g)*.35],-1); nn/=np.linalg.norm(nn,axis=-1,keepdims=True); yn=Image.fromarray(((nn*.5+.5)*255).astype(np.uint8))
class Strands:
    def __init__(s): s.p=[];s.t=[];s.u=[];s.n=0
    def add(s,path,rad,nu=9,tile=.055):
        path=np.array(path,float); rad=np.array(rad,float); d=np.gradient(path,axis=0); d/=np.linalg.norm(d,axis=1,keepdims=True); a=np.cross(d[0],[0,1,.13]); a/=np.linalg.norm(a); A=[a]
        for i in range(1,len(path)): a=a-d[i]*a.dot(d[i]); a/=np.linalg.norm(a); A.append(a)
        A=np.array(A); B=np.cross(d,A); ln=np.concatenate([[0],np.cumsum(np.linalg.norm(np.diff(path,axis=0),axis=1))]); th=np.linspace(0,2*np.pi,nu+1)
        pts=path[:,None]+rad[:,None,None]*(np.cos(th)[None,:,None]*A[:,None]+np.sin(th)[None,:,None]*B[:,None]); u=np.stack(np.broadcast_arrays(np.linspace(0,1,nu+1)[None],ln[:,None]/tile+rng.random()),-1)
        m_=len(path); i,j=np.mgrid[0:m_-1,0:nu]; q=i*(nu+1)+j; t1=np.stack([q,q+nu+1,q+1],-1).reshape(-1,3); t2=np.stack([q+1,q+nu+1,q+nu+2],-1).reshape(-1,3); tt=np.concatenate([t1,t2])
        e=np.cross(pts.reshape(-1,3)[tt[0,1]]-pts.reshape(-1,3)[tt[0,0]],pts.reshape(-1,3)[tt[0,2]]-pts.reshape(-1,3)[tt[0,0]]); out=pts.reshape(-1,3)[tt[0,0]]-path[0]
        if e.dot(out)<0: tt=tt[:,::-1]
        s.p.append(pts.reshape(-1,3)); s.u.append(u.reshape(-1,2)); s.t.append(tt+s.n); s.n+=m_*(nu+1)
    def save(s,name): piece(name,np.concatenate(s.p),np.concatenate(s.t),np.concatenate(s.u),yarn,yn)
def roots(n,ok):
    i=np.arange(n)+.5; ph=np.arccos(1-2*i/n); th=np.pi*(1+5**.5)*i; d=np.stack([np.sin(ph)*np.cos(th),np.cos(ph),np.sin(ph)*np.sin(th)],1); return [v for v in d if ok(v)]

# the head as the hair sees it: the skull or the face, whichever is further out
hold=np.setdiff1d(np.unique(T[~hf[TF]]),use); hp_=P[hold]; hp_=hp_[(hp_[:,1]>.70)&(hp_[:,1]<.875)&(np.linalg.norm((hp_-C)/R,axis=1)<1.35)&(abs(hp_[:,0])<.105)]; hd=hp_-C; hr=np.linalg.norm(hd,axis=1); hn=hd/hr[:,None]
def out(v,lift=0):
    v=np.array(v,float); v/=np.linalg.norm(v); r=1/np.linalg.norm(v/R); w=hn@v>np.cos(.07)
    if v[2]>0 and w.sum()>5: r=max(r,np.percentile(hr[w],90))
    return C+v*(r+lift)
LA=np.radians([0,40,62,78,100,125,180]); LY=np.array([.848,.840,.806,.742,.712,.690,.685])     # where the hair ends, by the way it faces
line=lambda az:np.interp(abs((az+np.pi)%(2*np.pi)-np.pi),LA,LY)
way=lambda az,th:np.array([np.sin(th)*np.sin(az),np.cos(th),np.sin(th)*np.cos(az)])
def ends(az):
    for th in np.linspace(.5,2.7,90):
        if out(way(az,th))[1]<line(az): return th
    return 2.7
# brows for the bald head: the braid used to cover one of them
def brows(K):
  for sx in(-1,1):
    t=np.linspace(0,1,18); x_=.026+.052*t; y_=.807+.013*np.sin(np.pi*(.18+.62*t))-.006*t; pth=[]
    for a_,b_ in zip(x_,y_):
        near=np.argsort(abs(P[:,0]-(sx*a_-.004))+abs(P[:,1]-b_)-(P[:,2]>.09)*9)[:14]; pth.append([sx*a_-.004,b_,np.median(P[near,2])+.002])
    pth=np.array(pth)
    for _ in range(5): pth[1:-1]=(pth[:-2]+2*pth[1:-1]+pth[2:])/4
    K.add(pth,.0062*np.sin(np.pi*(.10+.84*t))**.6+.0006,nu=10,tile=.05)
def lock(K,az,t0,t1,r,lift,sweep,tile=.07,n=22,tip=.45):
    t=np.linspace(0,1,n); th1=ends(az)*t1; p=np.array([out(way(az+sweep*(k-1)*1.0,t0+(th1-t0)*k),lift) for k in t])
    for _ in range(4): p[1:-1]=(p[:-2]+2*p[1:-1]+p[2:])/4
    K.add(p,r*np.minimum(1,np.sqrt(np.clip(t*6+.06,0,1)))*np.clip((1-t)*4,0,1)**tip+.0008,nu=10,tile=tile)
def under(K,lift=.004):         # a felt cap so no skin shows between the locks
    for az in np.linspace(0,2*np.pi,30,endpoint=False): lock(K,az,.02,.97,.0175,lift,.0)
def cap(K,n=34,lift=.010,skip=None):
    for i in range(n):
        az=2*np.pi*i/n+rng.uniform(-.04,.04); s_=.55 if abs((az+np.pi)%(2*np.pi)-np.pi)<1.2 else .28
        lock(K,az,.03,rng.uniform(.95,1.10),.0165*rng.uniform(.85,1.15),lift+rng.uniform(-.002,.006),s_+rng.uniform(-.06,.06))
    for i in range(n):          # a second row that starts lower and fills the widest part
        az=2*np.pi*(i+.5)/n; front=abs((az+np.pi)%(2*np.pi)-np.pi)<1.0
        lock(K,az,rng.uniform(.3,.6),rng.uniform(.90,1.10),.0145*rng.uniform(.85,1.2),lift+rng.uniform(.004,.012),.5 if front else .25)
K=Strands(); under(K); cap(K); brows(K); K.save('PersonShort')
def above(v):
    az=np.arctan2(v[0],v[2]); return out(v)[1]>line(az)+.004
K=Strands(); under(K,-.004)
for v in roots(640,above):
    v=v/np.linalg.norm(v); q=out(v,.008+.006*max(0,v[1])); d=v; a=np.cross(d,[0,1,.01]); a/=np.linalg.norm(a); b_=np.cross(d,a); t=np.linspace(0,1,24); r=.0125*(1-.35*t)*rng.uniform(.85,1.15); f0=rng.uniform(0,6.28); ln=.040*rng.uniform(.85,1.2); fr=v[2]>.5
    ax=q[None]-d*.008+np.outer(t,d)*ln*.75+np.outer(t**1.6,[0,-1,0])*ln*(.15 if fr else .6)
    K.add(ax+(r*np.cos(f0+t*2.1*2*np.pi))[:,None]*a+(r*np.sin(f0+t*2.1*2*np.pi))[:,None]*b_,.0060*np.minimum(1,np.sqrt(np.clip((1-t)*7+.05,0,1)))*(.9+.1*t),nu=7)
brows(K); K.save('PersonCurly')
K=Strands(); under(K); cap(K,lift=.004)
for v in roots(300,lambda v:v[1]>.30 and above(v)):
    q=out(v,-.004); up=np.array([0,1,0]); go=v*.85+up*.55+np.array([.10,0,-.10])+rng.normal(0,.07,3); go/=np.linalg.norm(go); ln=(.040+.030*max(0,v[1]))*rng.uniform(.8,1.2); t=np.linspace(0,1,12)
    K.add(q+np.outer(t,go)*ln+np.outer(t**2,up)*ln*.25,.0150*(1-t)**.7+.0010,nu=9,tile=.08)
brows(K); K.save('PersonSpiky')
K=Strands(); under(K); cap(K)
for row,(n,r0) in enumerate(((32,.0),(27,.009))):
    for i in range(n):
        az=np.radians(66+228*(i+.5*row)/(n-1)); 
        if az>np.radians(294): continue
        lf=rng.uniform(-.004,.005); top=[out(way(az,th),.008+r0+lf) for th in np.linspace(.35,1.35,5)]; x_,z_=np.sin(az),np.cos(az); low=.520+.03*abs(x_)+rng.uniform(-.015,.015)
        pts=np.array(top+[np.array([C[0]+x_*(.128+r0)*w,h_,C[2]-.022+z_*(.122+r0)*w]) for h_,w in((.70,1.0),(.65,1.03),(.60,1.08),(.56,1.10),(low,1.08))]); tt=np.linspace(0,1,len(pts)); t=np.linspace(0,1,34); q=np.stack([np.interp(t,tt,pts[:,k]) for k in range(3)],1)
        for _ in range(8): q[1:-1]=(q[:-2]+2*q[1:-1]+q[2:])/4
        ph=rng.uniform(0,6.28); wv=.007*S(.35,.8,t); q+=np.outer(wv*np.sin(ph+t*13),[z_,0,-x_])+np.outer(wv*.6*np.cos(ph+t*13),[x_,0,z_])
        K.add(q,.0155*np.minimum(1,np.sqrt(np.clip(t*9+.05,0,1)))*np.clip((1-t)*5,0,1)**.55+.001,nu=10,tile=.07)
brows(K); K.save('PersonLong')
K=Strands(); brows(K); K.save('PersonBald')
# the head: everything that was hair goes, and a clean skull closes it
im=np.asarray(pic).astype(float); H,Wd,_=im.shape; sk=np.array(sub['IrisMerinoSkin'].GetIndicesAttr().Get()); fu=np.stack([np.add.reduceat(uv[:,k],o)/N for k in range(2)],1)%1
lum=im.mean(2)[((1-fu[:,1])*H).astype(int).clip(0,H-1),(fu[:,0]*Wd).astype(int).clip(0,Wd-1)]
ck=sk[(c[sk,1]>.79)&(c[sk,1]<.835)&(c[sk,2]>.10)&(abs(c[sk,0])>.02)&(abs(c[sk,0])<.07)]; ii=((1-fu[ck,1])*H).astype(int).clip(0,H-1),(fu[ck,0]*Wd).astype(int).clip(0,Wd-1); tone=np.median(im[ii],0)
ff=lambda:np.asarray(Image.fromarray((rng.random((512,512))*255).astype(np.uint8))).astype(float)/255; blur=lambda a,k:sum(np.roll(a,(i,j),(0,1)) for i in range(k) for j in range(k))/k**2
tex=np.clip(tone*(1+(blur(ff(),3)-.5)*.55+(blur(ff(),9)-.5)*1.7)[...,None],0,255); Image.fromarray(tex.astype(np.uint8)).save(D+'/textures/Scalp.png')
fn=np.zeros(len(N),'U24'); G={g:np.array(sub[g].GetIndicesAttr().Get()) for g in sub}
for g,f_ in G.items(): fn[f_]=g
plain=np.isin(fn,['IrisMerino','IrisMerinoSkin']); ax_=abs(c[:,0]); head=c[:,1]>.69
feature=(c[:,2]>.09)&(((c[:,1]>.79)&(c[:,1]<.86)&(ax_>.018)&(ax_<.098))|((c[:,1]<.76)&(ax_<.08))|((ax_<.105)&(c[:,1]>.735)&(c[:,1]<.80)))
e_=np.linalg.norm((c-C)/R,axis=1)
kill=hf|(plain&head&(((lum<lum[ck].mean()*.62)&~feature)|((e_>1.10)&(ax_>.098))|((c[:,2]<.05)&(e_>1.0))))|((fn=='Honey_flax')&head&(ax_>.09)&(e_>1.10))|((fn!='BurnishedBrass')&(c[:,1]>.862)&(c[:,1]<1.2))
print('removed',kill.sum(),{k:int((fn[kill]==k).sum()) for k in np.unique(fn[kill])})

chin=hf&(ax_<.075)&(c[:,1]<.70)&(c[:,2]>-.03)&(e_<1.05); kill&=~chin; G['IrisMerino']=np.concatenate([G['IrisMerino'],np.where(chin)[0]])
from scipy.sparse import coo_matrix; from scipy.sparse.csgraph import connected_components
lv=~kill[TF]; _,wl=np.unique(np.round(P,5),axis=0,return_inverse=True); wl=wl.ravel(); tw_=wl[T[lv]]; nn_=wl.max()+1; _,lab=connected_components(coo_matrix((np.ones(len(tw_)*2),(np.r_[tw_[:,0],tw_[:,1]],np.r_[tw_[:,1],tw_[:,2]])),shape=(nn_,nn_)),directed=False)
fl_=lab[wl[I[o]]]; cnt=np.bincount(fl_[~kill],minlength=lab.max()+1); loose=~kill&(cnt[fl_]<400)&head&np.isin(fn,['IrisMerino','IrisMerinoSkin','Honey_flax'])&(ax_>.022)&((c[:,1]>.805)|(ax_>.095)); kill|=loose; print('loose',loose.sum(),'chin',chin.sum())
keepf=np.where(~kill)[0]; kc=~kill[np.repeat(np.arange(len(N)),N)]; I2=I[kc]; uq,I3=np.unique(I2,return_inverse=True)
nl,na_=36,56; th=np.linspace(0,np.pi,nl+1); ph_=np.linspace(0,2*np.pi,na_+1); u3=np.stack([np.outer(np.sin(th),np.cos(ph_)),np.outer(np.cos(th),np.ones(na_+1)),np.outer(np.sin(th),np.sin(ph_))],-1).reshape(-1,3); sp_=C+u3*R; sn=u3/R; sn/=np.linalg.norm(sn,axis=1,keepdims=True)
i,j=np.mgrid[0:nl,0:na_]; k_=(i*(na_+1)+j).ravel(); w1=na_+1; st_=np.concatenate([np.stack([k_,k_+1,k_+w1],1),np.stack([k_+1,k_+w1+1,k_+w1],1)]); ar_=np.linalg.norm(np.cross(sp_[st_[:,1]]-sp_[st_[:,0]],sp_[st_[:,2]]-sp_[st_[:,0]]),axis=1); st_=st_[ar_>1e-9]
fc_=np.cross(sp_[st_[:,1]]-sp_[st_[:,0]],sp_[st_[:,2]]-sp_[st_[:,0]]); 
if (fc_*(sp_[st_].mean(1)-C)).sum()<0: st_=st_[:,::-1]
dm=abs(sp_[st_].mean(1)-C).argmax(1).repeat(3); z4=sp_[st_].reshape(-1,3)*4.0; suv=np.where((dm==0)[:,None],z4[:,[2,1]],np.where((dm==1)[:,None],z4[:,[0,2]],z4[:,[0,1]]))
api=UsdGeom.PrimvarsAPI(m); print('primvars',[(p.GetPrimvarName(),str(p.GetInterpolation())) for p in api.GetPrimvars()],m.GetNormalsInterpolation())
na=m.GetNormalsAttr(); v=np.array(na.Get()).astype(np.float32); per=len(v)!=len(P)
base_n=len(uq); 
m.GetPointsAttr().Set(Vt.Vec3fArray.FromNumpy(np.concatenate([raw[uq].astype(np.float32),usd(sp_)])))
na.Set(Vt.Vec3fArray.FromNumpy(np.concatenate([v[kc],usd(sn)[st_.ravel()]]) if per else np.concatenate([v[uq],usd(sn)])))
m.GetFaceVertexCountsAttr().Set(Vt.IntArray.FromNumpy(np.concatenate([N[keepf],np.full(len(st_),3)]).astype(np.int32))); m.GetFaceVertexIndicesAttr().Set(Vt.IntArray.FromNumpy(np.concatenate([I3,st_.ravel()+base_n]).astype(np.int32)))
bj=js.index('brim') if 'brim' in js else js.index('head'); hj=js.index('head'); face_j=[(js[a_],int(((JI==a_)*JW).sum(1)[P[:,1]>.8].sum())) for a_ in range(len(js))]; print('joints up there',[x for x in face_j if x[1]>50])
nj=np.zeros((len(sp_),4),np.int32); nj[:,0]=hj; nw=np.zeros((len(sp_),4),np.float32); nw[:,0]=1
b.GetJointIndicesAttr().Set(Vt.IntArray.FromNumpy(np.concatenate([JI[uq],nj]).astype(np.int32).ravel())); b.GetJointWeightsAttr().Set(Vt.FloatArray.FromNumpy(np.concatenate([JW[uq],nw]).astype(np.float32).ravel()))
if st.IsIndexed(): st.BlockIndices()
st.Set(Vt.Vec2fArray.FromNumpy(np.concatenate([uv[kc],suv]).astype(np.float32))); st.SetInterpolation('faceVarying')
rem=-np.ones(len(N),int); rem[keepf]=np.arange(len(keepf))
for g,f_ in G.items():
    x_=rem[f_]; x_=x_[x_>=0]
    if g=='IrisMerinoCoat': x_=np.arange(len(st_))+len(keepf)
    sub[g].GetIndicesAttr().Set(Vt.IntArray.FromNumpy(x_.astype(np.int32)))
root=mt.GetPath().GetParentPath(); nm=material(s,str(root.AppendChild('ScalpSkin')),'Scalp.png',None,.86); gp=sub['IrisMerinoCoat'].GetPrim(); UsdShade.MaterialBindingAPI.Apply(gp).Bind(nm); s.RemovePrim(mt.GetPath())
s.GetRootLayer().Export(D+'/c.usdc'); os.replace(D+'/c.usdc',D+'/b.usdc'); cw=os.getcwd(); os.chdir(D); z=D+'.usdz'; os.path.exists(z) and os.remove(z); UsdUtils.CreateNewUsdzPackage('b.usdc',z); os.chdir(cw)

for n_ in('Bun','Short','Curly','Spiky','Long','Bald'): shutil.copy(f'/tmp/uz/out/Person{n_}.usdz','/home/claude/HERON-Project/shared/HeronAvatar/Sources/HeronAvatar/Companions/')
