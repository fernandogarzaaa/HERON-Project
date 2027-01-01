"""Makes the dog and the rabbit from the bear, and the cat from the fox: new shapes, coats and clothes on the same skeleton."""
import os,sys,shutil
from pxr import Usd,UsdGeom,UsdSkel,UsdShade,UsdUtils,Sdf,Gf,Vt
import numpy as np
from PIL import Image
S=lambda a,b,x:(lambda t:t*t*(3-2*t))(np.clip((x-a)/(b-a),0,1))
lin=lambda a:np.where(a<=.04045,a/12.92,((a+.055)/1.055)**2.4); gam=lambda a:np.where(a<=.0031308,a*12.92,1.055*np.clip(a,0,None)**(1/2.4)-.055)
hexl=lambda h:lin(np.array([int(h[i:i+2],16) for i in(1,3,5)])/255)
def paint(im,color,ref,k=1.0):
    "Keeps the light and dark of the fibres, changes their colour"
    a=lin(np.asarray(im.convert('RGB')).astype(float)/255); L=a@np.array([.2126,.7152,.0722]); r=(L/ref)**k
    return Image.fromarray((np.clip(gam(np.clip(r[...,None]*hexl(color),0,1)),0,1)*255).round().astype(np.uint8))
def ear(P,base,ang,long,wide,thick,mask,shift=(0,0,0)):
    Q=P.copy()
    for sg in(-1,1):
        m=mask(P,sg); d=P-np.array([sg*base[0],base[1],base[2]])
        ax=np.array([sg*np.sin(base[3]),np.cos(base[3])]); sd=np.array([ax[1],-ax[0]])   # along and across the ear, seen from the front
        l=d[:,0]*ax[0]+d[:,1]*ax[1]; w=d[:,0]*sd[0]+d[:,1]*sd[1]
        bx=np.array([sg*np.sin(ang),np.cos(ang)]); bd=np.array([bx[1],-bx[0]])
        l2=np.where(l>0,l*long,l); 
        n=np.stack([sg*base[0]+l2*bx[0]+w*wide*bd[0],base[1]+l2*bx[1]+w*wide*bd[1],base[2]+d[:,2]*thick],1)+np.array([sg*shift[0],shift[1],shift[2]])
        Q+=(n-P)*m[:,None]
    return Q
def dog(P):
    P=ear(P,(.185,.925,.035,.60),2.62,2.35,1.15,.80,lambda p,s:S(.150,.195,p[:,0]*s)*S(.885,.925,p[:,1]),shift=(.035,-.005,.02))
    x,h,f=P.T; c=x-.02; k=(1-S(.085,.135,abs(c)))*S(.61,.66,h)*(1-S(.765,.82,h)); g=S(.235,.275,f)*k
    P=P.copy(); P[:,2]+=g*(f-.235)*.75; P[:,1]-=g*.006
    return P
def rabbit(P):
    B=np.array([.180,.915,.035]); t0,t1=.62,.13
    x,h,f=P.T; Q=P.copy()
    for sg in(-1,1):
        d=P-B*[sg,1,1]; l=d[:,0]*sg*np.sin(t0)+d[:,1]*np.cos(t0); w=d[:,0]*sg*np.cos(t0)-d[:,1]*np.sin(t0)
        m=S(-.012,.040,l)*S(.085,.125,x*sg)*S(.86,.90,h)
        u=np.clip(l/.095,0,1); l2=np.where(l>0,l*3.5,l); w2=w*(.86+.22*np.sin(np.pi*np.clip(u*1.05,0,1))); a=t1-.25*u*u*.6
        n=np.stack([sg*(.108+l2*np.sin(a)+w2*np.cos(a)),.918+l2*np.cos(a)-w2*np.sin(a),.030+d[:,2]*.85-.05*u*u],1)
        Q+=(n-P)*m[:,None]
    P=Q; x,h,f=P.T; c=x-.02; k=(1-S(.09,.15,abs(c)))*S(.61,.66,h)*(1-S(.765,.82,h)); g=S(.235,.275,f)*k
    P=P.copy(); P[:,2]-=g*(f-.235)*.45
    return P
def cat(P):
    x,h,f=P.T; P=P.copy()
    g=S(.045,.075,f)*S(.690,.715,h)*(1-S(.80,.84,h))*(1-S(.05,.10,abs(x))); P[:,2]-=g*(f-.045)*.62
    k=S(.12,.16,abs(x))*S(.68,.71,h)*(1-S(.84,.88,h)); P[:,0]-=np.sign(x)*k*(abs(x)-.12)*.35          # no cheek ruffs
    e=S(.895,.915,h); P[:,1]-=e*(h-.895)*.30; P[:,0]-=np.tanh(x/.05)*e*.012                                 # shorter ears
    t=S(.12,.16,-f)                                                                                     # a slim tail, held high
    cy=np.interp(-f,[.12,.20,.28,.34],[.335,.36,.42,.47]); P[:,0]*=1-t*.42; P[:,1]=P[:,1]+t*((cy-P[:,1])*.42); P[:,1]+=S(.16,.34,-f)*.13
    return P
def whiskers(m):
    b=UsdSkel.BindingAPI(m.GetPrim()); P=np.array(m.GetPointsAttr().Get()); V=[];F=[];N=[]; base=len(P); near=np.stack([P[:,0],P[:,2],-P[:,1]],1)
    for sg in(-1,1):
        for k in range(3):
            x0,h0=.036,.741-.012*k; q=near[(abs(near[:,0]-sg*x0)<.012)&(abs(near[:,1]-h0)<.012)]; f0=q[:,2].max()-.002
            ring=[]
            for i in range(9):
                t=i/8; c=np.array([sg*(x0+.135*t),h0+(.022-.020*k)*t-.030*t*t,f0-.050*t*t]); r=.0017*(1-t)+.0003
                for a in range(5): e=2*np.pi*a/5; nn=np.array([0,np.sin(e),np.cos(e)]); V.append(c+r*nn); N.append(nn)
            o=base+len(V)-45
            for i in range(8):
                for a in range(5): z=[o+i*5+a,o+i*5+(a+1)%5,o+(i+1)*5+(a+1)%5,o+(i+1)*5+a]; F.append(z if sg<0 else z[::-1])
    V=np.array(V);N=np.array(N); z=lambda a:np.stack([a[:,0],-a[:,2],a[:,1]],1).astype(np.float32); F=np.array(F)
    I=np.array(m.GetFaceVertexIndicesAttr().Get()); C=np.array(m.GetFaceVertexCountsAttr().Get()); old=np.array(m.GetNormalsAttr().Get())
    m.GetPointsAttr().Set(Vt.Vec3fArray.FromNumpy(np.concatenate([P,z(V)]).astype(np.float32)))
    if len(old)==len(I): m.GetNormalsAttr().Set(Vt.Vec3fArray.FromNumpy(np.concatenate([old,z(N)[F.ravel()-base]]).astype(np.float32)))
    else: m.GetNormalsAttr().Set(Vt.Vec3fArray.FromNumpy(np.concatenate([old,z(N)]).astype(np.float32)))
    m.GetFaceVertexIndicesAttr().Set(Vt.IntArray.FromNumpy(np.concatenate([I,F.ravel()]).astype(np.int32))); m.GetFaceVertexCountsAttr().Set(Vt.IntArray.FromNumpy(np.concatenate([C,np.full(len(F),4)]).astype(np.int32)))
    j=np.zeros((len(V),4),np.int32); j[:,0]=1; w=np.zeros((len(V),4),np.float32); w[:,0]=1
    a=b.GetJointIndicesAttr(); a.Set(Vt.IntArray.FromNumpy(np.concatenate([np.array(a.Get()),j.ravel()]).astype(np.int32))); a=b.GetJointWeightsAttr(); a.Set(Vt.FloatArray.FromNumpy(np.concatenate([np.array(a.Get()),w.ravel()]).astype(np.float32)))
    pv=UsdGeom.PrimvarsAPI(m).GetPrimvar('st'); ix=pv.GetIndicesAttr().Get()
    if ix is not None and len(ix): pv.SetIndices(Vt.IntArray.FromNumpy(np.concatenate([np.array(ix),np.zeros(F.size)]).astype(np.int32)))
    else: u=np.array(pv.Get()); pv.Set(Vt.Vec2fArray.FromNumpy(np.concatenate([u,np.zeros((F.size if len(u)==len(I) else len(V),2))]).astype(np.float32)))
    for g in UsdGeom.Subset.GetAllGeomSubsets(m):
        if g.GetPrim().GetName()=='Lash': g.GetIndicesAttr().Set(Vt.IntArray.FromNumpy(np.concatenate([np.array(g.GetIndicesAttr().Get()),np.arange(len(C),len(C)+len(F))]).astype(np.int32)))
    print([ (a.GetName(),len(a.Get())) for a in m.GetPrim().GetAttributes() if a.GetName().startswith('primvars:display') and a.Get() is not None])
R={
 'Dog':('/home/claude/HERON-Project/shared/HeronAvatar/Sources/HeronAvatar/Companions/Cocoa.usdz','Cocoa',dog,
   dict(fur=('#C98F4E',.115,.85),knit=('#5C86A8',.62,1.0),face=('#F1DFC2',.62,1.0),lid=('#A06A36',.10,.8))),
 'Rabbit':('/home/claude/HERON-Project/shared/HeronAvatar/Sources/HeronAvatar/Companions/Cocoa.usdz','Cocoa',rabbit,
   dict(fur=('#D9CFC4',.115,.55),knit=('#5F8F73',.62,1.0),face=('#F6EEE4',.62,1.0),lid=('#C9BBAE',.10,.6))),
 'Cat':('/tmp/uz/out/Fox.usdz','Vesper',cat,None),
}
def main(n):
    src,mesh,fn,col=R[n]; out=f'/tmp/uz/out/{n}'; shutil.rmtree(out,ignore_errors=True); os.makedirs(out); os.system(f'cd {out} && unzip -qo {src}')
    root=[f for f in os.listdir(out) if f.endswith('usdc')][0]; s=Usd.Stage.Open(f'{out}/{root}')
    m=next(UsdGeom.Mesh(p) for p in s.Traverse() if p.IsA(UsdGeom.Mesh)); raw=np.array(m.GetPointsAttr().Get()).astype(float)
    P=np.stack([raw[:,0],raw[:,2],-raw[:,1]],1); Q=fn(P); h=1e-4
    J=np.stack([(fn(P+np.eye(3)[i]*h)-fn(P-np.eye(3)[i]*h))/(2*h) for i in range(3)],2)      # d out / d in
    na=m.GetNormalsAttr(); N=np.array(na.Get()).astype(float); idx=np.array(m.GetFaceVertexIndicesAttr().Get()); pv=idx if len(N)==len(idx) else np.arange(len(N))
    Nh=np.stack([N[:,0],N[:,2],-N[:,1]],1); moved=(abs(J-np.eye(3)).max((1,2))>1e-6)[pv]
    A=J[pv][moved]; cof=np.stack([np.cross(A[:,:,1],A[:,:,2]),np.cross(A[:,:,2],A[:,:,0]),np.cross(A[:,:,0],A[:,:,1])],2)
    G=np.einsum('nij,nj->ni',cof,Nh[moved]); G/=np.maximum(np.linalg.norm(G,axis=1,keepdims=True),1e-9); bad=np.linalg.det(A)<.05; G[bad]=Nh[moved][bad]; Nh[moved]=G
    na.Set(Vt.Vec3fArray.FromNumpy(np.stack([Nh[:,0],-Nh[:,2],Nh[:,1]],1).astype(np.float32)))
    m.GetPointsAttr().Set(Vt.Vec3fArray.FromNumpy(np.stack([Q[:,0],-Q[:,2],Q[:,1]],1).astype(np.float32)))
    if n=='Cat': whiskers(m)
    lo,hi=m.GetPointsAttr().Get(),None; a=np.array(lo); m.GetExtentAttr().Set([Gf.Vec3f(*a.min(0).tolist()),Gf.Vec3f(*a.max(0).tolist())])
    def recolour(match,name,f):
        for p in s.Traverse():
            if p.IsA(UsdShade.Shader) and p.GetPath().GetParentPath().name in match:
                i=UsdShade.Shader(p).GetInput('file')
                if i and i.Get() and UsdShade.Shader(p).GetInput('sourceColorSpace').Get()=='sRGB':
                    b=os.path.basename(i.Get().path); new=f'{name}{b[:-4]}.jpg'; dst=f'{out}/textures/{new}'
                    if not os.path.exists(dst): f(Image.open(f'{out}/textures/{b}')).save(dst,quality=91,subsampling=0)
                    i.Set(Sdf.AssetPath('./textures/'+new))
    if col:
        big=lambda c:(lambda im:paint(im.resize((1536,1536),Image.LANCZOS),*c))
        recolour(('Body','CocoaNap'),'Coat',big(col['fur'])); recolour(('Outfit','KnitNap'),'Knit',big(col['knit'])); recolour(('Face','FaceNap'),'Face',big(col['face'])); recolour(('CocoaLid',),'Lid',lambda im:paint(im.resize((512,512),Image.LANCZOS),*col['lid']))
    else:
        def cloth(im):
            a=np.asarray(im.convert('RGB')).astype(float)/255; hs=np.asarray(im.convert('HSV')).astype(float); hd=hs[...,0]*360/255; sa=hs[...,1]/255; v=hs[...,2]/255
            fur=S(4,10,hd)*(1-S(36,44,hd))*S(.45,.62,sa)*S(.30,.42,v)
            out_=a*(1-fur[...,None])+np.asarray(paint(im,'#A9A6A6',.20,.7)).astype(float)/255*fur[...,None]
            cream=(1-S(.42,.55,sa))*S(.45,.6,v)*S(14,20,hd)*(1-S(48,60,hd)); out_=out_*(1-cream[...,None])+np.asarray(paint(im,'#F1ECE6',.62,1)).astype(float)/255*cream[...,None]
            paw=S(2,8,hd)*(1-S(30,38,hd))*(1-S(.19,.26,v))*S(.18,.3,sa); out_=out_*(1-paw[...,None])+np.asarray(paint(im,'#6E6A6C',.03,.7)).astype(float)/255*paw[...,None]
            navy=S(190,200,hd)*(1-S(250,262,hd))*S(.12,.20,sa); out_=out_*(1-navy[...,None])+np.asarray(paint(im,'#8C3F55',.034,.9)).astype(float)/255*navy[...,None]
            return Image.fromarray((np.clip(out_,0,1)*255).round().astype(np.uint8))
        names={p.GetName() for p in s.Traverse() if p.IsA(UsdShade.Material)}-{'FaceChestnut'}; recolour(names,'Cat',cloth)
    used={os.path.basename(UsdShade.Shader(p).GetInput('file').Get().path) for p in s.Traverse() if p.IsA(UsdShade.Shader) and UsdShade.Shader(p).GetInput('file')}
    for f in os.listdir(out+'/textures'):
        if f not in used: os.remove(out+'/textures/'+f)
    s.GetRootLayer().Export(out+'/b.usdc'); z=out+'.usdz'; os.path.exists(z) and os.remove(z); os.chdir(out); UsdUtils.CreateNewUsdzPackage('b.usdc',z); print(n,os.path.getsize(z)//1024,'KB',used)
if __name__=='__main__':
    for n in sys.argv[1:] or R: main(n)
