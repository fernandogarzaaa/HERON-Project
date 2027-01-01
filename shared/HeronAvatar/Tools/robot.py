"""Builds the robot: the bear's knitted jumper and eyes, with a felt shell, a screen, an aerial and jointed arms and legs."""
import os,shutil
from pxr import Usd,UsdGeom,UsdSkel,UsdShade,UsdUtils,Sdf,Gf,Vt
import numpy as np
from PIL import Image,ImageFilter
from morph import paint,hexl,lin,gam
src='/home/claude/HERON-Project/shared/HeronAvatar/Sources/HeronAvatar/Companions/Cocoa.usdz'; out='/tmp/uz/out/Robot'
shutil.rmtree(out,ignore_errors=True); os.makedirs(out); os.system(f'cd {out} && unzip -qo {src}')
s=Usd.Stage.Open(out+'/Cocoa.usdc'); m=next(UsdGeom.Mesh(p) for p in s.Traverse() if p.IsA(UsdGeom.Mesh)); b=UsdSkel.BindingAPI(m.GetPrim())
P=np.array(m.GetPointsAttr().Get()).astype(float); I=np.array(m.GetFaceVertexIndicesAttr().Get()); C=np.array(m.GetFaceVertexCountsAttr().Get()); off=np.concatenate([[0],np.cumsum(C)])
N=np.array(m.GetNormalsAttr().Get()).astype(float); pv=UsdGeom.PrimvarsAPI(m).GetPrimvar('st'); uv=np.array(pv.ComputeFlattened()).astype(float)
N=N if len(N)==len(I) else N[I]; uv=uv if len(uv)==len(I) else uv[I]
k=UsdSkel.Skeleton(next(p for p in s.Traverse() if p.IsA(UsdSkel.Skeleton))); js=[j.split('/')[-1] for j in k.GetJointsAttr().Get()]; at=js.index
J=np.array(b.GetJointIndicesAttr().Get()).reshape(-1,4); W=np.array(b.GetJointWeightsAttr().Get()).reshape(-1,4)
eye=sum((W*(J==at(n))).sum(1) for n in js if n.startswith(('eye','lid')))>.5
P=np.stack([P[:,0],P[:,2],-P[:,1]],1); N=np.stack([N[:,0],N[:,2],-N[:,1]],1)
faces=[];mats=[];VP=[];VJ=[];VW=[];FI=[];FN=[];FU=[];nv=0
def grid(fn,nu,nv_,mat,joint,blend=None,tile=3.0,closed=True):
    "A surface from (u,v) to a point"
    global nv
    u=np.linspace(0,1,nu+1);v=np.linspace(0,1,nv_+1);U,V=np.meshgrid(u,v,indexing='ij'); pt=fn(U.ravel(),V.ravel()); e=1e-4
    du=fn(np.clip(U.ravel()+e,0,1),V.ravel())-fn(np.clip(U.ravel()-e,0,1),V.ravel()); dv=fn(U.ravel(),np.clip(V.ravel()+e,0,1))-fn(U.ravel(),np.clip(V.ravel()-e,0,1)); n=np.cross(du,dv); L=np.linalg.norm(n,axis=1); c=pt.mean(0)
    n=np.where(L[:,None]>1e-12,n/np.maximum(L[:,None],1e-12),(pt-c)/np.maximum(np.linalg.norm(pt-c,axis=1,keepdims=True),1e-9))
    out_=np.sign((n*(pt-c)).sum(1).mean()); n*=out_
    a=abs(n); ax=a.argmax(1); t=np.where((ax==0)[:,None],pt[:,[2,1]],np.where((ax==1)[:,None],pt[:,[0,2]],pt[:,[0,1]]))*tile
    VP.append(pt); j=np.zeros((len(pt),4),int); w=np.zeros((len(pt),4)); j[:,0]=at(joint); w[:,0]=1
    if blend is not None: q=blend(pt); j[:,1]=0; w[:,0]=1-q; w[:,1]=q
    VJ.append(j);VW.append(w); I0=nv+np.arange((nu+1)*(nv_+1)).reshape(nu+1,nv_+1)
    for i in range(nu):
        for l in range(nv_):
            z=[I0[i,l],I0[i+1,l],I0[i+1,l+1],I0[i,l+1]]; z=z if out_>0 else z[::-1]; y=np.array(z)-nv; tt=t[y].copy()
            if len({*ax[y].tolist()})>1:   # one way of laying the felt for each face
                aa=ax[y[0]]; q=pt[y]; tt=(q[:,[2,1]] if aa==0 else q[:,[0,2]] if aa==1 else q[:,[0,1]])*tile
            FI.append(np.array(z));FN.append(n[y]);FU.append(tt);mats.append(mat)
    nv+=len(pt)
def box(c,h,p,mat,joint,nu=40,nv_=24,q=None,**kw):
    c=np.array(c);h=np.array(h); q=q or p
    def f(u,v):
        a=2*np.pi*u; e=np.pi*(v-.5); sp=lambda x,k:np.sign(x)*abs(x)**(2/k)
        return c+h*np.stack([sp(np.cos(e),q)*sp(np.sin(a),p),sp(np.sin(e),q),sp(np.cos(e),q)*sp(np.cos(a),p)],1)
    grid(f,nu,nv_,mat,joint,**kw)
def tube(path,mat,joint,nu=14,nv_=20,ribs=0,caps=True,**kw):
    path=np.array(path,float)
    def f(u,v):
        t=v*(len(path)-1); i=np.clip(t.astype(int),0,len(path)-2); w=(t-i)[:,None]; q=path[i]*(1-w)+path[i+1]*w
        d=path[i+1,:3]-path[i,:3]; d/=np.linalg.norm(d,axis=1,keepdims=True); a=np.cross(d,[0,0,1.]); a/=np.maximum(np.linalg.norm(a,axis=1,keepdims=True),1e-9); bb=np.cross(d,a); r=q[:,3]*(1+.10*np.sin(v*2*np.pi*ribs)*(ribs>0))*(np.sqrt(np.clip(np.minimum(v,1-v)*nv_*.55,0,1))+1e-3 if caps else 1)
        return q[:,:3]+r[:,None]*(a*np.cos(2*np.pi*u)[:,None]+bb*np.sin(2*np.pi*u)[:,None])
    grid(f,nu,nv_,mat,joint,**kw)
def stitches(path,n,joint):
    "Small rivets along a seam"
    path=np.array(path,float); d=np.linalg.norm(np.diff(path,axis=0),axis=1); cu=np.concatenate([[0],np.cumsum(d)])/d.sum()
    for i in range(n): box([np.interp((i+.5)/n,cu,path[:,j]) for j in range(3)],[.0052,.0052,.0052],2,'Thread',joint,10,8)
HC,HH=[0,.775,.030],[.255,.180,.178]; front=.222
box(HC,HH,4.6,'Shell','head',72,44,q=4.0)
box([0,.778,.2005],[.198,.122,.020],4.6,'Screen','head',60,20,q=4.6); box([0,.778,.1950],[.214,.138,.018],4.6,'Steel','head',60,20,q=4.6)
an=np.linspace(0,2*np.pi,97); sp=lambda x,p:np.sign(x)*abs(x)**(2/p)
def ring(rx,ry,x,y,r,mat,joint,z0,nu=10): tube([[x+rx*sp(np.sin(t),4.6),y+ry*sp(np.cos(t),4.6),z0,r] for t in an],mat,joint,nu=nu,nv_=96,caps=False)
ring(.2005,.1245,0,.778,.0035,'Trim','head',.2115)
for x in(-.224,.224):
    for y in(.655,.901): box([x*.985,y,.190],[.0062,.0062,.0062],2,'Rivet','head',12,8)
tube([[0,.9535,.10,.0024],[0,.956,.03,.0024],[0,.9535,-.05,.0024]],'Steel','head',nu=8,nv_=24)
PV=(-.030); EY=.790; eyes_={}
for sg,sd in((-1,'L'),(1,'R')):
    x=sg*.076; eyes_[sd]=(x,EY,.060)
    box([x,EY,.2245],[.0275,.0400,.0085],2.3,'Glow','eye'+sd,32,16); box([x-.008,EY+.016,.2325],[.0065,.0085,.0022],2,'Spark','eye'+sd,14,8)
    R_=.1815                                        # lids slide on an arc in front of the light
    def lid(u,v,x=x,sgn=1,lo=.262,hi=.640):
        q=lo+(hi-lo)*v; w=(u-.5)*2; return np.stack([x+w*.040,EY+R_*np.sin(q),.060+R_*np.cos(q)],1)
    grid(lambda u,v,x=x:lid(u,v,x),8,10,'Lid','lidUpper'+sd); grid(lambda u,v,x=x:lid(u,v,x,lo=-.262,hi=-.52),8,9,'Lid','lidLower'+sd)
box([0,.7060,.2235],[.034,.0042,.0045],2.6,'Glow','head',28,10); box([0,.7035,.2240],[.030,.0042,.0045],2.6,'Glow','jaw',28,10)
for sg in(-1,1): box([sg*.132,.722,.2205],[.017,.0085,.0025],2,'Blush','head',18,8)
tube([[0,.950,.03,.022],[0,.963,.03,.020],[0,.968,.03,.0080],[0,1.040,.03,.0068],[0,1.046,.03,.006]],'Steel','brim',nv_=36); box([0,1.062,.03],[.0285,.0285,.0285],2,'Trim','brim',28,18)
for sg in(-1,1):
    box([sg*.262,.778,.03],[.022,.066,.066],3.0,'Steel','head',36,16); box([sg*.284,.778,.03],[.017,.044,.044],2.6,'Trim','head',30,14); box([sg*.300,.778,.03],[.0045,.019,.019],2.3,'Steel','head',20,8)
tube([[0,.545,.03,.062],[0,.612,.03,.062]],'Rubber','body',nu=30,nv_=56,ribs=5)
box([0,.385,.030],[.188,.172,.148],4.0,'Shell','body',64,40,q=3.4)
box([0,.545,.030],[.098,.018,.090],3.2,'Steel','body',40,12)
box([0,.410,.1705],[.106,.070,.0125],4.4,'Steel','body',52,14,q=4.4); box([0,.410,.1755],[.097,.061,.0125],4.4,'Screen','body',52,14,q=4.4)
for i,h in enumerate((.012,.024,.018,.032,.021)): box([.006+i*.0165,.396+h*.5,.1885],[.0050,h*.5+.002,.0022],3.2,'Glow','body',12,8)
box([-.053,.432,.1880],[.0165,.0165,.0085],2.3,'Trim','body',24,12); box([-.053,.388,.1880],[.0105,.0105,.0060],2.3,'Steel','body',20,10)
for x in(-.150,.150):
    for y in(.505,.300): box([x,y,.1625 if y>.4 else .1615],[.0060,.0060,.0060],2,'Rivet','body',12,8)
box([0,.205,.030],[.128,.030,.105],3.2,'Rubber','body',44,14); 
for sg,sd in((-1,'L'),(1,'R')):
    a='arm'+sd
    box([sg*.206,.470,.040],[.046,.050,.052],2.2,'Trim',a,28,18)
    tube([[sg*.222,.462,.044,.031],[sg*.262,.405,.064,.031],[sg*.268,.345,.110,.030]],'Rubber',a,nu=22,nv_=66,ribs=7)
    tube([[sg*.267,.375,.090,.044],[sg*.2665,.330,.122,.047],[sg*.262,.292,.150,.043]],'Shell',a,nu=30,nv_=26); 
    tube([[sg*.2625,.297,.1465,.0465],[sg*.2615,.286,.1545,.0465]],'Trim',a,nu=30,nv_=10)
    box([sg*.258,.258,.174],[.036,.034,.036],2.4,'Steel',a,26,16)
    for dx,dy,dz in((.018,-.036,.016),(-.012,-.040,.026),(-.036,-.016,.026)): tube([[sg*(.258+dx*.5),.258+dy*.4,.174+dz*.5,.0145],[sg*(.258+dx),.258+dy,.174+dz,.0140],[sg*(.258+dx*.9),.258+dy*1.45,.174+dz*1.5,.0105]],'Shell',a,nu=14,nv_=14)
    l='leg'+sd
    tube([[sg*.086,.215,.026,.036],[sg*.090,.085,.026,.036]],'Rubber',l,nu=22,nv_=66,ribs=7); tube([[sg*.0885,.128,.026,.052],[sg*.090,.070,.028,.060]],'Shell',l,nu=32,nv_=20)
    box([sg*.094,.044,.050],[.076,.040,.104],3.2,'Shell',l,44,18); box([sg*.094,.0125,.050],[.080,.0125,.109],3.6,'Rubber',l,44,10); box([sg*.094,.052,.1365],[.048,.018,.0165],2.8,'Trim',l,30,10)
# write
FC=np.array([len(f) for f in FI]); fi=np.concatenate(FI); fnn=np.concatenate(FN); fu=np.concatenate(FU); p=np.concatenate(VP); z=lambda a:np.stack([a[:,0],-a[:,2],a[:,1]],1).astype(np.float32)
m.GetPointsAttr().Set(Vt.Vec3fArray.FromNumpy(z(p))); m.GetFaceVertexIndicesAttr().Set(Vt.IntArray.FromNumpy(fi.astype(np.int32))); m.GetFaceVertexCountsAttr().Set(Vt.IntArray.FromNumpy(FC.astype(np.int32)))
m.GetNormalsAttr().Set(Vt.Vec3fArray.FromNumpy(z(fnn))); m.SetNormalsInterpolation('faceVarying')
if pv.GetIndicesAttr().HasAuthoredValue(): m.GetPrim().RemoveProperty('primvars:st:indices')
pv.SetInterpolation('faceVarying'); pv.Set(Vt.Vec2fArray.FromNumpy(fu.astype(np.float32)))
b.GetJointIndicesAttr().Set(Vt.IntArray.FromNumpy(np.concatenate(VJ).astype(np.int32).ravel())); b.GetJointWeightsAttr().Set(Vt.FloatArray.FromNumpy(np.concatenate(VW).astype(np.float32).ravel()))
m.GetExtentAttr().Set([Gf.Vec3f(*z(p).min(0).tolist()),Gf.Vec3f(*z(p).max(0).tolist())])
# joints that moved
jt=[str(j) for j in k.GetJointsAttr().Get()]; bt=list(k.GetBindTransformsAttr().Get()); rt=list(k.GetRestTransformsAttr().Get())
new={'head':(0,.600,.030),'brim':(0,.950,.03),'jaw':(0,.7035,.2240),'armL':(-.206,.470,.040),'armR':(.206,.470,.040),'legL':(-.086,.215,.026),'legR':(.086,.215,.026)}
for sd in 'LR':
    for n in('eye','lidUpper','lidLower'): new[n+sd]=eyes_[sd]
wd={n:np.array([bt[at(n)].ExtractTranslation()[0],bt[at(n)].ExtractTranslation()[2],-bt[at(n)].ExtractTranslation()[1]]) for n in js}; wd.update({a:np.array(c) for a,c in new.items()})
for i,n in enumerate(js):
    par=jt[i].split('/')[-2] if '/' in jt[i] else None; x=wd[n]; g=Gf.Matrix4d(bt[i]); g.SetTranslateOnly(Gf.Vec3d(float(x[0]),-float(x[2]),float(x[1]))); bt[i]=g
    if par: d=x-wd[par]; g=Gf.Matrix4d(rt[i]); g.SetTranslateOnly(Gf.Vec3d(*map(float,d))); rt[i]=g
k.GetBindTransformsAttr().Set(bt); k.GetRestTransformsAttr().Set(rt)
# surfaces
rng=np.random.default_rng(7); n=1024; a=np.zeros((n,n))
for i in range(5):   # short fibres lying every way, wrapped at the edges so the felt repeats
    e=rng.normal(size=(n,n)); fq=np.fft.fftfreq(n)[:,None],np.fft.fftfreq(n)[None]; th=np.pi*i/5; al=fq[0]*np.sin(th)+fq[1]*np.cos(th); ac=-fq[0]*np.cos(th)+fq[1]*np.sin(th); a+=np.fft.ifft2(np.fft.fft2(e)*np.exp(-(al*46)**2-(ac*5)**2)*(1-np.exp(-(np.hypot(*fq)*60)**2))).real/.02
a=(a-a.mean())/a.std(); T=out+'/textures/'
speck=(rng.random((n,n))>.9993).astype(float)
speck=np.asarray(Image.fromarray((speck*255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(1.1))).astype(float)/255*4
a=a*.35-speck   # paint with a little grain and a few worn specks
felt=lambda h,d:Image.fromarray((np.clip(gam(np.clip(hexl(h)*(1+d*a[...,None]),0,1)),0,1)*255).round().astype(np.uint8))
felt('#8FB4CC',.10).save(T+'ShellFelt.jpg',quality=90); gy,gx=np.gradient(a*1.1); nn=np.stack([-gx,gy,np.full_like(a,4)],2); nn/=np.linalg.norm(nn,axis=2,keepdims=True); Image.fromarray(((nn*.5+.5)*255).round().astype(np.uint8)).save(T+'ShellNormal.png',optimize=True)
root='/Cast/_materials/'; mt=lambda n:UsdShade.Material(s.GetPrimAtPath(root+n))
def tex(shader_path,f): UsdShade.Shader(s.GetPrimAtPath(shader_path)).GetInput('file').Set(Sdf.AssetPath('./textures/'+f))
def copy(a_,b_):
    Sdf.CopySpec(s.GetRootLayer(),root+a_,s.GetRootLayer(),root+b_)
    for q in Usd.PrimRange(s.GetPrimAtPath(root+b_)):
        for t in q.GetAttributes():
            cs=t.GetConnections()
            if cs: t.SetConnections([c_.ReplacePrefix(Sdf.Path(root+a_),Sdf.Path(root+b_)) for c_ in cs])
copy('Outfit','Shell'); tex(root+'Shell/Image_Texture','ShellFelt.jpg'); tex(root+'Shell/Image_Texture_001','ShellNormal.png')
q=UsdShade.Shader(s.GetPrimAtPath(root+'Shell/Principled_BSDF')); q.GetInput('roughness').Set(.40); q.GetInput('clearcoat').Set(.35); q.GetInput('clearcoatRoughness').Set(.22)
def plain(n,h,rough,emit=0,clear=0):
    copy('Lash',n); q=UsdShade.Shader(s.GetPrimAtPath(root+n+'/Principled_BSDF')); q.GetInput('diffuseColor').Set(Gf.Vec3f(*hexl(h).tolist())); q.GetInput('roughness').Set(rough); q.GetInput('clearcoat').Set(clear)
    if emit: q.CreateInput('emissiveColor',Sdf.ValueTypeNames.Color3f).Set(Gf.Vec3f(*(hexl(h)*emit).tolist()))
plain('Screen','#121C24',.16,clear=.8); plain('Lid','#121C24',.16,clear=.8); plain('Steel','#A7B2BA',.30); plain('Rubber','#3B444C',.62); plain('Rivet','#C9D2D8',.28); plain('Glow','#BDF6F0',.5,.85); plain('Spark','#FFFFFF',.4,1); plain('Blush','#E58E86',.7,.10); plain('Trim','#CC7650',.38,clear=.4)
UsdShade.Shader(s.GetPrimAtPath(root+'Steel/Principled_BSDF')).GetInput('metallic').Set(.55)
eyesmat=np.array(mats); par=m.GetPath()
order=['Shell','Trim','Screen','Lid','Steel','Rubber','Rivet','Glow','Spark','Blush']
for g in list(UsdGeom.Subset.GetAllGeomSubsets(m)): s.RemovePrim(g.GetPath())
for n in order:
    f=np.nonzero(eyesmat==n)[0]; assert len(f),n
    g=UsdGeom.Subset.Define(s,par.AppendChild(n)); g.CreateElementTypeAttr('face'); g.CreateFamilyNameAttr('materialBind'); g.CreateIndicesAttr(Vt.IntArray.FromNumpy(f.astype(np.int32))); UsdShade.MaterialBindingAPI.Apply(g.GetPrim()).Bind(mt(n))
UsdShade.MaterialBindingAPI(m.GetPrim()).Bind(mt('Shell'))
for p_ in list(s.GetPrimAtPath('/Cast/_materials').GetChildren()):
    if p_.GetName() not in order: s.RemovePrim(p_.GetPath())
used={os.path.basename(UsdShade.Shader(p).GetInput('file').Get().path) for p in s.Traverse() if p.IsA(UsdShade.Shader) and UsdShade.Shader(p).GetInput('file')}
for f in os.listdir(T):
    if f not in used: os.remove(T+f)
s.GetRootLayer().Export(out+'/b.usdc'); z_=out+'.usdz'; os.path.exists(z_) and os.remove(z_); os.chdir(out); UsdUtils.CreateNewUsdzPackage('b.usdc',z_); print(os.path.getsize(z_)//1024,'KB',len(p),'points')
