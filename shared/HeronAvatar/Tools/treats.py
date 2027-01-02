"""The treats, whole and bitten: python3 treats.py OUT_FOLDER
Each is a solid worked out from distances, cut by bites, then turned into a light mesh. It lies along +x with the end that is
eaten first at x = 0, its top at +y and its best side at +z, in metres in the space of a character that is 1 high.
Colours and shine are one small picture all treats share: a row for each surface, lighter to darker along it."""
import os,sys,io
import numpy as np
from concurrent.futures import ProcessPoolExecutor
from PIL import Image
from scipy.ndimage import gaussian_filter,map_coordinates
from skimage.measure import marching_cubes
import fast_simplification as fs
STEP=.0021
# name: dark, middle, light, roughness
ROWS=dict(crust=('#8a4212','#d08a35','#f3c67a',.55), crumb=('#e2b56c','#fbdc9c','#fff0c8',.88), gold=('#c2710d','#f2ac22','#ffdc70',.26),
 cake=('#e9a94c','#fbd98c','#fff0c4',.86), bean=('#1f0d06','#4a2411','#7d4625',.22), choc=('#4d2714','#7c4727','#a86f45',.66),
 shell=('#a5632a','#dda356','#f4d08f',.62), custard=('#f1b53c','#fbd670','#ffeba6',.30), red=('#a30d22','#dd2438','#f6646c',.16),
 blue=('#1b2250','#37468c','#7d8dc6',.34), leaf=('#2f6b2a','#57a043','#97cf6e',.5), ink=('#0d0a09','#1b1512','#3a2f29',.12), white=('#e9e2d4','#fbf7ee','#ffffff',.3))
NAMES=list(ROWS); H=16
def rgb(h): return np.array([int(h[i:i+2],16) for i in (1,3,5)],float)
def noise(P,f,seed):
    r=np.random.default_rng(seed); g=gaussian_filter(r.standard_normal((32,32,32)),1.1,mode='wrap'); g/=np.abs(g).max(); return map_coordinates(g,(P*f).T%32,order=1,mode='grid-wrap')
def smin(a,b,k): h=np.clip(.5+.5*(b-a)/k,0,1); return b+(a-b)*h-k*h*(1-h)
def smax(a,b,k): return -smin(-a,-b,k)
def ell(P,c,r):
    q=(P-np.array(c))/np.array(r); n=np.linalg.norm(q,axis=-1); m=np.linalg.norm(q/np.array(r),axis=-1)+1e-9; return n*(n-1)/m
def ball(P,c,r): return np.linalg.norm(P-np.array(c),axis=-1)-r
def ease(a): a=np.clip(a,0,1); return a*a*(3-2*a)

# every treat gives parts: (distance, row, shade 0..1). The nearest part paints a point.
def croissant(P):
    L=.285; x=P[:,0]; s=x/L*2-1                                    # -1..1 along it
    cy=-.018*s*s+.004; cz=.052*(s*s)-.012                           # both horns come toward whoever looks
    y=P[:,1]-cy; z=P[:,2]-cz
    n=6.5; u=(s*.5+.5)*n; roll=u-np.floor(u); R=.047*np.sqrt(np.clip(1-np.abs(s)**2.3,0,1))+.004
    a=np.arctan2(y,z); tilt=.33*np.sin(a*1.0)
    u=(s*.5+.5)*n+tilt*np.sign(-s+1e-9); roll=u-np.floor(u)
    step=(roll**.55)*(1-ease((roll-.9)/.1)); ridge=.0098*(step-.55)*np.clip(R/.03,0,1)
    leaf=.0011*np.sin(u*2*np.pi*5+noise(P,90,1)*2)
    r=np.sqrt((y*1.12)**2+z*z); d=(r-R-ridge-leaf-.0012*noise(P,210,2))*.72
    d=np.maximum(d,np.abs(x-L/2)-L/2)
    top=ease((y/np.maximum(R,.01)+.9)/1.9); shade=.93-.62*top*(.35+.65*step)-.18*noise(P,70,3)
    return L,[(d,'crust',shade)]
def fish(P):
    L=.30; x,y,z=P.T
    b=ell(P,(.098,0,0),(.100,.060,.034)); b=smin(b,ell(P,(.185,.002,0),(.060,.026,.019)),.030)
    def fin(c,ang,l,w,t):
        co,si=np.cos(ang),np.sin(ang); q=P-np.array(c); u=q[:,0]*co+q[:,1]*si; v=-q[:,0]*si+q[:,1]*co
        e=ell(np.c_[u-l/2,v,q[:,2]],(0,0,0),(l/2,w,t)); ray=.0011*np.cos(np.arctan2(v,u+.02)*26); return e-ray
    tail=smin(fin((.212,.004,0),.62,.088,.022,.012),fin((.212,0,0),-.62,.088,.022,.012),.010)
    top=fin((.072,.040,0),.36,.100,.026,.011); low=fin((.100,-.042,0),-.55,.060,.017,.010)
    d=smin(smin(smin(b,tail,.014),top,.010),low,.010)
    side=fin((.082,-.012,.030),-.30,.060,.017,.010)
    sidel=ell(P*[1,1,-1],(.108,-.018,.030),(.030,.015,.010))
    d=smin(d,side,.004); d=smin(d,sidel,.006)
    # scales behind the gill, in rows
    row=np.round((x-.07)/.0155); off=(row%2)*.5; col=np.round(y/.0165-off)+off
    q=np.hypot((x-.07)-row*.0155+.004,(y-col*.0165)*.94); body=ease((x-.068)/.01)*(1-ease((x-.188)/.02))*ease((.046-np.abs(y))/.012)*(side>.003)
    d=d-.0021*body*(1-np.clip(q/.0105,0,1)**2)
    gill=np.abs(np.hypot(x-.022,y*.92)-.042); d=d+.0026*np.exp(-(gill/.0026)**2)*(np.abs(y)<.040)*(x>.03)
    smile=np.abs(np.hypot(x-.022,y-.004)-.020); d=d+.0022*np.exp(-(smile/.0019)**2)*(y<-.010)*(x<.032)
    sh=.55-.30*ease((y+.05)/.1)+.22*noise(P,60,4); fins=np.minimum(np.minimum(tail,top),np.minimum(low,side)); sh=np.where(fins<b,sh+.16,sh); sh=sh+.35*body*np.clip(q/.0105,0,1)**3*.6
    parts=[(d*.8,'gold',sh)]
    return L,parts
def eyes():
    """Round enough to see oneself in, so they are made apart from the fish."""
    V,N,U,T=[],[],[],[]; a,b=np.meshgrid(np.linspace(0,2*np.pi,21),np.linspace(0,np.pi,13)); n=np.stack([np.cos(a)*np.sin(b),np.cos(b),np.sin(a)*np.sin(b)],-1).reshape(-1,3); q=np.arange(12*21).reshape(12,21)[:,:-1].ravel(); tri=np.r_[np.c_[q,q+1,q+21],np.c_[q+1,q+22,q+21]]
    for side in (1,-1):
        for c,r,row,sh in [((.040,.015,.0235),(.0150,.0160,.0090),'white',.3),((.0385,.0155,.0292),(.0098,.0110,.0052),'ink',.45),((.0350,.0205,.0335),(.0031,.0034,.0016),'white',0.02)]:
            f=np.array([1,1,side]); m=n/np.array(r); m/=np.linalg.norm(m,axis=1)[:,None]; t=tri if side<0 else tri[:,::-1]; T.append((t if True else t)+sum(map(len,V))); V.append((n*r+c)*f); N.append(m*f); U.append(np.tile([sh,1-(NAMES.index(row)+.5)/len(NAMES)],(len(n),1)))
    return np.concatenate(V),np.concatenate(N),np.concatenate(U),np.concatenate(T)
def bean(P):
    L=.185; x,y,z=P.T; d=ell(P,(L/2,0,-.006),(L/2,.060,.050))
    d=smax(d,-(z+.046),.02)
    c=.012*np.sin((x/L-.5)*2*np.pi*.95); g=np.abs(y-c); deep=.017*np.sqrt(np.clip(1-((x/L-.5)*2.02)**2,0,1))
    d=d+deep*np.exp(-(g/.0062)**2)*(z>0)-.0032*np.exp(-((g-.013)/.008)**2)*(z>0)*(deep>.004)
    sh=.58-.35*ease((y+.05)/.11)+.16*noise(P,38,5)+.35*np.exp(-(g/.005)**2)*(z>0)+.10*noise(P*[.25,1,1],160,6)
    return L,[(d*.85-.0006*noise(P*[.3,1,1],170,7),'bean',sh)]
def tart(P):
    """Round, and stood on its edge a little so the fruit looks at whoever looks. Made lying flat, then turned."""
    L=.215; c=np.array([L/2,0,0]); t=1.02; co,si=np.cos(t),np.sin(t); q=P-c; X=q[:,0]; Y=q[:,1]*co+q[:,2]*si; Z=-q[:,1]*si+q[:,2]*co; Q=np.c_[X,Y,Z]
    r=np.hypot(X,Z); a=np.arctan2(Z,X); R=.0945+.19*Y+.0032*np.cos(a*26)
    out=np.maximum(r-R,np.abs(Y)-.026); out=smax(r-R,np.abs(Y)-.0255,.006); well=smax(r-(R-.0135),-(Y-.004),.004); d=smax(out,-well,.004)-.0008*noise(Q,150,8)
    parts=[(d*.9,'shell',.55-.5*ease((Y+.02)/.05)+.25*noise(Q,60,9)+.15*np.cos(a*26))]
    cus=smax(r-(R-.010),np.abs(Y-.004)-.013-.0022*noise(Q,45,10),.005); parts.append((cus,'custard',.5-.3*noise(Q,40,11)))
    def straw(x,z,ang,s=1.0):
        co,si=np.cos(ang),np.sin(ang); u=(X-x)*co+(Z-z)*si; v=-(X-x)*si+(Z-z)*co; h=Y-.016
        k=1-.42*np.clip(u/(.030*s)*.5+.5,0,1)**1.4; e=ell(np.c_[u,h,v/np.maximum(k,.3)],(0,.004,0),(.0315*s,.0225*s,.0245*s))*.75
        su=np.round(u/.0095); sv=np.round(v/.0085-(su%2)*.5)+(su%2)*.5; pit=np.hypot(u-su*.0095,(v-sv*.0085)*1.3); hole=np.clip(1-pit/.0027,0,1)
        leafd=min_leaf(u+.030*s,h-.010,v,s)
        return [(e+.0013*hole,'red',.42-.3*ease(h/.03)+.5*ease((-.5*.031*s-u)/.010)*-.5-.9*hole*0+.25*noise(Q,70,12)),(leafd,'leaf',.4+.4*noise(Q,90,13))]
    def min_leaf(u,h,v,s):
        d=9.
        for k in (-.9,0,.9):
            co,si=np.cos(k),np.sin(k); uu=u*co+v*si; vv=-u*si+v*co; d=np.minimum(d,ell(np.c_[uu-.006,h-.10*np.abs(uu),vv],(0,0,0),(.0125*s,.0036,.0052*s)))
        return d
    for x,z,g,s in [(-.040,.020,2.6,1.0),(.030,-.030,-.7,1.02),(.026,.044,1.0,.98)]: parts+=straw(x,z,g,s)
    rr=np.random.default_rng(3)
    for x,z,s in [(-.034,-.036,.0165),(-.006,-.056,.0145),(-.004,.004,.0170),(-.006,.060,.0150),(.060,.004,.0165),(-.068,-.010,.0140),(.064,-.032,.012),(-.030,.058,.012)]:
        b=np.linalg.norm(np.c_[X-x,Y-.022,Z-z],axis=1)-s; top=np.hypot(X-x,Z-z); star=np.exp(-((top-.0052)/.0019)**2)*(Y>.022); b=b+.0016*star+.0014*np.exp(-(top/.003)**2)*(Y>.022)
        parts.append((b,'blue',.55-.45*ease((Y-.018)/.022)+.45*star+.2*noise(Q,110,14)))
    return L,parts
TREATS=dict(WarmCroissant=(croissant,'crumb',(.30,.63)),GoldenFish=(fish,'cake',(.25,.58)),EspressoBean=(bean,'choc',(.34,.67)),BerryTart=(tart,'cake',(.33,.66)))
INSIDE=dict(WarmCroissant=.0052,GoldenFish=.0050,EspressoBean=.0042,BerryTart=.0085)

def bite(P,at,seed):
    """Outside is what is left. A round mouth, a little from above and the front, with the marks of teeth."""
    d=9.
    for j in range(-3,4):
        r=.036+.004*np.cos(j*2.1+seed); c=np.array([at-.030+.007*np.cos(j*1.7+seed*2)+.006*(j==0),.006+j*.041,.014]); q=(P-c)*[1,1,.52]; n=np.linalg.norm(q,axis=1)+1e-9; a=np.arctan2(q[:,1],q[:,0]+.004)
        d=np.minimum(d,n-r-.0021*np.abs(np.sin(a*4.5+seed+j)))
    return np.minimum(d-.0022*noise(P,120,20+seed),P[:,0]-(at-.024)-.004*noise(P,70,30+seed))
def mesh(job):
    name,k,tris=job; f,inner,cuts=TREATS[name]
    lo=np.array([-.012,-.105,-.085]); hi=np.array([.320,.105,.095]); n=np.ceil((hi-lo)/STEP).astype(int); g=np.stack(np.meshgrid(*[lo[i]+np.arange(n[i])*STEP for i in range(3)],indexing='ij'),-1).reshape(-1,3).astype(np.float32)
    def solid(P):
        L,parts=f(P); d=np.min([p[0] for p in parts],0)
        return L,parts,d
    L,_,d=solid(g); at=[0]+[c*L for c in cuts]
    if k: d=np.maximum(d,-bite(g,at[k],k))
    v,t,_,_=marching_cubes(d.reshape(n),0,spacing=(STEP,)*3); v+=lo
    # only the largest piece: a bite leaves no crumbs in the air
    from scipy.sparse import coo_matrix; from scipy.sparse.csgraph import connected_components
    e=np.r_[t[:,:2],t[:,1:]]; lab=connected_components(coo_matrix((np.ones(len(e)),e.T),shape=(len(v),)*2))[1]; keep=lab==np.bincount(lab).argmax(); t=t[keep[t[:,0]]]; u,i=np.unique(t,return_inverse=True); v=v[u]; t=i.reshape(-1,3)
    v,t=fs.simplify(v.astype(np.float32),t.astype(np.int32),target_count=tris)
    def total(P):
        _,parts,d=solid(P); return np.maximum(d,-bite(P,at[k],k)) if k else d
    h=.0011; N=np.stack([total(v+np.eye(3)[i]*h)-total(v-np.eye(3)[i]*h) for i in range(3)],1); N/=np.linalg.norm(N,axis=1)[:,None]+1e-9
    # which surface a triangle belongs to
    def paint(P):
        _,parts,d=solid(P); D=np.array([p[0] for p in parts]); w=D.argmin(0); row=np.array([NAMES.index(p[1]) for p in parts])[w]; sh=np.array([p[2] for p in parts])[w,np.arange(len(P))]
        if k:
            cut=-bite(P,at[k],k)>d+.0004; deep=-d; fruit=np.isin(row,[NAMES.index(x) for x in ('red','blue','custard')]); inn=cut&(deep>INSIDE[name]*.55)&~fruit
            # the baked edge stays darker, then the soft inside
            sh=np.where(inn,.42-.55*noise(P,150,40)-.25*ease(deep/.03)+.5*(1-ease((deep-INSIDE[name]*.5)/.004)),np.where(cut,sh*.5+(.02 if name!='WarmCroissant' else .2),sh)); row=np.where(inn,NAMES.index(inner),row)
        return row,np.clip(sh,.02,.98)
    face=paint(v[t].mean(1))[0]; pv=paint(v); key=t.ravel()*len(NAMES)+np.repeat(face,3); u,i=np.unique(key,return_inverse=True); src=u//len(NAMES); row=u%len(NAMES)
    shade=pv[1][src]; other=pv[0][src]!=row; shade=np.where(other,.45,shade)
    v,N,uv,t=v[src],N[src],np.c_[shade,1-(row+.5)/len(NAMES)],i.reshape(-1,3)
    if name=='GoldenFish' and k==0: e=eyes(); t=np.r_[t,e[3]+len(v)]; v,N,uv=np.r_[v,e[0]],np.r_[N,e[1]],np.r_[uv,e[2]]
    # every triangle faces out
    w=np.einsum('ij,ij->i',np.cross(v[t[:,1]]-v[t[:,0]],v[t[:,2]]-v[t[:,0]]),N[t].sum(1))<0; t[w]=t[w][:,::-1]
    return name,k,at,L,v,N,uv,t
def picture():
    A=np.zeros((H*len(NAMES),128,3)); R=np.zeros(A.shape[:2]); x=np.linspace(0,1,128)
    for i,(d,m,l,r) in enumerate(ROWS.values()):
        for c in range(3): A[i*H:(i+1)*H,:,c]=np.interp(x,[0,.5,1],[rgb(l)[c],rgb(m)[c],rgb(d)[c]])
        R[i*H:(i+1)*H]=r*255
    out=[]
    for a in (A,R):
        b=io.BytesIO(); Image.fromarray(a.round().astype(np.uint8)).save(b,'PNG',optimize=True); out.append(b.getvalue())
    return out
def write(folder,name,stages):
    from pxr import Usd,UsdGeom,UsdShade,Sdf,Vt,UsdUtils,Gf
    import tempfile; d=tempfile.mkdtemp(); col,rough=picture(); open(d+'/treat_color.png','wb').write(col); open(d+'/treat_rough.png','wb').write(rough)
    s=Usd.Stage.CreateNew(d+f'/{name}.usdc'); UsdGeom.SetStageUpAxis(s,'Y'); UsdGeom.SetStageMetersPerUnit(s,1); root=UsdGeom.Xform.Define(s,'/'+name); s.SetDefaultPrim(root.GetPrim())
    M=UsdShade.Material.Define(s,f'/{name}/Look/Treat'); sh=UsdShade.Shader.Define(s,f'/{name}/Look/Treat/Surface'); sh.CreateIdAttr('UsdPreviewSurface'); st=UsdShade.Shader.Define(s,f'/{name}/Look/Treat/st'); st.CreateIdAttr('UsdPrimvarReader_float2'); st.CreateInput('varname',Sdf.ValueTypeNames.String).Set('st')
    for file,inp,kind,out,space in (('treat_color.png','diffuseColor','Color3f','rgb','sRGB'),('treat_rough.png','roughness','Float','r','raw')):
        t=UsdShade.Shader.Define(s,f'/{name}/Look/Treat/{inp}'); t.CreateIdAttr('UsdUVTexture'); t.CreateInput('file',Sdf.ValueTypeNames.Asset).Set(file); t.CreateInput('sourceColorSpace',Sdf.ValueTypeNames.Token).Set(space)
        for w in ('wrapS','wrapT'): t.CreateInput(w,Sdf.ValueTypeNames.Token).Set('clamp')
        t.CreateInput('st',Sdf.ValueTypeNames.Float2).ConnectToSource(st.ConnectableAPI(),'result'); ty=getattr(Sdf.ValueTypeNames,'Float3' if out=='rgb' else 'Float'); t.CreateOutput(out,ty)
        sh.CreateInput(inp,getattr(Sdf.ValueTypeNames,kind)).ConnectToSource(t.ConnectableAPI(),out)
    st.CreateOutput('result',Sdf.ValueTypeNames.Float2); sh.CreateInput('metallic',Sdf.ValueTypeNames.Float).Set(0.); M.CreateSurfaceOutput().ConnectToSource(sh.ConnectableAPI(),'surface')
    for k,(v,n,uv,t) in enumerate(stages):
        m=UsdGeom.Mesh.Define(s,f'/{name}/bite{k}'); m.CreatePointsAttr(Vt.Vec3fArray.FromNumpy(v.astype(np.float32).round(5))); m.CreateFaceVertexCountsAttr(Vt.IntArray([3]*len(t))); m.CreateFaceVertexIndicesAttr(Vt.IntArray.FromNumpy(t.ravel().astype(np.int32)))
        m.CreateNormalsAttr(Vt.Vec3fArray.FromNumpy(n.astype(np.float32).round(3))); m.SetNormalsInterpolation('vertex'); m.CreateSubdivisionSchemeAttr('none'); m.CreateExtentAttr([Gf.Vec3f(*map(float,v.min(0))),Gf.Vec3f(*map(float,v.max(0)))])
        UsdGeom.PrimvarsAPI(m).CreatePrimvar('st',Sdf.ValueTypeNames.TexCoord2fArray,'vertex').Set(Vt.Vec2fArray.FromNumpy(uv.astype(np.float32).round(4))); UsdShade.MaterialBindingAPI.Apply(m.GetPrim()).Bind(M)
    s.Save(); UsdUtils.CreateNewUsdzPackage(Sdf.AssetPath(d+f'/{name}.usdc'),f'{folder}/{name}.usdz')
if __name__=='__main__':
    folder=sys.argv[1]; os.makedirs(folder,exist_ok=True); want=sys.argv[2:] or list(TREATS)
    with ProcessPoolExecutor(4) as e: R=list(e.map(mesh,[(n,k,[6400,5200,3600][k] if n=='BerryTart' else [4600,3900,2700][k]) for n in want for k in range(3)]))
    for n in want:
        rs=[r for r in R if r[0]==n]; write(folder,n,[r[4:] for r in rs]); print(n,'long',rs[0][3],'cuts',[round(float(a),4) for a in rs[0][2]],[len(r[7]) for r in rs],os.path.getsize(f'{folder}/{n}.usdz'))
